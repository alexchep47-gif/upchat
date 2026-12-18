import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import '../mesh/state/message_status.dart';
import '../mesh/transport/radio_link.dart';
import 'protocol.dart';

enum McState { disconnected, connecting, ready, failed }

/// A message of a MeshCore conversation, sent or received.
class McMessage {
  McMessage({
    required this.localId,
    required this.conversation,
    required this.text,
    required this.time,
    required this.outgoing,
    required this.status,
    this.senderName,
    this.senderKey,
    this.hops,
    this.snr,
    this.error,
    this.roundTripMs,
  });

  /// Unique on this phone (MeshCore messages carry no id of their own).
  final String localId;

  /// `ch:N` for channel N, `dm:` and 12 hex digits of the key for a contact.
  final String conversation;
  final String text;
  final DateTime time;
  final bool outgoing;
  MessageStatus status;
  final String? senderName;

  /// Hex of the sender's key prefix (direct messages).
  final String? senderKey;
  final int? hops;
  final double? snr;
  String? error;
  int? roundTripMs;

  // Delivery bookkeeping of a direct message.
  int _ack = 0;
  int _attempt = 0;
  Timer? _timeout;

  static String channelKey(int index) => 'ch:$index';
  static String directKey(String keyPrefixHex) => 'dm:${keyPrefixHex.substring(0, 12)}';

  bool get isChannel => conversation.startsWith('ch:');

  Map<String, Object?> toJson() => {
        'id': localId,
        'c': conversation,
        't': text,
        'at': time.millisecondsSinceEpoch,
        'out': outgoing,
        's': status.index,
        'n': senderName,
        'k': senderKey,
        'h': hops,
        'snr': snr,
        'e': error,
        'rtt': roundTripMs,
      };

  static McMessage fromJson(Map<dynamic, dynamic> j) {
    var status = MessageStatus.values[j['s'] as int];
    // Still waiting for the radio when the app closed: it never went out.
    if (status == MessageStatus.queued) status = MessageStatus.failed;
    return McMessage(
      localId: j['id'] as String,
      conversation: j['c'] as String,
      text: j['t'] as String,
      time: DateTime.fromMillisecondsSinceEpoch(j['at'] as int),
      outgoing: j['out'] as bool,
      status: status,
      senderName: j['n'] as String?,
      senderKey: j['k'] as String?,
      hops: j['h'] as int?,
      snr: (j['snr'] as num?)?.toDouble(),
      error: j['e'] as String?,
      roundTripMs: j['rtt'] as int?,
    );
  }
}

class McCommandException implements Exception {
  McCommandException(this.message);
  final String message;
  @override
  String toString() => message;
}

class _Pending {
  _Pending(this.frame, this.accepts, this.completer, this.multi);
  final Uint8List frame;
  final Set<int> accepts;
  final Completer<List<Uint8List>> completer;

  /// For GET_CONTACTS: collect frames until END_OF_CONTACTS.
  final bool multi;
  final List<Uint8List> collected = [];
}

/// Talks to one MeshCore companion radio: the handshake, contacts, channels,
/// sending and receiving messages, delivery confirmations.
class MeshCoreClient {
  MeshCoreClient({DateTime Function()? clock, this.commandTimeout = const Duration(seconds: 8)})
      : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Duration commandTimeout;

  RadioLink? _link;
  StreamSubscription<Uint8List>? _sub;
  McState state = McState.disconnected;
  String? lastError;

  McSelfInfo? self;
  McDeviceInfo? device;
  final Map<String, McContact> contacts = {};
  final List<McChannel> channels = [];
  int _contactsSince = 0;
  int? batteryMillivolts;

  final _queue = Queue<_Pending>();
  _Pending? _current;
  Timer? _currentTimer;
  bool _syncing = false;
  bool _syncAgain = false;
  int _nextLocalId = 0;

