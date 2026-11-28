import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

/// Reads identities from the OpenSSH agent exposed through SSH_AUTH_SOCK.
///
/// Supported on macOS and Linux when the app inherits SSH_AUTH_SOCK. Windows
/// named-pipe agents and mobile platform keystores are intentionally not
/// guessed or silently treated as supported.
class SshAgentService implements SSHAgentHandler {
  static const _requestIdentities = 11;
  static const _identitiesAnswer = 12;
  static const _signRequest = 13;
  static const _signResponse = 14;
  static const _rsaSha256 = 2;

  @override
  Future<Uint8List> handleRequest(Uint8List request) async {
    final path = socketPath;
    if (path == null) return Uint8List.fromList([_failure]);
    try {
      return await _request(path, request);
    } catch (e) {
      stderr.writeln('SSH agent forwarding request failed: $e');
      return Uint8List.fromList([_failure]);
    }
  }

  static const _failure = 5;

  static String? get socketPath {
    if (!Platform.isLinux && !Platform.isMacOS) return null;
    final value = Platform.environment['SSH_AUTH_SOCK']?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  static Future<List<SSHIdentity>> loadIdentities() async {
    final path = socketPath;
    if (path == null) return const [];
    try {
      final response = await _request(path, Uint8List.fromList([_requestIdentities]));
      if (response.isEmpty || response[0] != _identitiesAnswer) {
        throw const FormatException('Unexpected SSH agent response');
      }
      var offset = 1;
      final count = _readUint32(response, offset);
      offset += 4;
      if (count > 128) throw const FormatException('Too many SSH agent identities');

      final identities = <SSHIdentity>[];
      for (var i = 0; i < count; i++) {
        final keyBlob = _readString(response, offset);
        offset += 4 + keyBlob.length;
        final commentBytes = _readString(response, offset);
        offset += 4 + commentBytes.length;
        final keyType = SSHHostKey.getType(keyBlob);
        final algorithm = _signatureAlgorithm(keyType);
        if (algorithm == null) continue;
        final comment = utf8.decode(commentBytes, allowMalformed: true);
        identities.add(SSHIdentity.custom(
          type: algorithm,
          publicKey: SSHRawHostKey(keyBlob),
          shouldProbe: true,
          comment: comment.isEmpty ? 'OpenSSH agent' : comment,
          signer: (data) async {
            final flags = keyType == 'ssh-rsa' ? _rsaSha256 : 0;
            final payload = BytesBuilder(copy: false)
              ..addByte(_signRequest)
              ..add(_encodeString(keyBlob))
              ..add(_encodeString(data))
              ..add(_encodeUint32(flags));
            final signed = await _request(path, payload.takeBytes());
            if (signed.isEmpty || signed[0] != _signResponse) {
              throw StateError('SSH agent refused to sign the challenge');
            }
            final signature = _readString(signed, 1);
            return SSHRawSignature(signature);
          },
        ));
      }
      return identities;
    } catch (e) {
      // Agent support is optional: normal key/password authentication remains
      // available if the agent is absent, locked, or refuses a request.
      stderr.writeln('SSH agent unavailable: $e');
      return const [];
    }
  }

  static String? _signatureAlgorithm(String keyType) {
    switch (keyType) {
      case 'ssh-ed25519':
      case 'ecdsa-sha2-nistp256':
      case 'ecdsa-sha2-nistp384':
      case 'ecdsa-sha2-nistp521':
        return keyType;
      case 'ssh-rsa':
        return 'rsa-sha2-256';
      default:
        return null;
    }
  }

  static Future<Uint8List> _request(String path, Uint8List payload) async {
    final socket = await Socket.connect(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
    ).timeout(const Duration(seconds: 4));
    final completer = Completer<Uint8List>();
    final builder = BytesBuilder(copy: false);
    late final StreamSubscription<List<int>> subscription;
    socket.add(_frame(payload));
    await socket.flush();
    subscription = socket.listen(
      (chunk) {
        builder.add(chunk);
        final bytes = builder.takeBytes();
        if (bytes.length >= 4) {
          final length = _readUint32(bytes, 0);
          if (length > 1024 * 1024) {
            if (!completer.isCompleted) {
              completer.completeError(const FormatException('SSH agent response is too large'));
            }
            return;
          }
          if (bytes.length >= length + 4) {
            if (!completer.isCompleted) {
              completer.complete(Uint8List.sublistView(bytes, 4, 4 + length));
            }
            return;
          }
        }
        builder.add(bytes);
      },
      onError: (Object error, StackTrace stack) {
        if (!completer.isCompleted) completer.completeError(error, stack);
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.completeError(const SocketException('SSH agent closed the socket'));
        }
      },
      cancelOnError: true,
    );
    try {
      return await completer.future.timeout(const Duration(seconds: 8));
    } finally {
      await subscription.cancel();
      socket.destroy();
    }
  }

  static Uint8List _frame(Uint8List payload) {
    return Uint8List.fromList([..._encodeUint32(payload.length), ...payload]);
  }

  static Uint8List _encodeUint32(int value) {
    final data = ByteData(4)..setUint32(0, value, Endian.big);
    return data.buffer.asUint8List();
  }

  static Uint8List _encodeString(List<int> value) {
    return Uint8List.fromList([..._encodeUint32(value.length), ...value]);
  }

  static int _readUint32(List<int> data, int offset) {
    if (offset + 4 > data.length) throw const FormatException('Truncated SSH agent packet');
    return ByteData.sublistView(Uint8List.fromList(data), offset, offset + 4)
        .getUint32(0, Endian.big);
  }

  static Uint8List _readString(List<int> data, int offset) {
    final length = _readUint32(data, offset);
    final start = offset + 4;
    final end = start + length;
    if (end > data.length) throw const FormatException('Truncated SSH agent string');
    return Uint8List.fromList(data.sublist(start, end));
  }
}
