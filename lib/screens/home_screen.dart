import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:local_auth/local_auth.dart';
import '../theme/app_theme.dart';
import '../services/database_service.dart';
import '../services/localization_service.dart';
import '../services/ssh_session_manager.dart';
import '../services/key_storage_service.dart';
import '../widgets/app_lock_gate.dart';
import 'terminal_screen.dart';
import 'keys_screen.dart';
import 'add_host_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  List<SshHost> _hosts = [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _loadHosts();
  }

  Future<void> _loadHosts() async {
    final hosts = await DatabaseService.getHosts();
    setState(() {
      _hosts = hosts;
      _loading = false;
    });
  }

  Future<void> _toggleAppLock() async {
    final auth = LocalAuthentication();
    try {
      final supported = await auth.isDeviceSupported();
      if (!supported) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Device authentication is not available on this device.')),
          );
        }
        return;
      }
      final authenticated = await auth.authenticate(
        localizedReason: AppLockGate.isEnabled
            ? 'Confirm to disable the app lock'
            : 'Confirm to enable the app lock',
        options: const AuthenticationOptions(
          biometricOnly: false,
          stickyAuth: true,
        ),
      );
      if (!authenticated || !mounted) return;
      await AppLockGate.setEnabled(!AppLockGate.isEnabled);
      if (!mounted) return;
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(AppLockGate.isEnabled
              ? 'App lock enabled. SSH screens will be locked in the background.'
              : 'App lock disabled.'),
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update app lock: $e')),
        );
      }
    }
  }

  Future<void> _exportHosts() async {
    try {
      final hosts = await DatabaseService.getHosts();
      final payload = hosts.map((host) => {
        'label': host.label,
        'host': host.host,
        'port': host.port,
        'username': host.username,
        'authType': host.authType,
        'keyId': host.keyId,
      }).toList();
      final bytes = Uint8List.fromList(utf8.encode(
        const JsonEncoder.withIndent('  ').convert({
          'format': 'terminal-ssh-hosts',
          'version': 1,
          'hosts': payload,
        }),
      ));
      try {
        final savedPath = await FilePicker.platform.saveFile(
          dialogTitle: 'Export SSH hosts',
          fileName: 'ssh-hosts.json',
          bytes: bytes,
          type: FileType.custom,
          allowedExtensions: ['json'],
        );
        if (savedPath == null) return;
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Host profiles exported to $savedPath')),
          );
        }
      } catch (pickerError) {
        // Some desktop file-picker backends cannot write supplied bytes.
        // Keep export available by writing a copy to the app documents folder.
        final directory = await getApplicationDocumentsDirectory();
        final fallback = File('${directory.path}/ssh-hosts.json');
        await fallback.writeAsBytes(bytes, flush: true);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('File picker unavailable ($pickerError). Export saved to ${fallback.path}')),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Export failed: $e')),
        );
      }
    }
  }

  Future<void> _importHosts() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.single;
      final raw = file.bytes != null
          ? utf8.decode(file.bytes!)
          : await File(file.path!).readAsString();
      final decoded = jsonDecode(raw);
      if (decoded is! Map ||
          decoded['format'] != 'terminal-ssh-hosts' ||
          decoded['version'] != 1 ||
          decoded['hosts'] is! List) {
        throw const FormatException('Unsupported SSH host export format');
      }

      final existing = await DatabaseService.getHosts();
      final existingKeys = existing
          .map((host) => '${host.host.toLowerCase()}:${host.port}:${host.username.toLowerCase()}')
          .toSet();
      var imported = 0;
      var skipped = 0;
      var missingKeys = 0;
      for (final entry in decoded['hosts'] as List) {
        if (entry is! Map) {
          skipped++;
          continue;
        }
        final label = entry['label'];
        final hostName = entry['host'];
        final username = entry['username'];
        final portValue = entry['port'];
        final port = portValue is int ? portValue : int.tryParse('$portValue');
        if (label is! String || label.trim().isEmpty ||
            hostName is! String || hostName.trim().isEmpty ||
            username is! String || username.trim().isEmpty ||
            port == null || port < 1 || port > 65535) {
          skipped++;
          continue;
        }
        final key = '${hostName.toLowerCase()}:$port:${username.toLowerCase()}';
        if (existingKeys.contains(key)) {
          skipped++;
          continue;
        }
        var authType = entry['authType'] == 'key' ? 'key' : 'password';
        String? keyId = entry['keyId'] is String ? entry['keyId'] as String : null;
        if (authType == 'key' &&
            (keyId == null || await KeyStorageService.getKeyPem(keyId) == null)) {
          authType = 'password';
          keyId = null;
          missingKeys++;
        }
        await DatabaseService.insertHost(SshHost(
          label: label.trim(),
          host: hostName.trim(),
          port: port,
          username: username.trim(),
          authType: authType,
          keyId: keyId,
        ));
        existingKeys.add(key);
        imported++;
      }
      await _loadHosts();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(
            'Imported $imported host(s); skipped $skipped duplicate/invalid entries'
            '${missingKeys > 0 ? '. $missingKeys key-based host(s) need a key selected again' : ''}.',
          )),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Import failed: $e')),
        );
      }
    }
  }


  Future<void> _importSshConfig() async {
    try {
      final picked = await FilePicker.platform.pickFiles(withData: true);
      if (picked == null || picked.files.isEmpty) return;
      final file = picked.files.single;
      final raw = file.bytes != null
          ? utf8.decode(file.bytes!, allowMalformed: true)
          : await File(file.path!).readAsString();
      final entries = <Map<String, String>>[];
      Map<String, String>? current;
      void finishBlock() {
        if (current == null) return;
        final aliases = current!['_aliases']?.split(' ') ?? const <String>[];
        for (final alias in aliases) {
          if (alias.isEmpty || alias.contains('*') || alias.contains('?') || alias.startsWith('!')) continue;
          entries.add({
            'alias': alias,
            'host': current!['hostname'] ?? alias,
            'user': current!['user'] ?? Platform.environment['USER'] ?? Platform.environment['USERNAME'] ?? 'root',
            'port': current!['port'] ?? '22',
          });
        }
      }

      for (final rawLine in const LineSplitter().convert(raw)) {
        final line = rawLine.trim();
        if (line.isEmpty || line.startsWith('#')) continue;
        final match = RegExp(r'^([A-Za-z][A-Za-z0-9]*)\\s+(.+?)\\s*
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: AppTheme.card,
        title: Text(LocalizationService.translate('delete_host_confirm'), style: const TextStyle(color: AppTheme.textPrimary)),
        content: Text(
          '${host.label} (${host.host})',
          style: const TextStyle(color: AppTheme.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(LocalizationService.translate('cancel'), style: const TextStyle(color: AppTheme.textSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(LocalizationService.translate('delete'), style: const TextStyle(color: AppTheme.danger)),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await DatabaseService.deleteHost(host.id!);
      _loadHosts();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: AppTheme.accent.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppTheme.accent.withValues(alpha: 0.3)),
              ),
              child: const Icon(Icons.terminal, color: AppTheme.accent, size: 18),
            ),
            const SizedBox(width: 10),
            Text(LocalizationService.translate('app_title')),
          ],
        ),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.import_export, color: AppTheme.textSecondary),
            tooltip: 'Import or export hosts',
            onSelected: (value) {
              if (value == 'import') _importHosts();
              if (value == 'export') _exportHosts();
              if (value == 'ssh_config') _importSshConfig();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'import', child: Text('Import hosts (JSON)')),
              PopupMenuItem(value: 'export', child: Text('Export hosts (JSON)')),
              PopupMenuItem(value: 'ssh_config', child: Text('Import OpenSSH config')),
            ],
          ),
          if (!Platform.isLinux)
            IconButton(
              icon: Icon(
                AppLockGate.isEnabled ? Icons.lock : Icons.lock_open,
                color: AppTheme.accent,
              ),
              tooltip: AppLockGate.isEnabled
                  ? 'Disable app lock'
                  : 'Enable app lock',
              onPressed: _toggleAppLock,
            ),
          IconButton(
            icon: const Icon(Icons.vpn_key_outlined, color: AppTheme.accentPurple),
            tooltip: LocalizationService.translate('keys_title'),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const KeysScreen()),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: AppTheme.accent))
          : _hosts.isEmpty
              ? _buildEmpty()
              : _buildHostList(),
      floatingActionButton: FloatingActionButton(
        onPressed: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const AddHostScreen()),
          );
          _loadHosts();
        },
        backgroundColor: AppTheme.accent,
        foregroundColor: AppTheme.bg,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.white24, width: 1.5),
        ),
        child: const Icon(Icons.add, size: 28),
      ),
    );
  }

  Widget _buildEmpty() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: AppTheme.card,
              shape: BoxShape.circle,
              border: Border.all(color: AppTheme.border),
            ),
            child: const Icon(Icons.dns_outlined, color: AppTheme.textSecondary, size: 48),
          ),
          const SizedBox(height: 20),
          Text(
            LocalizationService.translate('no_hosts'),
            style: const TextStyle(color: AppTheme.textPrimary, fontSize: 18, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            LocalizationService.translate('add_host_start'),
            style: const TextStyle(color: AppTheme.textSecondary, fontSize: 14),
          ),
        ],
      ),
    );
  }

  Widget _buildHostList() {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _hosts.length,
      itemBuilder: (ctx, i) {
        final host = _hosts[i];
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _HostCard(
            host: host,
            onTap: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => TerminalScreen(host: host)),
              );
              _loadHosts();
            },
            onDelete: () => _deleteHost(host),
            onEdit: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => AddHostScreen(editHost: host)),
              );
              _loadHosts();
            },
          ),
        );
      },
    );
  }
}

