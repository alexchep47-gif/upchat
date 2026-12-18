import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart' show SimpleKeyPair;
import 'package:flutter/foundation.dart';

import 'bitchat_packet.dart';
import 'identity.dart';
import 'noise.dart';
import 'private_payload.dart';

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
  MeshPeer({required this.id, required this.nickname, required this.signingKey, required this.lastSeen, required this.direct, this.noiseKey});
  final String id;
  String nickname;
  final Uint8List signingKey;
  final Uint8List? noiseKey;
  DateTime lastSeen;

  /// Heard without any relay (next to this phone).
  bool direct;
}

/// Where a private message is: for mine, how far it got; for received
/// ones, [PrivateStatus.read] once the read receipt was sent.
class PrivateStatus {
  static const sending = 0;
  static const sent = 1;
  static const delivered = 2;
  static const read = 3;
}

class PhoneMessage {
  PhoneMessage({
    required this.id,
    required this.from,
    required this.nickname,
    required this.text,
    required this.time,
    required this.mine,
    this.hops = 0,
    this.peer,
    this.peerName,
    this.status = PrivateStatus.sending,
  });
  final String id;
  final String from;
  final String nickname;
  final String text;
  final DateTime time;
  final bool mine;

  /// Phones it went through before reaching this one.
  final int hops;

  /// Private conversation (the other phone's id); null in the public room.
  final String? peer;

  /// The other phone's name when the message was written.
  final String? peerName;

  /// Private messages only (see [PrivateStatus]).
  int status;

  bool get isPrivate => peer != null;

  Map<String, Object?> toJson() => {
        'id': id,
        'from': from,
        'nick': nickname,
        'text': text,
        't': time.millisecondsSinceEpoch,
        'mine': mine,
        'hops': hops,
        if (peer != null) 'peer': peer,
        if (peerName != null) 'peerName': peerName,
        if (peer != null) 'status': status,
      };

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
        peer: j['peer'] as String?,
        peerName: j['peerName'] as String?,
        status: (j['status'] as int?) ?? PrivateStatus.sending,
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

