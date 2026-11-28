import 'dart:async';
import 'dart:io';

import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

class SshTunnelsScreen extends StatefulWidget {
  final SSHClient client;

  const SshTunnelsScreen({super.key, required this.client});

  @override
  State<SshTunnelsScreen> createState() => _SshTunnelsScreenState();
}

class _SshTunnelsScreenState extends State<SshTunnelsScreen> {
  final _localHostController = TextEditingController(text: '127.0.0.1');
  final _localPortController = TextEditingController(text: '8080');
  final _remoteHostController = TextEditingController(text: '127.0.0.1');
  final _remotePortController = TextEditingController(text: '80');
  ServerSocket? _server;
  StreamSubscription<Socket>? _subscription;
  final Set<Socket> _sockets = {};
  final Set<SSHForwardChannel> _channels = {};
  bool _starting = false;
  String? _error;
  int _connections = 0;

  Future<void> _startTunnel() async {
    if (_starting || _server != null || widget.client.isClosed) return;
    final localHost = _localHostController.text.trim();
    final remoteHost = _remoteHostController.text.trim();
    final localPort = int.tryParse(_localPortController.text);
    final remotePort = int.tryParse(_remotePortController.text);
    if (localHost.isEmpty || remoteHost.isEmpty ||
        localPort == null || localPort < 1 || localPort > 65535 ||
        remotePort == null || remotePort < 1 || remotePort > 65535) {
      setState(() => _error = 'Enter valid host names and ports (1–65535).');
      return;
    }

    setState(() { _starting = true; _error = null; });
    try {
      final server = await ServerSocket.bind(localHost, localPort);
      if (!mounted) {
        await server.close();
        return;
      }
      _server = server;
      _subscription = server.listen(_handleConnection, onError: (Object error) {
        if (mounted) setState(() => _error = error.toString());
      });
      setState(() => _starting = false);
    } catch (e) {
      if (mounted) setState(() { _starting = false; _error = e.toString(); });
    }
  }

  Future<void> _handleConnection(Socket socket) async {
    if (!mounted || _server == null || widget.client.isClosed) {
      socket.destroy();
      return;
    }
    _sockets.add(socket);
    try {
      final forward = await widget.client.forwardLocal(
        _remoteHostController.text.trim(),
        int.parse(_remotePortController.text),
      );
      if (!mounted || _server == null) {
        forward.destroy();
        socket.destroy();
        return;
      }
      _channels.add(forward);
      if (mounted) setState(() => _connections++);
      final remoteSubscription = forward.stream.listen(
        socket.add,
        onError: (_) => socket.destroy(),
        onDone: () => socket.destroy(),
      );
      final localSubscription = socket.listen(
        forward.sink.add,
        onError: (_) => forward.destroy(),
        onDone: () => forward.close(),
      );
      Future.wait([remoteSubscription.asFuture<void>(), localSubscription.asFuture<void>()])
          .whenComplete(() {
        _channels.remove(forward);
        _sockets.remove(socket);
        if (mounted) setState(() => _connections = _connections > 0 ? _connections - 1 : 0);
      });
    } catch (e) {
      socket.destroy();
      _sockets.remove(socket);
      if (mounted) setState(() => _error = 'Forwarding connection failed: $e');
    }
  }

  Future<void> _stopTunnel() async {
    final subscription = _subscription;
    _subscription = null;
    await subscription?.cancel();
    final server = _server;
    _server = null;
    await server?.close();
    for (final socket in _sockets.toList()) {
      socket.destroy();
    }
    for (final channel in _channels.toList()) {
      channel.destroy();
    }
    _sockets.clear();
    _channels.clear();
    if (mounted) setState(() => _connections = 0);
  }

  @override
  void dispose() {
    _stopTunnel();
    _localHostController.dispose();
    _localPortController.dispose();
    _remoteHostController.dispose();
    _remotePortController.dispose();
    super.dispose();
  }

  Widget _field(String label, TextEditingController controller, {TextInputType type = TextInputType.text}) {
    return Expanded(
      child: TextField(
        controller: controller,
        enabled: _server == null && !_starting,
        keyboardType: type,
        style: const TextStyle(color: AppTheme.textPrimary),
        decoration: InputDecoration(labelText: label),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final server = _server;
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(title: const Text('SSH port forwarding')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('Local forwarding', style: TextStyle(color: AppTheme.textPrimary, fontSize: 18, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          const Text('Connections to the local address are carried through this SSH session to the remote destination.', style: TextStyle(color: AppTheme.textSecondary)),
          const SizedBox(height: 16),
          Row(children: [
            _field('Local bind host', _localHostController),
            const SizedBox(width: 12),
            _field('Local port', _localPortController, type: TextInputType.number),
          ]),
          const SizedBox(height: 12),
          Row(children: [
            _field('Remote host', _remoteHostController),
            const SizedBox(width: 12),
            _field('Remote port', _remotePortController, type: TextInputType.number),
          ]),
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _starting ? null : server == null ? _startTunnel : _stopTunnel,
            icon: Icon(server == null ? Icons.play_arrow : Icons.stop),
            label: Text(_starting ? 'Starting…' : server == null ? 'Start tunnel' : 'Stop tunnel'),
          ),
          if (server != null) ...[
            const SizedBox(height: 12),
            Text('Listening on ${server.address.address}:${server.port}', style: const TextStyle(color: AppTheme.accentGreen)),
            Text('Active connections: $_connections', style: const TextStyle(color: AppTheme.textSecondary)),
          ],
          if (_error != null) ...[
            const SizedBox(height: 12),
            Text(_error!, style: const TextStyle(color: AppTheme.danger)),
          ],
          const SizedBox(height: 20),
          const Text('The tunnel runs only while this screen and SSH connection remain active. Bind to 127.0.0.1 unless you intentionally want other devices on your network to access this forwarded service.', style: TextStyle(color: AppTheme.textSecondary, fontSize: 12)),
        ],
      ),
    );
  }
}
