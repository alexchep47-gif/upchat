import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

import '../app/notifications.dart';
import '../app/storage.dart';
import '../app/voice.dart' show Recording;
import 'ble_transport.dart';
import 'identity.dart';
import 'lan.dart';
import 'multi_transport.dart';
import 'phone_mesh.dart';
import 'rich.dart';

/// Owns UpChat's network of phones for the app: this phone's identity and
/// history (in encrypted storage), the ways to reach the phones around
/// (Bluetooth, same Wi-Fi or hotspot), switching on and off, the shared
/// position, notifications.
class PhoneMeshController extends ChangeNotifier {
  PhoneMeshController({
    required this.store,
    this.notifier,
    List<(String, PhoneMeshTransport)> Function(PhoneMeshController)? ways,
    MethodChannel? platform,
  })  : _ways = ways,
        _platform = platform ?? const MethodChannel('upchat/platform');

  /// The one the app runs (set in main).
  static PhoneMeshController? instance;

  static const enabledKey = 'phone_mesh_enabled';
  static const bluetoothKey = 'use_bluetooth';
  static const wifiKey = 'use_wifi';
  static const relayKey = 'relay_enabled';
  static const positionKey = 'share_position';
  static const addressesKey = 'lan_addresses';
  static const aliasesKey = 'contact_aliases';
  static const placesKey = 'phone_mesh_places';
  static const alertsKey = 'phone_mesh_alerts';
  static const conversation = 'phones';

  final LocalStore? store;
  final MessageNotifier? notifier;
  final List<(String, PhoneMeshTransport)> Function(PhoneMeshController)? _ways;
  final MethodChannel _platform;

  PhoneMesh? _mesh;
  MultiTransport? _transport;
  StreamSubscription<PhoneMessage>? _sub;
  StreamSubscription<String>? _errSub;
  StreamSubscription<SosAlert>? _alertSub;
  Timer? _positionTimer;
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
  String get myId => _mesh?.myId ?? '';

  bool get useBluetooth => store?.setting<bool>(bluetoothKey) ?? true;
  bool get useWifi => store?.setting<bool>(wifiKey) ?? true;
  bool get relayEnabled => store?.setting<bool>(relayKey) ?? true;
  bool get sharingPosition => store?.setting<bool>(positionKey) ?? false;
  List<String> get addresses => [for (final a in store?.setting<List<dynamic>>(addressesKey) ?? const []) '$a'];

  /// The ways were given by the caller (the two-phone trial page, tests).
  bool get customWays => _ways != null;

  /// Whether this build has each way at all.
  static bool get hasBluetooth => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static bool get hasWifi => !kIsWeb;

  /// The ways that are on now ("ble", "lan"), and why others failed.
  Set<String> get activeWays => _transport?.running ?? const {};
  Map<String, String> get wayErrors => _transport?.errors ?? const {};

  /// Packets kept for phones out of reach.
  int get carried => _mesh?.stored.length ?? 0;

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

  /// Names given here to other phones (by id).
  Map<String, String> get aliases => {
        for (final e in (store?.setting<Map<dynamic, dynamic>>(aliasesKey) ?? const {}).entries) '${e.key}': '${e.value}',
      };

  /// Gives [peer] a name on this phone only (empty: its own name again).
  Future<void> renameContact(String peer, String name) async {
    final all = aliases;
    if (name.trim().isEmpty) {
      all.remove(peer);
    } else {
      all[peer] = name.trim();
    }
    await store?.setSetting(aliasesKey, all);
    notifyListeners();
  }

  /// The name [peer] gives itself (not the one given here).
  String ownName(String peer) {
    final live = _mesh?.peers[peer]?.nickname;
    if (live != null && live != peer.substring(0, min(8, peer.length))) return live;
    for (final m in (_mesh?.messages ?? const <PhoneMessage>[]).reversed) {
      if (m.peer == peer && m.peerName != null) return m.peerName!;
    }
    return live ?? peer.substring(0, min(8, peer.length));
  }

  /// The name of [peer]: the one given here, else as it announces itself
  /// now, else as last seen.
  String peerName(String peer) => aliases[peer] ?? ownName(peer);

  /// The name to show for the author of [m].
  String authorName(PhoneMessage m) => m.mine ? nickname : (aliases[m.from] ?? m.nickname);

  // ---- pictures ------------------------------------------------------------

  /// Bumped when [peer]'s picture changes.
  int avatarStamp(String peer) => _mesh?.avatarStamps[peer] ?? 0;

  /// [peer]'s picture (this phone's with [myId]).
  Future<Uint8List?> avatar(String peer) async => _mesh?.audio.get(PhoneMesh.avatarKey(peer));

