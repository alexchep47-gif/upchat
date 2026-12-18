import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../mesh/mesh_client.dart';
import '../mesh/mqtt/broker.dart';
import '../mesh/mqtt/mqtt_bridge.dart';
import '../mesh/models.dart';
import '../mesh/proto/config_fields.dart';
import '../mesh/proto/messages.dart';
import '../mesh/state/connection_machine.dart';
import '../mesh/state/message_status.dart';
import '../mesh/transport/radio_link.dart';
import '../mesh/transport/tcp_link.dart';
import 'notifications.dart';
import 'storage.dart';

/// How the last radio was reached, to reconnect at next launch.
enum RadioKind { bluetooth, network }

/// A radio this phone has connected to, kept so the user can switch back to
/// it in one tap.
class SavedRadio {
  SavedRadio({required this.kind, required this.address, required this.label, this.name, this.nodeNum, this.lastUsed});

  final RadioKind kind;

  /// Bluetooth address, or host:port on the network.
  final String address;

  /// How it was reached: "Bluetooth · name" or "Wi‑Fi · host".
  final String label;

  /// The radio's own name, once connected.
  final String? name;
  final int? nodeNum;
  final DateTime? lastUsed;

  String get id => '${kind.name}|$address';
  String get title => (name == null || name!.isEmpty) ? label.replaceFirst(RegExp(r'^(Bluetooth|Wi‑Fi) · '), '') : name!;

  SavedRadio copyWith({String? label, String? name, int? nodeNum, DateTime? lastUsed}) => SavedRadio(
        kind: kind,
        address: address,
        label: label ?? this.label,
        name: name ?? this.name,
        nodeNum: nodeNum ?? this.nodeNum,
        lastUsed: lastUsed ?? this.lastUsed,
      );

  Map<String, Object?> toJson() => {
        'kind': kind.name,
        'address': address,
        'label': label,
        'name': name,
        'nodeNum': nodeNum,
        'lastUsed': lastUsed?.millisecondsSinceEpoch,
      };

  static SavedRadio? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final kind = RadioKind.values.where((k) => k.name == raw['kind']).firstOrNull;
    final address = raw['address'];
    if (kind == null || address is! String || address.isEmpty) return null;
    final used = raw['lastUsed'];
    return SavedRadio(
      kind: kind,
      address: address,
      label: raw['label'] as String? ?? address,
      name: raw['name'] as String?,
      nodeNum: raw['nodeNum'] as int?,
      lastUsed: used is int ? DateTime.fromMillisecondsSinceEpoch(used) : null,
    );
  }
}

class ConversationSummary {
  ConversationSummary({required this.key, required this.title, this.last, this.unread = 0});
  final String key;
  final String title;
  final MeshMessage? last;
  final int unread;
}

/// App-level state: wraps [MeshClient], keeps the message history and node
/// list persisted, tracks unread counts and raises notifications.
class MeshController extends ChangeNotifier {
  MeshController({MeshClient? client, this.store, this.notifier, this.bleLinkFactory, BrokerConnector? brokerConnector})
      : client = client ?? MeshClient() {
    bridge = MqttBridge(this.client, connector: brokerConnector);
    _subs.addAll([
      this.client.stateChanges.listen(_onState),
      this.client.messages.listen(_onMessage),
      this.client.statusUpdates.listen(_onStatus),
      this.client.changes.listen((_) => _scheduleRefresh()),
      this.client.waypointUpdates.listen(_onWaypoint),
      this.client.notices.listen((n) {
        lastNotice = n;
        notifyListeners();
      }),
    ]);
    _armCheckIn();
  }

  final MeshClient client;

  /// Carries the radio's Internet link when it asks for it (pont Internet).
  late final MqttBridge bridge;
  final LocalStore? store;
  final MessageNotifier? notifier;

  /// Builds a BLE link from a saved address (injected so this class stays
  /// testable without Bluetooth).
  final RadioLink Function(String address, String? name)? bleLinkFactory;

  final List<StreamSubscription<dynamic>> _subs = [];
  final Map<String, List<MeshMessage>> _threads = {};
  final Map<String, int> _unread = {};
  int? _historyOf;

