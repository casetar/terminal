import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';

class SshHost {
  final int? id;
  final String label;
  final String host;
  final int port;
  final String username;
  final String authType; // 'password' | 'key'
  final String? keyId;   // reference to key in secure storage
  final String? proxyJump;
  final String? identityFile;

  SshHost({
    this.id,
    required this.label,
    required this.host,
    required this.port,
    required this.username,
    required this.authType,
    this.keyId,
    this.proxyJump,
    this.identityFile,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'label': label,
        'host': host,
        'port': port,
        'username': username,
        'auth_type': authType,
        'key_id': keyId,
        'proxy_jump': proxyJump,
        'identity_file': identityFile,
      };

  factory SshHost.fromMap(Map<String, dynamic> m) => SshHost(
        id: m['id'],
        label: m['label'],
        host: m['host'],
        port: m['port'],
        username: m['username'],
        authType: m['auth_type'],
        keyId: m['key_id'],
        proxyJump: m['proxy_jump'],
        identityFile: m['identity_file'],
      );
}

class DatabaseService {
  static Future<Database>? _opening;

  static Future<Database> get database {
    return _opening ??= _init().catchError((Object error, StackTrace stack) {
      _opening = null;
      Error.throwWithStackTrace(error, stack);
    });
  }

  static Future<Database> _init() async {
    final path = join(await getDatabasesPath(), 'vpngate.db');
    return openDatabase(
      path,
      version: 2,
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute('ALTER TABLE hosts ADD COLUMN proxy_jump TEXT');
          await db.execute('ALTER TABLE hosts ADD COLUMN identity_file TEXT');
          // Remove the legacy sample connection that referenced a private key
          // which is no longer shipped with the application.
          await db.delete(
            'hosts',
            where: 'host = ? AND key_id = ?',
            whereArgs: ['0i2.ru', 'default_rsa_savun'],
          );
        }
      },
      onCreate: (db, v) async {
        await db.execute('''
          CREATE TABLE hosts (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            label TEXT NOT NULL,
            host TEXT NOT NULL,
            port INTEGER NOT NULL DEFAULT 22,
            username TEXT NOT NULL,
            auth_type TEXT NOT NULL DEFAULT 'password',
            key_id TEXT,
            proxy_jump TEXT,
            identity_file TEXT
          )
        ''');
      },
    );
  }

  static Future<List<SshHost>> getHosts() async {
    final db = await database;
    final rows = await db.query('hosts', orderBy: 'label ASC');
    return rows.map(SshHost.fromMap).toList();
  }

  static Future<int> insertHost(SshHost host) async {
    final db = await database;
    return db.insert('hosts', host.toMap()..remove('id'));
  }

  static Future<void> updateHost(SshHost host) async {
    final db = await database;
    await db.update('hosts', host.toMap(), where: 'id = ?', whereArgs: [host.id]);
  }

  static Future<void> deleteHost(int id) async {
    final db = await database;
    await db.delete('hosts', where: 'id = ?', whereArgs: [id]);
  }
}
