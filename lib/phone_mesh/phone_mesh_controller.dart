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

  /// The public room is on screen (no notification then).
  bool viewing = false;

  /// The private conversation on screen, if any.
  String? viewingPeer;
  bool appInForeground = true;
  int publicUnread = 0;
  final Map<String, int> privateUnread = {};

  /// Everything unread (public room and private conversations).
  int get unread => publicUnread + privateUnread.values.fold(0, (a, b) => a + b);

  PhoneMesh? get mesh => _mesh;
  bool get running => _mesh?.running ?? false;
  bool get enabled => store?.setting<bool>(enabledKey) ?? false;
  String get nickname => _mesh?.identity.nickname ?? '';
  /// The public room.
  List<PhoneMessage> get messages => [for (final m in _mesh?.messages ?? const <PhoneMessage>[]) if (!m.isPrivate) m];

  /// The private conversation with [peer].
  List<PhoneMessage> thread(String peer) => [for (final m in _mesh?.messages ?? const <PhoneMessage>[]) if (m.peer == peer) m];

  /// Private conversations, most recent first.
  List<PhoneConversation> get conversations {
    final last = <String, PhoneMessage>{};
    for (final m in _mesh?.messages ?? const <PhoneMessage>[]) {
      if (m.peer != null) last[m.peer!] = m;
    }
    return [
      for (final e in last.entries)
        PhoneConversation(peer: e.key, name: peerName(e.key), last: e.value, unread: privateUnread[e.key] ?? 0),
    ]..sort((a, b) => b.last.time.compareTo(a.last.time));
  }

  /// The name of [peer]: as it announces itself now, else as last seen.
  String peerName(String peer) {
    final live = _mesh?.peers[peer]?.nickname;
    if (live != null) return live;
    for (final m in (_mesh?.messages ?? const <PhoneMessage>[]).reversed) {
      if (m.peer == peer && m.peerName != null) return m.peerName!;
    }
    return peer.substring(0, 8);
  }

  /// The phone is in range now (heard in the last minutes).
  bool inRange(String peer) => peers.any((p) => p.id == peer);
  bool hasSession(String peer) => _mesh?.hasSession(peer) ?? false;
  String? fingerprint(String peer) => _mesh?.fingerprint(peer);
  String get myFingerprint => _mesh == null ? '' : _mesh!.myFingerprint;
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
      onSave: (all) => unawaited(store?.setSetting('phone_mesh_messages', [for (final m in all.skip(max(0, all.length - 600))) m.toJson()])),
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

  Future<PhoneMessage> sendPrivate(String peer, String text) => _mesh!.sendPrivate(peer, text);

  static String privateConversation(String peer) => '$conversation:$peer';

  void markRead() {
    if (publicUnread == 0) return;
    publicUnread = 0;
    unawaited(notifier?.clear(conversation));
    notifyListeners();
  }

  /// The conversation with [peer] is read: clears the count and sends read
  /// receipts.
  void markPrivateRead(String peer) {
    if ((privateUnread.remove(peer) ?? 0) > 0) {
      unawaited(notifier?.clear(privateConversation(peer)));
      notifyListeners();
    }
    unawaited(_mesh?.markPrivateRead(peer));
  }

  void _onMessage(PhoneMessage m) {
    final peer = m.peer;
    if (peer != null) {
      if (viewingPeer == peer && appInForeground) {
        markPrivateRead(peer);
        return;
      }
      privateUnread[peer] = (privateUnread[peer] ?? 0) + 1;
      unawaited(notifier?.show(conversation: privateConversation(peer), title: '${m.nickname} · message privé', body: m.text));
      notifyListeners();
      return;
    }
    if (viewing && appInForeground) return;
    publicUnread++;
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

class PhoneConversation {
  PhoneConversation({required this.peer, required this.name, required this.last, required this.unread});
  final String peer;
  final String name;
  final PhoneMessage last;
  final int unread;
}