  /// Changes each time the user picks another radio: work started for the
  /// previous one must not touch the screen once it finishes.
  int _radioGeneration = 0;

  /// The radio whose discussions are loaded, or null while switching.
  int? get historyRadio => _historyOf;
  String? openConversation;
  String? lastNotice;
  bool appInForeground = true;
  Timer? _refreshTimer;
  Timer? _nodeSaveTimer;

  RadioConnectionState get state => client.state;
  bool get isReady => state == RadioConnectionState.ready;
  int get myNum => client.myNodeNum;
  String? get error => client.lastError;

  String? get savedRadioLabel => store?.setting<String>('radio_label');

  /// Radios already used on this phone, most recent first.
  List<SavedRadio> get savedRadios {
    final raw = store?.setting<List<dynamic>>('radios');
    final list = <SavedRadio>[
      for (final r in raw ?? const []) ?SavedRadio.fromJson(r),
    ];
    if (raw == null) {
      // Before the list existed only the last radio was kept.
      final kind = RadioKind.values.where((k) => k.name == store?.setting<String>('radio_kind')).firstOrNull;
      final address = store?.setting<String>('radio_address');
      if (kind != null && address != null) {
        list.add(SavedRadio(kind: kind, address: address, label: savedRadioLabel ?? address));
      }
    }
    list.sort((a, b) => (b.lastUsed?.millisecondsSinceEpoch ?? 0).compareTo(a.lastUsed?.millisecondsSinceEpoch ?? 0));
    return list;
  }

  /// Id of the radio in use (or last used), as [SavedRadio.id].
  String? get currentRadioId {
    final kind = store?.setting<String>('radio_kind');
    final address = store?.setting<String>('radio_address');
    return kind == null || address == null ? null : '$kind|$address';
  }

  Future<void> _saveRadios(List<SavedRadio> radios) async {
    await store?.setSetting('radios', [for (final r in radios) r.toJson()]);
    notifyListeners();
  }

  Future<void> _updateRadio(String id, SavedRadio Function(SavedRadio r) change) async {
    final list = savedRadios;
    final i = list.indexWhere((r) => r.id == id);
    if (i < 0) return;
    list[i] = change(list[i]);
    await _saveRadios(list);
  }

  /// Switches to a saved radio (disconnecting the current one first).
  Future<void> connectSaved(SavedRadio radio) async {
    if (radio.kind == RadioKind.network) {
      await connectNetwork(radio.address);
    } else {
      await connectBluetooth(radio.address, radio.label.replaceFirst('Bluetooth · ', ''));
    }
  }

  /// Removes a radio from the list; disconnects it if it is the one in use.
  Future<void> forgetSaved(SavedRadio radio) async {
    if (radio.id == currentRadioId) {
      await forgetRadio();
    }
    await _saveRadios(savedRadios.where((r) => r.id != radio.id).toList());
  }


  // ======================================================================
  // Connection

  Future<void> connectNetwork(String hostPort) async {
    final parsed = TcpRadioLink.parse(hostPort);
    await _connectRemembered(RadioKind.network, parsed.address, 'Wi‑Fi · ${parsed.host}', () => TcpRadioLink.parse(hostPort));
  }

  Future<void> connectBluetooth(String address, String name) async {
    final f = bleLinkFactory;
    if (f == null) throw RadioLinkException('Bluetooth indisponible');
    await _connectRemembered(RadioKind.bluetooth, address, 'Bluetooth · $name', () => f(address, name));
  }