  /// Direct messages waiting for the recipient's confirmation, by ack code.
  final Map<int, McMessage> _awaitingAck = {};

  final _stateCtrl = StreamController<McState>.broadcast();
  final _messageCtrl = StreamController<McMessage>.broadcast();
  final _statusCtrl = StreamController<McMessage>.broadcast();
  final _changesCtrl = StreamController<void>.broadcast();

  Stream<McState> get stateChanges => _stateCtrl.stream;

  /// Messages received, and the ones this app sends.
  Stream<McMessage> get messages => _messageCtrl.stream;

  /// Status changes of sent messages.
  Stream<McMessage> get statusUpdates => _statusCtrl.stream;

  /// Contacts, channels or identity changed.
  Stream<void> get changes => _changesCtrl.stream;

  bool get isReady => state == McState.ready;
  String get myName => self?.name ?? '';

  void _setState(McState s) {
    state = s;
    if (!_stateCtrl.isClosed) _stateCtrl.add(s);
  }

  /// Opens [link] and runs the handshake. Throws with a readable message.
  Future<void> connect(RadioLink link) async {
    await disconnect();
    _link = link;
    lastError = null;
    _setState(McState.connecting);
    try {
      await link.open();
      _sub = link.frames.listen(_onFrame);
      unawaited(link.done.then((_) => _onLinkClosed(link)));
      self = McSelfInfo.decode((await _command(McCommands.appStart('UpChat'), {McResp.selfInfo})).single);
      device = McDeviceInfo.decode((await _command(McCommands.deviceQuery(), {McResp.deviceInfo})).single);
      // The radio refuses a time earlier than its own: not an error.
      await _command(McCommands.setDeviceTime(_clock()), {McResp.ok, McResp.err});
      await refreshContacts(full: true);
      await refreshChannels();
      _setState(McState.ready);
      _changed();
      unawaited(refreshBattery());
      unawaited(syncMessages());
    } catch (e) {
      lastError = e is RadioLinkException || e is McCommandException ? e.toString() : 'Échec de la connexion : $e';
      await _teardown();
      _setState(McState.failed);
      rethrow;
    }
  }

  void _onLinkClosed(RadioLink link) {
    if (!identical(link, _link)) return;
    lastError = link.closeReason;
    unawaited(_teardown());
    _setState(lastError == null ? McState.disconnected : McState.failed);
  }

  Future<void> disconnect() async {
    final link = _link;
    if (link == null) return;
    await _teardown();
    await link.close();
    _setState(McState.disconnected);
  }

  Future<void> _teardown() async {
    _link = null;
    await _sub?.cancel();
    _sub = null;
    _currentTimer?.cancel();
    final err = McCommandException('Radio déconnectée');
    final cur = _current;
    _current = null;
    if (cur != null && !cur.completer.isCompleted) cur.completer.completeError(err);
    while (_queue.isNotEmpty) {
      final p = _queue.removeFirst();
      if (!p.completer.isCompleted) p.completer.completeError(err);
    }
    for (final m in _awaitingAck.values) {
      m._timeout?.cancel();
      _fail(m, 'Radio déconnectée avant la confirmation');
    }
    _awaitingAck.clear();
  }

  Future<void> dispose() async {
    await disconnect();
    await _stateCtrl.close();
    await _messageCtrl.close();
    await _statusCtrl.close();
    await _changesCtrl.close();
  }

  void _changed() {
    if (!_changesCtrl.isClosed) _changesCtrl.add(null);
  }

  // Commands: one at a time, each waiting for its answer.

  Future<List<Uint8List>> _command(Uint8List frame, Set<int> accepts, {bool multi = false}) {
    final p = _Pending(frame, accepts, Completer<List<Uint8List>>(), multi);
    _queue.add(p);
    _pump();
    return p.completer.future;
  }

