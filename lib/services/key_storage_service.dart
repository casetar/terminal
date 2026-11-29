import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'dart:math';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'simple_storage_service.dart';

class KeyStorageService {
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  static bool get _isDesktop =>
      !kIsWeb && (Platform.isMacOS || Platform.isLinux || Platform.isWindows);

  // Migrate existing desktop credentials from legacy plaintext storage.
  // Never fall back to plaintext if secure storage is unavailable.
  static Future<String?> _read(String key) async {
    final stored = await _storage.read(key: key);
    if (stored != null || !_isDesktop) return stored;
    final legacy = await SimpleStorageService.read(key);
    if (legacy == null) return null;
    await _storage.write(key: key, value: legacy);
    await SimpleStorageService.delete(key);
    return legacy;
  }

  static Future<void> _write(String key, String value) =>
      _storage.write(key: key, value: value);

  static Future<void> _delete(String key) async {
    await _storage.delete(key: key);
    if (_isDesktop) await SimpleStorageService.delete(key);
  }


  static String _generateId() {
    final rng = Random.secure();
    return List.generate(12, (_) => rng.nextInt(36).toRadixString(36)).join();
  }

  /// Save SSH private key, returns generated key ID
  static Future<String> saveKey({
    required String label,
    required String privateKey,
    String? passphrase,
  }) async {
    final id = _generateId();
    await _write('key_${id}_label', label);
    await _write('key_${id}_pem', privateKey);
    if (passphrase != null && passphrase.isNotEmpty) {
      await _write('key_${id}_pass', passphrase);
    }
    // Track key IDs
    final existing = await _read('key_ids') ?? '';
    final ids = existing.isEmpty ? <String>[] : existing.split(',');
    ids.add(id);
    await _write('key_ids', ids.join(','));
    return id;
  }

  /// Save password for a host
  static Future<void> savePassword(String hostId, String password) async {
    await _write('pwd_$hostId', password);
  }

  /// Store non-secret security preferences in the platform secure store
  /// where available (Android/iOS), with the existing desktop fallback.
  static Future<String?> readSetting(String key) => _read('setting_$key');

  static Future<void> writeSetting(String key, String value) =>
      _write('setting_$key', value);

  static Future<String?> getPassword(String hostId) async {
    return _read('pwd_$hostId');
  }

  static Future<String?> getKeyPem(String keyId) async {
    return _read('key_${keyId}_pem');
  }

  static Future<String?> getKeyPassphrase(String keyId) async {
    return _read('key_${keyId}_pass');
  }

  static Future<String?> getKeyLabel(String keyId) async {
    return _read('key_${keyId}_label');
  }

  static Future<List<Map<String, String>>> getAllKeys() async {
    final idsStr = await _read('key_ids') ?? '';
    if (idsStr.isEmpty) return [];
    final ids = idsStr.split(',');
    final result = <Map<String, String>>[];
    for (final id in ids) {
      final label = await _read('key_${id}_label') ?? id;
      result.add({'id': id, 'label': label});
    }
    return result;
  }

  static Future<void> deleteKey(String keyId) async {
    await _delete('key_${keyId}_label');
    await _delete('key_${keyId}_pem');
    await _delete('key_${keyId}_pass');
    final idsStr = await _read('key_ids') ?? '';
    final ids = idsStr.split(',')..remove(keyId);
    await _write('key_ids', ids.join(','));
  }


}