  /// Connects, remembering the radio. A device that never worked as a radio
  /// (a phone, earbuds…) is not kept: the previous radio stays the one
  /// reconnected at startup, and nothing keeps retrying the device.
  Future<void> _connectRemembered(RadioKind kind, String address, String label, RadioLinkFactory make) async {
    final id = '${kind.name}|$address';
    final worked = savedRadios.any((r) => r.id == id && r.nodeNum != null);
    final before = savedRadios;
    final prev = [for (final k in const ['radio_kind', 'radio_address', 'radio_label']) store?.setting<String>(k)];
    await _remember(kind, address, label);
    try {
      await client.connect(make);
    } catch (e) {
      if (worked || state == RadioConnectionState.ready) rethrow;
      final message = error ?? '$e';
      await client.disconnect();
      await store?.setSetting('radio_kind', prev[0]);
      await store?.setSetting('radio_address', prev[1]);
      await store?.setSetting('radio_label', prev[2]);
      await _saveRadios(before);
      throw RadioLinkException(message);
    }
  }

  /// Reconnects to the radio used last time, if any. Called at startup only
  /// when the needed permissions were already granted.
  Future<void> reconnectLast() async {
    final kind = store?.setting<String>('radio_kind');
    final address = store?.setting<String>('radio_address');
    if (kind == null || address == null) return;
    try {
      if (kind == RadioKind.network.name) {
        await connectNetwork(address);
      } else {
        final label = savedRadioLabel ?? '';
        await connectBluetooth(address, label.replaceFirst('Bluetooth · ', ''));
      }
    } catch (_) {
      // Error shown through state/error; the user can retry.
    }
  }

  Future<void> _remember(RadioKind kind, String address, String label) async {
    final list = savedRadios;
    if ('${kind.name}|$address' != currentRadioId) {
      // Another radio: its discussions replace the previous one's at once.
      _threads.clear();
      _unread.clear();
      _historyOf = null;
      _radioGeneration++;
    }
    await store?.setSetting('radio_kind', kind.name);
    await store?.setSetting('radio_address', address);
    await store?.setSetting('radio_label', label);
    final id = '${kind.name}|$address';
    final i = list.indexWhere((r) => r.id == id);
    final now = DateTime.now();
    if (i < 0) {
      list.add(SavedRadio(kind: kind, address: address, label: label, lastUsed: now));
    } else {
      list[i] = list[i].copyWith(label: label, lastUsed: now);
    }
    await _saveRadios(list);
  }

  Future<void> disconnect() => client.disconnect();

  Future<void> forgetRadio() async {
    await client.disconnect();
    await store?.setSetting('radio_kind', null);
    await store?.setSetting('radio_address', null);
    await store?.setSetting('radio_label', null);
    notifyListeners();
  }

  Future<void> _onState(RadioConnectionState s) async {
    if (s == RadioConnectionState.ready) {
      // Read now: a switch to another radio may start while this awaits.
      final id = currentRadioId;
      final num = myNum;
      final name = client.myNode?.longName;
      if (id != null) {
        await _updateRadio(id, (r) => r.copyWith(nodeNum: num, name: name));
      }
      await _openHistory();
      unawaited(client.syncTime().catchError((_) {}));
      // Ask for notifications once, right after the first successful
      // connection: that is when incoming messages become possible.
      if (store != null && store!.setting<bool>('notif_asked') != true) {
        await store!.setSetting('notif_asked', true);
        unawaited(notifier?.requestPermission());
      }
    }
    notifyListeners();
  }

  /// Messages sent or received before this radio's history was open, with
  /// the radio they belong to: written once it is.
  final Map<String, (int, MeshMessage)> _unsaved = {};

  void _persist(MeshMessage m) {
    final st = store;
    if (st == null) return;
    // A sent message belongs to the radio that sent it, even when its status
    // changes after a switch to another radio.
    final owner = m.outgoing && m.from != 0 ? m.from : myNum;
    if (st.openRadioNum == owner) {
      unawaited(st.saveMessage(m));
    } else {
      _unsaved[m.key] = (owner, m);
      // Kept until that radio's history is open again; bounded.
      if (_unsaved.length > 500) _unsaved.remove(_unsaved.keys.first);
    }
  }

