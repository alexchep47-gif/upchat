import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter/foundation.dart';

import 'bitchat_packet.dart';
import 'identity.dart';

/// Moves raw packets between this phone and the phones in Bluetooth range.
/// Each neighbour is a "link"; a packet received on one link is relayed on
/// the others.
abstract class PhoneMeshTransport {
  /// (link id, bytes) for each packet a neighbour sent.
  Stream<(String, Uint8List)> get incoming;

  /// Number of phones connected directly, as it changes.
  Stream<int> get links;

  /// Starts advertising, scanning and connecting. [peerId] is announced so
  /// phones can tell each other apart when Bluetooth addresses rotate.
  Future<void> start(Uint8List peerId);
  Future<void> stop();

  /// Sends to every neighbour but [except].
  Future<void> send(Uint8List packet, {String? except});
}

class MeshPeer {
  MeshPeer({required this.id, required this.nickname, required this.signingKey, required this.lastSeen, required this.direct});
  final String id;
  String nickname;
  final Uint8List signingKey;
  DateTime lastSeen;

  /// Heard without any relay (next to this phone).
  bool direct;
}

class PhoneMessage {
  PhoneMessage({required this.id, required this.from, required this.nickname, required this.text, required this.time, required this.mine, this.hops = 0});
  final String id;
  final String from;
  final String nickname;
  final String text;
  final DateTime time;
  final bool mine;

  /// Phones it went through before reaching this one.
  final int hops;

  Map<String, Object?> toJson() =>
      {'id': id, 'from': from, 'nick': nickname, 'text': text, 't': time.millisecondsSinceEpoch, 'mine': mine, 'hops': hops};