  Future<void> setAvatar(Uint8List? jpeg) async {
    await load();
    await _mesh!.setAvatar(jpeg);
    if (jpeg == null) await store?.setSetting('my_avatar_removed', true);
  }

  // ---- places, alerts --------------------------------------------------------

  List<Place> get places => [for (final p in _mesh?.places.values ?? const <Place>[]) if (!p.deleted) p]
    ..sort((a, b) => b.time.compareTo(a.time));

  Future<Place> addPlace({required String category, required String name, String note = '', required double latitude, required double longitude}) =>
      _mesh!.addPlace(category: category, name: name, note: note, latitude: latitude, longitude: longitude);

  Future<void> deletePlace(Place p) => _mesh!.deletePlace(p);

  /// Alerts, most recent first.
  List<SosAlert> get alerts => (_mesh?.alerts.values.toList() ?? <SosAlert>[])..sort((a, b) => b.time.compareTo(a.time));

  /// Other phones' alerts still on.
  List<SosAlert> get activeAlerts => [for (final a in alerts) if (a.active && a.from != myId) a];

  /// This phone's alert, while it is on.
  SosAlert? get myActiveAlert {
    for (final a in alerts) {
      if (a.from == myId && a.active) return a;
    }
    return null;
  }

  Future<Uint8List?> media(String key) async => _mesh?.audio.get(key);

  Future<void> _onAlert(SosAlert a) async {
    if (a.from == myId) return;
    final name = aliases[a.from] ?? a.name;
    final photo = a.hasPhoto ? await media(SosAlert.photoKey(a.id)) : null;
    final where = a.viaInternet ? ' (par Internet)' : '';
    await notifier?.showSos(
      id: a.id,
      cancelled: a.cancelled,
      title: a.cancelled ? '$name a annulé son SOS' : '🆘 SOS de $name$where',
      body: a.cancelled
          ? 'Fausse alerte ou personne en sécurité.'
          : '${a.summary()}${a.hasVoice ? ' · enregistrement vocal' : ''}. Touche pour voir.',
      photo: photo,
    );
    notifyListeners();
  }

  /// The phone is in reach now (heard in the last minutes).
  bool inRange(String peer) => peers.any((p) => p.id == peer);
  bool hasSession(String peer) => _mesh?.hasSession(peer) ?? false;
  String? fingerprint(String peer) => _mesh?.fingerprint(peer);
  String get myFingerprint => _mesh == null ? '' : _mesh!.myFingerprint;
  List<MeshPeer> get peers => _mesh?.activePeers ?? const [];

  /// Every phone known (around now or met before), with its last position.
  List<MeshPeer> get knownPeers => (_mesh?.peers.values.toList() ?? <MeshPeer>[])
    ..sort((a, b) => b.lastSeen.compareTo(a.lastSeen));
  int get directLinks => _mesh?.directLinks ?? 0;

  List<(String, PhoneMeshTransport)> _defaultWays() => [
        if (hasBluetooth && useBluetooth) ('ble', BlePhoneTransport()),
        if (hasWifi && useWifi) ...[
          if (makeLanTransport(onLock: _wifiLock) case final lan?) ('lan', lan),
        ],
      ];