  Future<void> _openHistory() async {
    final st = store;
    if (st == null) return;
    final num = myNum;
    final generation = _radioGeneration;
    await st.openRadio(num);
    if (generation != _radioGeneration) return; // another radio was picked meanwhile
    for (final e in _unsaved.entries.toList()) {
      if (e.value.$1 != num) continue;
      _unsaved.remove(e.key);
      await st.saveMessage(e.value.$2);
    }
    if (_historyOf != myNum) _unread.clear();
    _historyOf = myNum;
    _threads.clear();
    for (final m in st.loadMessages()) {
      _threads.putIfAbsent(m.conversation(myNum), () => []).add(m);
    }
    // Merge stored nodes the radio no longer lists (kept for history).
    for (final n in st.loadNodes()) {
      final live = client.nodes.putIfAbsent(n.num, () => n);
      if (!identical(live, n)) live.mergeHistory(n.history);
    }
    unawaited(st.saveNodes(client.nodes.values));
    final now = DateTime.now();
    for (final (w, by) in st.loadWaypoints()) {
      if (w.isExpired(now)) {
        unawaited(st.deleteWaypoint(w.id));
        continue;
      }
      client.waypoints.putIfAbsent(w.id, () => w);
      client.waypointAuthors.putIfAbsent(w.id, () => by);
    }
  }

  // ======================================================================
  // Waypoints

  void _onWaypoint(Waypoint w) {
    final kept = client.waypoints[w.id];
    if (kept == null) {
      unawaited(store?.deleteWaypoint(w.id));
    } else {
      unawaited(store?.saveWaypoint(kept, client.waypointAuthors[w.id] ?? 0));
    }
    notifyListeners();
  }

  /// Live (not expired) shared points, newest first.
  List<Waypoint> waypoints() {
    final now = DateTime.now();
    return client.waypoints.values.where((w) => !w.isExpired(now)).toList()..sort((a, b) => b.id.compareTo(a.id));
  }

  /// Creates or updates a point and shares it on the primary channel.
  Future<Waypoint> saveWaypoint({
    int? id,
    required double latitude,
    required double longitude,
    required String name,
    String description = '',
    String? emoji,
    Duration? lifetime,
    bool locked = false,
  }) {
    final w = Waypoint(
      id: id ?? client.newWaypointId(),
      latitudeI: (latitude * 1e7).round(),
      longitudeI: (longitude * 1e7).round(),
      name: name.trim(),
      description: description.trim(),
      icon: (emoji == null || emoji.isEmpty) ? 0 : emoji.runes.first,
      expire: lifetime == null ? 0 : DateTime.now().add(lifetime).millisecondsSinceEpoch ~/ 1000,
      lockedTo: locked ? myNum : 0,
    );
    return client.sendWaypoint(w);
  }

  Future<void> deleteWaypoint(int id) => client.deleteWaypoint(id);

  /// True if this phone's radio may change the point.
  bool canEditWaypoint(Waypoint w) => w.lockedTo == 0 || w.lockedTo == myNum;

  // ======================================================================
  // Messages

  void _onMessage(MeshMessage m) {
    final key = m.conversation(myNum);
    final list = _threads.putIfAbsent(key, () => []);
    if (list.any((e) => e.key == m.key)) return; // duplicate delivery
    list.add(m);
    _persist(m);
    if (!m.outgoing) {
      if (openConversation != key || !appInForeground) {
        _unread[key] = (_unread[key] ?? 0) + 1;
        if (m.isAlert) {
          final node = client.nodes[m.from];
          notifier?.alert(
            conversation: key,
            title: '🆘 Alerte de ${node?.longName ?? 'un nœud'}',
            body: m.display,
          );
        } else if (!isMuted(key)) {
          final node = client.nodes[m.from];
          final target = m.isReaction ? messageById(key, m.replyId) : null;
          notifier?.show(
            conversation: key,
            title: m.isDirect ? (node?.longName ?? 'Message privé') : '${channelTitle(m.channel)} · ${node?.shortName ?? '?'}',
            body: m.isReaction ? 'A réagi ${m.text}${target != null ? ' à « ${target.text} »' : ''}' : m.text,
          );
        }
      }
    }
    notifyListeners();
  }

  void _onStatus(MeshMessage m) {
    _persist(m);
    notifyListeners();
  }