  void _pump() {
    if (_current != null || _queue.isEmpty) return;
    final link = _link;
    if (link == null) return;
    final p = _current = _queue.removeFirst();
    _currentTimer = Timer(commandTimeout, () {
      if (!identical(_current, p)) return;
      _current = null;
      if (!p.completer.isCompleted) p.completer.completeError(McCommandException('La radio ne répond pas'));
      _pump();
    });
    link.send(p.frame).catchError((Object e) {
      if (identical(_current, p)) {
        _currentTimer?.cancel();
        _current = null;
        if (!p.completer.isCompleted) p.completer.completeError(McCommandException('Envoi à la radio impossible : $e'));
        _pump();
      }
    });
  }

  void _finishCurrent(List<Uint8List> frames, {String? error}) {
    final p = _current;
    if (p == null) return;
    _currentTimer?.cancel();
    _current = null;
    if (!p.completer.isCompleted) {
      error == null ? p.completer.complete(frames) : p.completer.completeError(McCommandException(error));
    }
    _pump();
  }

  void _onFrame(Uint8List f) {
    if (f.isEmpty) return;
    final code = f[0];
    try {
      if (McPush.isPush(code)) {
        _onPush(code, f);
        return;
      }
      final p = _current;
      if (p == null) return; // unsolicited answer: ignore
      if (p.multi) {
        if (code == McResp.contactsStart || code == McResp.contact) {
          p.collected.add(f);
          return;
        }
        if (code == McResp.endOfContacts) {
          _finishCurrent([...p.collected, f]);
          return;
        }
      }
      if (code == McResp.err && !p.accepts.contains(McResp.err)) {
        _finishCurrent(const [], error: McErr.describe(f.length > 1 ? f[1] : 0));
        return;
      }
      if (p.accepts.contains(code)) _finishCurrent([f]);
    } on FormatException {
      // A malformed frame from the radio: skip it.
    }
  }

  void _onPush(int code, Uint8List f) {
    switch (code) {
      case McPush.msgWaiting:
        unawaited(syncMessages());
      case McPush.newAdvert:
        final c = McContact.decode(f);
        contacts[c.id] = c;
        _changed();
      case McPush.advert || McPush.pathUpdated:
        unawaited(refreshContacts().catchError((_) {}));
      case McPush.contactDeleted:
        if (f.length >= 1 + mcPubKeySize) {
          contacts.remove(mcHex(f.sublist(1, 1 + mcPubKeySize)));
          _changed();
        }
      case McPush.sendConfirmed:
        final c = McConfirmed.decode(f);
        final m = _awaitingAck.remove(c.ack);
        if (m != null) {
          m._timeout?.cancel();
          final next = MessageStatusMachine.next(m.status, MessageStatusEvent.ack);
          if (next != null) {
            m
              ..status = next
              ..roundTripMs = c.roundTripMs;
            if (!_statusCtrl.isClosed) _statusCtrl.add(m);
          }
        }
    }
  }

  // Contacts and channels

  /// Reads the contacts the radio knows; only those changed since the last
  /// read unless [full].
  Future<void> refreshContacts({bool full = false}) async {
    final frames = await _command(McCommands.getContacts(since: full || _contactsSince == 0 ? null : _contactsSince), {},
        multi: true);
    if (full) contacts.clear();
    for (final f in frames) {
      if (f[0] == McResp.contact) {
        final c = McContact.decode(f);
        contacts[c.id] = c;
      } else if (f[0] == McResp.endOfContacts && f.length >= 5) {
        _contactsSince = ByteData.sublistView(f, 1, 5).getUint32(0, Endian.little);
      }
    }
    _changed();
  }

  Future<void> refreshChannels() async {
    channels.clear();
    final count = device?.maxChannels ?? 1;
    for (var i = 0; i < count; i++) {
      try {
        final ch = McChannel.decode((await _command(McCommands.getChannel(i), {McResp.channelInfo})).single);
        if (!ch.isEmpty) channels.add(ch);
      } on McCommandException {
        break; // beyond the last slot
      }
    }
    _changed();
  }

