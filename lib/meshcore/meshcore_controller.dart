import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';

import '../app/notifications.dart';
import '../app/storage.dart';
import '../mesh/transport/radio_link.dart';
import 'links.dart';
import 'meshcore_client.dart';
import 'protocol.dart';

/// One MeshCore conversation in the list: a channel or a contact.
class McConversation {
  McConversation({required this.key, required this.title, required this.last, required this.unread, this.channel});
  final String key;
  final String title;
  final McMessage? last;
  final int unread;

  /// The channel, for a channel conversation.
  final McChannel? channel;
  bool get isChannel => channel != null;
}

/// Owns the MeshCore radio for the app: connecting (Bluetooth or Wi‑Fi),
/// the history of each radio's conversations, unread counts, notifications.
class MeshCoreController extends ChangeNotifier {
  MeshCoreController({this.store, this.notifier, MeshCoreClient? client, RadioLink Function(String address, String? name)? bleLink})
      : client = client ?? MeshCoreClient(),
        _bleLink = bleLink {
    _subs = [
      this.client.stateChanges.listen((_) => _onState()),
      this.client.messages.listen(_onMessage),
      this.client.statusUpdates.listen((_) => _save()),
      this.client.changes.listen((_) => notifyListeners()),
    ];
  }

  /// The one the app runs (set in main).
  static MeshCoreController? instance;

  static const lastKey = 'meshcore_last';
  static const notifyPrefix = 'mc:';

  final LocalStore? store;
  final MessageNotifier? notifier;
  final MeshCoreClient client;
  final RadioLink Function(String address, String? name)? _bleLink;
  late final List<StreamSubscription<Object?>> _subs;

  /// Messages of the connected (or last) radio, oldest first.
  final List<McMessage> messages = [];
  final Map<String, int> unread = {};
  String? _radioId;
  String? error;
  bool busy = false;
  String? linkLabel;

  /// The conversation on screen, if any (no notification for it).
  String? viewing;
  bool appInForeground = true;

  bool get connected => client.isReady;
  McState get state => client.state;
  int get totalUnread => unread.values.fold(0, (a, b) => a + b);

  /// The radio last used, to reconnect to it: kind ('ble' or 'tcp'),
  /// address, name.
  Map<dynamic, dynamic>? get last => store?.setting<Map<dynamic, dynamic>>(lastKey);
  bool get hasHistory => messages.isNotEmpty || last != null;

  // Connecting

  Future<void> connectNetwork(String address) =>
      _connect(MeshCoreTcpLink.parse(address), {'kind': 'tcp', 'address': address, 'name': address});

  Future<void> connectBluetooth(String address, String? name) {
    final make = _bleLink;
    if (make == null) throw McCommandException('Bluetooth indisponible');
    return _connect(make(address, name), {'kind': 'ble', 'address': address, 'name': name ?? address});
  }

  /// Reconnects to the radio used last time, if any.
  Future<void> reconnectLast() async {
    final l = last;
    if (l == null || connected || busy) return;
    try {
      if (l['kind'] == 'tcp') {
        await connectNetwork(l['address'] as String);
      } else {
        await connectBluetooth(l['address'] as String, l['name'] as String?);
      }
    } catch (_) {
      // The error is shown where the radio is listed.
    }
  }