  void _scheduleRefresh() {
    _refreshTimer ??= Timer(const Duration(milliseconds: 150), () {
      _refreshTimer = null;
      notifyListeners();
    });
    _nodeSaveTimer ??= Timer(const Duration(seconds: 5), () {
      _nodeSaveTimer = null;
      if (store?.radioOpen ?? false) unawaited(store!.saveNodes(client.nodes.values));
    });
  }

  /// Forgets the in-memory history (after the local data was wiped).
  void clearHistory() {
    _threads.clear();
    _unread.clear();
    notifyListeners();
  }

  /// Messages shown as bubbles (reactions are attached to their message).
  List<MeshMessage> thread(String key) => [
        for (final m in _threads[key] ?? const <MeshMessage>[])
          if (!m.isReaction) m,
      ];

  /// The message with protocol id [packetId] in conversation [key].
  MeshMessage? messageById(String key, int packetId) {
    if (packetId == 0) return null;
    for (final m in _threads[key] ?? const <MeshMessage>[]) {
      if (m.packetId == packetId && !m.isReaction) return m;
    }
    return null;
  }

  /// Reactions per target message id: emoji → who reacted (one reaction per
  /// person and emoji; failed sends are left out).
  Map<int, Map<String, Set<int>>> reactions(String key) {
    final out = <int, Map<String, Set<int>>>{};
    for (final m in _threads[key] ?? const <MeshMessage>[]) {
      if (!m.isReaction || m.status == MessageStatus.failed) continue;
      out.putIfAbsent(m.replyId, () => {}).putIfAbsent(m.text, () => {}).add(m.from);
    }
    return out;
  }

  int unread(String key) => _unread[key] ?? 0;
  int get totalUnread => _unread.values.fold(0, (a, b) => a + b);

  void markRead(String key) {
    if (_unread.remove(key) != null) notifyListeners();
    notifier?.clear(key);
  }

  String channelTitle(int index) {
    final ch = client.channels[index];
    final name = ch?.settings.name ?? '';
    if (name.isNotEmpty) return name;
    return index == 0 ? 'Canal principal' : 'Canal $index';
  }

  String conversationTitle(String key) {
    final v = ConversationKey.value(key);
    if (ConversationKey.isDirect(key)) return client.nodes[v]?.longName ?? nodeIdFromNum(v);
    return channelTitle(v);
  }

  /// Channels and private chats in one list, most recent activity first;
  /// channels with no message yet follow, in channel order.
  List<ConversationSummary> conversations() {
    final out = <ConversationSummary>[];
    for (final ch in client.activeChannels) {
      final key = ConversationKey.channel(ch.index);
      final t = _threads[key];
      out.add(ConversationSummary(
        key: key,
        title: channelTitle(ch.index),
        last: (t == null || t.isEmpty) ? null : t.last,
        unread: unread(key),
      ));
    }
    for (final e in _threads.entries) {
      if (!ConversationKey.isDirect(e.key) || e.value.isEmpty) continue;
      out.add(ConversationSummary(key: e.key, title: conversationTitle(e.key), last: e.value.last, unread: unread(e.key)));
    }
    final order = {for (var i = 0; i < out.length; i++) out[i].key: i};
    out.sort((a, b) {
      final ta = a.last?.time, tb = b.last?.time;
      if (ta != null && tb != null) return tb.compareTo(ta);
      if (ta != null) return -1;
      if (tb != null) return 1;
      return order[a.key]!.compareTo(order[b.key]!);
    });
    return out;
  }

  /// Sends [text] to conversation [key], optionally quoting [replyTo].
  Future<MeshMessage> send(String key, String text, {MeshMessage? replyTo}) {
    final v = ConversationKey.value(key);
    final replyId = replyTo?.packetId ?? 0;
    if (ConversationKey.isDirect(key)) {
      // Direct messages go out on the primary channel slot, encrypted for
      // the recipient by the radio.
      return client.sendText(text, to: v, replyId: replyId);
    }
    return client.sendText(text, channel: v, replyId: replyId);
  }