  /// Creates or replaces channel slot [index].
  Future<void> setChannel(int index, String name, List<int> secret) async {
    await _command(McCommands.setChannel(index, name, secret), {McResp.ok});
    await refreshChannels();
  }

  Future<void> refreshBattery() async {
    try {
      batteryMillivolts = McBattery.decode((await _command(McCommands.getBattAndStorage(), {McResp.battAndStorage})).single).millivolts;
      _changed();
    } catch (_) {}
  }

  McContact? contactByPrefix(String hexPrefix) {
    for (final c in contacts.values) {
      if (c.id.startsWith(hexPrefix)) return c;
    }
    return null;
  }

  McChannel? channel(int index) {
    for (final c in channels) {
      if (c.index == index) return c;
    }
    return null;
  }

  // Messages

  /// Reads every message waiting in the radio.
  Future<void> syncMessages() async {
    if (_syncing) {
      _syncAgain = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _syncAgain = false;
        while (_link != null) {
          final f = (await _command(McCommands.syncNextMessage(), {
            McResp.noMoreMessages,
            McResp.contactMsgRecv,
            McResp.contactMsgRecvV3,
            McResp.channelMsgRecv,
            McResp.channelMsgRecvV3,
          }))
              .single;
          if (f[0] == McResp.noMoreMessages) break;
          _received(McReceived.decode(f));
        }
      } while (_syncAgain && _link != null);
    } on McCommandException {
      // Lost link or slow radio: the next "message waiting" tries again.
    } finally {
      _syncing = false;
    }
  }

  void _received(McReceived r) {
    if (r.textType != McTxtType.plain && r.textType != McTxtType.signedPlain) return;
    final String conversation;
    String? name;
    String text;
    String? key;
    if (r.isChannel) {
      conversation = McMessage.channelKey(r.channel);
      (name, text) = r.channelSenderAndText;
    } else {
      key = mcHex(r.senderPrefix!);
      conversation = McMessage.directKey(key);
      name = contactByPrefix(key)?.name;
      text = r.text;
    }
    final m = McMessage(
      localId: 'r${_clock().microsecondsSinceEpoch}-${_nextLocalId++}',
      conversation: conversation,
      text: text,
      // The sender's clock may be wrong: keep the time it arrived here.
      time: _clock(),
      outgoing: false,
      status: MessageStatus.received,
      senderName: name,
      senderKey: key,
      hops: r.pathLength < 0 ? null : r.pathLength,
      snr: r.snr,
    );
    if (!_messageCtrl.isClosed) _messageCtrl.add(m);
  }

  McMessage _outgoing(String conversation, String text) => McMessage(
        localId: 's${_clock().microsecondsSinceEpoch}-${_nextLocalId++}',
        conversation: conversation,
        text: text,
        time: _clock(),
        outgoing: true,
        status: MessageStatus.queued,
        senderName: myName,
      );

  /// Sends [text] in channel [index]. Channels have no delivery
  /// confirmation: "sent" means the radio transmitted it.
  Future<McMessage> sendChannel(int index, String text) async {
    _checkText(text, channel: true);
    final m = _outgoing(McMessage.channelKey(index), text);
    if (!_messageCtrl.isClosed) _messageCtrl.add(m);
    try {
      await _command(McCommands.sendChannelText(index, text, m.time), {McResp.ok});
      _move(m, MessageStatusEvent.radioAccepted);
    } on McCommandException catch (e) {
      _fail(m, e.message);
    }
    return m;
  }

  /// Sends [text] to [contact]. The radio tries again up to 3 times while
  /// the recipient does not confirm.
  Future<McMessage> sendDirect(McContact contact, String text) async {
    _checkText(text, channel: false);
    final m = _outgoing(McMessage.directKey(contact.id), text);
    if (!_messageCtrl.isClosed) _messageCtrl.add(m);
    await _sendAttempt(m, contact);
    return m;
  }

  static const maxAttempts = 3;

  Future<void> _sendAttempt(McMessage m, McContact contact) async {
    try {
      final sent = McSent.decode(
          (await _command(McCommands.sendText(contact.publicKey, m.text, m.time, attempt: m._attempt), {McResp.sent})).single);
      if (m._attempt == 0) _move(m, MessageStatusEvent.radioAccepted);
      if (sent.expectedAck == 0) return;
      _awaitingAck.remove(m._ack);
      m._ack = sent.expectedAck;
      _awaitingAck[sent.expectedAck] = m;
      // The radio says how long a confirmation may take; leave a margin.
      final wait = Duration(milliseconds: (sent.timeoutMs * 1.5).round().clamp(4000, 120000));
      m._timeout?.cancel();
      m._timeout = Timer(wait, () {
        if (_awaitingAck[m._ack] != m) return;
        _awaitingAck.remove(m._ack);
        if (++m._attempt < maxAttempts && _link != null) {
          unawaited(_sendAttempt(m, contact));
        } else {
          _fail(m, 'Pas de confirmation du destinataire');
        }
      });
    } on McCommandException catch (e) {
      _fail(m, e.message);
    }
  }

  void _move(McMessage m, MessageStatusEvent e) {
    final next = MessageStatusMachine.next(m.status, e);
    if (next == null) return;
    m.status = next;
    if (!_statusCtrl.isClosed) _statusCtrl.add(m);
  }

  void _fail(McMessage m, String why) {
    final next = MessageStatusMachine.next(m.status, MessageStatusEvent.error);
    if (next == null) return;
    m
      ..status = next
      ..error = why;
    if (!_statusCtrl.isClosed) _statusCtrl.add(m);
  }

  /// Longest text the radio carries: its frame, less the header and, in a
  /// channel, the "Name: " the radio puts in front.
  int maxTextBytes({required bool channel}) => channel ? 160 - 5 - (myName.length + 2) : 160 - 1;

  void _checkText(String text, {required bool channel}) {
    if (!isReady) throw McCommandException('Radio MeshCore non connectée');
    if (text.trim().isEmpty) throw McCommandException('Message vide');
    if (utf8.encode(text).length > maxTextBytes(channel: channel)) throw McCommandException('Message trop long');
  }

  // Identity

  /// Announces this radio, across the mesh when [flood].
  Future<void> advertise({bool flood = true}) => _command(McCommands.sendSelfAdvert(flood: flood), {McResp.ok});

  Future<void> rename(String name) async {
    await _command(McCommands.setAdvertName(name), {McResp.ok});
    self = McSelfInfo.decode((await _command(McCommands.appStart('UpChat'), {McResp.selfInfo})).single);
    _changed();
  }

  Future<void> setPosition(double lat, double lon) async {
    await _command(McCommands.setAdvertLatLon(lat, lon), {McResp.ok});
    self = McSelfInfo.decode((await _command(McCommands.appStart('UpChat'), {McResp.selfInfo})).single);
    _changed();
  }

  /// Whether this radio's adverts carry its position (off on a new radio).
  Future<void> setShareLocation(bool share) async {
    final me = self;
    if (me == null) throw McCommandException('Radio MeshCore non connectée');
    await _command(
        McCommands.setOtherParams(
          manualAddContacts: me.manualAddContacts,
          telemetryModes: me.telemetryModes,
          advertLocationPolicy: share ? 1 : 0,
          multiAcks: me.multiAcks,
        ),
        {McResp.ok});
    self = McSelfInfo.decode((await _command(McCommands.appStart('UpChat'), {McResp.selfInfo})).single);
    _changed();
  }

  Future<void> removeContact(McContact c) async {
    await _command(McCommands.removeContact(c.publicKey), {McResp.ok});
    contacts.remove(c.id);
    _changed();
  }
}
