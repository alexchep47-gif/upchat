import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../mesh/mesh_client.dart';
import '../mesh/models.dart';
import '../mesh/proto/messages.dart';
import '../mesh/state/connection_machine.dart';
import '../mesh/state/message_status.dart';
import '../mesh/transport/radio_link.dart';
import '../mesh/transport/tcp_link.dart';
import 'notifications.dart';
import 'storage.dart';

/// How the last radio was reached, to reconnect at next launch.
enum RadioKind { bluetooth, network }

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
  MeshController({MeshClient? client, this.store, this.notifier, this.bleLinkFactory})
      : client = client ?? MeshClient() {
    _subs.addAll([
      this.client.stateChanges.listen(_onState),
      this.client.messages.listen(_onMessage),
      this.client.statusUpdates.listen(_onStatus),
      this.client.changes.listen((_) => _scheduleRefresh()),
      this.client.notices.listen((n) {
        lastNotice = n;
        notifyListeners();
      }),
    ]);
  }

  final MeshClient client;
  final LocalStore? store;
  final MessageNotifier? notifier;

  /// Builds a BLE link from a saved address (injected so this class stays
  /// testable without Bluetooth).
  final RadioLink Function(String address, String? name)? bleLinkFactory;

  final List<StreamSubscription<dynamic>> _subs = [];
  final Map<String, List<MeshMessage>> _threads = {};
  final Map<String, int> _unread = {};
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

  // ======================================================================
  // Connection

  Future<void> connectNetwork(String hostPort) async {
    final parsed = TcpRadioLink.parse(hostPort);
    await _remember(RadioKind.network, parsed.address, 'Wi‑Fi · ${parsed.host}');
    await client.connect(() => TcpRadioLink.parse(hostPort));
  }

  Future<void> connectBluetooth(String address, String name) async {
    final f = bleLinkFactory;
    if (f == null) throw RadioLinkException('Bluetooth indisponible');
    await _remember(RadioKind.bluetooth, address, 'Bluetooth · $name');
    await client.connect(() => f(address, name));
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
    await store?.setSetting('radio_kind', kind.name);
    await store?.setSetting('radio_address', address);
    await store?.setSetting('radio_label', label);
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

  Future<void> _openHistory() async {
    final st = store;
    if (st == null) return;
    await st.openRadio(myNum);
    _threads.clear();
    for (final m in st.loadMessages()) {
      _threads.putIfAbsent(m.conversation(myNum), () => []).add(m);
    }
    // Merge stored nodes the radio no longer lists (kept for history).
    for (final n in st.loadNodes()) {
      client.nodes.putIfAbsent(n.num, () => n);
    }
    unawaited(st.saveNodes(client.nodes.values));
  }

  // ======================================================================
  // Messages

  void _onMessage(MeshMessage m) {
    final key = m.conversation(myNum);
    final list = _threads.putIfAbsent(key, () => []);
    if (list.any((e) => e.key == m.key)) return; // duplicate delivery
    list.add(m);
    unawaited(store?.saveMessage(m));
    if (!m.outgoing) {
      if (openConversation != key || !appInForeground) {
        _unread[key] = (_unread[key] ?? 0) + 1;
        final node = client.nodes[m.from];
        notifier?.show(
          conversation: key,
          title: m.isDirect ? (node?.longName ?? 'Message privé') : '${channelTitle(m.channel)} · ${node?.shortName ?? '?'}',
          body: m.text,
        );
      }
    }
    notifyListeners();
  }

  void _onStatus(MeshMessage m) {
    unawaited(store?.saveMessage(m));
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

  List<MeshMessage> thread(String key) => _threads[key] ?? const [];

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

  /// Channels first (in index order), then direct threads by recent activity.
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
    final dms = _threads.entries.where((e) => ConversationKey.isDirect(e.key) && e.value.isNotEmpty).toList()
      ..sort((a, b) => b.value.last.time.compareTo(a.value.last.time));
    for (final e in dms) {
      out.add(ConversationSummary(key: e.key, title: conversationTitle(e.key), last: e.value.last, unread: unread(e.key)));
    }
    return out;
  }

  Future<MeshMessage> send(String key, String text) {
    final v = ConversationKey.value(key);
    if (ConversationKey.isDirect(key)) {
      // Direct messages go out on the primary channel slot, encrypted for
      // the recipient by the radio.
      return client.sendText(text, to: v);
    }
    return client.sendText(text, channel: v);
  }

  /// Sends the text of a failed message again as a new message.
  Future<void> retry(MeshMessage failed) async {
    if (failed.status != MessageStatus.failed) return;
    await send(failed.conversation(myNum), failed.text);
  }

  Future<void> deleteConversation(String key) async {
    _threads.remove(key);
    _unread.remove(key);
    await store?.deleteConversation(key, myNum);
    notifyListeners();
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

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _refreshTimer?.cancel();
    _nodeSaveTimer?.cancel();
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