  Future<void> _connect(RadioLink link, Map<String, Object?> remember) async {
    busy = true;
    error = null;
    linkLabel = link.label;
    notifyListeners();
    try {
      await client.connect(link);
      await store?.setSetting(lastKey, remember);
    } catch (e) {
      error = client.lastError ?? '$e';
      rethrow;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> disconnect() async {
    await client.disconnect();
    notifyListeners();
  }

  /// Disconnects and forgets the radio (its history stays on the phone).
  Future<void> forget() async {
    await client.disconnect();
    await store?.setSetting(lastKey, null);
    notifyListeners();
  }

  void _onState() {
    if (client.isReady) _openHistory();
    if (client.state == McState.failed) error = client.lastError;
    notifyListeners();
  }

  /// Each radio keeps its own conversations: channels and contacts differ
  /// from one radio to another.
  void _openHistory() {
    final id = mcHex(client.self!.publicKey).substring(0, 16);
    if (id == _radioId) return;
    _radioId = id;
    messages
      ..clear()
      ..addAll([
        for (final j in store?.setting<List<dynamic>>('meshcore_messages_$id') ?? const [])
          if (j is Map) McMessage.fromJson(j),
      ]);
    unread.clear();
  }

  void _save() {
    final id = _radioId;
    if (id != null) {
      final keep = messages.skip(max(0, messages.length - 1000)).map((m) => m.toJson()).toList();
      unawaited(store?.setSetting('meshcore_messages_$id', keep));
    }
    notifyListeners();
  }

  void _onMessage(McMessage m) {
    if (_radioId == null && client.self != null) _openHistory();
    messages.add(m);
    if (!m.outgoing) {
      if (viewing == m.conversation && appInForeground) {
        // On screen: already read.
      } else {
        unread[m.conversation] = (unread[m.conversation] ?? 0) + 1;
        unawaited(notifier?.show(
          conversation: '$notifyPrefix${m.conversation}',
          title: '${m.senderName ?? 'Inconnu'} · ${titleOf(m.conversation)}',
          body: m.text,
        ));
      }
    }
    _save();
  }

  // Conversations

  List<McMessage> thread(String conversation) => [for (final m in messages) if (m.conversation == conversation) m];

  /// The contact behind a `dm:` conversation, if the radio knows it.
  McContact? contactOf(String conversation) =>
      conversation.startsWith('dm:') ? client.contactByPrefix(conversation.substring(3)) : null;

  McChannel? channelOf(String conversation) =>
      conversation.startsWith('ch:') ? client.channel(int.tryParse(conversation.substring(3)) ?? -1) : null;

  String titleOf(String conversation) {
    final ch = channelOf(conversation);
    if (ch != null) return ch.isPublic ? 'Public' : ch.name;
    final c = contactOf(conversation);
    if (c != null) return c.name;
    for (final m in messages.reversed) {
      if (m.conversation == conversation && !m.outgoing && m.senderName != null) return m.senderName!;
    }
    return conversation.startsWith('ch:') ? 'Canal ${conversation.substring(3)}' : conversation.substring(3);
  }

  /// Channels of the radio, then contacts written with, most recent first.
  List<McConversation> get conversations {
    final last = <String, McMessage>{};
    for (final m in messages) {
      last[m.conversation] = m;
    }
    final out = <McConversation>[
      for (final ch in connected ? client.channels : const <McChannel>[])
        McConversation(
          key: McMessage.channelKey(ch.index),
          title: ch.isPublic ? 'Public' : ch.name,
          last: last[McMessage.channelKey(ch.index)],
          unread: unread[McMessage.channelKey(ch.index)] ?? 0,
          channel: ch,
        ),
    ];
    final shown = {for (final c in out) c.key};
    final others = [
      for (final e in last.entries)
        if (!shown.contains(e.key))
          McConversation(key: e.key, title: titleOf(e.key), last: e.value, unread: unread[e.key] ?? 0, channel: channelOf(e.key)),
    ]..sort((a, b) => b.last!.time.compareTo(a.last!.time));
    return [...out, ...others];
  }

  void markRead(String conversation) {
    if ((unread.remove(conversation) ?? 0) > 0) {
      unawaited(notifier?.clear('$notifyPrefix$conversation'));
      notifyListeners();
    }
  }

  /// Contacts, people first, then by name.
  List<McContact> get contacts => client.contacts.values.toList()
    ..sort((a, b) {
      final t = (a.type == McAdvType.chat ? 0 : 1).compareTo(b.type == McAdvType.chat ? 0 : 1);
      return t != 0 ? t : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

  // Sending

  Future<McMessage> send(String conversation, String text) async {
    final ch = channelOf(conversation);
    if (conversation.startsWith('ch:')) {
      if (ch == null) throw McCommandException('Ce canal n’existe plus sur la radio');
      return client.sendChannel(ch.index, text);
    }
    final c = contactOf(conversation);
    if (c == null) throw McCommandException('Contact inconnu de la radio : attends son annonce');
    return client.sendDirect(c, text);
  }

  int maxBytes(String conversation) => client.maxTextBytes(channel: conversation.startsWith('ch:'));

  // Radio settings

  Future<void> rename(String name) => client.rename(name.trim());
  Future<void> setPosition(double lat, double lon) => client.setPosition(lat, lon);
  Future<void> setShareLocation(bool share) => client.setShareLocation(share);
  Future<void> advertise({bool flood = true}) => client.advertise(flood: flood);
  Future<void> refreshContacts() => client.refreshContacts(full: true);

  Future<void> removeContact(McContact c) => client.removeContact(c);

  /// Key of a hashtag channel: the first 16 bytes of SHA-256 of its name
  /// ("#name"), so everyone typing the same name lands in the same channel.
  static Uint8List hashtagSecret(String name) {
    final n = name.startsWith('#') ? name : '#$name';
    return Uint8List.fromList(sha256.convert(utf8.encode(n)).bytes.sublist(0, 16));
  }

  /// Adds a channel in the first free slot: a hashtag channel ("#name"), a
  /// private channel with a shared [secretHex] key, or a new private
  /// channel with a fresh random key.
  Future<McChannel> addChannel(String name, {String? secretHex}) async {
    final n = name.trim();
    if (n.isEmpty) throw McCommandException('Nom du canal vide');
    final Uint8List secret;
    if (n.startsWith('#')) {
      secret = hashtagSecret(n);
    } else if (secretHex != null && secretHex.trim().isNotEmpty) {
      secret = parseSecret(secretHex);
    } else {
      final r = Random.secure();
      secret = Uint8List.fromList(List.generate(16, (_) => r.nextInt(256)));
    }
    final used = {for (final c in client.channels) c.index};
    final max = client.device?.maxChannels ?? 8;
    var slot = 0;
    while (used.contains(slot)) {
      slot++;
    }
    if (slot >= max) throw McCommandException('Plus de place pour un canal sur cette radio');
    await client.setChannel(slot, n, secret);
    notifyListeners();
    return client.channel(slot)!;
  }

  Future<void> removeChannel(McChannel ch) async {
    await client.setChannel(ch.index, '', Uint8List(16));
    notifyListeners();
  }

  /// A 16-byte channel key written as 32 hex digits (spaces allowed).
  static Uint8List parseSecret(String hex) {
    final h = hex.replaceAll(RegExp(r'[\s:-]'), '').toLowerCase();
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(h)) {
      throw McCommandException('La clé doit faire 32 caractères hexadécimaux');
    }
    return Uint8List.fromList([for (var i = 0; i < 32; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);
  }

  @override
  void dispose() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    unawaited(client.dispose());
    super.dispose();
  }
}
