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

/// Small, deliberately conservative parser for the common OpenSSH client
/// directives used to create app host profiles. Unknown directives are ignored.
class SshConfigParser {
  static SshConfigParseResult parse(
    String source, {
    String? defaultUsername,
  }) {
    final global = <String, String>{};
    final wildcard = <String, String>{};
    final blocks = <({List<String> aliases, Map<String, String> values})>[];
    Map<String, String>? values;
    List<String> aliases = const [];
    var inMatch = false;
    final warnings = <String>[];

    void finish() {
      if (values == null) return;
      final hasWildcard = aliases.any(
        (alias) => alias.contains('*') || alias.contains('?'),
      );
      if (hasWildcard && aliases.every(
        (alias) => alias.contains('*') || alias.contains('?') || alias.startsWith('!'),
      )) {
        values!.forEach((key, value) => wildcard.putIfAbsent(key, () => value));
      } else {
        blocks.add((aliases: aliases, values: values!));
      }
      values = null;
    }

    for (final rawLine in const LineSplitter().convert(source)) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final splitAt = line.indexOf(RegExp(r'\s'));
      if (splitAt < 0) continue;
      final key = line.substring(0, splitAt).toLowerCase();
      var rawValue = line.substring(splitAt).trim();
      if (key == 'host') {
        finish();
        inMatch = false;
        aliases = _tokens(rawValue);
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
      rawValue = tokens.join(' ');
      final target = values ?? global;
      // OpenSSH generally uses the first obtained value for a parameter.
      target.putIfAbsent(key, () => rawValue);
    }
    finish();

    final entries = <SshConfigEntry>[];
    for (final block in blocks) {
      final effective = <String, String>{};
      for (final sourceMap in [global, wildcard, block.values]) {
        sourceMap.forEach((key, value) => effective.putIfAbsent(key, () => value));
      }
      for (final alias in block.aliases) {
        if (alias.isEmpty || alias.startsWith('!') ||
            alias.contains('*') || alias.contains('?')) {
          continue;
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
    }
    return SshConfigParseResult(entries, warnings);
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
      } else if ((char == '"' || char == "'")) {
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