  // Private conversations: one Noise session per phone.
  final _sessions = <String, NoiseSession>{};
  final _handshakes = <String, NoiseHandshake>{};
  final _decryptFailures = <String, int>{};
  SimpleKeyPair? _noiseKey;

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
    _announceTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      unawaited(announce());
      _retryPending();
    });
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
    _sessions.clear();
    _handshakes.clear();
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

  // ---- private messages (Noise, end-to-end encrypted) ----------------------

  /// This phone's fingerprint (SHA-256 of its Noise key), to compare.
  String get myFingerprint => hex(sha256.convert(identity.noisePublic).bytes);

  /// Whether an encrypted session with [peer] is open.
  bool hasSession(String peer) => _sessions.containsKey(peer);

  /// Fingerprint of [peer]'s key once a session proved it (SHA-256 of its
  /// Noise static key, as bitchat shows it).
  String? fingerprint(String peer) {
    final s = _sessions[peer];
    return s == null ? null : hex(sha256.convert(s.remoteStatic).bytes);
  }

  /// Sends [text] to [peer] only, encrypted end to end. Without a session
  /// yet, it waits until the handshake is done.
  Future<PhoneMessage> sendPrivate(String peer, String text) async {
    final body = text.trim();
    if (body.isEmpty) throw ArgumentError('message vide');
    if (utf8.encode(body).length > phoneMessageMaxBytes) throw ArgumentError('message trop long');
    final m = PhoneMessage(
      id: newMessageId(_random),
      from: myId,
      nickname: identity.nickname,
      text: body,
      time: DateTime.now(),
      mine: true,
      peer: peer,
      peerName: peers[peer]?.nickname,
    );
    _add(m);
    if (_sessions.containsKey(peer)) {
      await _deliver(m);
    } else {
      await _startHandshake(peer);
    }
    return m;
  }

  /// Tells [peer] its messages were read (read receipts).
  Future<void> markPrivateRead(String peer) async {
    final unread = messages.where((m) => m.peer == peer && !m.mine && m.status != PrivateStatus.read).toList();
    if (unread.isEmpty) return;
    for (final m in unread) {
      m.status = PrivateStatus.read;
    }
    _save();
    for (final m in unread) {
      await _sendPrivatePayload(peer, NoisePayloadType.readReceipt, utf8.encode(m.id));
    }
  }

  Future<void> _deliver(PhoneMessage m) async {
    final tlv = PrivateMessageTlv(m.id, m.text).encode();
    if (tlv == null) return;
    if (await _sendPrivatePayload(m.peer!, NoisePayloadType.privateMessage, tlv) && m.status < PrivateStatus.sent) {
      m.status = PrivateStatus.sent;
      _save();
    }
  }

  Future<bool> _sendPrivatePayload(String peer, int type, List<int> data) async {
    final session = _sessions[peer];
    if (session == null || !running) return false;
    final c = await session.encrypt([type, ...data]);
    final p = await identity.signed(_packet(BitchatType.noiseEncrypted, c, recipient: unhex(peer)));
    _markSeen(p);
    await _send(p);
    return true;
  }

  Future<void> _sendHandshake(String peer, Uint8List data) async {
    final p = await identity.signed(_packet(BitchatType.noiseHandshake, data, recipient: unhex(peer)));
    _markSeen(p);
    await _send(p);
  }

  bool _fresh(NoiseHandshake? h) => h != null && DateTime.now().difference(h.started) < const Duration(seconds: 10);

  Future<void> _startHandshake(String peer) async {
    if (!running || _fresh(_handshakes[peer])) return;
    final h = await NoiseHandshake.create(initiator: true, staticKey: _noiseKey ??= await identity.noiseKeyPair());
    _handshakes[peer] = h;
    await _sendHandshake(peer, await h.writeMessage1());
  }

  /// Messages still waiting for a session: try again.
  void _retryPending() {
    final waiting = {for (final m in messages) if (m.mine && m.peer != null && m.status == PrivateStatus.sending) m.peer!};
    for (final peer in waiting) {
      if (_sessions.containsKey(peer)) {
        for (final m in messages.where((m) => m.peer == peer && m.mine && m.status == PrivateStatus.sending).toList()) {
          unawaited(_deliver(m));
        }
      } else {
        unawaited(_startHandshake(peer));
      }
    }
  }

  Future<void> _onHandshake(BitchatPacket p) async {
    final from = p.senderHex;
    final data = p.payload;
    try {
      if (data.length == 32) {
        // A new handshake. If both phones started one at once, bitchat's
        // rule: the phone with the greater id answers the other's.
        final mine = _handshakes[from];
        if (mine != null && mine.initiator && _fresh(mine) && myId.compareTo(from) < 0) return;
        final h = await NoiseHandshake.create(initiator: false, staticKey: _noiseKey ??= await identity.noiseKeyPair());
        _handshakes[from] = h;
        await _sendHandshake(from, await h.readMessage1WriteMessage2(data));
        return;
      }
      final h = _handshakes[from];
      if (h == null) return;
      if (h.initiator) {
        final m3 = await h.readMessage2WriteMessage3(data);
        // Check the key before answering: it must be the phone we meant.
        if (hex(peerIdFor(h.remoteStatic!)) != from) throw NoiseException('identité différente');
        await _sendHandshake(from, m3);
      } else {
        await h.readMessage3(data);
      }
      await _established(from, h);
    } on NoiseException {
      _handshakes.remove(from);
    }
  }

  Future<void> _established(String peer, NoiseHandshake h) async {
    final s = await h.split();
    _handshakes.remove(peer);
    // The id the other phone claims must be the one its key gives.
    if (hex(peerIdFor(s.remoteStatic)) != peer) return;
    final known = peers[peer];
    if (known != null && known.noiseKey != null && hex(known.noiseKey!) != hex(s.remoteStatic)) return;
    _sessions[peer] = s;
    _decryptFailures.remove(peer);
    notifyListeners();
    // Not confirmed yet: maybe sent with a session the other phone lost.
    // Sent again (the other phone ignores one it already has).
    final since = DateTime.now().subtract(const Duration(days: 2));
    for (final m in messages
        .where((m) => m.peer == peer && m.mine && m.status < PrivateStatus.delivered && m.time.isAfter(since))
        .toList()) {
      await _deliver(m);
    }
  }

  Future<void> _onEncrypted(BitchatPacket p) async {
    final from = p.senderHex;
    final session = _sessions[from];
    if (session == null) {
      // The other phone kept a session this one lost (restart): redo it.
      await _startHandshake(from);
      return;
    }
    final Uint8List plain;
    try {
      plain = await session.decrypt(p.payload);
    } on NoiseException {
      final n = (_decryptFailures[from] ?? 0) + 1;
      _decryptFailures[from] = n;
      if (n >= 3) {
        _sessions.remove(from);
        _decryptFailures.remove(from);
        await _startHandshake(from);
      }
      return;
    }
    _decryptFailures.remove(from);
    if (plain.isEmpty) return;
    final data = Uint8List.sublistView(plain, 1);
    switch (plain[0]) {
      case NoisePayloadType.privateMessage:
        final pm = PrivateMessageTlv.decode(data);
        if (pm == null) return;
        if (!messages.any((m) => m.id == pm.id && m.peer == from)) {
          final name = peers[from]?.nickname ?? from.substring(0, 8);
          final m = PhoneMessage(
            id: pm.id,
            from: from,
            nickname: name,
            text: pm.text,
            time: DateTime.fromMillisecondsSinceEpoch(p.timestamp),
            mine: false,
            hops: bitchatMaxTtl - p.ttl,
            peer: from,
            peerName: name,
            status: PrivateStatus.delivered,
          );
          _add(m);
          _messageCtrl.add(m);
        }
        await _sendPrivatePayload(from, NoisePayloadType.delivered, utf8.encode(pm.id));
      case NoisePayloadType.delivered:
        _setStatus(from, utf8.decode(data, allowMalformed: true), PrivateStatus.delivered);
      case NoisePayloadType.readReceipt:
        _setStatus(from, utf8.decode(data, allowMalformed: true), PrivateStatus.read);
    }
  }

  void _setStatus(String peer, String id, int status) {
    for (final m in messages) {
      if (m.mine && m.peer == peer && m.id == id && m.status < status) {
        m.status = status;
        _save();
      }
    }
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
          peers[p.senderHex] = MeshPeer(
              id: p.senderHex, nickname: a.nickname, signingKey: a.signingKey, lastSeen: DateTime.now(), direct: direct, noiseKey: a.noiseKey);
          // Private messages written while it was away can go now (an
          // earlier attempt went nowhere: start over).
          if (!_sessions.containsKey(p.senderHex) &&
              messages.any((m) => m.mine && m.peer == p.senderHex && m.status == PrivateStatus.sending)) {
            if (_handshakes[p.senderHex]?.initiator ?? false) _handshakes.remove(p.senderHex);
            unawaited(_startHandshake(p.senderHex));
          }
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
      case BitchatType.noiseHandshake || BitchatType.noiseEncrypted:
        if (!_markSeen(p)) return;
        final peer = peers[p.senderHex];
        if (p.signature != null && peer != null && !await verifySignature(p, peer.signingKey)) return;
        final to = p.recipientId;
        if (to != null && hex(to) == myId) {
          // For this phone: not relayed further.
          if (p.type == BitchatType.noiseHandshake) {
            await _onHandshake(p);
          } else {
            await _onEncrypted(p);
          }
          return;
        }
      default:
        // Other traffic: not for us to read, but relayed so the mesh keeps
        // working for bitchat users.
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
    if (messages.length > 1000) messages.removeRange(0, messages.length - 1000);
    _save();
  }

  void _save() {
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
