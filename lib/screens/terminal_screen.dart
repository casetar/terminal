import 'dart:io' show Platform, File;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'dart:convert';
import 'dart:async';
import 'package:dartssh2/dartssh2.dart';
import 'package:dart_mosh/dart_mosh.dart';
import 'package:xterm/xterm.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:permission_handler/permission_handler.dart';
import 'package:url_launcher/url_launcher.dart';
import '../theme/app_theme.dart';
import '../services/database_service.dart';
import '../services/key_storage_service.dart';
import '../services/localization_service.dart';
import '../services/simple_storage_service.dart';
import '../services/ssh_session_manager.dart';
import '../services/ssh_agent_service.dart';
import 'sftp_screen.dart';
import 'ssh_tunnels_screen.dart';
import 'server_monitor_screen.dart';
import 'split_terminal_screen.dart';

class TerminalScreen extends StatefulWidget {
  final SshHost host;
  const TerminalScreen({super.key, required this.host});

  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends State<TerminalScreen> {
  late final Terminal terminal;
  late final TerminalController terminalController;
  final _inputController = TextEditingController();
  final _inputFocus = FocusNode();

  SSHClient? _client;
  final List<SSHClient> _jumpClients = [];
  SSHSession? _session;
  MoshSession? _moshSession;
  StreamSubscription<List<int>>? _moshOutputSubscription;
  StreamSubscription<Object>? _moshErrorSubscription;
  bool _connected = false;
  bool _connecting = false;
  bool _loading = true;
  String _statusMsg = '';

  // Voice
  late final stt.SpeechToText _speech;
  bool _speechAvailable = false;
  bool _isListening = false;
  bool _speechInitializationAttempted = false;
  Future<bool>? _speechInitFuture;
  String? _speechLocaleId;
  String _voiceBuffer = '';

  // Arrow keys overlay (shown after Escape)
  // Arrow keys overlay (shown after Escape)
  bool _showArrows = false;
  bool _searchOpen = false;
  bool _fullscreen = false;
  double _fontSize = 13;
  String _terminalTheme = 'midnight';
  bool _autoTmux = false;
  bool _useMosh = false;
  bool _forwardAgent = false;
  bool _autoReconnect = false;
  Timer? _reconnectTimer;
  int _reconnectAttempts = 0;
  final _searchController = TextEditingController();
  int _searchIndex = 0;
  bool _searchCaseSensitive = false;
  bool _ctrlModifierActive = false;
  bool _altModifierActive = false;
  List<int> _searchLines = [];
  // Scroll controller for terminal view
  final ScrollController _terminalScrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _speech = stt.SpeechToText();
    // Speech permissions are requested only after the user taps the mic.
    _loadTerminalPreferences();
    _initSession();
  }

  String get _fontSizePreferenceKey =>
      'terminal_font_size_${widget.host.id ?? widget.host.host}';

  String get _tmuxPreferenceKey =>
      'terminal_tmux_${widget.host.id ?? widget.host.host}';

  String get _moshPreferenceKey =>
      'terminal_mosh_${widget.host.id ?? widget.host.host}';

  String get _agentForwardPreferenceKey =>
      'terminal_agent_forward_${widget.host.id ?? widget.host.host}';

  String get _autoReconnectPreferenceKey =>
      'terminal_auto_reconnect_${widget.host.id ?? widget.host.host}';

  Future<void> _loadTerminalPreferences() async {
    final saved = await SimpleStorageService.read(_fontSizePreferenceKey);
    final savedTheme = await SimpleStorageService.read(
      'terminal_theme_${widget.host.id ?? widget.host.host}',
    );
    final savedTmux = await SimpleStorageService.read(_tmuxPreferenceKey);
    final savedMosh = await SimpleStorageService.read(_moshPreferenceKey);
    final savedAgentForward =
        await SimpleStorageService.read(_agentForwardPreferenceKey);
    final savedAutoReconnect =
        await SimpleStorageService.read(_autoReconnectPreferenceKey);
    final value = double.tryParse(saved ?? '');
    if (mounted) {
      setState(() {
        if (value != null && value >= 10 && value <= 22) _fontSize = value;
        if (['midnight', 'amber', 'light'].contains(savedTheme)) {
          _terminalTheme = savedTheme!;
        }
        _autoTmux = savedTmux == 'true';
        _useMosh = savedMosh == 'true';
        _forwardAgent = savedAgentForward == 'true';
        _autoReconnect = savedAutoReconnect == 'true';
      });
    }
  }

  Future<void> _saveTerminalTheme(String value) async {
    await SimpleStorageService.write(
      'terminal_theme_${widget.host.id ?? widget.host.host}',
      value,
    );
  }

  TerminalTheme _buildTerminalTheme() {
    final amber = _terminalTheme == 'amber';
    final light = _terminalTheme == 'light';
    final background = light ? const Color(0xFFF4F6F8) : const Color(0xFF080B10);
    final foreground = light ? const Color(0xFF17212B) : AppTheme.textPrimary;
    final accent = amber ? const Color(0xFFFFB74D) : (light ? const Color(0xFF1769AA) : AppTheme.accent);
    final red = light ? const Color(0xFFB3261E) : AppTheme.danger;
    final green = light ? const Color(0xFF137333) : AppTheme.accentGreen;
    final purple = light ? const Color(0xFF7B1FA2) : AppTheme.accentPurple;
    return TerminalTheme(
      cursor: accent,
      selection: accent.withValues(alpha: 0.3),
      foreground: foreground,
      background: background,
      black: light ? const Color(0xFF202124) : Colors.black,
      white: foreground,
      red: red,
      green: green,
      yellow: const Color(0xFFFFD60A),
      blue: accent,
      magenta: purple,
      cyan: accent,
      brightBlack: AppTheme.textSecondary,
      brightWhite: foreground,
      brightRed: red,
      brightGreen: green,
      brightYellow: const Color(0xFFFFD60A),
      brightBlue: accent,
      brightMagenta: purple,
      brightCyan: accent,
      searchHitBackground: accent.withValues(alpha: 0.4),
      searchHitBackgroundCurrent: accent.withValues(alpha: 0.7),
      searchHitForeground: background,
    );
  }

  Future<void> _saveFontSize(double value) async {
    await SimpleStorageService.write(_fontSizePreferenceKey, value.toString());
  }

  Future<bool> _ensureSpeechReady() async {
    if (_speechAvailable) return true;
    final pending = _speechInitFuture;
    if (pending != null) return pending;

    final future = _initializeSpeech();
    _speechInitFuture = future;
    try {
      return await future;
    } finally {
      _speechInitFuture = null;
    }
  }

