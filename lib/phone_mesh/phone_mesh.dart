import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart' show SimpleKeyPair;
import 'package:flutter/foundation.dart';

import 'file_packet.dart';
import 'identity.dart';
import 'mesh_packet.dart';
import 'noise.dart';
import 'private_payload.dart';
import 'sealed.dart';

/// Moves raw packets between this phone and the phones it reaches directly
/// (Bluetooth, the same Wi-Fi or a phone's hotspot). Each neighbour is a
/// "link"; a packet received on one link is relayed on the others.
abstract class PhoneMeshTransport {
  /// (link id, bytes) for each packet a neighbour sent. Link ids start with
  /// the kind of link ("ble:", "lan:").
  Stream<(String, Uint8List)> get incoming;

  /// Number of phones connected directly, as it changes.
  Stream<int> get links;

  /// Starts advertising, scanning and connecting. [peerId] is announced so
  /// phones can tell each other apart when addresses change.
  Future<void> start(Uint8List peerId);
  Future<void> stop();

  /// Sends to every neighbour but [except].
  Future<void> send(Uint8List packet, {String? except});
}

/// Where the voice messages' sound is kept (encrypted app storage in the
/// app; memory in tests).
abstract class AudioStore {
  Future<void> put(String id, Uint8List bytes);
  Future<Uint8List?> get(String id);
}

class MemoryAudioStore implements AudioStore {
  final _data = <String, Uint8List>{};
  @override
  Future<void> put(String id, Uint8List bytes) async => _data[id] = bytes;
  @override
  Future<Uint8List?> get(String id) async => _data[id];
}

/// A shared position.
class PeerPosition {
  const PeerPosition(this.latitude, this.longitude, this.accuracy, this.time);
  final double latitude;
  final double longitude;

  /// Metres.
  final int accuracy;
  final DateTime time;

  /// Latitude and longitude to 1e-7 degree, accuracy in metres (u16).
  Uint8List encode() {
    final b = ByteData(10)
      ..setInt32(0, (latitude * 1e7).round())
      ..setInt32(4, (longitude * 1e7).round())
      ..setUint16(8, accuracy.clamp(0, 0xFFFF));
    return b.buffer.asUint8List();
  }

  static PeerPosition? decode(Uint8List data, DateTime time) {
    if (data.length < 10) return null;
    final b = ByteData.sublistView(data);
    final lat = b.getInt32(0) / 1e7;
    final lon = b.getInt32(4) / 1e7;
    if (lat.abs() > 90 || lon.abs() > 180) return null;
    return PeerPosition(lat, lon, b.getUint16(8), time);
  }
}

class MeshPeer {
  MeshPeer({required this.id, required this.nickname, this.signingKey, required this.lastSeen, required this.direct, this.noiseKey});
  final String id;
  String nickname;
  Uint8List? signingKey;
  Uint8List? noiseKey;
  DateTime lastSeen;

  /// Heard without any relay (next to this phone).
  bool direct;

  /// How it was last heard directly: "ble" or "lan".
  String? via;

  /// Its last shared position, if it shares one.
  PeerPosition? position;

  Map<String, Object?> toJson() => {
        'id': id,
        'nick': nickname,
        if (signingKey != null) 'sign': hex(signingKey!),
        if (noiseKey != null) 'noise': hex(noiseKey!),
        't': lastSeen.millisecondsSinceEpoch,
      };

