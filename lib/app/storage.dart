import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../phone_mesh/phone_mesh.dart' show AudioStore;

/// Local, encrypted persistence. The AES key lives in the Android
/// Keystore-backed secure storage; nothing leaves the phone except to the
/// phones around.
class LocalStore implements AudioStore {
  LocalStore._([this._prefix = '']);
  static final LocalStore instance = LocalStore._();

  /// Another store beside the app's (several phones in one test).
  @visibleForTesting
  factory LocalStore.forTest(String prefix) => LocalStore._(prefix);
  final String _prefix;

  static const _keyBase = 'upchat_hive_key_v2';

  /// Prefix of every stored box. Empty in the app; set for each of the two
  /// phones of the web test page (web/twin.html), which share one browser.
  static String namespace = '';
  static String get _keyName => '$namespace$_keyBase';

  /// Keeps everything in memory only (the web test page: its frame may
  /// refuse browser storage, and each reload starts afresh).
  static bool memoryOnly = false;

  Future<Box<dynamic>> _open(String name) => memoryOnly
      ? Hive.openBox<dynamic>('$namespace$_prefix$name', bytes: Uint8List(0))
      : Hive.openBox<dynamic>('$namespace$_prefix$name', encryptionCipher: _cipher);
  late HiveAesCipher _cipher;
  Box<dynamic>? _settings;
  Box<dynamic>? _voice;

  /// True once the storage is open.
  bool get isOpen => _settings != null;

  Future<void> init() async {
    if (memoryOnly) {
      _cipher = HiveAesCipher(List<int>.filled(32, 7));
      await _openAll();
      return;
    }
    await Hive.initFlutter('upchat');
    const secure = FlutterSecureStorage();
    var encoded = await secure.read(key: _keyName);
    if (encoded == null) {
      encoded = base64Encode(Hive.generateSecureKey());
      await secure.write(key: _keyName, value: encoded);
    }
    _cipher = HiveAesCipher(base64Decode(encoded));
    await _openAll();
  }

  Future<void> _openAll() async {
    _settings = await _open('settings');
    _voice = await _open('voice');
  }

  /// Same storage in a plain folder with a fixed key, for tests on a computer
  /// (no Android keystore there).
  @visibleForTesting
  Future<void> initForTest(String directory) async {
    Hive.init(directory);
    _cipher = HiveAesCipher(List<int>.filled(32, 7));
    await _openAll();
  }

  // ---- settings ----------------------------------------------------------
  T? setting<T>(String key) => _settings?.get(key) as T?;
  Future<void> setSetting(String key, Object? value) async {
    final box = _settings;
    if (box == null) return;
    value == null ? await box.delete(key) : await box.put(key, value);
  }

  // ---- voice messages (the sound, by message id) --------------------------
  @override
  Future<void> put(String id, Uint8List bytes) async => _voice?.put(id, bytes);

  @override
  Future<Uint8List?> get(String id) async {
    final v = _voice?.get(id);
    if (v is Uint8List) return v;
    if (v is List) return Uint8List.fromList(v.cast<int>());
    return null;
  }

  /// Keeps only the sounds and photos of [keep] (messages still in the
  /// history) and the keys starting with [keepPrefixes] (pictures, alerts).
  Future<void> pruneVoice(Set<String> keep, {List<String> keepPrefixes = const []}) async {
    final box = _voice;
    if (box == null) return;
    final doomed = [
      for (final k in box.keys)
        if (!keep.contains(k) && !keepPrefixes.any((p) => '$k'.startsWith(p))) k,
    ];
    if (doomed.isNotEmpty) await box.deleteAll(doomed);
  }

  /// Erases everything on this phone (Réglages → Effacer).
  Future<void> wipeAll() async {
    await _settings?.clear();
    await _voice?.clear();
    if (memoryOnly) return;
    await Hive.deleteFromDisk();
    await Hive.initFlutter('upchat');
    await _openAll();
  }
}
