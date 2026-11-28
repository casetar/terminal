import 'dart:convert';

class SshConfigEntry {
  final String alias;
  final String host;
  final String? username;
  final int port;
  final String? identityFile;
  final String? proxyJump;

  const SshConfigEntry({
    required this.alias,
    required this.host,
    required this.port,
    this.username,
    this.identityFile,
    this.proxyJump,
  });
}

class SshConfigParseResult {
  final List<SshConfigEntry> entries;
  final List<String> warnings;

  const SshConfigParseResult(this.entries, this.warnings);
}

/// Conservative parser for the common OpenSSH directives used by this app.
/// Unsupported directives are reported rather than silently interpreted.
class SshConfigParser {
  static SshConfigParseResult parse(
    String source, {
    String? defaultUsername,
  }) {
    final global = <String, String>{};
    final blocks = <({List<String> patterns, Map<String, String> values})>[];
    Map<String, String>? values;
    List<String> patterns = const [];
    var inMatch = false;
    final warnings = <String>[];

    void finish() {
      if (values == null) return;
      blocks.add((patterns: patterns, values: values!));
      values = null;
    }

    for (final rawLine in const LineSplitter().convert(source)) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final splitAt = line.indexOf(RegExp(r'\s'));
      if (splitAt < 0) continue;
      final key = line.substring(0, splitAt).toLowerCase();
      final rawValue = line.substring(splitAt).trim();
      if (key == 'host') {
        finish();
        inMatch = false;
        patterns = _tokens(rawValue);
        values = <String, String>{};
        continue;
      }
      if (key == 'match') {
        finish();
        inMatch = true;
        warnings.add('Match blocks are skipped.');
        continue;
      }
      if (inMatch) continue;
      if (key == 'include') {
        warnings.add('Include directives are not expanded.');
        continue;
      }
      final tokens = _tokens(rawValue);
      if (tokens.isEmpty) continue;
      final target = values ?? global;
      // OpenSSH uses the first obtained value for most scalar options.
      target.putIfAbsent(key, () => tokens.join(' '));
    }
    finish();

    final aliases = <String>{};
    for (final block in blocks) {
      for (final pattern in block.patterns) {
        if (!pattern.startsWith('!') &&
            !pattern.contains('*') &&
            !pattern.contains('?')) {
          aliases.add(pattern);
        }
      }
    }

    final entries = <SshConfigEntry>[];
    for (final alias in aliases) {
      final effective = <String, String>{...global};
      for (final block in blocks) {
        if (_matchesHost(alias, block.patterns)) {
          block.values.forEach((key, value) => effective.putIfAbsent(key, () => value));
        }
      }
      final port = int.tryParse(effective['port'] ?? '22');
      if (port == null || port < 1 || port > 65535) {
        warnings.add('Invalid port for Host $alias; entry skipped.');
        continue;
      }
      final identity = effective['identityfile'];
      final proxy = effective['proxyjump'];
      entries.add(SshConfigEntry(
        alias: alias,
        host: effective['hostname'] ?? alias,
        username: effective['user'] ?? defaultUsername,
        port: port,
        identityFile: identity == null || identity.toLowerCase() == 'none'
            ? null
            : identity,
        proxyJump: proxy == null || proxy.toLowerCase() == 'none'
            ? null
            : proxy,
      ));
    }
    return SshConfigParseResult(entries, warnings);
  }

  static bool _matchesHost(String host, List<String> patterns) {
    final positive = patterns.where((item) => !item.startsWith('!')).toList();
    final negative = patterns
        .where((item) => item.startsWith('!'))
        .map((item) => item.substring(1))
        .toList();
    final matchesPositive = positive.isEmpty ||
        positive.any((pattern) => _matchesPattern(host, pattern));
    final matchesNegative =
        negative.any((pattern) => _matchesPattern(host, pattern));
    return matchesPositive && !matchesNegative;
  }

  static bool _matchesPattern(String value, String pattern) {
    final expression = '^' +
        RegExp.escape(pattern)
            .replaceAll(r'\*', '.*')
            .replaceAll(r'\?', '.') +
        r'$';
    return RegExp(expression, caseSensitive: false).hasMatch(value);
  }

  static List<String> _tokens(String input) {
    final result = <String>[];
    final buffer = StringBuffer();
    String? quote;
    var escaped = false;
    for (final rune in input.runes) {
      final char = String.fromCharCode(rune);
      if (escaped) {
        buffer.write(char);
        escaped = false;
      } else if (char == r'\' && quote != "'") {
        escaped = true;
      } else if (char == '"' || char == "'") {
        if (quote == null) {
          quote = char;
        } else if (quote == char) {
          quote = null;
        } else {
          buffer.write(char);
        }
      } else if (char == '#' && quote == null) {
        break;
      } else if (char.trim().isEmpty && quote == null) {
        if (buffer.isNotEmpty) {
          result.add(buffer.toString());
          buffer.clear();
        }
      } else {
        buffer.write(char);
      }
    }
    if (escaped) buffer.write(r'\');
    if (buffer.isNotEmpty) result.add(buffer.toString());
    return result;
  }
}