  /// Reacts to [target] with [emoji]. Sending the same reaction again
  /// does nothing (the protocol has no way to take one back).
  Future<MeshMessage?> react(String key, MeshMessage target, String emoji) async {
    if (reactions(key)[target.packetId]?[emoji]?.contains(myNum) ?? false) return null;
    final v = ConversationKey.value(key);
    if (ConversationKey.isDirect(key)) {
      return client.sendText(emoji, to: v, replyId: target.packetId, reaction: true);
    }
    return client.sendText(emoji, channel: v, replyId: target.packetId, reaction: true);
  }

  /// Sends the text of a failed message again as a new message.
  Future<void> retry(MeshMessage failed) async {
    if (failed.status != MessageStatus.failed) return;
    final key = failed.conversation(myNum);
    if (failed.isReaction) {
      final target = messageById(key, failed.replyId);
      if (target != null) await react(key, target, failed.text);
      return;
    }
    await send(key, failed.text, replyTo: messageById(key, failed.replyId));
  }

  // SOS and check-in

  /// Text of an SOS: the bell character makes it an alert, on UpChat and
  /// on radios whose buzzer is set to ring for alerts.
  static String sosText(String name, {double? lat, double? lon}) =>
      '$alertBell🆘 SOS — $name a besoin d’aide${_where(lat, lon)}';

  /// Text of an automatic "I'm fine" message.
  static String checkInText(String name, {double? lat, double? lon}) => '✅ Check-in — $name va bien${_where(lat, lon)}';

  static String _where(double? lat, double? lon) =>
      lat == null || lon == null ? '' : '\nPosition : ${lat.toStringAsFixed(5)}, ${lon.toStringAsFixed(5)}';

  String get _myName => client.myNode?.longName ?? 'Moi';

  /// The radio's own position, when it has a valid one.
  (double, double)? get radioPosition {
    final p = client.myNode?.position;
    return p != null && p.isValid ? (p.latitude!, p.longitude!) : null;
  }

  /// Sends an SOS to [key], with the position given (the phone's) or else
  /// the radio's.
  Future<MeshMessage> sendSos(String key, {double? lat, double? lon}) {
    final pos = lat != null && lon != null ? (lat, lon) : radioPosition;
    return send(key, sosText(_myName, lat: pos?.$1, lon: pos?.$2));
  }

  static const checkInChoices = [15, 30, 60, 120, 240];

  /// Conversation that receives the automatic check-ins (null: off).
  String? get checkInConversation => (_get<int>('checkin_min') ?? 0) > 0 ? _get<String>('checkin_key') : null;
  int get checkInMinutes => checkInConversation == null ? 0 : _get<int>('checkin_min')!;
  DateTime? lastCheckIn;
  Timer? _checkInTimer;
  DateTime? _checkInStart;

  /// When the next check-in goes out, or null when off.
  DateTime? get nextCheckIn {
    final start = _checkInStart;
    if (start == null || checkInMinutes == 0) return null;
    final every = Duration(minutes: checkInMinutes);
    final ticks = DateTime.now().difference(start).inMicroseconds ~/ every.inMicroseconds + 1;
    return start.add(every * ticks);
  }

  /// Starts automatic check-ins every [minutes] in [key] (0 stops them).
  /// The first one goes out right away so the others know it works.
  Future<void> setCheckIn(String key, int minutes) async {
    await _set('checkin_key', minutes > 0 ? key : null);
    await _set('checkin_min', minutes > 0 ? minutes : null);
    lastCheckIn = null;
    _armCheckIn();
    if (minutes > 0) await checkInNow();
    notifyListeners();
  }

  void _armCheckIn() {
    _checkInTimer?.cancel();
    _checkInTimer = null;
    _checkInStart = null;
    final minutes = checkInMinutes;
    if (minutes == 0) return;
    _checkInStart = DateTime.now();
    _checkInTimer = Timer.periodic(Duration(minutes: minutes), (_) => checkInNow());
  }

  /// Sends a check-in now (skipped while no radio is ready).
  Future<void> checkInNow() async {
    final key = checkInConversation;
    if (key == null || !isReady) return;
    final pos = radioPosition;
    try {
      await send(key, checkInText(_myName, lat: pos?.$1, lon: pos?.$2));
      lastCheckIn = DateTime.now();
    } catch (_) {
      // Shown in the conversation as a failed message.
    }
    notifyListeners();
  }