  static MeshPeer? fromJson(Object? j) {
    if (j is! Map) return null;
    try {
      final noise = j['noise'] as String?;
      final sign = j['sign'] as String?;
      return MeshPeer(
        id: j['id'] as String,
        nickname: j['nick'] as String,
        signingKey: sign == null ? null : unhex(sign),
        noiseKey: noise == null ? null : unhex(noise),
        // Known from before: not "around" until heard again.
        lastSeen: DateTime.fromMillisecondsSinceEpoch(min((j['t'] as int?) ?? 0, DateTime.now().millisecondsSinceEpoch - 600000)),
        direct: false,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Where a private message is: for mine, how far it got; for received
/// ones, [PrivateStatus.read] once the read receipt was sent.
class PrivateStatus {
  static const sending = 0;
  static const sent = 1;
  static const delivered = 2;
  static const read = 3;
}

/// A voice message's description (the sound itself is in the AudioStore,
/// under the message id).
class VoiceNote {
  const VoiceNote({required this.mime, required this.durationMs, required this.size});
  final String mime;
  final int durationMs;
  final int size;

  Map<String, Object?> toJson() => {'mime': mime, 'ms': durationMs, 'size': size};
  static VoiceNote? fromJson(Object? j) =>
      j is Map ? VoiceNote(mime: j['mime'] as String? ?? 'audio/mp4', durationMs: j['ms'] as int? ?? 0, size: j['size'] as int? ?? 0) : null;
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
    this.voice,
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

  /// A voice message (then [text] is empty).
  final VoiceNote? voice;

  bool get isPrivate => peer != null;

  /// One line for lists and notifications.
  String get preview => voice == null ? text : 'Message vocal (${formatDuration(voice!.durationMs)})';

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
        if (voice != null) 'voice': voice!.toJson(),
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
        voice: VoiceNote.fromJson(j['voice']),
      );
    } catch (_) {
      return null;
    }
  }
}

/// "0:07", "1:15".
String formatDuration(int ms) {
  final s = (ms / 1000).round();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

/// Longest text in one message; longer ones are split into fragments on
/// the air.
const phoneMessageMaxBytes = 4000;

/// A packet kept to hand over to a phone out of reach when it comes back.
class StoredPacket {
  StoredPacket(this.recipient, this.bytes, this.storedAt);
  final String recipient;

  /// The whole packet (unpadded).
  final Uint8List bytes;
  final DateTime storedAt;
  DateTime? lastPushed;

  /// Times handed over to the recipient while it was next to this phone.
  int pushes = 0;

  Map<String, Object?> toJson() => {'to': recipient, 'p': base64Encode(bytes), 't': storedAt.millisecondsSinceEpoch};
  static StoredPacket? fromJson(Object? j) {
    if (j is! Map) return null;
    try {
      return StoredPacket(
          j['to'] as String, base64Decode(j['p'] as String), DateTime.fromMillisecondsSinceEpoch(j['t'] as int));
    } catch (_) {
      return null;
    }
  }
}

/// Chat between UpChat phones, with no radio and no Internet: signed
/// announcements and messages relayed up to 7 hops, voice messages,
/// private messages encrypted end to end, and sealed private messages that
/// the phones in between keep and hand over when the recipient comes back.
class PhoneMesh extends ChangeNotifier {
  PhoneMesh({
    required this.identity,
    required this.transport,
    this.onSave,
    this.onPeersChanged,
    this.onStoreChanged,
    AudioStore? audio,
    List<PhoneMessage> history = const [],
    List<MeshPeer> knownPeers = const [],
    List<StoredPacket> stored = const [],
    Random? random,
  })  : audio = audio ?? MemoryAudioStore(),
        _random = random ?? Random.secure() {
    messages.addAll(history);
    for (final p in knownPeers) {
      peers[p.id] = p;
    }
    _stored.addAll(stored);
  }

  final MeshIdentity identity;
  final PhoneMeshTransport transport;
  final AudioStore audio;

  /// Called after the history changes (to store it).
  final void Function(List<PhoneMessage>)? onSave;

  /// Called when a phone's keys or name change (to remember them).
  final void Function(List<MeshPeer>)? onPeersChanged;

  /// Called when the packets kept for others change.
  final void Function(List<StoredPacket>)? onStoreChanged;
  final Random _random;

  /// Keep and hand over the sealed messages of other phones.
  bool relayEnabled = true;

  /// Packets kept for others: at most this many, this long.
  static const storeLimit = 300;
  static const storeBytes = 4 * 1024 * 1024;
  static const storeFor = Duration(hours: 24);

  final Map<String, MeshPeer> peers = {};
  final List<PhoneMessage> messages = [];
  final List<StoredPacket> _stored = [];
  int directLinks = 0;
  bool running = false;
  String? error;

  /// This phone's own shared position, if sharing.
  PeerPosition? myPosition;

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

  /// Packets this phone keeps for phones out of reach.
  List<StoredPacket> get stored => List.unmodifiable(_stored);

  /// Phones heard in the last few minutes.
  List<MeshPeer> get activePeers {
    final since = DateTime.now().subtract(const Duration(minutes: 3));
    return peers.values.where((p) => p.lastSeen.isAfter(since)).toList()
      ..sort((a, b) => a.nickname.toLowerCase().compareTo(b.nickname.toLowerCase()));
  }

  Future<SimpleKeyPair> get _myNoise async => _noiseKey ??= await identity.noiseKeyPair();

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
      _expireStore();
    });
    notifyListeners();
    await announce();
  }

  Future<void> stop() async {
    if (!running) return;
    running = false;
    _announceTimer?.cancel();
    try {
      await _send(await identity.signed(_packet(PacketType.leave, Uint8List(0))));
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

  Future<void> announce() async {
    await _sendNew(PacketType.announce, identity.announcement().encode()!);
    final pos = myPosition;
    if (pos != null) await _sendNew(PacketType.location, pos.encode());
  }

  /// Sends [text] to every phone in reach (and further through relays).
  Future<PhoneMessage> send(String text) async {
    final body = text.trim();
    if (body.isEmpty) throw ArgumentError('message vide');
    final bytes = Uint8List.fromList(utf8.encode(body));
    if (bytes.length > phoneMessageMaxBytes) throw ArgumentError('message trop long');
    final p = await identity.signed(_packet(PacketType.message, bytes, recipient: broadcastId));
    _markSeen(p);
    await _send(p);
    final m = PhoneMessage(id: _key(p), from: myId, nickname: identity.nickname, text: body, time: DateTime.now(), mine: true);
    _add(m);
    return m;
  }

  /// Sends a voice message to every phone in reach.
  Future<PhoneMessage> sendVoice(Uint8List sound, {required String mime, required int durationMs}) async {
    final file = FilePacket(name: _voiceName(mime), mime: mime, content: sound, durationMs: durationMs).encode();
    if (file == null) throw ArgumentError('message vocal trop long');
    final p = await identity.signed(_packet(PacketType.fileTransfer, file, recipient: broadcastId));
    _markSeen(p);
    final m = PhoneMessage(
      id: _key(p),
      from: myId,
      nickname: identity.nickname,
      text: '',
      time: DateTime.now(),
      mine: true,
      voice: VoiceNote(mime: mime, durationMs: durationMs, size: sound.length),
    );
    await audio.put(m.id, sound);
    _add(m);
    await _send(p);
    return m;
  }

  /// Shares this phone's position with the phones around (null stops).
  Future<void> sharePosition(PeerPosition? position) async {
    myPosition = position;
    notifyListeners();
    if (position != null && running) await _sendNew(PacketType.location, position.encode());
  }

  static String _voiceName(String mime) => mime.contains('webm') ? 'voix.webm' : mime.contains('ogg') ? 'voix.ogg' : 'voix.m4a';

  // ---- private messages (end-to-end encrypted) -----------------------------

  /// This phone's fingerprint (SHA-256 of its Noise key), to compare.
  String get myFingerprint => hex(sha256.convert(identity.noisePublic).bytes);

  /// Whether an encrypted session with [peer] is open.
  bool hasSession(String peer) => _sessions.containsKey(peer);

  /// Fingerprint of [peer]'s key, once known.
  String? fingerprint(String peer) {
    final key = _sessions[peer]?.remoteStatic ?? peers[peer]?.noiseKey;
    return key == null ? null : hex(sha256.convert(key).bytes);
  }

  /// Sends [text] to [peer] only, encrypted end to end: in the open session
  /// if there is one, else sealed so other phones can carry it.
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
    await _deliverOrWait(m);
    return m;
  }

  /// A voice message to [peer] only, encrypted end to end.
  Future<PhoneMessage> sendPrivateVoice(String peer, Uint8List sound, {required String mime, required int durationMs}) async {
    if (sound.length > FilePacket.maxContent) throw ArgumentError('message vocal trop long');
    final m = PhoneMessage(
      id: newMessageId(_random),
      from: myId,
      nickname: identity.nickname,
      text: '',
      time: DateTime.now(),
      mine: true,
      peer: peer,
      peerName: peers[peer]?.nickname,
      voice: VoiceNote(mime: mime, durationMs: durationMs, size: sound.length),
    );
    await audio.put(m.id, sound);
    _add(m);
    await _deliverOrWait(m);
    return m;
  }

  Future<void> _deliverOrWait(PhoneMessage m) async {
    final peer = m.peer!;
    if (_sessions.containsKey(peer) || peers[peer]?.noiseKey != null) {
      await _deliver(m);
    }
    // A session gives forward secrecy for what follows.
    if (!_sessions.containsKey(peer)) await _startHandshake(peer);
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
    final Uint8List? data;
    final int type;
    if (m.voice != null) {
      final sound = await audio.get(m.id);
      if (sound == null) return;
      data = FilePacket(name: _voiceName(m.voice!.mime), mime: m.voice!.mime, content: sound, durationMs: m.voice!.durationMs, id: m.id)
          .encode();
      type = NoisePayloadType.fileTransfer;
    } else {
      data = PrivateMessageTlv(m.id, m.text).encode();
      type = NoisePayloadType.privateMessage;
    }
    if (data == null) return;
    if (await _sendPrivatePayload(m.peer!, type, data) && m.status < PrivateStatus.sent) {
      m.status = PrivateStatus.sent;
      _save();
    }
  }

  /// Sends [data] to [peer]: in the session if open, else sealed to its key
  /// (then kept by this phone too, to hand over when it comes back).
  Future<bool> _sendPrivatePayload(String peer, int type, List<int> data) async {
    if (!running) return false;
    final session = _sessions[peer];
    if (session != null) {
      final c = await session.encrypt([type, ...data]);
      final p = await identity.signed(_packet(PacketType.noiseEncrypted, c, recipient: unhex(peer)));
      _markSeen(p);
      await _send(p);
      return true;
    }
    final key = peers[peer]?.noiseKey;
    if (key == null) return false;
    final ts = DateTime.now().millisecondsSinceEpoch;
    final sealed = await Sealed.seal(
      sender: await _myNoise,
      recipient: key,
      plain: [type, ...data],
      ad: _sealedAd(identity.peerId, unhex(peer), ts),
    );
    final p = await identity.signed(MeshPacket(
      type: PacketType.sealed,
      ttl: maxTtl,
      timestamp: ts,
      senderId: identity.peerId,
      recipientId: unhex(peer),
      payload: sealed,
    ));
    _markSeen(p);
    _keep(p);
    await _send(p);
    return true;
  }

  static List<int> _sealedAd(Uint8List from, Uint8List to, int ts) => utf8.encode('${hex(from)}>${hex(to)}@$ts');

  Future<void> _sendHandshake(String peer, Uint8List data) async {
    final p = await identity.signed(_packet(PacketType.noiseHandshake, data, recipient: unhex(peer)));
    _markSeen(p);
    await _send(p);
  }

  bool _fresh(NoiseHandshake? h) => h != null && DateTime.now().difference(h.started) < const Duration(seconds: 10);

  Future<void> _startHandshake(String peer) async {
    if (!running || _fresh(_handshakes[peer])) return;
    final h = await NoiseHandshake.create(initiator: true, staticKey: await _myNoise);
    _handshakes[peer] = h;
    await _sendHandshake(peer, await h.writeMessage1());
  }

  /// Messages still waiting (no key known yet, or never confirmed): try
  /// again.
  void _retryPending() {
    final waiting = {for (final m in messages) if (m.mine && m.peer != null && m.status == PrivateStatus.sending) m.peer!};
    for (final peer in waiting) {
      if (_sessions.containsKey(peer) || peers[peer]?.noiseKey != null) {
        for (final m in messages.where((m) => m.peer == peer && m.mine && m.status == PrivateStatus.sending).toList()) {
          unawaited(_deliver(m));
        }
      }
      if (!_sessions.containsKey(peer)) unawaited(_startHandshake(peer));
    }
  }

  Future<void> _onHandshake(MeshPacket p) async {
    final from = p.senderHex;
    final data = p.payload;
    try {
      if (data.length == 32) {
        // A new handshake. If both phones started one at once, the phone
        // with the greater id answers the other's.
        final mine = _handshakes[from];
        if (mine != null && mine.initiator && _fresh(mine) && myId.compareTo(from) < 0) return;
        final h = await NoiseHandshake.create(initiator: false, staticKey: await _myNoise);
        _handshakes[from] = h;
        await h.readMessage1(data);
        await _sendHandshake(from, await h.writeMessage2());
        return;
      }
      final h = _handshakes[from];
      if (h == null) return;
      if (h.initiator) {
        await h.readMessage2(data);
        final m3 = await h.writeMessage3();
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

  Future<void> _onEncrypted(MeshPacket p) async {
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
    await _onPrivatePayload(from, plain, p);
  }

  Future<void> _onSealed(MeshPacket p) async {
    final opened = await Sealed.open(me: await _myNoise, data: p.payload, ad: _sealedAd(p.senderId, p.recipientId!, p.timestamp));
    if (opened == null) return;
    final (senderKey, plain) = opened;
    final from = p.senderHex;
    // Only the phone whose key gives this id could have sealed it.
    if (hex(peerIdFor(senderKey)) != from) return;
    final known = peers[from];
    if (known == null) {
      peers[from] = MeshPeer(
        id: from,
        nickname: from.substring(0, 8),
        noiseKey: senderKey,
        lastSeen: DateTime.fromMillisecondsSinceEpoch(0),
        direct: false,
      );
      _peersChanged();
    } else if (known.noiseKey == null) {
      known.noiseKey = senderKey;
      _peersChanged();
    } else if (hex(known.noiseKey!) != hex(senderKey)) {
      return;
    }
    await _onPrivatePayload(from, plain, p);
  }

  Future<void> _onPrivatePayload(String from, Uint8List plain, MeshPacket p) async {
    if (plain.isEmpty) return;
    final data = Uint8List.sublistView(plain, 1);
    switch (plain[0]) {
      case NoisePayloadType.privateMessage:
        final pm = PrivateMessageTlv.decode(data);
        if (pm == null) return;
        await _receivePrivate(from, pm.id, p, text: pm.text);
      case NoisePayloadType.fileTransfer:
        final f = FilePacket.decode(data);
        if (f == null || f.id == null || !f.mime.startsWith('audio/')) return;
        await _receivePrivate(from, f.id!, p, voice: f);
      case NoisePayloadType.delivered:
        _setStatus(from, utf8.decode(data, allowMalformed: true), PrivateStatus.delivered);
      case NoisePayloadType.readReceipt:
        _setStatus(from, utf8.decode(data, allowMalformed: true), PrivateStatus.read);
    }
  }

  Future<void> _receivePrivate(String from, String id, MeshPacket p, {String text = '', FilePacket? voice}) async {
    if (!messages.any((m) => m.id == id && m.peer == from)) {
      final name = peers[from]?.nickname ?? from.substring(0, 8);
      if (voice != null) await audio.put(id, voice.content);
      final m = PhoneMessage(
        id: id,
        from: from,
        nickname: name,
        text: text,
        time: DateTime.fromMillisecondsSinceEpoch(p.timestamp),
        mine: false,
        hops: maxTtl - p.ttl,
        peer: from,
        peerName: name,
        status: PrivateStatus.delivered,
        voice: voice == null ? null : VoiceNote(mime: voice.mime, durationMs: voice.durationMs, size: voice.content.length),
      );
      _add(m);
      _messageCtrl.add(m);
    }
    await _sendPrivatePayload(from, NoisePayloadType.delivered, utf8.encode(id));
  }

  void _setStatus(String peer, String id, int status) {
    for (final m in messages) {
      if (m.mine && m.peer == peer && m.id == id && m.status < status) {
        m.status = status;
        _save();
      }
    }
  }

  // ---- keeping sealed packets for phones out of reach -----------------------

  void _keep(MeshPacket p) {
    final to = p.recipientId;
    if (to == null) return;
    final bytes = p.copyWith(ttl: maxTtl).encode(padding: false);
    if (bytes == null) return;
    if (_stored.any((s) => listEquals(s.bytes, bytes))) return;
    _stored.add(StoredPacket(hex(to), bytes, DateTime.now()));
    _expireStore();
    onStoreChanged?.call(stored);
    notifyListeners();
  }

  void _expireStore() {
    final before = _stored.length;
    final limit = DateTime.now().subtract(storeFor);
    _stored.removeWhere((s) => s.storedAt.isBefore(limit));
    var total = _stored.fold<int>(0, (a, s) => a + s.bytes.length);
    while (_stored.length > storeLimit || total > storeBytes) {
      total -= _stored.removeAt(0).bytes.length;
    }
    if (_stored.length != before) onStoreChanged?.call(stored);
  }

  /// [peer] is back in reach: hands over what was kept for it. Once given
  /// twice to the phone itself (next to this one), it is dropped.
  Future<void> _handOver(String peer) async {
    final now = DateTime.now();
    final direct = peers[peer]?.direct ?? false;
    final due = _stored
        .where((s) => s.recipient == peer && (s.lastPushed == null || now.difference(s.lastPushed!) > const Duration(minutes: 2)))
        .toList();
    if (due.isEmpty) return;
    for (final s in due) {
      final p = MeshPacket.decode(s.bytes);
      if (p == null) continue;
      s.lastPushed = now;
      if (direct) s.pushes++;
      await _send(p.copyWith(ttl: maxTtl));
    }
    final before = _stored.length;
    _stored.removeWhere((s) => s.pushes >= 2);
    if (_stored.length != before) {
      onStoreChanged?.call(stored);
      notifyListeners();
    }
  }

  /// Forgets what was kept for others (setting off).
  void clearStore() {
    _stored.clear();
    onStoreChanged?.call(stored);
    notifyListeners();
  }

  // ---- packets ---------------------------------------------------------------

  MeshPacket _packet(int type, Uint8List payload, {Uint8List? recipient}) => MeshPacket(
        type: type,
        ttl: maxTtl,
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
  Future<void> _send(MeshPacket p, {String? except}) async {
    for (final bytes in fragment(p, _random)) {
      await transport.send(bytes, except: except);
    }
  }

  /// Handles one packet from a neighbour (public for tests).
  Future<void> handle(String link, Uint8List data) async {
    final p = MeshPacket.decode(data);
    if (p == null || p.senderHex == myId) return;
    if (p.type == PacketType.fragment) {
      if (!_markSeen(p)) return;
      _relay(p, link);
      final whole = _reassemble(p);
      // As far as its last piece came (the hops it made).
      if (whole != null) await _accept(whole..ttl = p.ttl, link, relayed: true);
      return;
    }
    await _accept(p, link, relayed: false);
  }

  static String _kind(String link) => link.contains(':') ? link.substring(0, link.indexOf(':')) : link;

  Future<void> _accept(MeshPacket p, String link, {required bool relayed}) async {
    if (p.senderHex == myId) return;
    // A reassembled packet was already deduplicated as fragments.
    if (!relayed && _isSeen(p)) return;
    switch (p.type) {
      case PacketType.announce:
        final a = await verifyAnnouncement(p);
        if (a == null) return;
        final known = peers[p.senderHex];
        if (known?.signingKey != null && hex(known!.signingKey!) != hex(a.signingKey)) return; // Key changed: refuse.
        if (known?.noiseKey != null && hex(known!.noiseKey!) != hex(a.noiseKey)) return;
        _markSeen(p);
        final direct = p.ttl >= maxTtl;
        final away = known == null || DateTime.now().difference(known.lastSeen) > const Duration(minutes: 3);
        final changed = known == null || known.signingKey == null || known.noiseKey == null || known.nickname != a.nickname;
        final peer = known ??
            (peers[p.senderHex] = MeshPeer(
                id: p.senderHex, nickname: a.nickname, lastSeen: DateTime.now(), direct: direct, signingKey: a.signingKey, noiseKey: a.noiseKey));
        peer
          ..nickname = a.nickname
          ..signingKey = a.signingKey
          ..noiseKey = a.noiseKey
          ..direct = direct || (!away && peer.direct && DateTime.now().difference(peer.lastSeen) < const Duration(minutes: 1))
          ..lastSeen = DateTime.now();
        if (direct) peer.via = _kind(link);
        if (changed) _peersChanged();
        if (away) {
          // Back in reach: what waited for it can go now (an earlier
          // attempt went nowhere: start over).
          if (messages.any((m) => m.mine && m.peer == p.senderHex && m.status == PrivateStatus.sending)) {
            if (_handshakes[p.senderHex]?.initiator ?? false) _handshakes.remove(p.senderHex);
            unawaited(Future(() async {
              for (final m in messages.where((m) => m.mine && m.peer == p.senderHex && m.status == PrivateStatus.sending).toList()) {
                await _deliver(m);
              }
              if (!_sessions.containsKey(p.senderHex)) await _startHandshake(p.senderHex);
            }));
          }
        }
        unawaited(_handOver(p.senderHex));
        notifyListeners();
      case PacketType.message || PacketType.fileTransfer || PacketType.location:
        final peer = peers[p.senderHex];
        // Only from a phone whose signing key we know.
        if (peer == null || peer.signingKey == null || !await verifySignature(p, peer.signingKey!)) return;
        _markSeen(p);
        peer.lastSeen = DateTime.now();
        if (p.type == PacketType.location) {
          peer.position = PeerPosition.decode(p.payload, DateTime.fromMillisecondsSinceEpoch(p.timestamp));
          notifyListeners();
        } else if (p.isBroadcast) {
          final file = p.type == PacketType.fileTransfer ? FilePacket.decode(p.payload) : null;
          if (p.type == PacketType.fileTransfer && (file == null || !file.mime.startsWith('audio/'))) {
            // Not a voice message: relayed, not shown.
          } else {
            final m = PhoneMessage(
              id: _key(p),
              from: p.senderHex,
              nickname: peer.nickname,
              text: file == null ? utf8.decode(p.payload, allowMalformed: true) : '',
              time: DateTime.fromMillisecondsSinceEpoch(p.timestamp),
              mine: false,
              hops: maxTtl - p.ttl,
              voice: file == null ? null : VoiceNote(mime: file.mime, durationMs: file.durationMs, size: file.content.length),
            );
            if (file != null) await audio.put(m.id, file.content);
            _add(m);
            _messageCtrl.add(m);
          }
        }
      case PacketType.leave:
        final peer = peers[p.senderHex];
        if (peer?.signingKey == null || !await verifySignature(p, peer!.signingKey!)) return;
        _markSeen(p);
        // Gone from around, but remembered for private messages.
        peer.lastSeen = DateTime.fromMillisecondsSinceEpoch(0);
        notifyListeners();
      case PacketType.noiseHandshake || PacketType.noiseEncrypted:
        if (!_markSeen(p)) return;
        final peer = peers[p.senderHex];
        if (p.signature != null && peer?.signingKey != null && !await verifySignature(p, peer!.signingKey!)) return;
        final to = p.recipientId;
        if (to != null && hex(to) == myId) {
          // For this phone: not relayed further.
          if (p.type == PacketType.noiseHandshake) {
            await _onHandshake(p);
          } else {
            await _onEncrypted(p);
          }
          return;
        }
      case PacketType.sealed:
        if (!_markSeen(p)) return;
        final to = p.recipientId;
        if (to == null) return;
        if (hex(to) == myId) {
          await _onSealed(p);
          return;
        }
        // For another phone: carried, and kept to hand over later.
        if (relayEnabled) _keep(p);
      default:
        // A kind this version does not know (a newer UpChat): relayed all
        // the same, so the mesh keeps working across versions.
        if (!_markSeen(p)) return;
    }
    if (!relayed) _relay(p, link);
  }

  void _relay(MeshPacket p, String from) {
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

  void _peersChanged() => onPeersChanged?.call([for (final p in peers.values) if (p.noiseKey != null) p]);

  String _key(MeshPacket p) => '${p.senderHex}-${hex(sha256.convert(p.idPreimage()).bytes.sublist(0, 16))}';

  bool _isSeen(MeshPacket p) => _seen.containsKey(_key(p));

  /// Remembers a packet; false if it was already seen.
  bool _markSeen(MeshPacket p) {
    final k = _key(p);
    if (_seen.containsKey(k)) return false;
    _seen[k] = DateTime.now().millisecondsSinceEpoch;
    while (_seen.length > 4000) {
      _seen.remove(_seen.keys.first);
    }
    return true;
  }

  MeshPacket? _reassemble(MeshPacket p) {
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
    return MeshPacket.decode(all.toBytes());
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

/// The packet's bytes, as one write or as fragments (the
/// unpadded packet over 512 bytes is cut in pieces, each its own packet).
List<Uint8List> fragment(MeshPacket p, Random random) {
  final whole = p.encode(padding: false)!;
  if (whole.length <= 512) return [p.encode()!];
  final overhead = 13 + 8 + (p.recipientId != null ? 8 : 0) + 13 + 16;
  final chunk = min(512 - overhead, 469);
  final id = Uint8List.fromList(List.generate(8, (_) => random.nextInt(256)));
  final total = (whole.length + chunk - 1) ~/ chunk;
  return [
    for (var i = 0; i < total; i++)
      MeshPacket(
        type: PacketType.fragment,
        ttl: p.ttl,
        timestamp: p.timestamp,
        senderId: p.senderId,
        recipientId: p.recipientId,
        payload: FragmentPart(id, i, total, p.type, Uint8List.sublistView(whole, i * chunk, min((i + 1) * chunk, whole.length))).encode(),
      ).encode()!,
  ];
}