  static PhoneMessage? fromJson(Object? j) {
    if (j is! Map) return null;
    try {
      return PhoneMessage(
        id: j['id'] as String,
        from: j['from'] as String,
        nickname: j['nick'] as String,
        text: j['text'] as String,
        time: DateTime.fromMillisecondsSinceEpoch(j['t'] as int),
        mine: j['mine'] == true,
        hops: (j['hops'] as int?) ?? 0,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Longest text in one packet (512 bytes on the wire); longer ones are
/// split into fragments like bitchat does.
const phoneMessageMaxBytes = 4000;

/// Phone-to-phone chat over Bluetooth, compatible with bitchat's public
/// mesh chat: signed announcements and messages, relayed up to 7 hops.
class PhoneMesh extends ChangeNotifier {
  PhoneMesh({required this.identity, required this.transport, this.onSave, List<PhoneMessage> history = const [], Random? random})
      : _random = random ?? Random.secure() {
    messages.addAll(history);
  }

  final MeshIdentity identity;
  final PhoneMeshTransport transport;

  /// Called after the history changes (to store it).
  final void Function(List<PhoneMessage>)? onSave;
  final Random _random;

  final Map<String, MeshPeer> peers = {};
  final List<PhoneMessage> messages = [];
  int directLinks = 0;
  bool running = false;
  String? error;

  final _seen = <String, int>{};
  final _fragments = <String, _Reassembly>{};
  final _messageCtrl = StreamController<PhoneMessage>.broadcast();
  StreamSubscription<(String, Uint8List)>? _inSub;
  StreamSubscription<int>? _linkSub;
  Timer? _announceTimer;

  /// Each message from another phone, as it arrives.
  Stream<PhoneMessage> get received => _messageCtrl.stream;

  String get myId => identity.peerHex;

  /// Phones heard in the last few minutes.
  List<MeshPeer> get activePeers {
    final since = DateTime.now().subtract(const Duration(minutes: 3));
    return peers.values.where((p) => p.lastSeen.isAfter(since)).toList()
      ..sort((a, b) => a.nickname.toLowerCase().compareTo(b.nickname.toLowerCase()));
  }

  Future<void> start() async {
    if (running) return;
    error = null;
    _inSub = transport.incoming.listen((e) => unawaited(handle(e.$1, e.$2)));
    _linkSub = transport.links.listen((n) {
      final more = n > directLinks;
      directLinks = n;
      notifyListeners();
      // Say hello to a new neighbour right away.
      if (more) unawaited(announce());
    });
    try {
      await transport.start(identity.peerId);
    } catch (e) {
      error = '$e';
      await _inSub?.cancel();
      await _linkSub?.cancel();
      notifyListeners();
      rethrow;
    }
    running = true;
    _announceTimer = Timer.periodic(const Duration(seconds: 30), (_) => unawaited(announce()));
    notifyListeners();
    await announce();
  }

  Future<void> stop() async {
    if (!running) return;
    running = false;
    _announceTimer?.cancel();
    try {
      await _send(await identity.signed(_packet(BitchatType.leave, Uint8List(0))));
    } catch (_) {}
    await transport.stop();
    await _inSub?.cancel();
    await _linkSub?.cancel();
    directLinks = 0;
    notifyListeners();
  }

  Future<void> rename(String nickname) async {
    identity.nickname = nickname.trim().isEmpty ? identity.nickname : nickname.trim();
    notifyListeners();
    if (running) await announce();
  }

  Future<void> announce() => _sendNew(BitchatType.announce, identity.announcement().encode()!);

  /// Sends [text] to every phone in reach (and further through relays).
  Future<PhoneMessage> send(String text) async {
    final body = text.trim();
    if (body.isEmpty) throw ArgumentError('message vide');
    final bytes = Uint8List.fromList(utf8.encode(body));
    if (bytes.length > phoneMessageMaxBytes) throw ArgumentError('message trop long');
    final p = await identity.signed(_packet(BitchatType.message, bytes, recipient: bitchatBroadcast));
    _markSeen(p);
    await _send(p);
    final m = PhoneMessage(id: _key(p), from: myId, nickname: identity.nickname, text: body, time: DateTime.now(), mine: true);
    _add(m);
    return m;
  }

  BitchatPacket _packet(int type, Uint8List payload, {Uint8List? recipient}) => BitchatPacket(
        type: type,
        ttl: bitchatMaxTtl,
        timestamp: DateTime.now().millisecondsSinceEpoch,
        senderId: identity.peerId,
        recipientId: recipient,
        payload: payload,
      );

  Future<void> _sendNew(int type, Uint8List payload) async {
    if (!running) return;
    final p = await identity.signed(_packet(type, payload));
    _markSeen(p);
    await _send(p);
  }

  /// Sends a packet, split into fragments when over 512 bytes.
  Future<void> _send(BitchatPacket p, {String? except}) async {
    for (final bytes in fragment(p, _random)) {
      await transport.send(bytes, except: except);
    }
  }

  /// Handles one packet from a neighbour (public for tests).
  Future<void> handle(String link, Uint8List data) async {
    final p = BitchatPacket.decode(data);
    if (p == null || p.senderHex == myId) return;
    if (p.type == BitchatType.fragment) {
      if (!_markSeen(p)) return;
      _relay(p, link);
      final whole = _reassemble(p);
      if (whole != null) await _accept(whole, link, relayed: true);
      return;
    }
    await _accept(p, link, relayed: false);
  }

  Future<void> _accept(BitchatPacket p, String link, {required bool relayed}) async {
    if (p.senderHex == myId) return;
    // A reassembled packet was already deduplicated as fragments.
    if (!relayed && _isSeen(p)) return;
    switch (p.type) {
      case BitchatType.announce:
        final a = await verifyAnnouncement(p);
        if (a == null) return;
        final known = peers[p.senderHex];
        if (known != null && hex(known.signingKey) != hex(a.signingKey)) return; // Key changed: refuse.
        _markSeen(p);
        final direct = p.ttl >= bitchatMaxTtl;
        if (known == null) {
          peers[p.senderHex] = MeshPeer(id: p.senderHex, nickname: a.nickname, signingKey: a.signingKey, lastSeen: DateTime.now(), direct: direct);
        } else {
          known
            ..nickname = a.nickname
            ..lastSeen = DateTime.now()
            ..direct = direct || (known.direct && DateTime.now().difference(known.lastSeen) < const Duration(minutes: 1));
        }
        notifyListeners();
      case BitchatType.message:
        final peer = peers[p.senderHex];
        // Like bitchat: only from a phone whose signing key we know.
        if (peer == null || !await verifySignature(p, peer.signingKey)) return;
        _markSeen(p);
        peer.lastSeen = DateTime.now();
        if (p.isBroadcast) {
          final m = PhoneMessage(
            id: _key(p),
            from: p.senderHex,
            nickname: peer.nickname,
            text: utf8.decode(p.payload, allowMalformed: true),
            time: DateTime.fromMillisecondsSinceEpoch(p.timestamp),
            mine: false,
            hops: bitchatMaxTtl - p.ttl,
          );
          _add(m);
          _messageCtrl.add(m);
        }
      case BitchatType.leave:
        final peer = peers[p.senderHex];
        if (peer == null || !await verifySignature(p, peer.signingKey)) return;
        _markSeen(p);
        peers.remove(p.senderHex);
        notifyListeners();
      default:
        // Private (encrypted) and other traffic: not for us to read, but
        // relayed so the mesh keeps working for bitchat users.
        if (!_markSeen(p)) return;
    }
    if (!relayed) _relay(p, link);
  }

  void _relay(BitchatPacket p, String from) {
    if (p.ttl == 0) return;
    unawaited(_send(p.copyWith(ttl: p.ttl - 1), except: from));
  }

  void _add(PhoneMessage m) {
    if (messages.any((x) => x.id == m.id)) return;
    messages.add(m);
    messages.sort((a, b) => a.time.compareTo(b.time));
    if (messages.length > 500) messages.removeRange(0, messages.length - 500);
    onSave?.call(List.unmodifiable(messages));
    notifyListeners();
  }

  String _key(BitchatPacket p) => '${p.senderHex}-${hex(sha256.convert(p.idPreimage()).bytes.sublist(0, 16))}';

  bool _isSeen(BitchatPacket p) => _seen.containsKey(_key(p));

  /// Remembers a packet; false if it was already seen.
  bool _markSeen(BitchatPacket p) {
    final k = _key(p);
    if (_seen.containsKey(k)) return false;
    _seen[k] = DateTime.now().millisecondsSinceEpoch;
    while (_seen.length > 4000) {
      _seen.remove(_seen.keys.first);
    }
    return true;
  }

  BitchatPacket? _reassemble(BitchatPacket p) {
    final f = FragmentPart.decode(p.payload);
    if (f == null || f.total > 256) return null;
    final key = '${p.senderHex}-${hex(f.id)}';
    final r = _fragments.putIfAbsent(key, () => _Reassembly(f.total, DateTime.now()));
    if (r.total != f.total) return null;
    r.parts[f.index] = f.data;
    _fragments.removeWhere((_, v) => DateTime.now().difference(v.started) > const Duration(minutes: 2));
    if (r.parts.length < r.total) return null;
    _fragments.remove(key);
    final all = BytesBuilder();
    for (var i = 0; i < r.total; i++) {
      final part = r.parts[i];
      if (part == null) return null;
      all.add(part);
    }
    return BitchatPacket.decode(all.toBytes());
  }

  @override
  void dispose() {
    _announceTimer?.cancel();
    unawaited(_inSub?.cancel());
    unawaited(_linkSub?.cancel());
    unawaited(_messageCtrl.close());
    super.dispose();
  }
}

class _Reassembly {
  _Reassembly(this.total, this.started);
  final int total;
  final DateTime started;
  final Map<int, Uint8List> parts = {};
}

/// One piece of a packet too big for a single Bluetooth write:
/// 8-byte id, index (u16), total (u16), original type, data.
class FragmentPart {
  FragmentPart(this.id, this.index, this.total, this.type, this.data);
  final Uint8List id;
  final int index;
  final int total;
  final int type;
  final Uint8List data;

  Uint8List encode() {
    final out = Uint8List(13 + data.length);
    out.setRange(0, 8, id);
    out[8] = index >> 8;
    out[9] = index & 0xFF;
    out[10] = total >> 8;
    out[11] = total & 0xFF;
    out[12] = type;
    out.setRange(13, out.length, data);
    return out;
  }

  static FragmentPart? decode(Uint8List p) {
    if (p.length < 13) return null;
    final index = p[8] << 8 | p[9];
    final total = p[10] << 8 | p[11];
    if (total == 0 || index >= total) return null;
    return FragmentPart(Uint8List.fromList(p.sublist(0, 8)), index, total, p[12], Uint8List.fromList(p.sublist(13)));
  }
}

/// The packet's bytes, as one write or as fragments (bitchat's rule: the
/// unpadded packet over 512 bytes is cut in pieces, each its own packet).
List<Uint8List> fragment(BitchatPacket p, Random random) {
  final whole = p.encode(padding: false)!;
  if (whole.length <= 512) return [p.encode()!];
  final overhead = 13 + 8 + (p.recipientId != null ? 8 : 0) + 13 + 16;
  final chunk = min(512 - overhead, 469);
  final id = Uint8List.fromList(List.generate(8, (_) => random.nextInt(256)));
  final total = (whole.length + chunk - 1) ~/ chunk;
  return [
    for (var i = 0; i < total; i++)
      BitchatPacket(
        type: BitchatType.fragment,
        ttl: p.ttl,
        timestamp: p.timestamp,
        senderId: p.senderId,
        recipientId: p.recipientId,
        payload: FragmentPart(id, i, total, p.type, Uint8List.sublistView(whole, i * chunk, min((i + 1) * chunk, whole.length))).encode(),
      ).encode()!,
  ];
}
