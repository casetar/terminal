import 'package:dartssh2/dartssh2.dart';
import 'package:dart_mosh/dart_mosh.dart';
import 'package:xterm/xterm.dart';
import 'database_service.dart';

class SshSession {
  final SSHClient client;
  final SSHSession? session;
  final MoshSession? moshSession;
  final List<SSHClient> jumpClients;
  final Terminal terminal;
  final TerminalController terminalController;
  final SshHost host;
  bool connected;
  String statusMsg;

  bool get isAlive => connected && (moshSession != null || !client.isClosed);

  SshSession({
    required this.client,
    this.session,
    this.moshSession,
    this.jumpClients = const [],
    required this.terminal,
    required this.terminalController,
    required this.host,
    required this.connected,
    required this.statusMsg,
  });
}

class SshSessionManager {
  static final Map<int, SshSession> _sessions = {};

  static SshSession? getSession(int hostId) => _sessions[hostId];

  static void addSession(int hostId, SshSession session) {
    final previous = _sessions[hostId];
    if (identical(previous, session)) return;
    if (previous != null) removeSession(hostId);
    _sessions[hostId] = session;
  }

  static void removeSession(int hostId) {
    final session = _sessions.remove(hostId);
    if (session != null) {
      try {
        session.session?.close();
      } catch (_) {}
      try {
        session.moshSession?.close();
      } catch (_) {}
      try {
        session.client.close();
      } catch (_) {}
      for (final jumpClient in session.jumpClients.reversed) {
        try { jumpClient.close(); } catch (_) {}
      }
    }
  }

  /// Detach a session without closing any of its active transports.
  /// The caller assumes responsibility for closing the detached session.
  static SshSession? removeSessionOnly(int hostId) {
    return _sessions.remove(hostId);
  }

  static List<SshSession> get activeSessions => _sessions.values.toList();
}
