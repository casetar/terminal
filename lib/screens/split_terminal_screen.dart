import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:xterm/xterm.dart';

import '../theme/app_theme.dart';

class SplitTerminalScreen extends StatefulWidget {
  final SSHClient client;
  final String hostLabel;

  const SplitTerminalScreen({
    super.key,
    required this.client,
    required this.hostLabel,
  });

  @override
  State<SplitTerminalScreen> createState() => _SplitTerminalScreenState();
}

class _SplitTerminalScreenState extends State<SplitTerminalScreen> {
  final Terminal _left = Terminal(maxLines: 5000);
  final Terminal _right = Terminal(maxLines: 5000);
  final TerminalController _leftController = TerminalController();
  final TerminalController _rightController = TerminalController();
  SSHSession? _leftSession;
  SSHSession? _rightSession;
  StreamSubscription<List<int>>? _leftOutput;
  StreamSubscription<List<int>>? _rightOutput;
  bool _loading = true;
  bool _leftClosed = false;
  bool _rightClosed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _openShells();
  }

  Future<void> _openShells() async {
    try {
      final sessions = await Future.wait([
        widget.client.shell(pty: SSHPtyConfig(width: _left.viewWidth, height: _left.viewHeight)),
        widget.client.shell(pty: SSHPtyConfig(width: _right.viewWidth, height: _right.viewHeight)),
      ]).timeout(const Duration(seconds: 15));
      if (!mounted) {
        for (final session in sessions) {
          session.close();
        }
        return;
      }
      _leftSession = sessions[0];
      _rightSession = sessions[1];
      _left.onOutput = (data) => _leftSession?.write(utf8.encode(data));
      _right.onOutput = (data) => _rightSession?.write(utf8.encode(data));
      _left.onResize = (w, h, pw, ph) => _leftSession?.resizeTerminal(w, h);
      _right.onResize = (w, h, pw, ph) => _rightSession?.resizeTerminal(w, h);
      _leftOutput = _leftSession!.stdout.listen((bytes) {
        _left.write(utf8.decode(bytes, allowMalformed: true));
      });
      _rightOutput = _rightSession!.stdout.listen((bytes) {
        _right.write(utf8.decode(bytes, allowMalformed: true));
      });
      _leftSession!.stderr.listen((bytes) {
        _left.write('\x1b[31m' + utf8.decode(bytes, allowMalformed: true) + '\x1b[0m');
      });
      _rightSession!.stderr.listen((bytes) {
        _right.write('\x1b[31m' + utf8.decode(bytes, allowMalformed: true) + '\x1b[0m');
      });
      _leftSession!.done.then((_) {
        if (mounted) setState(() => _leftClosed = true);
      });
      _rightSession!.done.then((_) {
        if (mounted) setState(() => _rightClosed = true);
      });
      setState(() => _loading = false);
    } catch (e) {
      if (mounted) setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Widget _pane(String label, Terminal terminal, TerminalController controller, SSHSession? session, bool closed) {
    return Column(
      children: [
        Container(
          width: double.infinity,
          color: AppTheme.surface,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          child: Row(
            children: [
              Text(label, style: const TextStyle(color: AppTheme.accent, fontSize: 11, fontWeight: FontWeight.bold)),
              const Spacer(),
              Icon(
                session != null && !closed ? Icons.circle : Icons.circle_outlined,
                size: 8,
                color: session != null && !closed ? AppTheme.accentGreen : AppTheme.danger,
              ),
            ],
          ),
        ),
        Expanded(
          child: TerminalView(
            terminal,
            controller: controller,
            autofocus: false,
            hardwareKeyboardOnly: false,
            padding: const EdgeInsets.all(6),
            readOnly: session == null || closed,
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _leftOutput?.cancel();
    _rightOutput?.cancel();
    _leftSession?.close();
    _rightSession?.close();
    _leftController.dispose();
    _rightController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.bg,
      appBar: AppBar(
        title: Text('Split terminal · ' + widget.hostLabel, style: const TextStyle(fontSize: 15)),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator(color: AppTheme.accent))
          : _error != null
              ? Center(child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(_error!, style: const TextStyle(color: AppTheme.danger)),
                ))
              : LayoutBuilder(
                  builder: (context, constraints) {
                    if (constraints.maxWidth >= 720) {
                      return Row(
                        children: [
                          Expanded(child: _pane('SHELL 1', _left, _leftController, _leftSession, _leftClosed)),
                          const VerticalDivider(width: 1, color: AppTheme.border),
                          Expanded(child: _pane('SHELL 2', _right, _rightController, _rightSession, _rightClosed)),
                        ],
                      );
                    }
                    return Column(
                      children: [
                        Expanded(child: _pane('SHELL 1', _left, _leftController, _leftSession, _leftClosed)),
                        const Divider(height: 1, color: AppTheme.border),
                        Expanded(child: _pane('SHELL 2', _right, _rightController, _rightSession, _rightClosed)),
                      ],
                    );
                  },
                ),
    );
  }
}