  Future<bool> _initializeSpeech() async {
    try {
      // macOS permission prompts are handled by speech_to_text itself.
      // iOS requires both microphone and speech-recognition permissions.
      if (!Platform.isMacOS) {
        final permissions = <Permission>[
          Permission.microphone,
          if (Platform.isIOS) Permission.speech,
        ];
        for (final permission in permissions) {
          var status = await permission.status;
          if (!status.isGranted) {
            status = await permission.request();
          }
          if (!status.isGranted) {
            debugPrint('Speech permission denied ($permission): $status');
            if (mounted) {
              final permanentlyDenied =
                  status.isPermanentlyDenied || status.isRestricted;
              final permissionName = permission == Permission.speech
                  ? 'Speech recognition'
                  : 'Microphone';
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(permanentlyDenied
                      ? 'Enable $permissionName permission in system settings.'
                      : '$permissionName permission is required for voice input.'),
                  action: permanentlyDenied
                      ? SnackBarAction(
                          label: 'Settings',
                          onPressed: openAppSettings,
                        )
                      : null,
                ),
              );
              setState(() => _speechAvailable = false);
            }
            return false;
          }
        }
      }

      // initialize() is a one-time operation for this SpeechToText instance.
      if (_speechInitializationAttempted) return _speechAvailable;

