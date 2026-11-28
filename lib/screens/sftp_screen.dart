import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:open_filex/open_filex.dart';
import '../theme/app_theme.dart';
import '../services/database_service.dart';
import '../services/key_storage_service.dart';
import '../services/ssh_session_manager.dart';
import '../services/simple_storage_service.dart';
import '../services/ssh_agent_service.dart';
import 'text_editor_screen.dart';

class SftpScreen extends StatefulWidget {
  final SshHost host;

  const SftpScreen({super.key, required this.host});

  @override
  State<SftpScreen> createState() => _SftpScreenState();
}

class _SftpScreenState extends State<SftpScreen> {
  SSHClient? _client;
  SftpClient? _sftp;
  List<SftpName> _items = [];
  bool _loading = true;
  String _currentPath = '.';
  String _error = '';
  final Set<String> _selectedForDownload = {};
  double? _transferProgress;
  String _transferMessage = '';
  bool _cancelTransfer = false;
  SftpFile? _activeRemoteTransferFile;
  String? _localPath;
  List<FileSystemEntity> _localItems = [];
  final Set<String> _selectedLocalFiles = {};
  bool _localLoading = true;

  @override
  void initState() {
    super.initState();
    _initSftp();
    _initLocalDirectory();
  }

  Future<bool> _verifyHostKey(String type, Uint8List fingerprint) async {
    final value = utf8.decode(fingerprint, allowMalformed: true);
    final key = 'ssh_hostkey_${widget.host.host.toLowerCase()}_${widget.host.port}';
    final known = await SimpleStorageService.read(key);
    if (known == value) return true;
    if (!mounted) return false;
    final changed = known != null;
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(changed ? 'SSH host key changed' : 'Trust SSH host?'),
        content: SelectableText(
          '${widget.host.host}:${widget.host.port}\n$type\n$value\n\n'
          '${changed ? 'The saved fingerprint differs. Verify the new key before accepting it.' : 'Verify this fingerprint with the server administrator.'}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Reject')),
          TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: Text(changed ? 'Trust new key' : 'Trust host')),
        ],
      ),
    );
    if (accepted != true) return false;
    await SimpleStorageService.write(key, value);
    return true;
  }

  Future<void> _initSftp() async {
    try {
      final agentIdentities = await SshAgentService.loadIdentities();
      final existing = widget.host.id != null
          ? SshSessionManager.getSession(widget.host.id!)
          : null;
          
      if (existing != null && !existing.client.isClosed) {
        _client = existing.client;
      } else {
        if (widget.host.authType == 'key' && widget.host.keyId != null) {
          final pem = await KeyStorageService.getKeyPem(widget.host.keyId!);
          final pass = await KeyStorageService.getKeyPassphrase(widget.host.keyId!);
          _client = SSHClient(
            await SSHSocket.connect(widget.host.host, widget.host.port, timeout: const Duration(seconds: 15)),
            username: widget.host.username,
            onVerifyHostKey: _verifyHostKey,
            handshakeTimeout: const Duration(seconds: 15),
            authTimeout: const Duration(seconds: 20),
            identities: [
              ...SSHKeyPair.fromPem(pem!, pass),
              ...agentIdentities,
            ],
          );
        } else {
          final password = await KeyStorageService.getPassword('${widget.host.id}');
          _client = SSHClient(
            await SSHSocket.connect(widget.host.host, widget.host.port, timeout: const Duration(seconds: 15)),
            username: widget.host.username,
            onVerifyHostKey: _verifyHostKey,
            identities: agentIdentities,
            onPasswordRequest: () => password ?? '',
            handshakeTimeout: const Duration(seconds: 15),
            authTimeout: const Duration(seconds: 20),
            onUserInfoRequest: (request) =>
                request.prompts.map((p) => password ?? '').toList(),
          );
        }
      }

      _sftp = await _client!.sftp();
      await _loadDirectory(_currentPath);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  Future<void> _loadDirectory(String path) async {
    setState(() {
      _loading = true;
      _error = '';
    });
    try {
      final items = await _sftp!.listdir(path);
      items.sort((a, b) {
        final aIsDir = a.attr.isDirectory;
        final bIsDir = b.attr.isDirectory;
        if (aIsDir && !bIsDir) return -1;
        if (!aIsDir && bIsDir) return 1;
        return a.filename.compareTo(b.filename);
      });
      
      if (mounted) {
        setState(() {
          _currentPath = path;
          _items = items.where((item) => item.filename != '.').toList();
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }


  Future<void> _initLocalDirectory() async {
    final downloads = await getDownloadsDirectory();
    final directory = downloads ?? await getApplicationDocumentsDirectory();
    await _loadLocalDirectory(directory.path);
  }

  Future<void> _loadLocalDirectory(String path) async {
    if (mounted) setState(() => _localLoading = true);
    try {
      final entities = await Directory(path).list(followLinks: false).toList();
      entities.sort((a, b) {
        final aDir = FileSystemEntity.typeSync(a.path, followLinks: false) == FileSystemEntityType.directory;
        final bDir = FileSystemEntity.typeSync(b.path, followLinks: false) == FileSystemEntityType.directory;
        if (aDir != bDir) return aDir ? -1 : 1;
        return p.basename(a.path).toLowerCase().compareTo(p.basename(b.path).toLowerCase());
      });
      if (!mounted) return;
      setState(() {
        _localPath = path;
        _localItems = entities;
        _localLoading = false;
        _selectedLocalFiles.removeWhere((selected) => !entities.any((entity) => entity.path == selected));
      });
    } catch (e) {
      if (mounted) setState(() => _localLoading = false);
    }
  }

  Future<void> _chooseLocalDirectory() async {
    final path = await FilePicker.platform.getDirectoryPath();
    if (path != null && mounted) await _loadLocalDirectory(path);
  }

  Future<void> _uploadLocalSelected() async {
    if (_transferMessage.isNotEmpty || _selectedLocalFiles.isEmpty) return;
    final files = _localItems
        .where((entity) => _selectedLocalFiles.contains(entity.path) &&
            FileSystemEntity.typeSync(entity.path, followLinks: false) == FileSystemEntityType.file)
        .map((entity) => File(entity.path))
        .toList();
    if (files.isEmpty) return;
    final sizes = <File, int>{};
    for (final file in files) {
      sizes[file] = await file.length();
    }
    final totalBytes = sizes.values.fold<int>(0, (sum, size) => sum + size);
    var completedBytes = 0;
    var uploaded = 0;
    _cancelTransfer = false;
    setState(() {
      _transferProgress = totalBytes > 0 ? 0 : null;
      _transferMessage = 'Preparing upload(s)…';
    });
    try {
      for (final file in files) {
        if (_cancelTransfer) break;
        final name = p.basename(file.path);
        final remotePath = _remotePath(name);
        final remoteFile = await _sftp!.open(
          remotePath,
          mode: SftpFileOpenMode.create | SftpFileOpenMode.write,
        );
        _activeRemoteTransferFile = remoteFile;
        var sent = 0;
        try {
          await remoteFile.write(_uploadChunks(
            file,
            baseBytes: completedBytes,
            totalBytes: totalBytes,
            filename: name,
            onBytesSent: (count) => sent = count,
          ));
          if (!_cancelTransfer) {
            completedBytes += sent;
            uploaded++;
          }
        } finally {
          _activeRemoteTransferFile = null;
          try { await remoteFile.close(); } catch (_) {}
        }
        if (_cancelTransfer) {
          try { await _sftp!.remove(remotePath); } catch (_) {}
          break;
        }
      }
      if (!mounted) return;
      setState(() {
        _transferProgress = null;
        _transferMessage = '';
        if (!_cancelTransfer) _selectedLocalFiles.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_cancelTransfer
            ? 'Upload cancelled after ' + uploaded.toString() + ' file(s)'
            : 'Uploaded ' + uploaded.toString() + ' file(s)')),
      );
      await _loadDirectory(_currentPath);
    } catch (e) {
      if (mounted) setState(() {
        _transferProgress = null;
        _transferMessage = '';
        _error = 'Upload error: ' + e.toString();
      });
    }
  }

  Widget _buildLocalPanel() {
    final localPath = _localPath ?? '';
    return Column(
      children: [
        Container(
          color: AppTheme.surface,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            children: [
              const Icon(Icons.phone_android, color: AppTheme.accentGreen, size: 18),
              const SizedBox(width: 8),
              const Expanded(child: Text('LOCAL FILES', style: TextStyle(color: AppTheme.textPrimary, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1))),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Choose local folder',
                onPressed: _chooseLocalDirectory,
                icon: const Icon(Icons.folder_open, color: AppTheme.accent),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Upload selected',
                onPressed: _selectedLocalFiles.isNotEmpty && _transferMessage.isEmpty ? _uploadLocalSelected : null,
                icon: const Icon(Icons.upload, color: AppTheme.accentGreen),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            children: [
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: 'Parent folder',
                onPressed: localPath.isEmpty || p.dirname(localPath) == localPath
                    ? null
                    : () => _loadLocalDirectory(p.dirname(localPath)),
                icon: const Icon(Icons.arrow_upward, size: 18),
              ),
              Expanded(
                child: Text(localPath, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: AppTheme.textSecondary, fontSize: 10)),
              ),
              if (_selectedLocalFiles.isNotEmpty)
                Text(_selectedLocalFiles.length.toString() + ' selected',
                    style: const TextStyle(color: AppTheme.accentGreen, fontSize: 10)),
            ],
          ),
        ),
        Expanded(
          child: _localLoading
              ? const Center(child: CircularProgressIndicator(strokeWidth: 2))
              : ListView.builder(
                  itemCount: _localItems.length,
                  itemBuilder: (context, index) {
                    final entity = _localItems[index];
                    final isDirectory = FileSystemEntity.typeSync(entity.path, followLinks: false) == FileSystemEntityType.directory;
                    final name = p.basename(entity.path);
                    final selected = _selectedLocalFiles.contains(entity.path);
                    return ListTile(
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      leading: Icon(isDirectory ? Icons.folder : Icons.insert_drive_file,
                          color: isDirectory ? AppTheme.accent : AppTheme.textSecondary, size: 19),
                      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: const TextStyle(color: AppTheme.textPrimary, fontSize: 12)),
                      trailing: isDirectory
                          ? const Icon(Icons.chevron_right, color: AppTheme.textSecondary, size: 18)
                          : Checkbox(
                              value: selected,
                              onChanged: (value) => setState(() {
                                if (value == true) {
                                  _selectedLocalFiles.add(entity.path);
                                } else {
                                  _selectedLocalFiles.remove(entity.path);
                                }
                              }),
                            ),
                      onTap: isDirectory
                          ? () => _loadLocalDirectory(entity.path)
                          : () => setState(() {
                                if (selected) {
                                  _selectedLocalFiles.remove(entity.path);
                                } else {
                                  _selectedLocalFiles.add(entity.path);
                                }
                              }),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildRemotePanel() {
    return Column(
      children: [
        Container(
          color: AppTheme.surface,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            children: const [
              Icon(Icons.cloud, color: AppTheme.accentPurple, size: 18),
              SizedBox(width: 8),
              Text('REMOTE FILES', style: TextStyle(color: AppTheme.textPrimary, fontSize: 11, fontWeight: FontWeight.bold, letterSpacing: 1)),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: () => _loadDirectory(_currentPath),
            color: AppTheme.accent,
            child: ListView.builder(
              itemCount: _items.length,
              itemBuilder: (context, index) {
                final item = _items[index];
                final isDir = item.attr.isDirectory;
                return ListTile(
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  leading: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(isDir ? Icons.folder : Icons.insert_drive_file,
                          color: isDir ? AppTheme.accent : AppTheme.textSecondary, size: 19),
                      if (!isDir)
                        SizedBox(
                          width: 28,
                          child: Checkbox(
                            value: _selectedForDownload.contains(item.filename),
                            onChanged: (selected) => setState(() {
                              if (selected == true) {
                                _selectedForDownload.add(item.filename);
                              } else {
                                _selectedForDownload.remove(item.filename);
                              }
                            }),
                          ),
                        ),
                    ],
                  ),
                  title: Text(item.filename, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: AppTheme.textPrimary, fontSize: 12)),
                  subtitle: !isDir && item.attr.size != null
                      ? Text(item.attr.size.toString() + ' bytes', style: const TextStyle(color: AppTheme.textSecondary, fontSize: 10))
                      : null,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isDir)
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.archive, color: AppTheme.accentPurple, size: 18),
                          tooltip: 'Zip & Download',
                          onPressed: () => _zipAndDownloadFolder(item),
                        )
                      else ...[
                        if (_isTextFile(item.filename))
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            icon: const Icon(Icons.edit, color: AppTheme.accent, size: 18),
                            tooltip: 'Edit',
                            onPressed: () => _openTextFile(item),
                          ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.download, color: AppTheme.accent, size: 18),
                          tooltip: 'Download',
                          onPressed: () => _downloadFile(item),
                        ),
                      ],
                      PopupMenuButton<String>(
                        icon: const Icon(Icons.more_vert, color: AppTheme.textSecondary, size: 18),
                        onSelected: (action) {
                          if (action == 'rename') _renameItem(item);
                          if (action == 'delete') _deleteItem(item);
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'rename', child: Text('Rename')),
                          PopupMenuItem(value: 'delete', child: Text('Delete')),
                        ],
                      ),
                    ],
                  ),
                  onTap: () => _onItemTap(item),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _uploadFile() async {
    if (_transferMessage.isNotEmpty) return;
    try {
      final result = await FilePicker.platform.pickFiles(allowMultiple: true);
      if (result == null || result.files.isEmpty || !mounted) return;

      final files = result.files.where((file) => file.path != null).toList();
      if (files.isEmpty) return;
      final totalBytes = files.fold<int>(
        0,
        (sum, file) => sum + file.size,
      );
      var completedBytes = 0;
      _cancelTransfer = false;
      setState(() {
        _transferProgress = totalBytes > 0 ? 0 : null;
        _transferMessage = 'Preparing ${files.length} upload(s)…';
        _loading = false;
      });

      var uploaded = 0;
      for (final file in files) {
        if (_cancelTransfer) break;
        final localFile = File(file.path!);
        final remotePath = _remotePath(file.name);
        final remoteFile = await _sftp!.open(
          remotePath,
          mode: SftpFileOpenMode.create | SftpFileOpenMode.write,
        );
        _activeRemoteTransferFile = remoteFile;
        var fileBytesSent = 0;
        try {
          try {
            await remoteFile.write(_uploadChunks(
              localFile,
              baseBytes: completedBytes,
              totalBytes: totalBytes,
              filename: file.name,
              onBytesSent: (count) => fileBytesSent = count,
            ));
            if (!_cancelTransfer) {
              completedBytes += fileBytesSent;
              uploaded++;
            }
          } catch (e) {
            if (!_cancelTransfer) rethrow;
          }
        } finally {
          _activeRemoteTransferFile = null;
          try {
            await remoteFile.close();
          } catch (_) {}
        }
        if (_cancelTransfer) {
          try {
            await _sftp!.remove(remotePath);
          } catch (_) {
            // The server may already have removed the partial file.
          }
          break;
        }
      }

      if (!mounted) return;
      setState(() {
        _transferProgress = null;
        _transferMessage = '';
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_cancelTransfer
            ? 'Upload cancelled after $uploaded file(s)'
            : 'Uploaded $uploaded file(s)')),
      );
      await _loadDirectory(_currentPath);
    } catch (e) {
      if (mounted) {
        setState(() {
          _transferProgress = null;
          _transferMessage = '';
          if (!_cancelTransfer) _error = 'Upload error: $e';
        });
        if (_cancelTransfer) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Upload cancelled')),
          );
        }
      }
    }
  }

  Stream<Uint8List> _uploadChunks(
    File file, {
    required int baseBytes,
    required int totalBytes,
    required String filename,
    required void Function(int count) onBytesSent,
  }) async* {
    var sent = 0;
    await for (final chunk in file.openRead()) {
      if (_cancelTransfer) break;
      yield Uint8List.fromList(chunk);
      sent += chunk.length;
      onBytesSent(sent);
      if (mounted && totalBytes > 0) {
        setState(() {
          _transferProgress =
              ((baseBytes + sent) / totalBytes).clamp(0.0, 1.0);
          _transferMessage = 'Uploading $filename';
        });
      }
    }
  }

  Future<void> _downloadSelected() async {
    if (_transferMessage.isNotEmpty) return;
    final selected = _items
        .where((item) =>
            !item.attr.isDirectory &&
            _selectedForDownload.contains(item.filename))
        .toList();
    if (selected.isEmpty) return;
    final directory = await FilePicker.platform.getDirectoryPath();
    if (directory == null || !mounted) return;

    _cancelTransfer = false;
    final totalBytes = selected.fold<int>(
      0,
      (sum, item) => sum + (item.attr.size ?? 0),
    );
    var completedBytes = 0;
    setState(() {
      _transferProgress = totalBytes > 0 ? 0 : null;
      _transferMessage = 'Preparing ${selected.length} download(s)…';
      _loading = false;
    });
    var downloaded = 0;
    try {
      for (final item in selected) {
        if (_cancelTransfer) break;
        final remoteFile = await _sftp!.open(
          _remotePath(item.filename),
          mode: SftpFileOpenMode.read,
        );
        _activeRemoteTransferFile = remoteFile;
        final localFile = File(p.join(directory, p.basename(item.filename)));
        final sink = localFile.openWrite();
        var fileCompleted = false;
        try {
          await for (final chunk in remoteFile.read()) {
            if (_cancelTransfer) break;
            sink.add(chunk);
            completedBytes += chunk.length;
            if (mounted && totalBytes > 0) {
              setState(() {
                _transferProgress =
                    (completedBytes / totalBytes).clamp(0.0, 1.0);
                _transferMessage = 'Downloading ${item.filename}';
              });
            }
          }
          fileCompleted = !_cancelTransfer;
        } finally {
          try {
            await sink.close();
          } finally {
            _activeRemoteTransferFile = null;
            try {
              await remoteFile.close();
            } catch (_) {}
            if (!fileCompleted && await localFile.exists()) {
              await localFile.delete();
            }
          }
        }
        if (!fileCompleted) break;
        downloaded++;
      }
      if (!mounted) return;
      setState(() {
        _transferProgress = null;
        _transferMessage = '';
        if (!_cancelTransfer) _selectedForDownload.clear();
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_cancelTransfer
            ? 'Download cancelled after $downloaded file(s)'
            : 'Downloaded $downloaded file(s) to $directory')),
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _transferProgress = null;
          _transferMessage = '';
          if (!_cancelTransfer) _error = 'Download error: $e';
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(_cancelTransfer
              ? 'Download cancelled'
              : 'Download error: $e')),
        );
      }
    }
  }

  void _cancelCurrentTransfer() {
    _cancelTransfer = true;
    final activeFile = _activeRemoteTransferFile;
    if (activeFile != null) {
      unawaited(activeFile.close().catchError((_) {}));
    }
  }

  Future<void> _downloadFile(SftpName item) async {
    setState(() => _loading = true);
    try {
      String remotePath;
      if (_currentPath == '.') {
        remotePath = item.filename;
      } else if (_currentPath.endsWith('/')) {
        remotePath = '$_currentPath${item.filename}';
      } else {
        remotePath = '$_currentPath/${item.filename}';
      }

      final remoteFile = await _sftp!.open(remotePath, mode: SftpFileOpenMode.read);

      // Save to Downloads folder
      final downloadsDir = await getDownloadsDirectory();
      final saveDir = downloadsDir?.path ?? (await getApplicationDocumentsDirectory()).path;
      if (saveDir.isEmpty) {
        throw Exception('Save directory not available');
      }

      final localFile = File('$saveDir/${item.filename}');
      final sink = localFile.openWrite();
      await for (var chunk in remoteFile.read()) {
        sink.add(chunk);
      }
      await sink.close();
      await remoteFile.close();

      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Downloaded to $saveDir/${item.filename}'),
            backgroundColor: AppTheme.accentGreen,
            behavior: SnackBarBehavior.floating,
          ),
        );
        try {
          await OpenFilex.open('$saveDir/${item.filename}');
        } catch (_) {}
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Download error: ${e.toString()}';
          _loading = false;
        });
      }
    }
  }

  String _shellQuote(String value) =>
      "'${value.replaceAll("'", "'\\''")}'";

  String _remotePath(String name) {
    if (_currentPath == '.') return name;
    return _currentPath.endsWith('/') ? '$_currentPath$name' : '$_currentPath/$name';
  }

  Future<String?> _askForName(String title, {String initial = ''}) async {
    final controller = TextEditingController(text: initial);
    final value = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(title, style: const TextStyle(color: AppTheme.textPrimary)),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: const TextStyle(color: AppTheme.textPrimary),
          decoration: const InputDecoration(hintText: 'Name'),
          onSubmitted: (value) => Navigator.pop(dialogContext, value.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(dialogContext, controller.text.trim()), child: const Text('OK')),
        ],
      ),
    );
    controller.dispose();
    if (value == null || value.isEmpty || value == '.' || value == '..' || value.contains('/')) return null;
    return value;
  }

  Future<void> _createDirectory() async {
    final name = await _askForName('Create folder');
    if (name == null || !mounted) return;
    try {
      await _sftp!.mkdir(_remotePath(name));
      await _loadDirectory(_currentPath);
    } catch (e) {
      if (mounted) setState(() { _error = 'Create folder failed: $e'; _loading = false; });
    }
  }

  Future<void> _renameItem(SftpName item) async {
    final name = await _askForName('Rename', initial: item.filename);
    if (name == null || name == item.filename || !mounted) return;
    try {
      await _sftp!.rename(_remotePath(item.filename), _remotePath(name));
      await _loadDirectory(_currentPath);
    } catch (e) {
      if (mounted) setState(() { _error = 'Rename failed: $e'; _loading = false; });
    }
  }

  Future<void> _deleteItem(SftpName item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Delete item?', style: TextStyle(color: AppTheme.textPrimary)),
        content: Text(
          item.attr.isDirectory
              ? 'Delete empty folder “${item.filename}”?'
              : 'Delete “${item.filename}”?',
          style: const TextStyle(color: AppTheme.textSecondary),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Delete')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    try {
      if (item.attr.isDirectory) {
        await _sftp!.rmdir(_remotePath(item.filename));
      } else {
        await _sftp!.remove(_remotePath(item.filename));
      }
      await _loadDirectory(_currentPath);
    } catch (e) {
      if (mounted) setState(() {
        _error = 'Delete failed: ${item.attr.isDirectory ? 'Folder must be empty' : e}';
        _loading = false;
      });
    }
  }

  Future<void> _zipAndDownloadFolder(SftpName item) async {
    try {
      setState(() => _loading = true);
      final folderName = item.filename;
      String remotePath;
      if (_currentPath == '.') {
        remotePath = folderName;
      } else if (_currentPath.endsWith('/')) {
        remotePath = '$_currentPath$folderName';
      } else {
        remotePath = '$_currentPath/$folderName';
      }
      final zipRemotePath =
          '/tmp/${folderName.replaceAll('/', '_')}_${DateTime.now().microsecondsSinceEpoch}.zip';

      // Quote both paths as POSIX shell arguments. Folder names may contain
      // quotes, dollar signs, or shell metacharacters supplied by the server.
      final result = await _client!.runWithResult(
        'zip -r ${_shellQuote(zipRemotePath)} ${_shellQuote(remotePath)}',
        stdout: false,
        stderr: true,
      );
      if (result.exitCode != 0) {
        throw Exception('zip failed: ${utf8.decode(result.stderr)}');
      }

      // Download the zip via SFTP
      final String? selectedDirectory =
          await FilePicker.platform.getDirectoryPath();
      if (selectedDirectory == null) {
        // Clean up temp zip on server
        try {
          await _sftp!.remove(zipRemotePath);
        } catch (_) {}
        if (mounted) setState(() => _loading = false);
        return;
      }

      final localFile = File('$selectedDirectory/${folderName}.zip');
      final remoteFile = await _sftp!.open(zipRemotePath, mode: SftpFileOpenMode.read);
      final sink = localFile.openWrite();
      await for (var chunk in remoteFile.read()) {
        sink.add(chunk);
      }
      await sink.close();
      await remoteFile.close();

      // Clean up temp zip on server
      try {
        await _sftp!.remove(zipRemotePath);
      } catch (_) {}

      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Zipped and downloaded ${folderName}.zip'),
            backgroundColor: AppTheme.accentGreen,
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Zip/download error: ${e.toString()}';
          _loading = false;
        });
      }
    }
  }

  bool _isTextFile(String filename) {
    final ext = p.extension(filename).toLowerCase();
    final textExtensions = ['.txt', '.sh', '.json', '.yaml', '.yml', '.md', '.csv', '.log', '.conf', '.cfg', '.ini', '.py', '.js', '.html', '.css', '.xml', '.dart', '.swift', '.kt', '.java', '.c', '.cpp', '.h', '.hpp', '.rb', '.go', '.rs'];
    return textExtensions.contains(ext);
  }

  void _onItemTap(SftpName item) {
    if (item.attr.isDirectory) {
      if (item.filename == '..') {
        if (_currentPath == '.' || _currentPath == '/') {
          _loadDirectory('/');
        } else {
          final parts = _currentPath.split('/');
          parts.removeLast();
          if (parts.isEmpty || (parts.length == 1 && parts[0] == '')) {
            _loadDirectory('/');
          } else {
            _loadDirectory(parts.join('/'));
          }
        }
      } else {
        String newPath;
        if (_currentPath == '.') {
          newPath = item.filename;
        } else {
          newPath = _currentPath.endsWith('/') 
              ? '$_currentPath${item.filename}' 
              : '$_currentPath/${item.filename}';
        }
        _loadDirectory(newPath);
      }
    } else {
      final ext = p.extension(item.filename).toLowerCase();
      final textExtensions = ['.txt', '.sh', '.json', '.yaml', '.md'];
      
      if (textExtensions.contains(ext)) {
        _openTextFile(item);
      } else {
        _openOtherFile(item);
      }
    }
  }

  Future<void> _openTextFile(SftpName item) async {
    setState(() => _loading = true);
    try {
      String remotePath;
      if (_currentPath == '.') {
        remotePath = item.filename;
      } else if (_currentPath.endsWith('/')) {
        remotePath = '$_currentPath${item.filename}';
      } else {
        remotePath = '$_currentPath/${item.filename}';
      }
      
      final remoteFile = await _sftp!.open(remotePath, mode: SftpFileOpenMode.read);
      final bytes = <int>[];
      await for (var chunk in remoteFile.read()) {
        bytes.addAll(chunk);
      }
      final content = utf8.decode(bytes, allowMalformed: true);
      
      if (mounted) {
        setState(() => _loading = false);
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => TextEditorScreen(
              title: item.filename,
              initialContent: content,
              onSave: (newContent) async {
                final saveFile = await _sftp!.open(remotePath, mode: SftpFileOpenMode.create | SftpFileOpenMode.write | SftpFileOpenMode.truncate);
                await saveFile.write(Stream.value(Uint8List.fromList(utf8.encode(newContent))));
              },
            ),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Error reading file: ${e.toString()}';
          _loading = false;
        });
      }
    }
  }

  Future<void> _openOtherFile(SftpName item) async {
    setState(() => _loading = true);
    try {
      String remotePath;
      if (_currentPath == '.') {
        remotePath = item.filename;
      } else if (_currentPath.endsWith('/')) {
        remotePath = '$_currentPath${item.filename}';
      } else {
        remotePath = '$_currentPath/${item.filename}';
      }
      
      final remoteFile = await _sftp!.open(remotePath, mode: SftpFileOpenMode.read);
      
      final extDir = await getExternalStorageDirectory();
      final tempDir = extDir ?? await getApplicationDocumentsDirectory();
      final tempFile = File(p.join(tempDir.path, item.filename));
      
      final sink = tempFile.openWrite();
      await for (var chunk in remoteFile.read()) {
        sink.add(chunk);
      }
      await sink.close();
      
      if (mounted) {
        setState(() => _loading = false);
        await OpenFilex.open(tempFile.path);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = 'Error opening file: ${e.toString()}';
          _loading = false;
        });
      }
    }
  }

  @override
  void dispose() {
    final existing = widget.host.id != null
          ? SshSessionManager.getSession(widget.host.id!)
          : null;
    if (existing == null || existing.client != _client) {
      _client?.close();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        title: Text(
          'SFTP: $_currentPath', 
          style: const TextStyle(fontSize: 15),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          if (_selectedForDownload.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.download_for_offline, color: AppTheme.accentGreen),
              tooltip: 'Download selected files',
              onPressed: _transferMessage.isEmpty ? _downloadSelected : null,
            ),
          IconButton(
            icon: const Icon(Icons.create_new_folder, color: AppTheme.accent),
            tooltip: 'Create folder',
            onPressed: _transferMessage.isEmpty ? _createDirectory : null,
          ),
          IconButton(
            icon: const Icon(Icons.upload_file, color: AppTheme.accentGreen),
            tooltip: 'Upload File',
            onPressed: _transferMessage.isEmpty ? _uploadFile : null,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: AppTheme.accent))
          : _error.isNotEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      'Error: $_error',
                      style: const TextStyle(color: AppTheme.danger),
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : Column(
              children: [
                if (_transferProgress != null || _transferMessage.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                    child: Row(children: [
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(_transferMessage, style: const TextStyle(color: AppTheme.textSecondary, fontSize: 12)),
                        if (_transferProgress != null) LinearProgressIndicator(value: _transferProgress),
                      ])),
                      IconButton(icon: const Icon(Icons.close, color: AppTheme.danger), tooltip: 'Cancel transfer', onPressed: _cancelCurrentTransfer),
                    ]),
                  ),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      if (constraints.maxWidth >= 720) {
                        return Row(
                          children: [
                            Expanded(child: _buildLocalPanel()),
                            const VerticalDivider(width: 1, color: AppTheme.border),
                            Expanded(child: _buildRemotePanel()),
                          ],
                        );
                      }
                      return Column(
                        children: [
                          Expanded(child: _buildLocalPanel()),
                          const Divider(height: 1, color: AppTheme.border),
                          Expanded(child: _buildRemotePanel()),
                        ],
                      );
                    },
                  ),
                ),
              ],
            )
    );
  }
}
