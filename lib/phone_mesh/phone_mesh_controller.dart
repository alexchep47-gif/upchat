import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../app/notifications.dart';
import '../app/storage.dart';
import 'ble_transport.dart';
import 'identity.dart';
import 'phone_mesh.dart';

/// Owns the phone mesh for the app: this phone's identity and chat history
/// (kept in encrypted storage), switching it on and off, notifications.
class PhoneMeshController extends ChangeNotifier {
  PhoneMeshController({required this.store, this.notifier, PhoneMeshTransport Function()? transport})
      : _makeTransport = transport ?? BlePhoneTransport.new;

  /// The one the app runs (set in main).
  static PhoneMeshController? instance;

  static const enabledKey = 'phone_mesh_enabled';
  static const conversation = 'phones';

  final LocalStore? store;
  final MessageNotifier? notifier;
  final PhoneMeshTransport Function() _makeTransport;

  PhoneMesh? _mesh;
  PhoneMeshTransport? _transport;
  StreamSubscription<PhoneMessage>? _sub;
  StreamSubscription<String>? _errSub;
  String? error;
  bool starting = false;

  /// The chat screen is open (no notification then).
  bool viewing = false;
  bool appInForeground = true;
  int unread = 0;

  PhoneMesh? get mesh => _mesh;
  bool get running => _mesh?.running ?? false;
  bool get enabled => store?.setting<bool>(enabledKey) ?? false;
  String get nickname => _mesh?.identity.nickname ?? '';
  List<PhoneMessage> get messages => _mesh?.messages ?? const [];
  List<MeshPeer> get peers => _mesh?.activePeers ?? const [];
  int get directLinks => _mesh?.directLinks ?? 0;

  /// Loads (or creates) this phone's identity and history.
  Future<void> load() async {
    if (_mesh != null) return;
    final saved = store?.setting<Map<dynamic, dynamic>>('phone_mesh_identity');
    MeshIdentity identity;
    if (saved != null) {
      identity = await MeshIdentity.fromJson(saved);
    } else {
      final n = Random.secure().nextInt(0xFFFF).toRadixString(16).padLeft(4, '0');
      identity = await MeshIdentity.generate('UpChat-$n');
      await store?.setSetting('phone_mesh_identity', await identity.toJson());
    }
    final history = [
      for (final j in store?.setting<List<dynamic>>('phone_mesh_messages') ?? const []) ?PhoneMessage.fromJson(j),
    ];
    _transport = _makeTransport();
    _mesh = PhoneMesh(
      identity: identity,
      transport: _transport!,
      history: history,
      onSave: (all) => unawaited(store?.setSetting('phone_mesh_messages', [for (final m in all.skip(max(0, all.length - 300))) m.toJson()])),
    )..addListener(notifyListeners);
    _sub = _mesh!.received.listen(_onMessage);
    final t = _transport;
    if (t is BlePhoneTransport) {
      _errSub = t.errors.listen((e) {
        error = e;
        notifyListeners();
      });
    }
    notifyListeners();
  }

  Future<void> start() async {
    await load();
    if (running || starting) return;
    starting = true;
    error = null;
    notifyListeners();
    try {
      await _mesh!.start();
      await store?.setSetting(enabledKey, true);
    } catch (e) {
      error = '$e';
    } finally {
      starting = false;
      notifyListeners();
    }
  }

  Future<void> stop() async {
    await store?.setSetting(enabledKey, false);
    await _mesh?.stop();
    notifyListeners();
  }

  Future<void> rename(String name) async {
    await load();
    await _mesh!.rename(name);
    await store?.setSetting('phone_mesh_identity', await _mesh!.identity.toJson());
    notifyListeners();
  }

  Future<PhoneMessage> send(String text) => _mesh!.send(text);

  void markRead() {
    if (unread == 0) return;
    unread = 0;
    unawaited(notifier?.clear(conversation));
    notifyListeners();
  }

  void _onMessage(PhoneMessage m) {
    if (viewing && appInForeground) return;
    unread++;
    unawaited(notifier?.show(conversation: conversation, title: '${m.nickname} · téléphones proches', body: m.text));
    notifyListeners();
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    unawaited(_errSub?.cancel());
    _mesh?.dispose();
    super.dispose();
  }
}