      final available = await _speech.initialize(
        onError: (error) {
          debugPrint('Speech error: ${error.errorMsg}');
          if (mounted) {
            setState(() => _isListening = false);
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text('Voice input error: ${error.errorMsg}')),
            );
          }
        },
        onStatus: (status) {
          debugPrint('Speech status: $status');
          if (mounted && (status == 'done' || status == 'notListening')) {
            setState(() => _isListening = false);
          }
        },
      );

      // Mark the attempt only after initialize completes. If it throws before
      // completing, a later user action can safely retry initialization.
      _speechInitializationAttempted = true;

      if (available) {
        try {
          final locales = await _speech.locales();
          final systemLocale = await _speech.systemLocale();
          final requestedLocale =
              LocalizationService.language.value == 'ru' ? 'ru-RU' : 'en-US';
          final localeIds = locales.map((locale) => locale.localeId).toSet();
          if (localeIds.contains(requestedLocale)) {
            _speechLocaleId = requestedLocale;
          } else if (systemLocale != null &&
              localeIds.contains(systemLocale.localeId)) {
            _speechLocaleId = systemLocale.localeId;
          } else if (locales.isNotEmpty) {
            _speechLocaleId = locales.first.localeId;
          }
        } catch (e) {
          // A null locale lets the platform use its configured default.
          debugPrint('Could not enumerate speech locales: $e');
          _speechLocaleId = null;
        }
      }

      if (mounted) setState(() => _speechAvailable = available);
      return available;
    } catch (e) {
      debugPrint('Speech initialization failed: $e');
      _speechAvailable = false;
      if (mounted) {
        setState(() => _isListening = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Speech recognition initialization failed: $e')),
        );
      }
      return false;
    }
  }

  void _initSession() {
    final existing = widget.host.id != null
        ? SshSessionManager.getSession(widget.host.id!)
        : null;
    if (existing != null && existing.isAlive) {
      terminal = existing.terminal;
      terminalController = existing.terminalController;
      _client = existing.client;
      _session = existing.session;
      _moshSession = existing.moshSession;
      _connected = existing.connected;
      _statusMsg = existing.statusMsg;
      _loading = false;

      // Ensure the terminal's onOutput updates for our current state
      terminal.onOutput = _handleTerminalOutput;

      // Set up terminal resize for either SSH shell or Mosh transport.
      terminal.onResize = _resizeRemoteTerminal;
    } else {
      // Discard broken session if any
      if (widget.host.id != null) {
        SshSessionManager.removeSession(widget.host.id!);
      }
      terminal = Terminal(maxLines: 10000);
      terminalController = TerminalController();
      _statusMsg = LocalizationService.translate('connecting');
      _connect();
    }
  }

  Future<bool> _verifyHostKey(String type, Uint8List fingerprint) =>
      _verifyHostKeyFor(widget.host, type, fingerprint);

  Future<bool> _verifyHostKeyFor(
    SshHost host,
    String type,
    Uint8List fingerprint,
  ) async {
    final fingerprintText = utf8.decode(fingerprint, allowMalformed: true);
    final preferenceKey =
        'ssh_hostkey_${host.host.toLowerCase()}_${host.port}';
    final knownFingerprint = await SimpleStorageService.read(preferenceKey);
    if (knownFingerprint == fingerprintText) return true;
    if (!mounted) return false;

    final isChanged = knownFingerprint != null;
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(
          isChanged ? 'SSH host key changed' : 'Trust SSH host?',
          style: const TextStyle(color: AppTheme.textPrimary),
        ),
        content: SelectableText(
          '${host.host}:${host.port}\n$type\n$fingerprintText\n\n'
          '${isChanged ? 'The saved fingerprint does not match. This can indicate a server reinstall or a man-in-the-middle attack.' : 'Verify this fingerprint with the server administrator before trusting it.'}',
          style: const TextStyle(color: AppTheme.textSecondary, fontSize: 13),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Reject'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(isChanged ? 'Trust new key' : 'Trust host'),
          ),
        ],
      ),
    );
    if (accepted != true) return false;
    await SimpleStorageService.write(preferenceKey, fingerprintText);
    return true;
  }

  String _expandIdentityPath(String value) {
    final trimmed = value.trim();
    if (trimmed == '~') return Platform.environment['HOME'] ?? trimmed;
    if (trimmed.startsWith('~/')) {
      final home = Platform.environment['HOME'];
      if (home != null && home.isNotEmpty) return '$home/${trimmed.substring(2)}';
    }
    return trimmed;
  }

  Future<SshHost> _resolveJumpHost(String specification) async {
    final first = specification.split(',').first.trim();
    if (first.isEmpty) throw StateError('ProxyJump is empty.');
    final at = first.lastIndexOf('@');
    final requestedUser = at >= 0 ? first.substring(0, at) : null;
    final authority = at >= 0 ? first.substring(at + 1) : first;
    String alias = authority;
    int? requestedPort;
    if (authority.startsWith('[')) {
      final closing = authority.indexOf(']');
      if (closing > 0) {
        alias = authority.substring(1, closing);
        if (closing + 1 < authority.length && authority[closing + 1] == ':') {
          requestedPort = int.tryParse(authority.substring(closing + 2));
        }
      }
    } else {
      final colon = authority.lastIndexOf(':');
      if (colon > 0 && authority.indexOf(':') == colon) {
        alias = authority.substring(0, colon);
        requestedPort = int.tryParse(authority.substring(colon + 1));
      }
    }
    final hosts = await DatabaseService.getHosts();
    SshHost? match;
    for (final candidate in hosts) {
      if (candidate.label.toLowerCase() == alias.toLowerCase() ||
          candidate.host.toLowerCase() == alias.toLowerCase()) {
        match = candidate;
        break;
      }
    }
    if (match == null) {
      throw StateError(
        'ProxyJump "$alias" is not in the host list. Import/add the jump host and configure its credentials first.',
      );
    }
    if (requestedUser == null && requestedPort == null) return match;
    return SshHost(
      id: match.id,
      label: match.label,
      host: match.host,
      port: requestedPort ?? match.port,
      username: requestedUser ?? match.username,
      authType: match.authType,
      keyId: match.keyId,
      proxyJump: match.proxyJump,
      identityFile: match.identityFile,
    );
  }

  Future<String?> _requestIdentityPassphrase(SshHost host) async {
    if (!mounted) return null;
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text('Private key passphrase · ${host.label}'),
        content: TextField(
          controller: controller,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Passphrase'),
          onSubmitted: (value) => Navigator.pop(dialogContext, value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, controller.text),
            child: const Text('Unlock'),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  Future<SSHClient> _createClientForHost(
    SshHost host, {
    Set<int> visited = const {},
    bool forwardAgent = false,
    SSHSocket? socketOverride,
    bool ignoreProxyJump = false,
  }) async {
    final nextVisited = {...visited};
    if (host.id != null) {
      if (!nextVisited.add(host.id!)) {
        throw StateError('ProxyJump cycle detected at "${host.label}".');
      }
    }
    if (nextVisited.length > 4) {
      throw StateError('ProxyJump chains are limited to four jump hosts.');
    }

    SSHSocket socket;
    if (socketOverride != null) {
      socket = socketOverride;
    } else if (!ignoreProxyJump &&
        host.proxyJump != null && host.proxyJump!.trim().isNotEmpty) {
      final jumpSpecs = host.proxyJump!
          .split(',')
          .map((item) => item.trim())
          .where((item) => item.isNotEmpty)
          .toList();
      if (jumpSpecs.isEmpty) throw StateError('ProxyJump is empty.');
      SSHClient? upstream;
      final chainVisited = {...nextVisited};
      try {
        for (final jumpSpec in jumpSpecs) {
          final jumpHost = await _resolveJumpHost(jumpSpec);
          if (jumpHost.id != null && chainVisited.contains(jumpHost.id)) {
            throw StateError('ProxyJump cycle detected at "\${jumpHost.label}".');
          }
          if (upstream == null) {
            upstream = await _createClientForHost(
              jumpHost,
              visited: chainVisited,
            );
          } else {
            await upstream.authenticated.timeout(const Duration(seconds: 30));
            final jumpSocket = await upstream
                .forwardLocal(jumpHost.host, jumpHost.port)
                .timeout(const Duration(seconds: 15));
            final nextClient = await _createClientForHost(
              jumpHost,
              visited: chainVisited,
              socketOverride: jumpSocket,
              ignoreProxyJump: true,
            );
            _jumpClients.add(upstream);
            upstream = nextClient;
          }
          if (jumpHost.id != null) chainVisited.add(jumpHost.id!);
        }
        await upstream!.authenticated.timeout(const Duration(seconds: 30));
        socket = await upstream
            .forwardLocal(host.host, host.port)
            .timeout(const Duration(seconds: 15));
        _jumpClients.add(upstream);
      } catch (_) {
        await upstream?.close();
        rethrow;
      }
    } else {
      socket = await SSHSocket.connect(
        host.host,
        host.port,
        timeout: const Duration(seconds: 15),
      );
    }

    final identities = await SshAgentService.loadIdentities();
    List<SSHKeyPair> keyPairs = const [];
    String? pem;
    String? passphrase;
    if (host.keyId != null) {
      pem = await KeyStorageService.getKeyPem(host.keyId!);
      passphrase = await KeyStorageService.getKeyPassphrase(host.keyId!);
    } else if (host.identityFile != null && host.identityFile!.trim().isNotEmpty) {
      final identityPath = _expandIdentityPath(host.identityFile!);
      final identityFile = File(identityPath);
      if (await identityFile.exists()) {
        pem = await identityFile.readAsString();
      } else if (host.authType == 'key') {
        socket.destroy();
        throw StateError(
          'IdentityFile "$identityPath" is not accessible on this device. Import the private key in the Keys screen and select it for "${host.label}".',
        );
      }
    }
    if (pem != null && pem.isNotEmpty) {
      try {
        keyPairs = SSHKeyPair.fromPem(pem, passphrase);
      } catch (_) {
        final enteredPassphrase = await _requestIdentityPassphrase(host);
        if (enteredPassphrase == null) {
          socket.destroy();
          rethrow;
        }
        try {
          keyPairs = SSHKeyPair.fromPem(pem, enteredPassphrase);
        } catch (_) {
          socket.destroy();
          rethrow;
        }
      }
    }
    final password = await KeyStorageService.getPassword('${host.id}');
    return SSHClient(
      socket,
      username: host.username,
      onVerifyHostKey: (type, fingerprint) =>
          _verifyHostKeyFor(host, type, fingerprint),
      identities: [...keyPairs, ...identities],
      agentHandler: forwardAgent && SshAgentService.socketPath != null
          ? SshAgentService()
          : null,
      onPasswordRequest: () => password ?? '',
      onUserInfoRequest: (request) =>
          request.prompts.map((prompt) => password ?? '').toList(),
      keepAliveInterval: const Duration(seconds: 15),
      handshakeTimeout: const Duration(seconds: 15),
      authTimeout: const Duration(seconds: 20),
    );
  }


  void _scheduleReconnect() {
    if (!_autoReconnect || !mounted || _connected || _connecting || _reconnectTimer != null) return;
    final seconds = (1 << _reconnectAttempts.clamp(0, 5).toInt()).clamp(2, 30).toInt();
    _reconnectAttempts++;
    setState(() => _statusMsg = 'Reconnecting in ${seconds}s…');
    _reconnectTimer = Timer(Duration(seconds: seconds), () {
      _reconnectTimer = null;
      if (mounted && !_connected && !_connecting) _connect();
    });
  }

  Future<void> _connect() async {
    if (!mounted || _connecting || _connected) return;
    _connecting = true;
    setState(() {
      _loading = true;
      _statusMsg = LocalizationService.translate('connecting');
    });
    try {
      try {
        _session?.close();
      } catch (_) {}
      try {
        _client?.close();
      } catch (_) {}

      terminal
          .write('\r\n\x1b[36m┌─────────────────────────────────┐\x1b[0m\r\n');
      terminal.write('\x1b[36m│  Terminal                            │\x1b[0m\r\n');
      terminal
          .write('\x1b[36m└─────────────────────────────────┘\x1b[0m\r\n\r\n');
      terminal.write(
          '\x1b[33m⟶ ${LocalizationService.translate('connecting')} ${widget.host.host}:${widget.host.port}...\x1b[0m\r\n');

      _jumpClients.clear();
      final forwardAgent =
          await SimpleStorageService.read(_agentForwardPreferenceKey) == 'true';
      final client = await _createClientForHost(
        widget.host,
        forwardAgent: forwardAgent,
      );

      _client = client;
      final useMosh =
          await SimpleStorageService.read(_moshPreferenceKey) == 'true';
      SSHSession? session;
      MoshSession? moshSession;

      if (useMosh) {
        terminal.write('\x1b[36mStarting Mosh over SSH…\x1b[0m\r\n');
        final bootstrapSession = await client.execute(
          MoshSshBootstrap(
            locale: 'C.UTF-8',
            term: 'xterm-256color',
          ).command(),
        );
        final bootstrapOutput = StringBuffer();
        Future<void> drain(Stream<List<int>> stream) async {
          await for (final chunk in stream) {
            bootstrapOutput.write(utf8.decode(chunk, allowMalformed: true));
          }
        }
        try {
          await Future.wait([
            drain(bootstrapSession.stdout),
            drain(bootstrapSession.stderr),
          ]).timeout(const Duration(seconds: 20));
        } catch (_) {
          bootstrapSession.close();
          rethrow;
        }
        bootstrapSession.close();
        late final MoshServerConfig server;
        try {
          server = MoshServerConfig.parse(
            bootstrapOutput.toString(),
            host: widget.host.host,
          );
        } catch (e) {
          final details = bootstrapOutput.toString().trim();
          throw StateError(
            details.isEmpty
                ? 'Remote host did not start mosh-server. Install mosh-server and allow its UDP port range.'
                : details,
          );
        }
        moshSession = await MoshSession.connect(
          server: server,
          cipher: MoshPacketCipher.aesOcb(server.key),
          columns: terminal.viewWidth,
          rows: terminal.viewHeight,
        );
        _moshSession = moshSession;
      } else {
        session = await client.shell(
          pty: SSHPtyConfig(
            width: terminal.viewWidth,
            height: terminal.viewHeight,
          ),
        );
        _session = session;
      }

      if (!mounted) {
        await moshSession?.close();
        session?.close();
        await client.close();
        return;
      }

      terminal.onResize = _resizeRemoteTerminal;
      terminal.write(
        useMosh
            ? '\x1b[32m✓ Mosh connected over UDP!\x1b[0m\r\n\r\n'
            : '\x1b[32m✓ ${LocalizationService.translate('connected')}!\x1b[0m\r\n\r\n',
      );
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      _reconnectAttempts = 0;
      setState(() {
        _connected = true;
        _loading = false;
        _statusMsg = useMosh ? 'Mosh connected' : LocalizationService.translate('connected');
      });

      if (widget.host.id != null) {
        SshSessionManager.addSession(
          widget.host.id!,
          SshSession(
            client: client,
            session: session,
            moshSession: moshSession,
            jumpClients: List<SSHClient>.from(_jumpClients),
            terminal: terminal,
            terminalController: terminalController,
            host: widget.host,
            connected: true,
            statusMsg: _statusMsg,
          ),
        );
        if (mounted) setState(() {});
      }

      terminal.onOutput = _sendInput;

      if (moshSession != null) {
        _moshOutputSubscription = moshSession.stdout.listen(
          (bytes) => terminal.write(utf8.decode(bytes, allowMalformed: true)),
        );
        _moshErrorSubscription = moshSession.errors.listen((error) {
          terminal.write('\r\n\x1b[31mMosh transport: $error\x1b[0m\r\n');
        });
        moshSession.done.then((_) {
          if (widget.host.id != null) {
            final current = SshSessionManager.getSession(widget.host.id!);
            if (current?.moshSession == moshSession) {
              SshSessionManager.removeSessionOnly(widget.host.id!);
            }
          }
          if (mounted && _connected) {
            setState(() {
              _connected = false;
              _loading = false;
              _statusMsg = 'Mosh disconnected';
            });
            _scheduleReconnect();
          }
        });
      } else {
        final sshSession = session;
        if (sshSession == null) {
          throw StateError('SSH shell was not created.');
        }
        sshSession.stdout
            .cast<List<int>>()
            .transform(const Utf8Decoder(allowMalformed: true))
            .listen((text) => terminal.write(text));
        sshSession.stderr
            .cast<List<int>>()
            .transform(const Utf8Decoder(allowMalformed: true))
            .listen((text) {
          terminal.write('\x1b[31m$text\x1b[0m');
        });
      }

      final attachTmux =
          await SimpleStorageService.read(_tmuxPreferenceKey) == 'true';
      if (!useMosh && attachTmux && !client.isClosed && session != null) {
        session.write(utf8.encode(
          'if command -v tmux >/dev/null 2>&1; then tmux attach -t savun || tmux new -s savun; fi\r',
        ));
      }

      client.done.then((_) {
        if (moshSession != null) return; // Mosh UDP transport is independent.
        if (widget.host.id != null) {
          final currentSession = SshSessionManager.getSession(widget.host.id!);
          if (currentSession != null && currentSession.client == client) {
            SshSessionManager.removeSessionOnly(widget.host.id!);
          }
        }
        if (mounted && _connected) {
          terminal.write(
              '\r\n\x1b[33m[${LocalizationService.translate('disconnected')}]\x1b[0m\r\n');
          setState(() {
            _connected = false;
            _loading = false;
            _statusMsg = LocalizationService.translate('disconnected');
          });
          _scheduleReconnect();
        }
      });

      session?.done.then((_) {
        if (widget.host.id != null) {
          final currentSession = SshSessionManager.getSession(widget.host.id!);
          if (currentSession != null && currentSession.session == session) {
            SshSessionManager.removeSessionOnly(widget.host.id!);
          }
        }
        if (mounted && _connected) {
          terminal.write(
              '\r\n\x1b[33m[${LocalizationService.translate('disconnected')}]\x1b[0m\r\n');
          setState(() {
            _connected = false;
            _loading = false;
            _statusMsg = LocalizationService.translate('disconnected');
          });
          _scheduleReconnect();
        }
      });
    } catch (e) {
      try { _session?.close(); } catch (_) {}
      try { await _moshSession?.close(); } catch (_) {}
      try { await _client?.close(); } catch (_) {}
      for (final jumpClient in _jumpClients.reversed) {
        try { await jumpClient.close(); } catch (_) {}
      }
      _jumpClients.clear();
      _session = null;
      _moshSession = null;
      _client = null;
      terminal.write(
          '\x1b[31m✗ ${LocalizationService.translate('error')}: $e\x1b[0m\r\n');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _connected = false;
        _statusMsg = LocalizationService.translate('error');
      });
      _scheduleReconnect();
    } finally {
      _connecting = false;
    }
  }

  void _disconnect() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    if (widget.host.id != null) {
      SshSessionManager.removeSession(widget.host.id!);
    } else {
      _session?.close();
      _moshSession?.close();
      _client?.close();
      for (final jumpClient in _jumpClients.reversed) {
        jumpClient.close();
      }
      _jumpClients.clear();
    }
    Navigator.pop(context);
  }

  void _handleTerminalOutput(String text) {
    if (text.isEmpty || (!_ctrlModifierActive && !_altModifierActive)) {
      _sendInput(text);
      return;
    }

    var transformed = text;
    if (_ctrlModifierActive) {
      final first = text.codeUnitAt(0);
      int? controlCode;
      if (first == 0x3F) {
        controlCode = 0x7F;
      } else if ((first >= 0x40 && first <= 0x5F) ||
          (first >= 0x61 && first <= 0x7A)) {
        controlCode = first & 0x1F;
      }
      if (controlCode != null) {
        transformed = String.fromCharCode(controlCode) + text.substring(1);
      }
    }
    if (_altModifierActive) transformed = '\x1b$transformed';
    setState(() {
      _ctrlModifierActive = false;
      _altModifierActive = false;
    });
    _sendInput(transformed);
  }

  void _sendInput(String text) {
    if (!_connected || text.isEmpty) return;
    final bytes = utf8.encode(text);
    if (_moshSession != null) {
      _moshSession!.send(bytes);
    } else {
      _session?.write(bytes);
    }
  }

  void _resizeRemoteTerminal(int width, int height, int pxWidth, int pxHeight) {
    if (_moshSession != null) {
      _moshSession!.resize(width, height);
    } else {
      _session?.resizeTerminal(width, height);
    }
  }

  void _sendControl(String key) {
    final code = key.toUpperCase().codeUnitAt(0) - 64;
    _sendInput(String.fromCharCode(code));
  }

  List<int> _findSearchMatches(String query) {
    if (query.trim().isEmpty) return [];
    final needle = _searchCaseSensitive ? query : query.toLowerCase();
    final matches = <int>[];
    for (var i = 0; i < terminal.buffer.lines.length; i++) {
      final original = terminal.buffer.lines[i].getText();
      final line = _searchCaseSensitive ? original : original.toLowerCase();
      var offset = 0;
      while (offset <= line.length - needle.length) {
        final found = line.indexOf(needle, offset);
        if (found < 0) break;
        matches.add(i);
        offset = found + needle.length;
      }
    }
    return matches;
  }

  void _updateSearch(String value) {
    setState(() {
      _searchLines = _findSearchMatches(value);
      _searchIndex = 0;
    });
    if (_searchLines.isNotEmpty) _jumpToSearchMatch(0);
  }

  void _jumpToSearchMatch(int index) {
    if (_searchLines.isEmpty || !_terminalScrollController.hasClients) return;
    final line = _searchLines[index.clamp(0, _searchLines.length - 1).toInt()];
    final fraction = terminal.buffer.lines.length <= 1
        ? 1.0
        : line / (terminal.buffer.lines.length - 1);
    final position = _terminalScrollController.position;
    _terminalScrollController.animateTo(
      position.maxScrollExtent * fraction,
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
    );
  }

  void _moveSearch(int delta) {
    if (_searchLines.isEmpty) return;
    setState(() => _searchIndex = (_searchIndex + delta + _searchLines.length) % _searchLines.length);
    _jumpToSearchMatch(_searchIndex);
  }

  Future<void> _showTerminalSettings() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      isScrollControlled: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('Terminal appearance', style: TextStyle(color: AppTheme.textPrimary, fontSize: 18, fontWeight: FontWeight.w600)),
              const SizedBox(height: 18),
              Row(children: [const Expanded(child: Text('Font size', style: TextStyle(color: AppTheme.textPrimary))), Text(_fontSize.toStringAsFixed(0), style: const TextStyle(color: AppTheme.accent))]),
              Slider(value: _fontSize, min: 10, max: 22, divisions: 12, activeColor: AppTheme.accent, onChanged: (value) { setState(() => _fontSize = value); setSheetState(() {}); _saveFontSize(value); }),
              const SizedBox(height: 12),
              const Text('Color theme', style: TextStyle(color: AppTheme.textPrimary)),
              DropdownButtonFormField<String>(
                value: _terminalTheme,
                dropdownColor: AppTheme.surface,
                items: const [
                  DropdownMenuItem(value: 'midnight', child: Text('Midnight')),
                  DropdownMenuItem(value: 'amber', child: Text('Amber')),
                  DropdownMenuItem(value: 'light', child: Text('Light')),
                ],
                onChanged: (value) {
                  if (value == null) return;
                  setState(() => _terminalTheme = value);
                  setSheetState(() {});
                  _saveTerminalTheme(value);
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Reconnect automatically', style: TextStyle(color: AppTheme.textPrimary)),
                subtitle: const Text('Retry a dropped connection with an increasing delay. Reconnecting starts a new shell; use tmux to preserve remote processes.', style: TextStyle(color: AppTheme.textSecondary, fontSize: 11)),
                value: _autoReconnect,
                onChanged: (value) async {
                  setState(() => _autoReconnect = value);
                  await SimpleStorageService.write(_autoReconnectPreferenceKey, value.toString());
                  if (!value) {
                    _reconnectTimer?.cancel();
                    _reconnectTimer = null;
                  } else if (!_connected && !_loading) {
                    _scheduleReconnect();
                  }
                  setSheetState(() {});
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Forward SSH agent', style: TextStyle(color: AppTheme.textPrimary)),
                subtitle: const Text('The remote host can request signatures from your local agent or selected key. Enable only on trusted servers.', style: TextStyle(color: AppTheme.textSecondary, fontSize: 11)),
                value: _forwardAgent,
                onChanged: (value) async {
                  setState(() => _forwardAgent = value);
                  await SimpleStorageService.write(
                    _agentForwardPreferenceKey,
                    value.toString(),
                  );
                  setSheetState(() {});
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Use Mosh transport', style: TextStyle(color: AppTheme.textPrimary)),
                subtitle: const Text('Requires mosh-server on the remote host and UDP access. Applies after reconnecting.', style: TextStyle(color: AppTheme.textSecondary, fontSize: 11)),
                value: _useMosh,
                onChanged: (value) async {
                  setState(() => _useMosh = value);
                  await SimpleStorageService.write(_moshPreferenceKey, value.toString());
                  setSheetState(() {});
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Attach to tmux when connecting', style: TextStyle(color: AppTheme.textPrimary)),
                subtitle: const Text('Only if tmux is already installed. Never installs packages.', style: TextStyle(color: AppTheme.textSecondary, fontSize: 11)),
                value: _autoTmux,
                onChanged: (value) async {
                  setState(() => _autoTmux = value);
                  await SimpleStorageService.write(_tmuxPreferenceKey, value.toString());
                  setSheetState(() {});
                },
              ),
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Fullscreen', style: TextStyle(color: AppTheme.textPrimary)), value: _fullscreen, onChanged: (value) { setState(() => _fullscreen = value); setSheetState(() {}); SystemChrome.setEnabledSystemUIMode(value ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge); }),
            ]),
          ),
        ),
      ),
    );
  }

  void _toggleArrows() {
    setState(() => _showArrows = !_showArrows);
  }

  void _sendArrow(String sequence) {
    _sendInput(sequence);
  }

  Future<void> _copySelection() async {
    final selection = terminalController.selection;
    if (selection == null) return;
    final text = terminal.buffer.getText(selection);
    if (text.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: text));
    }
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (data != null && data.text != null && data.text!.isNotEmpty) {
      terminal.paste(data.text!);
    }
  }

  void _handleTerminalTap(TapUpDetails details, CellOffset cellOffset) {
    if (terminalController.selection != null) return;
    
    int lineIndex = terminal.buffer.scrollBack + cellOffset.y;
    if (lineIndex < 0 || lineIndex >= terminal.buffer.height) return;
    
    int start = lineIndex - 3 < 0 ? 0 : lineIndex - 3;
    int end = lineIndex + 3 >= terminal.buffer.height ? terminal.buffer.height - 1 : lineIndex + 3;
    
    String block = "";
    for (int i = start; i <= end; i++) {
      String text = terminal.buffer.lines[i].getText();
      block += text.trimRight();
    }
    
    final matches = _urlRegex.allMatches(block);
    if (matches.isNotEmpty) {
      final url = matches.first.group(0)!;
      final uri = Uri.tryParse(url);
      if (uri != null && (uri.isScheme('http') || uri.isScheme('https'))) {
        launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    }
  }

  static final _urlRegex = RegExp(r'https?://[^\s]+');

  Future<void> _toggleVoice() async {
    _inputFocus.unfocus();
    if (_isListening) {
      try {
        await _speech.stop();
      } catch (e) {
        debugPrint('Speech stop failed: $e');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not stop voice input: $e')),
          );
        }
      } finally {
        if (mounted) {
          setState(() => _isListening = false);
          // Keep the transcript in the input field for review before sending.
          _inputFocus.requestFocus();
        }
      }
      return;
    }
    await _startVoice();
  }

  Future<void> _startVoice() async {
    final ready = await _ensureSpeechReady();
    if (!mounted || !ready) return;

    try {
      if (_speech.isListening) {
        await _speech.cancel();
      }

      _voiceBuffer = _inputController.text.trim();
      if (!mounted) return;
      setState(() => _isListening = true);

      await _speech.listen(
        onResult: (result) {
          final recognized = result.recognizedWords.trim();
          if (mounted && recognized.isNotEmpty) {
            setState(() {
              // Partial results replace the current phrase; final results commit it.
              final draft = _voiceBuffer.isEmpty
                  ? recognized
                  : '$_voiceBuffer $recognized';
              _inputController.value = TextEditingValue(
                text: draft,
                selection: TextSelection.collapsed(offset: draft.length),
              );
              if (result.finalResult) _voiceBuffer = draft;
            });
          }
        },
        listenOptions: stt.SpeechListenOptions(
          localeId: _speechLocaleId,
          // iOS speech recognition sessions are limited to about one minute.
          listenFor: Platform.isIOS
              ? const Duration(seconds: 55)
              : const Duration(minutes: 5),
          pauseFor: const Duration(seconds: 5),
          partialResults: true,
          cancelOnError: false,
        ),
      );
    } catch (e) {
      debugPrint('Speech listen failed: $e');
      if (mounted) {
        setState(() => _isListening = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not start voice input: $e')),
        );
      }
    }
  }

  @override
  void dispose() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    if (widget.host.id == null) {
      _session?.close();
      _moshSession?.close();
      _client?.close();
    }
    if (widget.host.id == null) {
      _moshOutputSubscription?.cancel();
      _moshErrorSubscription?.cancel();
    }
    _speech.cancel();
    _terminalScrollController.dispose();
    _inputController.dispose();
    _searchController.dispose();
    _inputFocus.dispose();
    if (_fullscreen) SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.host.label, style: const TextStyle(fontSize: 15)),
            Text(
              '${widget.host.username}@${widget.host.host}',
              style:
                  const TextStyle(fontSize: 11, color: AppTheme.textSecondary),
            ),
          ],
        ),
        actions: [
          // Status indicator
          GestureDetector(
            onTap: _connected || _loading ? null : _connect,
            child: Container(
              margin: const EdgeInsets.symmetric(vertical: 12),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: _connected
                    ? AppTheme.accentGreen.withValues(alpha: 0.15)
                    : AppTheme.danger.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: _connected
                      ? AppTheme.accentGreen.withValues(alpha: 0.4)
                      : AppTheme.danger.withValues(alpha: 0.4),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 6,
                    height: 6,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _connected ? AppTheme.accentGreen : (_loading ? AppTheme.accent : AppTheme.danger),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(
                    _connected ||
                            _statusMsg.isEmpty ||
                            _statusMsg ==
                                LocalizationService.translate('connecting')
                        ? _statusMsg
                        : _statusMsg,
                    style: TextStyle(
                      fontSize: 11,
                      color: _connected ? AppTheme.accentGreen : AppTheme.danger,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (!_connected && !_loading)
            IconButton(icon: const Icon(Icons.refresh, color: AppTheme.accent), tooltip: 'Reconnect', onPressed: _connect),
          IconButton(
            icon: const Icon(Icons.vertical_split, color: AppTheme.accent),
            tooltip: 'Split terminal',
            onPressed: _connected && _client != null
                ? () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => SplitTerminalScreen(
                          client: _client!,
                          hostLabel: widget.host.label,
                        ),
                      ),
                    )
                : null,
          ),
          IconButton(
            icon: const Icon(Icons.monitor_heart_outlined, color: AppTheme.accentGreen),
            tooltip: 'Server status',
            onPressed: _connected && _client != null
                ? () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => ServerMonitorScreen(
                          client: _client!,
                          hostLabel: widget.host.label,
                        ),
                      ),
                    )
                : null,
          ),
          IconButton(
            icon: const Icon(Icons.folder, color: AppTheme.accentPurple),
            tooltip: 'SFTP',
            onPressed: () {
              Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => SftpScreen(host: widget.host)),
              );
            },
          ),
          IconButton(
            icon: const Icon(Icons.swap_horiz, color: AppTheme.accent),
            tooltip: 'SSH port forwarding',
            onPressed: _connected && _client != null
                ? () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => SshTunnelsScreen(client: _client!),
                      ),
                    )
                : null,
          ),
          IconButton(
            icon: const Icon(Icons.power_settings_new, color: AppTheme.danger),
            tooltip: LocalizationService.translate('disconnected'),
            onPressed: _disconnect,
          ),
        ],
      ),
      drawer: Drawer(
        backgroundColor: AppTheme.bg,
        child: ListView(
          padding: EdgeInsets.zero,
          children: [
            DrawerHeader(
              decoration: BoxDecoration(
                color: AppTheme.surface,
                border: Border(bottom: BorderSide(color: AppTheme.border)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  const Icon(Icons.computer, color: AppTheme.accent, size: 40),
                  const SizedBox(height: 12),
                  Text(
                    widget.host.label,
                    style: const TextStyle(color: AppTheme.textPrimary, fontSize: 18),
                  ),
                  Text(
                    '${widget.host.username}@${widget.host.host}',
                    style: const TextStyle(color: AppTheme.textSecondary, fontSize: 12),
                  ),
                ],
              ),
            ),
            ListTile(
              leading: const Icon(Icons.folder, color: AppTheme.accentPurple),
              title: const Text('SFTP File Manager', style: TextStyle(color: AppTheme.textPrimary)),
              onTap: () {
                Navigator.pop(context); // close drawer
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => SftpScreen(host: widget.host)),
                );
              },
            ),
          ],
        ),
      ),
      resizeToAvoidBottomInset: true,
      body: Column(
        children: [
          if (SshSessionManager.activeSessions.length > 1)
            SizedBox(
              height: 46,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                children: [
                  for (final active in SshSessionManager.activeSessions)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(active.host.label),
                        selected: active.host.id == widget.host.id,
                        onSelected: active.host.id == widget.host.id
                            ? null
                            : (_) => Navigator.pushReplacement(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => TerminalScreen(host: active.host),
                                  ),
                                ),
                      ),
                    ),
                ],
              ),
            ),
          // Terminal scroll area — fills remaining space above input bar
          Expanded(
            child: Scrollbar(
              controller: _terminalScrollController,
              thumbVisibility: true,
              child: MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  viewInsets: EdgeInsets.zero,
                  padding: EdgeInsets.zero,
                ),
                child: TerminalView(
                  terminal,
                  scrollController: _terminalScrollController,
                  autofocus: false,
                  hardwareKeyboardOnly: true,
                  readOnly: false,
                  controller: terminalController,
                  theme: _buildTerminalTheme(),
                  padding: const EdgeInsets.all(8),
                  textStyle: TerminalStyle(fontSize: _fontSize),
                  onTapUp: _handleTerminalTap,
                ),
              ),
            ),
          ),



          // Input bar with voice
          if (_searchOpen)
            Container(
              color: AppTheme.surface,
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
              child: Row(children: [
                Expanded(child: TextField(controller: _searchController, onChanged: _updateSearch, onSubmitted: (_) => _moveSearch(1), style: const TextStyle(color: AppTheme.textPrimary), decoration: const InputDecoration(hintText: 'Search terminal output', isDense: true, prefixIcon: Icon(Icons.search)))),
                IconButton(
                  icon: Text('Aa', style: TextStyle(color: _searchCaseSensitive ? AppTheme.accent : AppTheme.textSecondary, fontWeight: FontWeight.w700)),
                  tooltip: 'Toggle case sensitivity',
                  onPressed: () {
                    setState(() => _searchCaseSensitive = !_searchCaseSensitive);
                    _updateSearch(_searchController.text);
                  },
                ),
                Text(_searchLines.isEmpty ? '0' : '${_searchIndex + 1}/${_searchLines.length}', style: const TextStyle(color: AppTheme.textSecondary)),
                IconButton(icon: const Icon(Icons.keyboard_arrow_up), onPressed: () => _moveSearch(-1)),
                IconButton(icon: const Icon(Icons.keyboard_arrow_down), onPressed: () => _moveSearch(1)),
                IconButton(icon: const Icon(Icons.close), onPressed: () => setState(() { _searchOpen = false; _searchController.clear(); _searchLines = []; })),
              ]),
            ),
          Container(
            color: AppTheme.surface,
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Дополнительные стрелки и Esc (открываются поверх кнопок по кнопке клавиатуры)
                  if (_showArrows) ...[
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        // Escape
                        _ArrowBtn(
                          icon: null,
                          label: 'Esc',
                          onTap: () {
                            _sendInput('\x1b');
                          },
                        ),
                        const SizedBox(width: 8),
                        _ArrowBtn(
                          icon: Icons.arrow_upward,
                          onTap: () => _sendArrow('\x1b[A'),
                        ),
                        const SizedBox(width: 8),
                        _ArrowBtn(
                          icon: Icons.arrow_downward,
                          onTap: () => _sendArrow('\x1b[B'),
                        ),
                        const SizedBox(width: 8),
                        _ArrowBtn(
                          icon: Icons.arrow_left,
                          onTap: () => _sendArrow('\x1b[D'),
                        ),
                        const SizedBox(width: 8),
                        _ArrowBtn(
                          icon: Icons.arrow_right,
                          onTap: () => _sendArrow('\x1b[C'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
                      ActionChip(
                        label: Text(_ctrlModifierActive ? 'Ctrl ✓' : 'Ctrl', style: const TextStyle(fontSize: 11)),
                        backgroundColor: _ctrlModifierActive ? AppTheme.accent.withValues(alpha: 0.18) : AppTheme.bg,
                        side: BorderSide(color: _ctrlModifierActive ? AppTheme.accent : AppTheme.border),
                        onPressed: () => setState(() {
                          _ctrlModifierActive = !_ctrlModifierActive;
                        }),
                      ),
                      ActionChip(
                        label: Text(_altModifierActive ? 'Alt ✓' : 'Alt', style: const TextStyle(fontSize: 11)),
                        backgroundColor: _altModifierActive ? AppTheme.accent.withValues(alpha: 0.18) : AppTheme.bg,
                        side: BorderSide(color: _altModifierActive ? AppTheme.accent : AppTheme.border),
                        onPressed: () => setState(() {
                          _altModifierActive = !_altModifierActive;
                        }),
                      ),
                      for (final key in ['Ctrl+C', 'Ctrl+D', 'Ctrl+Z', 'Ctrl+L', 'Ctrl+A', 'Ctrl+E', 'Ctrl+R', 'Home', 'End', 'PgUp', 'PgDn'])
                        ActionChip(label: Text(key, style: const TextStyle(fontSize: 11)), backgroundColor: AppTheme.bg, side: BorderSide(color: AppTheme.border), onPressed: () { if (key.startsWith('Ctrl+')) { _sendControl(key.substring(5)); } else { _sendInput({'Home': '\x1b[H', 'End': '\x1b[F', 'PgUp': '\x1b[5~', 'PgDn': '\x1b[6~'}[key]!); } }),
                    ]),
                  ],
                  // Длинное поле ввода команды во всю ширину
                  TextField(
                    controller: _inputController,
                    focusNode: _inputFocus,
                    style: const TextStyle(
                      color: AppTheme.textPrimary,
                      fontSize: 14,
                      fontFamily: 'JetBrains Mono',
                    ),
                    decoration: InputDecoration(
                      hintText: _isListening
                          ? LocalizationService.translate('speak_hint')
                          : LocalizationService.translate('command_hint'),
                      hintStyle: TextStyle(
                        color: _isListening
                            ? AppTheme.accent
                            : AppTheme.textSecondary,
                        fontSize: 13,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 10),
                      isDense: true,
                    ),
                    onSubmitted: (v) {
                      _sendInput('$v\r');
                      _inputController.clear();
                    },
                    textInputAction: TextInputAction.send,
                  ),
                  const SizedBox(height: 8),
                  // Панель всех кнопок внизу в одну аккуратную строку
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        // Escape / Arrows toggle (кнопка в виде клавиатуры)
                        _IconBtn(
                          icon: _showArrows ? Icons.close : Icons.keyboard,
                          color: _showArrows ? AppTheme.accent : AppTheme.textSecondary,
                          tooltip: _showArrows ? 'Hide arrows' : 'Keyboard arrows',
                          onTap: _toggleArrows,
                        ),
                        const SizedBox(width: 8),
                        _IconBtn(icon: Icons.search, color: AppTheme.textSecondary, tooltip: 'Search', onTap: () => setState(() => _searchOpen = !_searchOpen)),
                        const SizedBox(width: 8),
                        _IconBtn(icon: Icons.tune, color: AppTheme.textSecondary, tooltip: 'Terminal settings', onTap: _showTerminalSettings),
                        const SizedBox(width: 8),
                        // Tab
                        _IconBtn(
                          icon: Icons.keyboard_tab,
                          color: AppTheme.textSecondary,
                          tooltip: 'Tab',
                          onTap: () => _sendInput('\t'),
                        ),
                        const SizedBox(width: 8),
                        // Ctrl+C
                        _IconBtn(
                          icon: Icons.cancel_outlined,
                          color: AppTheme.danger,
                          tooltip: 'Ctrl+C',
                          onTap: () => _sendInput('\x03'),
                        ),
                        const SizedBox(width: 8),
                        // Copy
                        _IconBtn(
                          icon: Icons.copy_outlined,
                          color: AppTheme.textSecondary,
                          tooltip: LocalizationService.translate('copy'),
                          onTap: _copySelection,
                        ),
                        const SizedBox(width: 8),
                        // Paste
                        _IconBtn(
                          icon: Icons.paste_outlined,
                          color: AppTheme.textSecondary,
                          tooltip: LocalizationService.translate('paste'),
                          onTap: _pasteFromClipboard,
                        ),
                        const SizedBox(width: 8),
                        // Voice button (микрофончик)
                        _IconBtn(
                          icon: _isListening ? Icons.mic : Icons.mic_none,
                          color: _isListening
                              ? AppTheme.accent
                              : (_speechAvailable
                                  ? AppTheme.textSecondary
                                  : AppTheme.textSecondary.withValues(alpha: 0.4)),
                          tooltip: 'Voice',
                          onTap: _toggleVoice,
                        ),
                        const SizedBox(width: 8),
                        // Send button (самый правый)
                        _IconBtn(
                          icon: Icons.send,
                          color: AppTheme.accent,
                          tooltip: LocalizationService.translate('send'),
                          onTap: () {
                            final text = _inputController.text;
                            if (text.isNotEmpty) {
                              _sendInput('$text\r');
                            } else {
                              _sendInput('\r');
                            }
                            _inputController.clear();
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
    ],
  ),
);
  }
}


class _IconBtn extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String tooltip;
  final VoidCallback onTap;
  const _IconBtn({
    required this.icon,
    required this.color,
    required this.tooltip,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: color.withValues(alpha: 0.3)),
          ),
          child: Icon(icon, color: color, size: 20),
        ),
      ),
    );
  }
}

class _ArrowBtn extends StatelessWidget {
  final IconData? icon;
  final String? label;
  final VoidCallback onTap;
  const _ArrowBtn({this.icon, this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: label ?? '',
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: AppTheme.accent.withValues(alpha: 0.15),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: AppTheme.accent.withValues(alpha: 0.4)),
          ),
          child: Center(
            child: icon != null
                ? Icon(icon, color: AppTheme.accent, size: 20)
                : Text(
                    label ?? '',
                    style: TextStyle(
                      color: AppTheme.accent,
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
