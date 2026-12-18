import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive_flutter/hive_flutter.dart';

import '../mesh/models.dart';
import '../mesh/proto/messages.dart';

/// Local, encrypted persistence. The AES key lives in the Android
/// Keystore-backed secure storage; message content never leaves the phone
/// except over the radio.
class LocalStore {
  LocalStore._();
  static final LocalStore instance = LocalStore._();

  static const _keyBase = 'upchat_hive_key_v2';

  /// Prefix of every stored box. Empty in the app; set for each of the two
  /// phones of the web test page (web/twin.html), which share one browser.
  static String namespace = '';
  static String get _keyName => '$namespace$_keyBase';

  /// Keeps everything in memory only (the web test page: its frame may
  /// refuse browser storage, and each reload starts afresh).
  static bool memoryOnly = false;

  Future<Box<dynamic>> _open(String name) => memoryOnly
      ? Hive.openBox<dynamic>('$namespace$name', bytes: Uint8List(0))
      : Hive.openBox<dynamic>('$namespace$name', encryptionCipher: _cipher);
  late HiveAesCipher _cipher;
  Box<dynamic>? _settings;
  Box<dynamic>? _messages;
  Box<dynamic>? _nodes;
  Box<dynamic>? _waypoints;
  int _radioNum = 0;

  /// True once the storage is open.
  bool get isOpen => _settings != null;

  Future<void> init() async {
    if (memoryOnly) {
      _cipher = HiveAesCipher(List<int>.filled(32, 7));
      _settings = await _open('settings');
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
    _settings = await _open('settings');
  }

  /// Same storage in a plain folder with a fixed key, for tests on a computer
  /// (no Android keystore there).
  @visibleForTesting
  Future<void> initForTest(String directory) async {
    Hive.init(directory);
    _cipher = HiveAesCipher(List<int>.filled(32, 7));
    _settings = await _open('settings');
  }

  // ---- settings ----------------------------------------------------------
  T? setting<T>(String key) => _settings?.get(key) as T?;
  Future<void> setSetting(String key, Object? value) async {
    final box = _settings;
    if (box == null) return;
    value == null ? await box.delete(key) : await box.put(key, value);
  }

  // ---- per-radio data ----------------------------------------------------
  /// Opens the history of the radio [myNodeNum]. Each radio keeps its own
  /// messages and node list.
  Future<void> openRadio(int myNodeNum) async {
    if (_radioNum == myNodeNum && _messages != null) return;
    // Detach first: writes that arrive during the switch are dropped, not
    // sent to a box being closed.
    final old = [_messages, _nodes, _waypoints];
    _messages = _nodes = _waypoints = null;
    for (final box in old) {
      await box?.close();
    }
    final suffix = myNodeNum.toRadixString(16);
    _messages = await _open('msgs_$suffix');
    _nodes = await _open('nodes_$suffix');
    _waypoints = await _open('wps_$suffix');
    _radioNum = myNodeNum;
  }

  bool get radioOpen => _messages != null;

  /// Node number of the radio whose history is open, if any.
  int? get openRadioNum => _messages != null ? _radioNum : null;

  List<MeshMessage> loadMessages() {
    final box = _messages;
    if (box == null) return [];
    final out = <MeshMessage>[];
    for (final v in box.values) {
      try {
        out.add(MeshMessage.fromJson(v as Map));
      } catch (_) {
        // Skip a corrupted entry instead of losing the whole history.
      }
    }
    out.sort((a, b) => a.time.compareTo(b.time));
    return out;
  }

  Future<void> saveMessage(MeshMessage m) async => _messages?.put(m.key, m.toJson());

  Future<void> deleteConversation(String key, int myNum) async {
    final box = _messages;
    if (box == null) return;
    final doomed = <dynamic>[];
    for (final k in box.keys) {
      try {
        final m = MeshMessage.fromJson(box.get(k) as Map);
        if (m.conversation(myNum) == key) doomed.add(k);
      } catch (_) {}
    }
    await box.deleteAll(doomed);
  }

  List<MeshNode> loadNodes() {
    final box = _nodes;
    if (box == null) return [];
    return [
      for (final v in box.values)
        if (v is Map) MeshNode.fromJson(v),
    ];
  }

  Future<void> saveNodes(Iterable<MeshNode> nodes) async {
    final box = _nodes;
    if (box == null) return;
    await box.putAll({for (final n in nodes) n.num.toString(): n.toJson()});
  }

  Future<void> deleteNode(int num) async => _nodes?.delete(num.toString());

  /// Shared map points with who made them (radios do not keep them).
  List<(Waypoint, int)> loadWaypoints() {
    final box = _waypoints;
    if (box == null) return [];
    final out = <(Waypoint, int)>[];
    for (final v in box.values) {
      if (v is! Map) continue;
      try {
        out.add((Waypoint.fromJson(v['wp'] as Map), (v['by'] as int?) ?? 0));
      } catch (_) {}
    }
    return out;
  }

  Future<void> saveWaypoint(Waypoint w, int author) async =>
      _waypoints?.put(w.id.toString(), {'wp': w.toJson(), 'by': author});

  Future<void> deleteWaypoint(int id) async => _waypoints?.delete(id.toString());

  /// Erases every message and node of every radio (Réglages → Effacer).
  Future<void> wipeAll() async {
    await _messages?.close();
    await _nodes?.close();
    await _waypoints?.close();
    _messages = null;
    _nodes = null;
    _waypoints = null;
    _radioNum = 0;
    await _settings?.clear();
    if (memoryOnly) return;
    await Hive.deleteFromDisk();
    await Hive.initFlutter('upchat');
    _settings = await _open('settings');
  }
}