  Future<void> deleteConversation(String key) async {
    _threads.remove(key);
    _unread.remove(key);
    await store?.deleteConversation(key, myNum);
    notifyListeners();
  }

  // ---- per-conversation settings ------------------------------------------

  // Without a store (tests, first frames) settings live for the session.
  final Map<String, Object?> _volatile = {};
  T? _get<T>(String k) => store != null ? store!.setting<T>(k) : _volatile[k] as T?;
  Future<void> _set(String k, Object? v) async => store != null ? store!.setSetting(k, v) : _volatile[k] = v;

  Set<String> get _muted => {...?_get<List<dynamic>>('muted')?.cast<String>()};

  /// A muted conversation still counts unread messages but raises no
  /// notification.
  bool isMuted(String key) => _muted.contains(key);

  Future<void> setMuted(String key, bool muted) async {
    final s = _muted;
    muted ? s.add(key) : s.remove(key);
    await _set('muted', s.toList());
    notifyListeners();
  }

  /// Chat background chosen for [key] (index into the wallpaper list).
  int wallpaper(String key) => _get<int>('wallpaper:$key') ?? _get<int>('wallpaper') ?? 0;

  Future<void> setWallpaper(String key, int index, {bool everywhere = false}) async {
    if (everywhere) {
      await _set('wallpaper', index);
      await _set('wallpaper:$key', null);
    } else {
      await _set('wallpaper:$key', index);
    }
    notifyListeners();
  }

  /// Plain-text transcript of a conversation, for sharing or keeping.
  String exportConversation(String key) {
    String who(int num) => num == myNum ? 'Moi' : (client.nodes[num]?.longName ?? nodeIdFromNum(num));
    String two(int v) => v.toString().padLeft(2, '0');
    String stamp(DateTime t) => '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
    final b = StringBuffer('UpChat · ${conversationTitle(key)}\n');
    final reacts = reactions(key);
    for (final m in thread(key)) {
      final quote = messageById(key, m.replyId);
      b.write('[${stamp(m.time)}] ${who(m.from)} : ');
      if (quote != null) b.write('(en réponse à « ${quote.display} ») ');
      b.write(m.isAlert ? '🆘 ${m.display}' : m.text);
      if (m.outgoing && m.status == MessageStatus.failed) b.write(' [non envoyé]');
      final r = reacts[m.packetId];
      if (r != null && r.isNotEmpty) {
        b.write('  ${r.entries.map((e) => '${e.key}${e.value.length > 1 ? '×${e.value.length}' : ''}').join(' ')}');
      }
      b.write('\n');
    }
    return b.toString();
  }

  // ======================================================================
  // Nodes

  List<MeshNode> nodesSorted() {
    final list = client.nodes.values.toList()
      ..sort((a, b) {
        if (a.num == myNum) return -1;
        if (b.num == myNum) return 1;
        if (a.isFavorite != b.isFavorite) return a.isFavorite ? -1 : 1;
        return b.lastHeard.compareTo(a.lastHeard);
      });
    return list;
  }

  /// Distance in metres between two nodes with known positions.
  double? distanceBetween(MeshNode a, MeshNode b) {
    final p = a.position, q = b.position;
    if (p == null || q == null || !p.isValid || !q.isValid) return null;
    return haversine(p.latitude!, p.longitude!, q.latitude!, q.longitude!);
  }

  Future<void> removeNode(int num) async {
    await client.removeNode(num);
    await store?.deleteNode(num);
    notifyListeners();
  }

  /// Internet bridge: when this phone has Internet, the radio's messages go
  /// through it to the server and back (the firmware's "client proxy"
  /// mode). Every enabled channel is relayed both ways; the radio keeps the
  /// messages encrypted with the channel key.
  bool get internetBridgeOn => bridge.wanted;