  Future<void> _wifiLock(bool on) async {
    if (!hasBluetooth) return; // Android only.
    try {
      await _platform.invokeMethod<void>('wifiLock', {'on': on});
    } catch (_) {}
  }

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
    final known = [for (final j in store?.setting<List<dynamic>>('phone_mesh_peers') ?? const []) ?MeshPeer.fromJson(j)];
    final kept = [for (final j in store?.setting<List<dynamic>>('phone_mesh_relay') ?? const []) ?StoredPacket.fromJson(j)];
    final places = [for (final j in store?.setting<List<dynamic>>(placesKey) ?? const []) ?Place.fromJson(_map(j))];
    final alerts = [for (final j in store?.setting<List<dynamic>>(alertsKey) ?? const []) ?SosAlert.fromJson(_map(j))];
    final ways = _ways?.call(this) ?? _defaultWays();
    _transport = MultiTransport(ways);
    _mesh = PhoneMesh(
      identity: identity,
      transport: _transport!,
      audio: store,
      history: history,
      knownPeers: known,
      stored: kept,
      places: places,
      alerts: alerts,
      onPlacesChanged: (list) => unawaited(store?.setSetting(placesKey, [for (final p in list) p.toJson()])),
      onAlertsChanged: (list) => unawaited(store?.setSetting(alertsKey, [
            for (final a in list)
              if (DateTime.now().difference(a.time) < const Duration(days: 7)) a.toJson(),
          ])),
      onSave: (all) => unawaited(store?.setSetting('phone_mesh_messages', [for (final m in all.skip(max(0, all.length - 600))) m.toJson()])),
      onPeersChanged: (list) => unawaited(store?.setSetting('phone_mesh_peers', [for (final p in list) p.toJson()])),
      onStoreChanged: (list) => unawaited(store?.setSetting('phone_mesh_relay', [for (final s in list) s.toJson()])),
    )
      ..relayEnabled = relayEnabled
      ..addListener(notifyListeners);
    _sub = _mesh!.received.listen(_onMessage);
    _alertSub = _mesh!.alertsReceived.listen((a) => unawaited(_onAlert(a)));
    _mesh!.myAvatar = await _mesh!.audio.get(PhoneMesh.avatarKey(_mesh!.myId));
    for (final (_, t) in ways) {
      if (t is BlePhoneTransport) {
        _errSub = t.errors.listen((e) {
          error = e;
          notifyListeners();
        });
      }
    }
    if (history.isNotEmpty) {
      unawaited(store?.pruneVoice({
        for (final m in history)
          if (m.voice != null || m.photo != null) m.id,
      }, keepPrefixes: const ['avatar:', 'sos-', 'wallpaper:']));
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
      for (final a in addresses) {
        _addToLan(a);
      }
      _syncPosition();
      if (store?.setting<bool>('notifications_asked') != true) {
        await store?.setSetting('notifications_asked', true);
        unawaited(notifier?.requestPermission());
      }
    } catch (e) {
      error = _startError(e);
    } finally {
      starting = false;
      notifyListeners();
    }
  }

  String _startError(Object e) {
    if (_transport?.ways.isEmpty ?? true) {
      return kIsWeb
          ? 'Dans un navigateur, UpChat ne peut pas joindre les téléphones : installe l’application Android.'
          : 'Aucune liaison choisie : active le Bluetooth ou le Wi‑Fi dans Réglages.';
    }
    final why = wayErrors;
    final parts = [
      if (why['ble'] != null) 'Bluetooth indisponible',
      if (why['lan'] != null) 'Wi‑Fi indisponible',
    ];
    return parts.isEmpty ? '$e' : '${parts.join(' · ')}. Vérifie que le Bluetooth est allumé ou que tu es sur un Wi‑Fi ou un point d’accès.';
  }

  Future<void> stop() async {
    await store?.setSetting(enabledKey, false);
    _positionTimer?.cancel();
    await _mesh?.stop();
    notifyListeners();
  }

  /// Rebuilds the ways to reach the phones (a setting changed), keeping
  /// the history.
  Future<void> _rebuild() async {
    final wasOn = running;
    _positionTimer?.cancel();
    await _mesh?.stop();
    await _sub?.cancel();
    await _errSub?.cancel();
    await _alertSub?.cancel();
    _mesh?.removeListener(notifyListeners);
    _mesh?.dispose();
    _mesh = null;
    _transport = null;
    await load();
    if (wasOn) await start();
    notifyListeners();
  }

  Future<void> setBluetooth(bool on) async {
    await store?.setSetting(bluetoothKey, on);
    await _rebuild();
  }

  Future<void> setWifi(bool on) async {
    await store?.setSetting(wifiKey, on);
    await _rebuild();
  }

  Future<void> setRelay(bool on) async {
    await store?.setSetting(relayKey, on);
    _mesh?.relayEnabled = on;
    if (!on) _mesh?.clearStore();
    notifyListeners();
  }

  /// A phone to reach by its address on the network ("192.168.43.1" or
  /// "192.168.43.1:47852"), for networks that block the hellos.
  Future<bool> addAddress(String text) async {
    final a = text.trim();
    final m = RegExp(r'^([0-9]{1,3}(?:\.[0-9]{1,3}){3}|[a-zA-Z0-9.-]+)(?::([0-9]{1,5}))?$').firstMatch(a);
    if (m == null) return false;
    final norm = '${m[1]}:${m[2] ?? 47852}';
    final list = {...addresses, norm}.toList();
    await store?.setSetting(addressesKey, list);
    _addToLan(norm);
    notifyListeners();
    return true;
  }

  Future<void> removeAddress(String a) async {
    await store?.setSetting(addressesKey, [for (final x in addresses) if (x != a) x]);
    notifyListeners();
  }

  void _addToLan(String hostPort) {
    final i = hostPort.lastIndexOf(':');
    final host = hostPort.substring(0, i);
    final port = int.tryParse(hostPort.substring(i + 1)) ?? 47852;
    for (final (name, t) in _transport?.ways ?? const <(String, PhoneMeshTransport)>[]) {
      if (name == 'lan') addLanAddress(t, host, port);
    }
  }

  /// This phone's addresses on its networks and its link port, to give to
  /// another phone.
  Future<(List<String>, int?)> lanAddress() async {
    for (final (name, t) in _transport?.ways ?? const <(String, PhoneMeshTransport)>[]) {
      if (name == 'lan') return lanInfo(t);
    }
    return (const <String>[], null);
  }

  // ---- position --------------------------------------------------------------

  /// Shares (or stops sharing) this phone's position with the phones
  /// around. The caller asks for the permission first.
  Future<void> setSharePosition(bool on) async {
    await store?.setSetting(positionKey, on);
    _syncPosition();
    if (!on) await _mesh?.sharePosition(null);
    notifyListeners();
  }

  void _syncPosition() {
    _positionTimer?.cancel();
    if (!sharingPosition || !running) return;
    unawaited(_sendPosition());
    _positionTimer = Timer.periodic(const Duration(minutes: 1), (_) => unawaited(_sendPosition()));
  }

  Future<void> _sendPosition() async {
    try {
      final p = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 20)),
      );
      if (!sharingPosition) return;
      await _mesh?.sharePosition(PeerPosition(p.latitude, p.longitude, p.accuracy.round(), DateTime.now()));
    } catch (_) {
      // No fix now: next minute.
    }
  }

  /// Shares a position given by the caller (the map's own fix, or tests).
  Future<void> sharePositionNow(PeerPosition p) async {
    if (sharingPosition) await _mesh?.sharePosition(p);
  }

  // ---- messages --------------------------------------------------------------

  Future<void> rename(String name) async {
    await load();
    await _mesh!.rename(name);
    await store?.setSetting('phone_mesh_identity', await _mesh!.identity.toJson());
    notifyListeners();
  }

  Future<PhoneMessage> send(String text) => _mesh!.send(text);

  Future<PhoneMessage> sendPrivate(String peer, String text) => _mesh!.sendPrivate(peer, text);

  Future<PhoneMessage> sendVoice(Recording r, {String? peer}) => peer == null
      ? _mesh!.sendVoice(r.bytes, mime: r.mime, durationMs: r.durationMs)
      : _mesh!.sendPrivateVoice(peer, r.bytes, mime: r.mime, durationMs: r.durationMs);

  Future<PhoneMessage> sendPhoto(Uint8List jpeg, {String caption = '', int width = 0, int height = 0, String? peer}) =>
      _mesh!.sendPhoto(jpeg, caption: caption, width: width, height: height, peer: peer);

  Future<PhoneMessage> sendContact(ContactCard card, {String? peer}) => _mesh!.sendContact(card, peer: peer);

  Future<void> react(PhoneMessage m, String? emoji) => _mesh!.react(m, emoji);

  /// The sound of a voice message.
  Future<Uint8List?> sound(String id) async => _mesh?.audio.get(id);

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
      unawaited(notifier?.show(conversation: privateConversation(peer), title: '${authorName(m)} · message privé', body: m.preview));
      notifyListeners();
      return;
    }
    if (viewing && appInForeground) return;
    publicUnread++;
    unawaited(notifier?.show(conversation: conversation, title: '${authorName(m)} · téléphones proches', body: m.preview));
    notifyListeners();
  }

  /// Erases this phone's messages, keys and settings (a new identity).
  Future<void> wipe() async {
    await stop();
    await _sub?.cancel();
    await _errSub?.cancel();
    await _alertSub?.cancel();
    _mesh?.removeListener(notifyListeners);
    _mesh?.dispose();
    _mesh = null;
    _transport = null;
    publicUnread = 0;
    privateUnread.clear();
    await store?.wipeAll();
    await load();
  }

  /// Bluetooth switched on in Android (when Bluetooth is used).
  Future<bool> bluetoothOn() async {
    if (!hasBluetooth) return true;
    try {
      return await _platform.invokeMethod<bool>('bluetoothOn') ?? true;
    } catch (_) {
      return true;
    }
  }

  Future<void> askBluetoothOn() async {
    try {
      await _platform.invokeMethod<void>('askBluetoothOn');
    } catch (_) {}
  }

  @override
  void dispose() {
    _positionTimer?.cancel();
    unawaited(_sub?.cancel());
    unawaited(_errSub?.cancel());
    unawaited(_alertSub?.cancel());
    _mesh?.dispose();
    super.dispose();
  }
}

Map<String, Object?>? _map(Object? j) => j is Map ? {for (final e in j.entries) '${e.key}': e.value} : null;

class PhoneConversation {
  PhoneConversation({required this.peer, required this.name, required this.last, required this.unread});
  final String peer;
  final String name;
  final PhoneMessage last;
  final int unread;
}

/// How a phone was heard directly, for people.
String wayLabel(String? via) => switch (via) {
      'ble' => 'Bluetooth',
      'lan' => 'Wi‑Fi',
      'web' => 'navigateur',
      _ => 'relais',
    };
