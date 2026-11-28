import 'package:flutter_test/flutter_test.dart';
import 'package:terminal/services/ssh_config_parser.dart';

void main() {
  group('SshConfigParser', () {
    test('imports aliases, global defaults, identity and jump directives', () {
      const source = '''
User global-user
Port 2200

Host *
  IdentityFile "~/.ssh/default key"

Host bastion
  HostName bastion.example.net
  User jump-user
  Port 2222

Host prod-a prod-b
  HostName 10.0.0.8
  ProxyJump jump-user@bastion:2222
  IdentityFile ~/.ssh/prod_key
''';

      final result = SshConfigParser.parse(source);
      expect(result.entries, hasLength(3));
      final bastion = result.entries.firstWhere((entry) => entry.alias == 'bastion');
      expect(bastion.host, 'bastion.example.net');
      expect(bastion.username, 'jump-user');
      expect(bastion.port, 2222);
      expect(bastion.identityFile, '~/.ssh/default key');

      final prodA = result.entries.firstWhere((entry) => entry.alias == 'prod-a');
      final prodB = result.entries.firstWhere((entry) => entry.alias == 'prod-b');
      expect(prodA.host, '10.0.0.8');
      expect(prodA.username, 'global-user');
      expect(prodA.port, 2200);
      expect(prodA.proxyJump, 'jump-user@bastion:2222');
      expect(prodA.identityFile, '~/.ssh/default key');
      expect(prodB.host, prodA.host);
    });

    test('skips wildcard aliases and Match blocks with warnings', () {
      const source = '''
Host *.internal
  User ignored
Host app
  HostName app.internal
Match exec "test -f ~/.ssh/special"
  User conditional
Host after-match
  HostName after.example
''';
      final result = SshConfigParser.parse(source, defaultUsername: 'tester');
      expect(result.entries.map((entry) => entry.alias), ['app', 'after-match']);
      expect(result.entries.first.username, 'tester');
      expect(result.warnings, contains('Match blocks are skipped.'));
    });

    test('rejects invalid ports and ignores comments and quoted spaces', () {
      const source = '''
Host good
  HostName "server name"
  Port 2201 # custom SSH port
Host bad
  Port 70000
''';
      final result = SshConfigParser.parse(source, defaultUsername: 'user');
      expect(result.entries, hasLength(1));
      expect(result.entries.single.host, 'server name');
      expect(result.entries.single.port, 2201);
      expect(result.warnings, isNotEmpty);
    });
  });
}