class _HostCard extends StatelessWidget {
  final SshHost host;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onEdit;

  const _HostCard({
    required this.host,
    required this.onTap,
    required this.onDelete,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final isKey = host.authType == 'key';
    final activeSession = host.id != null ? SshSessionManager.getSession(host.id!) : null;
    final isConnected = activeSession != null && activeSession.connected;

    return Material(
      color: AppTheme.card,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isConnected 
                  ? AppTheme.accentGreen.withValues(alpha: 0.5) 
                  : AppTheme.border,
              width: isConnected ? 1.5 : 1.0,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: isConnected
                      ? AppTheme.accentGreen.withValues(alpha: 0.1)
                      : AppTheme.accent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isConnected
                        ? AppTheme.accentGreen.withValues(alpha: 0.3)
                        : AppTheme.accent.withValues(alpha: 0.3),
                  ),
                ),
                child: Icon(
                  Icons.computer,
                  color: isConnected ? AppTheme.accentGreen : AppTheme.accent,
                  size: 22,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            host.label,
                            style: const TextStyle(
                              color: AppTheme.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (isConnected) ...[
                          const SizedBox(width: 8),
                          Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                              color: AppTheme.accentGreen,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${host.username}@${host.host}:${host.port}',
                      style: const TextStyle(color: AppTheme.textSecondary, fontSize: 12),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: isKey
                      ? AppTheme.accentPurple.withValues(alpha: 0.15)
                      : AppTheme.accentGreen.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: isKey
                        ? AppTheme.accentPurple.withValues(alpha: 0.4)
                        : AppTheme.accentGreen.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isKey ? Icons.vpn_key : Icons.lock_outline,
                      size: 11,
                      color: isKey ? AppTheme.accentPurple : AppTheme.accentGreen,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      isKey ? 'key' : 'pwd',
                      style: TextStyle(
                        color: isKey ? AppTheme.accentPurple : AppTheme.accentGreen,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                color: AppTheme.card,
                icon: const Icon(Icons.more_vert, color: AppTheme.textSecondary, size: 20),
                onSelected: (v) {
                  if (v == 'edit') onEdit();
                  if (v == 'delete') onDelete();
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'edit',
                    child: Row(children: [
                      const Icon(Icons.edit_outlined, color: AppTheme.accent, size: 16),
                      const SizedBox(width: 10),
                      Text(LocalizationService.translate('edit_host'), style: const TextStyle(color: AppTheme.textPrimary)),
                    ]),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    child: Row(children: [
                      const Icon(Icons.delete_outline, color: AppTheme.danger, size: 16),
                      const SizedBox(width: 10),
                      Text(LocalizationService.translate('delete'), style: const TextStyle(color: AppTheme.danger)),
                    ]),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
).firstMatch(line);
        if (match == null) continue;
        final key = match.group(1)!.toLowerCase();
        final value = match.group(2)!.trim().replaceAll(RegExp(r'\\s+#.*
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: AppTheme.card,
        title: Text(LocalizationService.translate('delete_host_confirm'), style: const TextStyle(color: AppTheme.textPrimary)),
        content: Text(
          '${host.label} (${host.host})',
          style: const TextStyle(color: AppTheme.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(LocalizationService.translate('cancel'), style: const TextStyle(color: AppTheme.textSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(LocalizationService.translate('delete'), style: const TextStyle(color: AppTheme.danger)),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await DatabaseService.deleteHost(host.id!);
      _loadHosts();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: AppTheme.accent.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppTheme.accent.withValues(alpha: 0.3)),
              ),
              child: const Icon(Icons.terminal, color: AppTheme.accent, size: 18),
            ),
            const SizedBox(width: 10),
            Text(LocalizationService.translate('app_title')),
          ],
        ),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.import_export, color: AppTheme.textSecondary),
            tooltip: 'Import or export hosts',
            onSelected: (value) {
              if (value == 'import') _importHosts();
              if (value == 'export') _exportHosts();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'import', child: Text('Import hosts (JSON)')),
              PopupMenuItem(value: 'export', child: Text('Export hosts (JSON)')),
            ],
          ),
          if (!Platform.isLinux)
            IconButton(
              icon: Icon(
                AppLockGate.isEnabled ? Icons.lock : Icons.lock_open,
                color: AppTheme.accent,
              ),
              tooltip: AppLockGate.isEnabled
                  ? 'Disable app lock'
                  : 'Enable app lock',
              onPressed: _toggleAppLock,
            ),
          IconButton(
            icon: const Icon(Icons.vpn_key_outlined, color: AppTheme.accentPurple),
            tooltip: LocalizationService.translate('keys_title'),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const KeysScreen()),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: AppTheme.accent))
          : _hosts.isEmpty
              ? _buildEmpty()
              : _buildHostList(),
      floatingActionButton: FloatingActionButton(
        onPressed: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const AddHostScreen()),
          );
          _loadHosts();
        },
        backgroundColor: AppTheme.accent,
        foregroundColor: AppTheme.bg,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.white24, width: 1.5),
        ),
        child: const Icon(Icons.add, size: 28),
      ),
    );
  }

  Widget _buildEmpty() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: AppTheme.card,
              shape: BoxShape.circle,
              border: Border.all(color: AppTheme.border),
            ),
            child: const Icon(Icons.dns_outlined, color: AppTheme.textSecondary, size: 48),
          ),
          const SizedBox(height: 20),
          Text(
            LocalizationService.translate('no_hosts'),
            style: const TextStyle(color: AppTheme.textPrimary, fontSize: 18, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            LocalizationService.translate('add_host_start'),
            style: const TextStyle(color: AppTheme.textSecondary, fontSize: 14),
          ),
        ],
      ),
    );
  }

  Widget _buildHostList() {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _hosts.length,
      itemBuilder: (ctx, i) {
        final host = _hosts[i];
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _HostCard(
            host: host,
            onTap: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => TerminalScreen(host: host)),
              );
              _loadHosts();
            },
            onDelete: () => _deleteHost(host),
            onEdit: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => AddHostScreen(editHost: host)),
              );
              _loadHosts();
            },
          ),
        );
      },
    );
  }
}