  /// False when the radio drops messages that crossed the Internet (the
  /// firmware's default), even when a nearby radio puts them on the air.
  bool get acceptsInternetMessages {
    final lora = client.configs[ConfigSection.lora];
    return lora != null && !ConfigFields(lora.raw).boolean(104);
  }

  /// Lets this radio take messages that crossed the Internet. Needed on
  /// radios near a bridge that have no Internet themselves.
  Future<void> setAcceptInternetMessages(bool on) async {
    final lora = client.configs[ConfigSection.lora];
    if (lora == null) throw StateError('Réglages radio pas encore reçus');
    final l = ConfigFields(lora.raw)..setBool(104, !on);
    await client.applySettings(configs: [MeshConfig(ConfigSection.lora, l.encode())]);
    notifyListeners();
  }

  Future<void> setInternetBridge(
    bool on, {
    String? address,
    String? username,
    String? password,
    String? root,
    bool? tls,
  }) async {
    final current = client.moduleConfigs[MqttModuleSettings.section];
    final f = ConfigFields(current?.raw ?? Uint8List(0))
      ..setBool(1, on)
      ..setBool(9, on);
    if (on) f.setBool(5, true); // the server only sees encrypted packets
    if (address != null) f.setString(2, address);
    if (username != null) f.setString(3, username);
    if (password != null) f.setString(4, password);
    if (tls != null) f.setBool(7, tls);
    if (root != null) f.setString(8, root);
    final channels = <MeshChannel>[
      for (final ch in client.channels.values)
        if (ch.isEnabled && (ch.settings.uplinkEnabled != on || ch.settings.downlinkEnabled != on))
          MeshChannel(
            index: ch.index,
            role: ch.role,
            settings: ch.settings.copyWith(uplinkEnabled: on, downlinkEnabled: on),
          ),
    ];
    // Radios ignore what comes from the Internet by default, and only let
    // their own messages go there once the owner agrees: turning the bridge
    // on is that agreement.
    final configs = <MeshConfig>[];
    final lora = client.configs[ConfigSection.lora];
    if (on && lora != null) {
      final l = ConfigFields(lora.raw);
      if (l.boolean(104) || !l.boolean(105)) {
        l
          ..setBool(104, false) // ignore_mqtt
          ..setBool(105, true); // config_ok_to_mqtt
        configs.add(MeshConfig(ConfigSection.lora, l.encode()));
      }
    }
    await client.applySettings(
      configs: configs,
      moduleConfigs: [MeshConfig(MqttModuleSettings.section, f.encode())],
      channels: channels,
    );
    notifyListeners();
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _refreshTimer?.cancel();
    _nodeSaveTimer?.cancel();
    _checkInTimer?.cancel();
    bridge.dispose();
    unawaited(client.dispose());
    super.dispose();
  }
}

double haversine(double lat1, double lon1, double lat2, double lon2) {
  const r = 6371000.0;
  double rad(double d) => d * pi / 180;
  final dLat = rad(lat2 - lat1);
  final dLon = rad(lon2 - lon1);
  final a = sin(dLat / 2) * sin(dLat / 2) + cos(rad(lat1)) * cos(rad(lat2)) * sin(dLon / 2) * sin(dLon / 2);
  return 2 * r * asin(min(1, sqrt(a)));
}

/// Initial great-circle bearing from point 1 to point 2, 0–360° clockwise
/// from north.
double bearingDegrees(double lat1, double lon1, double lat2, double lon2) {
  double rad(double d) => d * pi / 180;
  final dLon = rad(lon2 - lon1);
  final y = sin(dLon) * cos(rad(lat2));
  final x = cos(rad(lat1)) * sin(rad(lat2)) - sin(rad(lat1)) * cos(rad(lat2)) * cos(dLon);
  return (atan2(y, x) * 180 / pi + 360) % 360;
}

/// French 8-point compass label for a bearing: N, NE, E, SE, S, SO, O, NO.
String compassPoint(double degrees) {
  const points = ['N', 'NE', 'E', 'SE', 'S', 'SO', 'O', 'NO'];
  return points[((degrees % 360 + 360) % 360 / 45).round() % 8];
}