class _HostCard extends StatelessWidget {
  final SshHost host;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onEdit;

  const _HostCard({
    required this.host,
    required this.onTap,
    required this.onDelete,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final isKey = host.authType == 'key';
    final activeSession = host.id != null ? SshSessionManager.getSession(host.id!) : null;
    final isConnected = activeSession != null && activeSession.connected;

    return Material(
      color: AppTheme.card,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isConnected 
                  ? AppTheme.accentGreen.withValues(alpha: 0.5) 
                  : AppTheme.border,
              width: isConnected ? 1.5 : 1.0,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: isConnected
                      ? AppTheme.accentGreen.withValues(alpha: 0.1)
                      : AppTheme.accent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isConnected
                        ? AppTheme.accentGreen.withValues(alpha: 0.3)
                        : AppTheme.accent.withValues(alpha: 0.3),
                  ),
                ),
                child: Icon(
                  Icons.computer,
                  color: isConnected ? AppTheme.accentGreen : AppTheme.accent,
                  size: 22,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            host.label,
                            style: const TextStyle(
                              color: AppTheme.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (isConnected) ...[
                          const SizedBox(width: 8),
                          Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                              color: AppTheme.accentGreen,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${host.username}@${host.host}:${host.port}',
                      style: const TextStyle(color: AppTheme.textSecondary, fontSize: 12),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: isKey
                      ? AppTheme.accentPurple.withValues(alpha: 0.15)
                      : AppTheme.accentGreen.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: isKey
                        ? AppTheme.accentPurple.withValues(alpha: 0.4)
                        : AppTheme.accentGreen.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isKey ? Icons.vpn_key : Icons.lock_outline,
                      size: 11,
                      color: isKey ? AppTheme.accentPurple : AppTheme.accentGreen,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      isKey ? 'key' : 'pwd',
                      style: TextStyle(
                        color: isKey ? AppTheme.accentPurple : AppTheme.accentGreen,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                color: AppTheme.card,
                icon: const Icon(Icons.more_vert, color: AppTheme.textSecondary, size: 20),
                onSelected: (v) {
                  if (v == 'edit') onEdit();
                  if (v == 'delete') onDelete();
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'edit',
                    child: Row(children: [
                      const Icon(Icons.edit_outlined, color: AppTheme.accent, size: 16),
                      const SizedBox(width: 10),
                      Text(LocalizationService.translate('edit_host'), style: const TextStyle(color: AppTheme.textPrimary)),
                    ]),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    child: Row(children: [
                      const Icon(Icons.delete_outline, color: AppTheme.danger, size: 16),
                      const SizedBox(width: 10),
                      Text(LocalizationService.translate('delete'), style: const TextStyle(color: AppTheme.danger)),
                    ]),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
), '');
        if (key == 'host') {
          finishBlock();
          current = {'_aliases': value.split(RegExp(r'\\s+')).join(' ')};
        } else if (current != null && ['hostname', 'user', 'port'].contains(key)) {
          current![key] = value.replaceAll(RegExp(r'''^["']|["']
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: AppTheme.card,
        title: Text(LocalizationService.translate('delete_host_confirm'), style: const TextStyle(color: AppTheme.textPrimary)),
        content: Text(
          '${host.label} (${host.host})',
          style: const TextStyle(color: AppTheme.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(LocalizationService.translate('cancel'), style: const TextStyle(color: AppTheme.textSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(LocalizationService.translate('delete'), style: const TextStyle(color: AppTheme.danger)),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await DatabaseService.deleteHost(host.id!);
      _loadHosts();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: AppTheme.accent.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppTheme.accent.withValues(alpha: 0.3)),
              ),
              child: const Icon(Icons.terminal, color: AppTheme.accent, size: 18),
            ),
            const SizedBox(width: 10),
            Text(LocalizationService.translate('app_title')),
          ],
        ),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.import_export, color: AppTheme.textSecondary),
            tooltip: 'Import or export hosts',
            onSelected: (value) {
              if (value == 'import') _importHosts();
              if (value == 'export') _exportHosts();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'import', child: Text('Import hosts (JSON)')),
              PopupMenuItem(value: 'export', child: Text('Export hosts (JSON)')),
            ],
          ),
          if (!Platform.isLinux)
            IconButton(
              icon: Icon(
                AppLockGate.isEnabled ? Icons.lock : Icons.lock_open,
                color: AppTheme.accent,
              ),
              tooltip: AppLockGate.isEnabled
                  ? 'Disable app lock'
                  : 'Enable app lock',
              onPressed: _toggleAppLock,
            ),
          IconButton(
            icon: const Icon(Icons.vpn_key_outlined, color: AppTheme.accentPurple),
            tooltip: LocalizationService.translate('keys_title'),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const KeysScreen()),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: AppTheme.accent))
          : _hosts.isEmpty
              ? _buildEmpty()
              : _buildHostList(),
      floatingActionButton: FloatingActionButton(
        onPressed: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const AddHostScreen()),
          );
          _loadHosts();
        },
        backgroundColor: AppTheme.accent,
        foregroundColor: AppTheme.bg,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.white24, width: 1.5),
        ),
        child: const Icon(Icons.add, size: 28),
      ),
    );
  }

  Widget _buildEmpty() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: AppTheme.card,
              shape: BoxShape.circle,
              border: Border.all(color: AppTheme.border),
            ),
            child: const Icon(Icons.dns_outlined, color: AppTheme.textSecondary, size: 48),
          ),
          const SizedBox(height: 20),
          Text(
            LocalizationService.translate('no_hosts'),
            style: const TextStyle(color: AppTheme.textPrimary, fontSize: 18, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            LocalizationService.translate('add_host_start'),
            style: const TextStyle(color: AppTheme.textSecondary, fontSize: 14),
          ),
        ],
      ),
    );
  }

  Widget _buildHostList() {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _hosts.length,
      itemBuilder: (ctx, i) {
        final host = _hosts[i];
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _HostCard(
            host: host,
            onTap: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => TerminalScreen(host: host)),
              );
              _loadHosts();
            },
            onDelete: () => _deleteHost(host),
            onEdit: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => AddHostScreen(editHost: host)),
              );
              _loadHosts();
            },
          ),
        );
      },
    );
  }
}

class _HostCard extends StatelessWidget {
  final SshHost host;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onEdit;

  const _HostCard({
    required this.host,
    required this.onTap,
    required this.onDelete,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final isKey = host.authType == 'key';
    final activeSession = host.id != null ? SshSessionManager.getSession(host.id!) : null;
    final isConnected = activeSession != null && activeSession.connected;

    return Material(
      color: AppTheme.card,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isConnected 
                  ? AppTheme.accentGreen.withValues(alpha: 0.5) 
                  : AppTheme.border,
              width: isConnected ? 1.5 : 1.0,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: isConnected
                      ? AppTheme.accentGreen.withValues(alpha: 0.1)
                      : AppTheme.accent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isConnected
                        ? AppTheme.accentGreen.withValues(alpha: 0.3)
                        : AppTheme.accent.withValues(alpha: 0.3),
                  ),
                ),
                child: Icon(
                  Icons.computer,
                  color: isConnected ? AppTheme.accentGreen : AppTheme.accent,
                  size: 22,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            host.label,
                            style: const TextStyle(
                              color: AppTheme.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (isConnected) ...[
                          const SizedBox(width: 8),
                          Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                              color: AppTheme.accentGreen,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${host.username}@${host.host}:${host.port}',
                      style: const TextStyle(color: AppTheme.textSecondary, fontSize: 12),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: isKey
                      ? AppTheme.accentPurple.withValues(alpha: 0.15)
                      : AppTheme.accentGreen.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: isKey
                        ? AppTheme.accentPurple.withValues(alpha: 0.4)
                        : AppTheme.accentGreen.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isKey ? Icons.vpn_key : Icons.lock_outline,
                      size: 11,
                      color: isKey ? AppTheme.accentPurple : AppTheme.accentGreen,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      isKey ? 'key' : 'pwd',
                      style: TextStyle(
                        color: isKey ? AppTheme.accentPurple : AppTheme.accentGreen,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                color: AppTheme.card,
                icon: const Icon(Icons.more_vert, color: AppTheme.textSecondary, size: 20),
                onSelected: (v) {
                  if (v == 'edit') onEdit();
                  if (v == 'delete') onDelete();
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'edit',
                    child: Row(children: [
                      const Icon(Icons.edit_outlined, color: AppTheme.accent, size: 16),
                      const SizedBox(width: 10),
                      Text(LocalizationService.translate('edit_host'), style: const TextStyle(color: AppTheme.textPrimary)),
                    ]),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    child: Row(children: [
                      const Icon(Icons.delete_outline, color: AppTheme.danger, size: 16),
                      const SizedBox(width: 10),
                      Text(LocalizationService.translate('delete'), style: const TextStyle(color: AppTheme.danger)),
                    ]),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
''), '');
        }
      }
      finishBlock();

      final existing = await DatabaseService.getHosts();
      final existingKeys = existing
          .map((host) => '${host.host.toLowerCase()}:${host.port}:${host.username.toLowerCase()}')
          .toSet();
      var imported = 0;
      var skipped = 0;
      for (final entry in entries) {
        final port = int.tryParse(entry['port'] ?? '');
        final hostName = entry['host'] ?? '';
        final username = entry['user'] ?? '';
        final alias = entry['alias'] ?? hostName;
        if (hostName.isEmpty || username.isEmpty || port == null || port < 1 || port > 65535) {
          skipped++;
          continue;
        }
        final key = '${hostName.toLowerCase()}:$port:${username.toLowerCase()}';
        if (existingKeys.contains(key)) {
          skipped++;
          continue;
        }
        await DatabaseService.insertHost(SshHost(
          label: alias,
          host: hostName,
          port: port,
          username: username,
          authType: 'password',
        ));
        existingKeys.add(key);
        imported++;
      }
      await _loadHosts();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(
            'SSH config: imported $imported host(s), skipped $skipped duplicate/unsupported entries. Select authentication for each imported host.',
          )),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('SSH config import failed: $e')),
        );
      }
    }
  }

  Future<void> _deleteHost(SshHost host) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: AppTheme.card,
        title: Text(LocalizationService.translate('delete_host_confirm'), style: const TextStyle(color: AppTheme.textPrimary)),
        content: Text(
          '${host.label} (${host.host})',
          style: const TextStyle(color: AppTheme.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(LocalizationService.translate('cancel'), style: const TextStyle(color: AppTheme.textSecondary)),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(LocalizationService.translate('delete'), style: const TextStyle(color: AppTheme.danger)),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await DatabaseService.deleteHost(host.id!);
      _loadHosts();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: AppTheme.accent.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppTheme.accent.withValues(alpha: 0.3)),
              ),
              child: const Icon(Icons.terminal, color: AppTheme.accent, size: 18),
            ),
            const SizedBox(width: 10),
            Text(LocalizationService.translate('app_title')),
          ],
        ),
        actions: [
          PopupMenuButton<String>(
            icon: const Icon(Icons.import_export, color: AppTheme.textSecondary),
            tooltip: 'Import or export hosts',
            onSelected: (value) {
              if (value == 'import') _importHosts();
              if (value == 'export') _exportHosts();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'import', child: Text('Import hosts (JSON)')),
              PopupMenuItem(value: 'export', child: Text('Export hosts (JSON)')),
            ],
          ),
          if (!Platform.isLinux)
            IconButton(
              icon: Icon(
                AppLockGate.isEnabled ? Icons.lock : Icons.lock_open,
                color: AppTheme.accent,
              ),
              tooltip: AppLockGate.isEnabled
                  ? 'Disable app lock'
                  : 'Enable app lock',
              onPressed: _toggleAppLock,
            ),
          IconButton(
            icon: const Icon(Icons.vpn_key_outlined, color: AppTheme.accentPurple),
            tooltip: LocalizationService.translate('keys_title'),
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const KeysScreen()),
            ),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: AppTheme.accent))
          : _hosts.isEmpty
              ? _buildEmpty()
              : _buildHostList(),
      floatingActionButton: FloatingActionButton(
        onPressed: () async {
          await Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const AddHostScreen()),
          );
          _loadHosts();
        },
        backgroundColor: AppTheme.accent,
        foregroundColor: AppTheme.bg,
        elevation: 6,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: const BorderSide(color: Colors.white24, width: 1.5),
        ),
        child: const Icon(Icons.add, size: 28),
      ),
    );
  }

  Widget _buildEmpty() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: AppTheme.card,
              shape: BoxShape.circle,
              border: Border.all(color: AppTheme.border),
            ),
            child: const Icon(Icons.dns_outlined, color: AppTheme.textSecondary, size: 48),
          ),
          const SizedBox(height: 20),
          Text(
            LocalizationService.translate('no_hosts'),
            style: const TextStyle(color: AppTheme.textPrimary, fontSize: 18, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 8),
          Text(
            LocalizationService.translate('add_host_start'),
            style: const TextStyle(color: AppTheme.textSecondary, fontSize: 14),
          ),
        ],
      ),
    );
  }

  Widget _buildHostList() {
    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: _hosts.length,
      itemBuilder: (ctx, i) {
        final host = _hosts[i];
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _HostCard(
            host: host,
            onTap: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => TerminalScreen(host: host)),
              );
              _loadHosts();
            },
            onDelete: () => _deleteHost(host),
            onEdit: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => AddHostScreen(editHost: host)),
              );
              _loadHosts();
            },
          ),
        );
      },
    );
  }
}

class _HostCard extends StatelessWidget {
  final SshHost host;
  final VoidCallback onTap;
  final VoidCallback onDelete;
  final VoidCallback onEdit;

  const _HostCard({
    required this.host,
    required this.onTap,
    required this.onDelete,
    required this.onEdit,
  });

  @override
  Widget build(BuildContext context) {
    final isKey = host.authType == 'key';
    final activeSession = host.id != null ? SshSessionManager.getSession(host.id!) : null;
    final isConnected = activeSession != null && activeSession.connected;

    return Material(
      color: AppTheme.card,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isConnected 
                  ? AppTheme.accentGreen.withValues(alpha: 0.5) 
                  : AppTheme.border,
              width: isConnected ? 1.5 : 1.0,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: isConnected
                      ? AppTheme.accentGreen.withValues(alpha: 0.1)
                      : AppTheme.accent.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: isConnected
                        ? AppTheme.accentGreen.withValues(alpha: 0.3)
                        : AppTheme.accent.withValues(alpha: 0.3),
                  ),
                ),
                child: Icon(
                  Icons.computer,
                  color: isConnected ? AppTheme.accentGreen : AppTheme.accent,
                  size: 22,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            host.label,
                            style: const TextStyle(
                              color: AppTheme.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (isConnected) ...[
                          const SizedBox(width: 8),
                          Container(
                            width: 8,
                            height: 8,
                            decoration: const BoxDecoration(
                              color: AppTheme.accentGreen,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      '${host.username}@${host.host}:${host.port}',
                      style: const TextStyle(color: AppTheme.textSecondary, fontSize: 12),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: isKey
                      ? AppTheme.accentPurple.withValues(alpha: 0.15)
                      : AppTheme.accentGreen.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: isKey
                        ? AppTheme.accentPurple.withValues(alpha: 0.4)
                        : AppTheme.accentGreen.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isKey ? Icons.vpn_key : Icons.lock_outline,
                      size: 11,
                      color: isKey ? AppTheme.accentPurple : AppTheme.accentGreen,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      isKey ? 'key' : 'pwd',
                      style: TextStyle(
                        color: isKey ? AppTheme.accentPurple : AppTheme.accentGreen,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              PopupMenuButton<String>(
                color: AppTheme.card,
                icon: const Icon(Icons.more_vert, color: AppTheme.textSecondary, size: 20),
                onSelected: (v) {
                  if (v == 'edit') onEdit();
                  if (v == 'delete') onDelete();
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'edit',
                    child: Row(children: [
                      const Icon(Icons.edit_outlined, color: AppTheme.accent, size: 16),
                      const SizedBox(width: 10),
                      Text(LocalizationService.translate('edit_host'), style: const TextStyle(color: AppTheme.textPrimary)),
                    ]),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    child: Row(children: [
                      const Icon(Icons.delete_outline, color: AppTheme.danger, size: 16),
                      const SizedBox(width: 10),
                      Text(LocalizationService.translate('delete'), style: const TextStyle(color: AppTheme.danger)),
                    ]),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
