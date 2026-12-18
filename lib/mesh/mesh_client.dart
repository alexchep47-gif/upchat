import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'models.dart';
import 'proto/messages.dart';
import 'state/connection_machine.dart';
import 'state/message_status.dart';
import 'transport/radio_link.dart';

typedef RadioLinkFactory = RadioLink Function();

/// Maximum UTF-8 size of one text message on the mesh.
const int maxTextBytes = 200;

/// Talks to one LoRa radio over a [RadioLink] using the radio client API:
/// config handshake, node database, channels, text messages with
/// acknowledgements, admin settings, traceroute and automatic reconnection.
///
/// Pure Dart: no Flutter dependency, so it runs in unit and integration
/// tests against a real radio firmware.
class MeshClient {
  MeshClient({
    Random? random,
    this.configTimeout = const Duration(seconds: 45),
    this.ackTimeout = const Duration(minutes: 3),
    this.heartbeatInterval = const Duration(minutes: 4),
    this.autoReconnect = true,
    this.textSpacing = const Duration(milliseconds: 2600),
    DateTime Function()? clock,
  })  : _random = random ?? Random.secure(),
        _clock = clock ?? DateTime.now;

  final Random _random;
  final DateTime Function() _clock;
  final Duration configTimeout;
  final Duration ackTimeout;
  final Duration heartbeatInterval;
  final bool autoReconnect;
  final Duration textSpacing;

  final ConnectionMachine _machine = ConnectionMachine();
  RadioLink? _link;
  RadioLinkFactory? _factory;
  StreamSubscription<Uint8List>? _sub;
  Timer? _heartbeat;
  Timer? _configTimer;
  Timer? _reconnectTimer;
  int _reconnectAttempt = 0;
  int _configNonce = 0;
  bool _userWantsConnection = false;
  // Auto-reconnect only once a session reached `ready` at least once, so a
  // wrong address fails fast instead of retrying forever.
  bool _hadReady = false;

  // ---- Radio state -------------------------------------------------------
  MyNodeInfo? myInfo;
  DeviceMetadata? metadata;
  final Map<int, MeshNode> nodes = {};
  final Map<int, MeshChannel> channels = {};
  final Map<int, MeshConfig> configs = {};

  /// Module settings by ModuleConfig member number (MQTT = 1 … TAK = 16).
  final Map<int, MeshConfig> moduleConfigs = {};

  /// Shared map points by id (deleted or expired ones are removed).
  final Map<int, Waypoint> waypoints = {};

  /// Who created or last changed each waypoint.
  final Map<int, int> waypointAuthors = {};
  String? lastError;

  int get myNodeNum => myInfo?.myNodeNum ?? 0;
  MeshNode? get myNode => nodes[myNodeNum];
  RadioConnectionState get state => _machine.state;
  RadioLink? get link => _link;
  String? get linkAddress => _link?.address;

  List<MeshChannel> get activeChannels =>
      (channels.values.where((c) => c.isEnabled).toList()..sort((a, b) => a.index.compareTo(b.index)));

  // ---- Outgoing message tracking ----------------------------------------
  final Map<int, MeshMessage> _pending = {};
  final Map<int, Timer> _ackTimers = {};
  final Map<int, Completer<AdminResponse>> _adminWaiters = {};
  final Map<int, Completer<TraceRouteResult>> _traceWaiters = {};

  // ---- Streams -----------------------------------------------------------
  final _stateCtrl = StreamController<RadioConnectionState>.broadcast();
  final _messageCtrl = StreamController<MeshMessage>.broadcast();
  final _statusCtrl = StreamController<MeshMessage>.broadcast();
  final _changeCtrl = StreamController<void>.broadcast();
  final _noticeCtrl = StreamController<String>.broadcast();
  final _proxyCtrl = StreamController<MqttProxyMessage>.broadcast();

  Stream<RadioConnectionState> get stateChanges => _stateCtrl.stream;

  /// Every new text message, incoming or outgoing.
  Stream<MeshMessage> get messages => _messageCtrl.stream;

  /// Outgoing message whose delivery status changed.
  Stream<MeshMessage> get statusUpdates => _statusCtrl.stream;

  /// Nodes, channels or config changed.
  Stream<void> get changes => _changeCtrl.stream;

  /// Human readable notices from the radio (errors, warnings).
  Stream<String> get notices => _noticeCtrl.stream;

  /// What the radio asks the phone to publish on the Internet (MQTT), when
  /// the phone carries its Internet link.
  Stream<MqttProxyMessage> get mqttProxyOut => _proxyCtrl.stream;

  final _waypointCtrl = StreamController<Waypoint>.broadcast();

  /// Every waypoint received or sent (deletions included, with a past expiry).
  Stream<Waypoint> get waypointUpdates => _waypointCtrl.stream;

  final _heardCtrl = StreamController<HeardSample>.broadcast();

  /// One sample per packet heard from another node: how strong it arrived.
  /// Used to home in on a radio (fox hunt).
  Stream<HeardSample> get heard => _heardCtrl.stream;

  void _fire(RadioConnectionEvent e) {
    final before = _machine.state;
    _machine.fire(e);
    if (_machine.state != before) _stateCtrl.add(_machine.state);
  }

  void _fireIfAllowed(RadioConnectionEvent e) {
    if (_machine.can(e)) _fire(e);
  }

  int newPacketId() {
    // Non-zero 32-bit id; the low bits must not be all zero.
    var id = 0;
    while (id == 0) {
      id = _random.nextInt(0x7FFFFFFF) | (_random.nextBool() ? 0x80000000 : 0);
    }
    return id;
  }

  // =======================================================================
  // Connection lifecycle

  /// Connects to the radio produced by [factory] and completes once the
  /// config handshake finished (state `ready`). Throws on failure.
  Future<void> connect(RadioLinkFactory factory) async {
    if (_machine.isActive) await disconnect();
    _factory = factory;
    _userWantsConnection = true;
    _hadReady = false;
    _reconnectAttempt = 0;
    _reconnectTimer?.cancel();
    await _open();
  }

  final List<Completer<void>> _readyWaiters = [];

  Future<void> _open() async {
    final factory = _factory;
    if (factory == null) return;
    if (_machine.state == RadioConnectionState.failed) _fire(RadioConnectionEvent.reset);
    _fire(RadioConnectionEvent.connect);
    final link = factory();
    _link = link;
    final ready = Completer<void>();
    _readyWaiters.add(ready);
    try {
      await link.open();
    } catch (e) {
      _fail(e is RadioLinkException ? e.message : 'Connexion impossible : $e');
      return ready.future;
    }
    if (!identical(_link, link) || _machine.state != RadioConnectionState.connecting) {
      // Cancelled while opening.
      await link.close();
      return ready.future;
    }
    _sub = link.frames.listen(_onFrame);
    unawaited(link.done.then((_) => _onLinkDone(link)));
    _fire(RadioConnectionEvent.linkOpened);
    await _startConfig();
    return ready.future;
  }

  Future<void> _startConfig() async {
    _configNonce = newPacketId() & 0x7FFFFFFF;
    _configTimer?.cancel();
    _configTimer = Timer(configTimeout, () {
      if (_machine.state == RadioConnectionState.configuring) {
        _fail('La radio n’a pas envoyé sa configuration à temps');
      }
    });
    try {
      await _link!.send(ToRadio.wantConfig(_configNonce).encode());
      await _link!.poll();
    } catch (e) {
      _fail('Échec de l’envoi à la radio : $e');
    }
  }

  void _onLinkDone(RadioLink link) {
    if (!identical(link, _link)) return;
    _sub?.cancel();
    _sub = null;
    if (_machine.state == RadioConnectionState.disconnecting ||
        _machine.state == RadioConnectionState.disconnected) {
      return;
    }
    _fail(link.closeReason ?? 'La radio s’est déconnectée');
  }

  /// Owner and config changes make the radio reboot a few seconds later.
  DateTime? _rebootExpectedUntil;
  bool get rebootExpected =>
      _rebootExpectedUntil != null && _clock().isBefore(_rebootExpectedUntil!);
  void _expectReboot() => _rebootExpectedUntil = _clock().add(const Duration(seconds: 40));

  void _fail(String reason) {
    lastError = rebootExpected ? 'La radio redémarre pour appliquer les réglages…' : reason;
    _configTimer?.cancel();
    _heartbeat?.cancel();
    final link = _link;
    _link = null;
    _sub?.cancel();
    _sub = null;
    if (link != null) unawaited(link.close());
    _fireIfAllowed(RadioConnectionEvent.failed);
    _fireIfAllowed(RadioConnectionEvent.linkLost);
    for (final w in _readyWaiters) {
      if (!w.isCompleted) w.completeError(RadioLinkException(reason));
    }
    _readyWaiters.clear();
    _failAllPending('Connexion à la radio perdue');
    _abortWaiters(reason);
    _changeCtrl.add(null);
    if (autoReconnect && _userWantsConnection && _hadReady) _scheduleReconnect();
  }

  void _scheduleReconnect() {
    _reconnectTimer?.cancel();
    final delay = rebootExpected
        ? const Duration(seconds: 3)
        : Duration(seconds: min(30, 2 << min(_reconnectAttempt, 4)));
    _reconnectAttempt++;
    _reconnectTimer = Timer(delay, () {
      if (!_userWantsConnection || _machine.state != RadioConnectionState.failed) return;
      _open().catchError((_) {});
    });
  }

  /// Closes the link on user request; no automatic reconnection.
  Future<void> disconnect() async {
    _userWantsConnection = false;
    _reconnectTimer?.cancel();
    _configTimer?.cancel();
    _heartbeat?.cancel();
    final link = _link;
    if (_machine.state == RadioConnectionState.failed) {
      _fire(RadioConnectionEvent.disconnect);
      return;
    }
    if (!_machine.can(RadioConnectionEvent.disconnect)) return;
    _fire(RadioConnectionEvent.disconnect);
    if (link != null) {
      try {
        await link.send(ToRadio.disconnect().encode()).timeout(const Duration(seconds: 2));
      } catch (_) {}
      await _sub?.cancel();
      _sub = null;
      await link.close();
    }
    _link = null;
    _fireIfAllowed(RadioConnectionEvent.closed);
    _failAllPending('Déconnecté de la radio');
    _abortWaiters('Déconnecté');
    for (final w in _readyWaiters) {
      if (!w.isCompleted) w.completeError(RadioLinkException('Déconnecté'));
    }
    _readyWaiters.clear();
  }

  Future<void> dispose() async {
    await disconnect();
    for (final t in _ackTimers.values) {
      t.cancel();
    }
    await _stateCtrl.close();
    await _messageCtrl.close();
    await _statusCtrl.close();
    await _changeCtrl.close();
    await _noticeCtrl.close();
    await _proxyCtrl.close();
    await _waypointCtrl.close();
    await _heardCtrl.close();
  }

  void _abortWaiters(String reason) {
    for (final c in _adminWaiters.values) {
      if (!c.isCompleted) c.completeError(RadioLinkException(reason));
    }
    _adminWaiters.clear();
    for (final c in _traceWaiters.values) {
      if (!c.isCompleted) c.completeError(RadioLinkException(reason));
    }
    _traceWaiters.clear();
  }

  // =======================================================================
  // Incoming frames

  void _onFrame(Uint8List frame) {
    FromRadio msg;
    try {
      msg = FromRadio.decode(frame);
    } catch (_) {
      return; // Corrupt frame: ignore, the stream resynchronises.
    }
    switch (msg.kind) {
      case FromRadioKind.myInfo:
        final previous = myInfo?.myNodeNum;
        myInfo = msg.myInfo;
        // Another radio than last time: drop what belonged to the old one.
        if (previous != null && previous != myInfo?.myNodeNum) _forgetRadioState();
      case FromRadioKind.nodeInfo:
        _mergeNodeInfo(msg.nodeInfo!);
      case FromRadioKind.channel:
        final ch = msg.channel!;
        channels[ch.index] = ch;
      case FromRadioKind.config:
        final c = msg.config;
        if (c != null) configs[c.section] = c;
      case FromRadioKind.moduleConfig:
        final c = msg.moduleConfig;
        if (c != null) moduleConfigs[c.section] = c;
      case FromRadioKind.metadata:
        metadata = msg.metadata;
      case FromRadioKind.configComplete:
        if (msg.configCompleteId == _configNonce) _onConfigComplete();
      case FromRadioKind.rebooted:
        // The radio restarted: request a fresh configuration.
        if (_machine.state == RadioConnectionState.ready) {
          _fire(RadioConnectionEvent.linkOpened);
          unawaited(_startConfig());
        }
      case FromRadioKind.queueStatus:
        _onQueueStatus(msg.queueStatus!);
      case FromRadioKind.clientNotification:
        final n = msg.notification!;
        if (n.message.isNotEmpty) _noticeCtrl.add(n.message);
      case FromRadioKind.packet:
        _onPacket(msg.packet!);
      case FromRadioKind.mqttProxy:
        _proxyCtrl.add(msg.mqttProxy!);
      default:
        break;
    }
    if (msg.kind != FromRadioKind.logRecord && msg.kind != FromRadioKind.other && msg.kind != FromRadioKind.mqttProxy) {
      _changeCtrl.add(null);
    }
  }

  void _onConfigComplete() {
    _configTimer?.cancel();
    if (_machine.state != RadioConnectionState.configuring) return;
    _fire(RadioConnectionEvent.configComplete);
    _reconnectAttempt = 0;
    _hadReady = true;
    lastError = null;
    for (final w in _readyWaiters) {
      if (!w.isCompleted) w.complete();
    }
    _readyWaiters.clear();
    _heartbeat?.cancel();
    _heartbeat = Timer.periodic(heartbeatInterval, (_) {
      if (_machine.state == RadioConnectionState.ready) {
        _link?.send(ToRadio.heartbeat().encode()).catchError((_) {});
      }
    });
  }

  void _mergeNodeInfo(NodeInfo info) {
    final node = nodes.putIfAbsent(info.num, () => MeshNode(info.num));
    if (info.user != null) node.user = info.user;
    if (info.position != null && info.position!.isValid) node.position = info.position;
    if (info.lastHeard > node.lastHeard) node.lastHeard = info.lastHeard;
    if (info.deviceMetrics != null) {
      node.deviceMetrics = info.deviceMetrics;
      node.recordMetrics(info.lastHeard);
    }
    if (info.snr != 0) node.snr = info.snr;
    node
      ..hopsAway = info.hopsAway ?? node.hopsAway
      ..viaMqtt = info.viaMqtt
      ..isFavorite = info.isFavorite;
  }

  int _nowSeconds() => _clock().millisecondsSinceEpoch ~/ 1000;

  void _touchNode(MeshPacket p) {
    if (p.from == 0) return;
    final node = nodes.putIfAbsent(p.from, () => MeshNode(p.from));
    node.lastHeard = p.rxTime > 0 ? p.rxTime : _nowSeconds();
    if (p.from != myNodeNum) {
      if (p.rxSnr != 0) node.snr = p.rxSnr;
      if (p.rxRssi != 0) node.rssi = p.rxRssi;
      final hops = p.hopsTravelled;
      if (hops != null) node.hopsAway = hops;
      node.viaMqtt = p.viaMqtt;
      if (!_heardCtrl.isClosed) {
        _heardCtrl.add(HeardSample(
          node: p.from,
          at: _clock(),
          snr: p.rxSnr,
          rssi: p.rxRssi == 0 ? null : p.rxRssi,
          hops: hops,
          port: p.decoded?.portnum ?? 0,
          viaMqtt: p.viaMqtt,
        ));
      }
    }
  }

  void _onPacket(MeshPacket p) {
    final data = p.decoded;
    if (data == null) return; // Encrypted for a channel we do not have.
    _touchNode(p);
    try {
      switch (data.portnum) {
        case PortNum.textMessage:
          _onText(p, data);
        case PortNum.position:
          final pos = MeshPosition.decode(data.payload);
          if (pos.isValid) nodes[p.from]?.position = pos;
        case PortNum.nodeInfo:
          final user = MeshUser.decode(data.payload);
          nodes[p.from]?.user = user;
        case PortNum.telemetry:
          final t = Telemetry.decode(data.payload);
          final node = nodes[p.from];
          if (node != null) {
            if (t.deviceMetrics != null) node.deviceMetrics = t.deviceMetrics;
            if (t.environmentMetrics != null) node.environment = t.environmentMetrics;
            node.recordMetrics(t.time > 0 ? t.time : _nowSeconds());
          }
        case PortNum.routing:
          _onRouting(p, data);
        case PortNum.admin:
          final waiter = _adminWaiters.remove(data.requestId);
          if (waiter != null && !waiter.isCompleted) {
            waiter.complete(AdminResponse.decode(data.payload));
          }
        case PortNum.traceroute:
          _onTraceroute(p, data);
        case PortNum.waypoint:
          _applyWaypoint(Waypoint.decode(data.payload), p.from);
      }
    } on FormatException {
      // Malformed application payload from a remote node: ignore it.
    } catch (_) {
      // Same as above for protobuf errors.
    }
  }

  void _onText(MeshPacket p, DataPayload data) {
    final text = utf8.decode(data.payload, allowMalformed: true);
    final fromMe = p.from == myNodeNum && myNodeNum != 0;
    final msg = MeshMessage(
      packetId: p.id,
      from: p.from,
      to: p.to,
      channel: p.channel,
      text: text,
      time: p.rxTime > 0 ? DateTime.fromMillisecondsSinceEpoch(p.rxTime * 1000) : _clock(),
      outgoing: fromMe,
      status: MessageStatus.received,
      snr: p.rxSnr == 0 ? null : p.rxSnr,
      rssi: p.rxRssi == 0 ? null : p.rxRssi,
      hops: p.hopsTravelled,
      replyId: data.replyId,
      emoji: data.emoji,
      viaInternet: p.viaMqtt,
    );
    _messageCtrl.add(msg);
  }

  void _onRouting(MeshPacket p, DataPayload data) {
    final routing = Routing.decode(data.payload);
    final requestId = data.requestId;
    if (requestId == 0) return;
    final msg = _pending[requestId];
    final err = routing.errorReason ?? RoutingError.none;
    if (msg == null) {
      // Could be the answer to a traceroute that failed.
      final tw = _traceWaiters[requestId];
      if (tw != null && err != RoutingError.none) {
        _traceWaiters.remove(requestId);
        tw.completeError(RadioLinkException(RoutingError.describe(err)));
      }
      return;
    }
    if (err != RoutingError.none) {
      // On a channel, "max retransmit" only means no other radio was heard
      // repeating it: radios in direct range may well have received it.
      // That is not a failure, so the message simply stays "sent".
      if (!msg.isDirect && (err == RoutingError.maxRetransmit || err == RoutingError.timeout)) {
        _finishPending(requestId);
        return;
      }
      _transition(msg, MessageStatusEvent.error, error: RoutingError.describe(err));
      _finishPending(requestId);
      return;
    }
    final fromRecipient = msg.isDirect && p.from == msg.to;
    if (fromRecipient) {
      _transition(msg, MessageStatusEvent.ack);
      _finishPending(requestId);
    } else if (msg.isDirect) {
      // Implicit ACK: a relay rebroadcast it; keep waiting for the real ACK.
      _transition(msg, MessageStatusEvent.relayed);
    } else {
      // Broadcast: hearing a rebroadcast is the best confirmation available.
      _transition(msg, MessageStatusEvent.relayed);
      _finishPending(requestId);
    }
  }

  void _onQueueStatus(QueueStatus q) {
    final msg = _pending[q.meshPacketId];
    if (msg == null) return;
    if (q.res == 0) {
      _transition(msg, MessageStatusEvent.radioAccepted);
    } else {
      _transition(msg, MessageStatusEvent.error, error: 'La radio a refusé le message (file pleine)');
      _finishPending(q.meshPacketId);
    }
  }

  void _onTraceroute(MeshPacket p, DataPayload data) {
    final waiter = _traceWaiters.remove(data.requestId);
    if (waiter == null || waiter.isCompleted) return;
    final rd = RouteDiscovery.decode(data.payload);
    waiter.complete(TraceRouteResult(destination: p.from, towards: rd.route, back: rd.routeBack));
  }

  void _transition(MeshMessage msg, MessageStatusEvent event, {String? error}) {
    final next = MessageStatusMachine.next(msg.status, event);
    if (next == null) return; // Not allowed from current status: ignore.
    msg.status = next;
    if (error != null) msg.error = error;
    _statusCtrl.add(msg);
  }

  void _finishPending(int id) {
    _pending.remove(id);
    _ackTimers.remove(id)?.cancel();
  }

  void _failAllPending(String reason) {
    for (final id in _pending.keys.toList()) {
      final msg = _pending[id]!;
      _transition(msg, MessageStatusEvent.error, error: reason);
      _finishPending(id);
    }
  }

  // =======================================================================
  // Sending

  void _requireReady() {
    if (_machine.state != RadioConnectionState.ready || _link == null) {
      throw RadioLinkException('Aucune radio connectée');
    }
  }

  /// Hands the radio a message that arrived from the Internet (MQTT).
  Future<void> sendMqttProxy(MqttProxyMessage m) async {
    _requireReady();
    await _link!.send(ToRadio.mqttProxy(m).encode());
  }

  Future<void> _sendPacket(MeshPacket packet) async {
    _requireReady();
    await _link!.send(ToRadio.packet(packet).encode());
  }

  /// Validates a text before sending. Returns an error message or null.
  static String? validateText(String text) {
    final t = text.trim();
    if (t.isEmpty) return 'Le message est vide';
    final bytes = utf8.encode(t).length;
    if (bytes > maxTextBytes) return 'Message trop long ($bytes/$maxTextBytes octets)';
    return null;
  }

  /// Sends a text to a channel (broadcast) or to one node ([to]).
  /// The returned message is updated in place as ACKs arrive; listen to
  /// [statusUpdates] to be notified.
  ///
  /// [replyId] quotes an earlier message. With [reaction] set, [text] is an
  /// emoji reacting to [replyId] (the protocol's "emoji" flag), shown on that
  /// message instead of as a new bubble by apps that know it.
  Future<MeshMessage> sendText(
    String text, {
    int channel = 0,
    int to = broadcastAddr,
    int replyId = 0,
    bool reaction = false,
  }) async {
    if (reaction && replyId == 0) throw ArgumentError('Une réaction vise un message');
    final error = validateText(text);
    if (error != null) throw ArgumentError(error);
    _requireReady();
    final payload = Uint8List.fromList(utf8.encode(text.trim()));
    final id = newPacketId();
    final msg = MeshMessage(
      packetId: id,
      from: myNodeNum,
      to: to,
      channel: channel,
      text: text.trim(),
      time: _clock(),
      outgoing: true,
      status: MessageStatus.queued,
      replyId: replyId,
      emoji: reaction ? 1 : 0,
    );
    _pending[id] = msg;
    _messageCtrl.add(msg);
    _ackTimers[id] = Timer(ackTimeout, () {
      final m = _pending[id];
      if (m != null) {
        // Same reasoning as above: silence on a channel is not a failure,
        // but a radio that never took the message is one.
        if (m.isDirect || m.status == MessageStatus.queued) {
          _transition(m, MessageStatusEvent.error, error: 'Pas d’accusé de réception');
        }
        _finishPending(id);
      }
    });
    // The firmware rejects texts sent faster than ~1 every 2 s from the
    // app (rate limit). Pace them through one serial queue.
    final packet = MeshPacket(
      to: to,
      channel: channel,
      id: id,
      wantAck: true,
      priority: PacketPriority.reliable,
      decoded: DataPayload(portnum: PortNum.textMessage, payload: payload, replyId: replyId, emoji: reaction ? 1 : 0),
    );
    _textQueue = _textQueue.then((_) async {
      final wait = _nextTextAt.difference(_clock());
      if (wait > Duration.zero) await Future<void>.delayed(wait);
      if (!_pending.containsKey(id)) return; // failed meanwhile (disconnect)
      try {
        await _sendPacket(packet);
      } catch (e) {
        _transition(msg, MessageStatusEvent.error, error: 'Envoi impossible : $e');
        _finishPending(id);
      }
      _nextTextAt = _clock().add(textSpacing);
    });
    return msg;
  }

  Future<void> _textQueue = Future<void>.value();
  DateTime _nextTextAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Waits until the connection is ready again (e.g. after the radio
  /// rebooted to apply new settings).
  Future<void> waitUntilReady({Duration timeout = const Duration(seconds: 90)}) {
    if (state == RadioConnectionState.ready) return Future.value();
    return stateChanges.firstWhere((s) => s == RadioConnectionState.ready).timeout(timeout);
  }

  /// Sends an admin message to the local radio and, when [expectResponse]
  /// is set, waits for the reply.
  Future<AdminResponse?> _admin(AdminMessage m, {bool expectResponse = false}) async {
    _requireReady();
    final id = newPacketId();
    Completer<AdminResponse>? waiter;
    if (expectResponse) {
      waiter = Completer<AdminResponse>();
      _adminWaiters[id] = waiter;
    }
    await _sendPacket(MeshPacket(
      to: myNodeNum,
      id: id,
      wantAck: false,
      decoded: DataPayload(portnum: PortNum.admin, payload: m.encode(), wantResponse: expectResponse),
    ));
    if (waiter == null) return null;
    return waiter.future.timeout(const Duration(seconds: 20), onTimeout: () {
      _adminWaiters.remove(id);
      throw RadioLinkException('La radio n’a pas répondu');
    });
  }

  void _forgetRadioState() {
    metadata = null;
    nodes.clear();
    channels.clear();
    configs.clear();
    moduleConfigs.clear();
    waypoints.clear();
    waypointAuthors.clear();
  }

  Future<MeshConfig> fetchConfig(int section) async {
    final r = await _admin(AdminMessage.getConfig(AdminMessage.configTypeForSection(section)), expectResponse: true);
    final cfg = r?.config;
    if (cfg == null) throw RadioLinkException('Réponse de configuration vide');
    configs[cfg.section] = cfg;
    _changeCtrl.add(null);
    return cfg;
  }

  /// Reads one module's settings again from the radio ([section] is the
  /// ModuleConfig member number).
  Future<MeshConfig> fetchModuleConfig(int section) async {
    final r = await _admin(AdminMessage.getModuleConfig(section - 1), expectResponse: true);
    final cfg = r?.moduleConfig;
    if (cfg == null) throw RadioLinkException('Réponse de module vide');
    moduleConfigs[cfg.section] = cfg;
    _changeCtrl.add(null);
    return cfg;
  }

  Future<MeshChannel> fetchChannel(int index) async {
    final r = await _admin(AdminMessage.getChannel(index), expectResponse: true);
    final ch = r?.channel;
    if (ch == null) throw RadioLinkException('Réponse de canal vide');
    channels[ch.index] = ch;
    _changeCtrl.add(null);
    return ch;
  }

  Future<MeshUser> fetchOwner() async {
    final r = await _admin(AdminMessage.getOwner(), expectResponse: true);
    final u = r?.owner;
    if (u == null) throw RadioLinkException('Réponse de propriétaire vide');
    myNode?.user = u;
    _changeCtrl.add(null);
    return u;
  }

  /// Changes the radio's name. Long name max 39 bytes, short max 4 chars.
  Future<void> setOwner({required String longName, required String shortName}) async {
    final ln = longName.trim();
    final sn = shortName.trim();
    if (ln.isEmpty || utf8.encode(ln).length > 39) {
      throw ArgumentError('Le nom doit faire entre 1 et 39 octets');
    }
    if (sn.isEmpty || sn.runes.length > 4) {
      throw ArgumentError('Le nom court doit faire entre 1 et 4 caractères');
    }
    final base = myNode?.user ?? MeshUser(id: nodeIdFromNum(myNodeNum));
    final user = base.copyWith(longName: ln, shortName: sn);
    await _admin(AdminMessage.setOwner(user));
    _expectReboot();
    myNode?.user = user;
    _changeCtrl.add(null);
  }

  Future<void> setChannel(MeshChannel channel) async {
    if (channel.index < 0 || channel.index > 7) throw ArgumentError('Index de canal invalide');
    if (channel.settings.name.length > 11) {
      throw ArgumentError('Le nom du canal doit faire 11 caractères maximum');
    }
    await _admin(AdminMessage.setChannel(channel));
    channels[channel.index] = channel;
    _changeCtrl.add(null);
  }

  /// Writes several settings as one transaction (one radio reboot at most).
  Future<void> applySettings({
    List<MeshConfig> configs = const [],
    List<MeshConfig> moduleConfigs = const [],
    List<MeshChannel> channels = const [],
  }) async {
    await _admin(AdminMessage.beginEditSettings());
    for (final ch in channels) {
      await setChannel(ch);
    }
    for (final c in configs) {
      await _admin(AdminMessage.setConfig(c));
      this.configs[c.section] = c;
    }
    for (final c in moduleConfigs) {
      await _admin(AdminMessage.setModuleConfig(c));
      this.moduleConfigs[c.section] = c;
    }
    await _admin(AdminMessage.commitEditSettings());
    if (configs.isNotEmpty || moduleConfigs.isNotEmpty) _expectReboot();
    _changeCtrl.add(null);
  }

  Future<void> setConfig(MeshConfig config) => applySettings(configs: [config]);

  /// Imports a shared channel link: replaces channels and, if present, the
  /// LoRa settings, in one transaction.
  Future<void> importChannelSet(ChannelSet set, {bool replaceAll = true}) async {
    final list = <MeshChannel>[];
    for (var i = 0; i < 8; i++) {
      if (i < set.settings.length) {
        list.add(MeshChannel(
          index: i,
          settings: set.settings[i],
          role: i == 0 ? ChannelRole.primary : ChannelRole.secondary,
        ));
      } else if (replaceAll && (channels[i]?.isEnabled ?? false)) {
        list.add(MeshChannel(index: i, role: ChannelRole.disabled));
      }
    }
    final cfgs = <MeshConfig>[];
    final lora = set.loraConfig;
    final current = configs[ConfigSection.lora];
    if (lora != null) {
      // Keep local-only fields (tx enabled, power) from the current config.
      final merged = current == null
          ? lora
          : current.lora.patch(
              region: lora.region,
              modemPreset: lora.modemPreset,
              usePreset: lora.usePreset,
              hopLimit: lora.hopLimit == 0 ? null : lora.hopLimit,
            );
      cfgs.add(MeshConfig(ConfigSection.lora, merged.raw));
    }
    await applySettings(configs: cfgs, channels: list);
  }

  ChannelSet exportChannelSet() => ChannelSet(
        settings: [for (final c in activeChannels) c.settings],
        loraConfig: configs[ConfigSection.lora]?.lora,
      );

  Future<void> setFavorite(int nodeNum, bool favorite) async {
    await _admin(favorite ? AdminMessage.setFavorite(nodeNum) : AdminMessage.removeFavorite(nodeNum));
    nodes[nodeNum]?.isFavorite = favorite;
    _changeCtrl.add(null);
  }

  Future<void> removeNode(int nodeNum) async {
    if (nodeNum == myNodeNum) throw ArgumentError('Impossible de retirer ta propre radio');
    await _admin(AdminMessage.removeNode(nodeNum));
    nodes.remove(nodeNum);
    _changeCtrl.add(null);
  }

  /// Gives the phone's position to the radio (fixed position), so it is
  /// shared with the mesh even if the radio has no GPS.
  /// Minimum gap between two waypoint broadcasts the firmware accepts.
  static const waypointSpacing = Duration(seconds: 11);
  DateTime? _lastWaypointSent;

  void _applyWaypoint(Waypoint w, int author) {
    if (w.id == 0) return;
    if (w.isExpired(_clock()) || !w.hasPosition) {
      waypoints.remove(w.id);
      waypointAuthors.remove(w.id);
    } else {
      waypoints[w.id] = w;
      waypointAuthors[w.id] = author;
    }
    _waypointCtrl.add(w);
    _changeCtrl.add(null);
  }

  /// Shares a map point on [channel]. Reusing an existing [Waypoint.id]
  /// updates that point everywhere.
  Future<Waypoint> sendWaypoint(Waypoint w, {int channel = 0}) async {
    _requireReady();
    final locked = waypoints[w.id]?.lockedTo ?? 0;
    if (locked != 0 && locked != myNodeNum) {
      throw RadioLinkException('Ce point est verrouillé par un autre nœud');
    }
    // The firmware drops a waypoint broadcast that follows the previous one
    // by less than about ten seconds (measured on the lab radios), so space
    // them out instead of losing an edit or a deletion.
    final last = _lastWaypointSent;
    if (last != null) {
      final wait = waypointSpacing - _clock().difference(last);
      if (wait > Duration.zero) await Future<void>.delayed(wait);
    }
    _lastWaypointSent = _clock();
    await _sendPacket(MeshPacket(
      to: broadcastAddr,
      channel: channel,
      id: newPacketId(),
      wantAck: true,
      decoded: DataPayload(portnum: PortNum.waypoint, payload: w.encode()),
    ));
    _applyWaypoint(w, myNodeNum);
    return w;
  }

  /// Removes a shared point for everyone (sent again with a past expiry).
  Future<void> deleteWaypoint(int id, {int channel = 0}) =>
      sendWaypoint(Waypoint(id: id, expire: 1), channel: channel);

  /// A fresh random waypoint id.
  int newWaypointId() => newPacketId();

  Future<void> setFixedPosition(double lat, double lon, {int? altitude}) async {
    final p = MeshPosition.fromDegrees(lat, lon, altitude: altitude, time: _nowSeconds());
    await _admin(AdminMessage.setFixedPosition(p));
    myNode?.position = p;
    _changeCtrl.add(null);
  }

  Future<void> removeFixedPosition() => _admin(AdminMessage.removeFixedPosition());

  Future<void> syncTime() => _admin(AdminMessage.setTimeOnly(_nowSeconds()));

  Future<void> reboot({int seconds = 2}) async {
    await _admin(AdminMessage.rebootSeconds(seconds));
    _expectReboot();
  }

  /// Discovers the path to [dest]. Completes when the answer comes back.
  Future<TraceRouteResult> traceRoute(int dest, {int channel = 0, Duration timeout = const Duration(minutes: 2)}) async {
    _requireReady();
    final id = newPacketId();
    final waiter = Completer<TraceRouteResult>();
    _traceWaiters[id] = waiter;
    await _sendPacket(MeshPacket(
      to: dest,
      channel: channel,
      id: id,
      wantAck: true,
      decoded: DataPayload(
        portnum: PortNum.traceroute,
        payload: RouteDiscovery().encode(),
        wantResponse: true,
      ),
    ));
    return waiter.future.timeout(timeout, onTimeout: () {
      _traceWaiters.remove(id);
      throw RadioLinkException('Pas de réponse du nœud');
    });
  }

  /// Asks a node for its user info (and sends ours).
  Future<void> requestNodeInfo(int dest, {int channel = 0}) async {
    final me = myNode?.user;
    await _sendPacket(MeshPacket(
      to: dest,
      channel: channel,
      id: newPacketId(),
      decoded: DataPayload(
        portnum: PortNum.nodeInfo,
        payload: me?.encode() ?? Uint8List(0),
        wantResponse: true,
      ),
    ));
  }

  /// Asks [dest] for its current position. Its radio answers with a
  /// position packet if it has one and shares it.
  Future<void> requestPosition(int dest, {int channel = 0}) async {
    _requireReady();
    final mine = myNode?.position;
    await _sendPacket(MeshPacket(
      to: dest,
      channel: channel,
      id: newPacketId(),
      decoded: DataPayload(
        portnum: PortNum.position,
        payload: (mine != null && mine.isValid) ? mine.encode() : MeshPosition().encode(),
        wantResponse: true,
      ),
    ));
  }

  /// Asks [dest] for its current device measurements (battery, channel
  /// use…). Its answer lands in the node and its history.
  Future<void> requestTelemetry(int dest, {int channel = 0}) async {
    _requireReady();
    await _sendPacket(MeshPacket(
      to: dest,
      channel: channel,
      id: newPacketId(),
      decoded: DataPayload(
        portnum: PortNum.telemetry,
        payload: Telemetry(deviceMetrics: DeviceMetrics()).encode(),
        wantResponse: true,
      ),
    ));
  }
}

/// How one packet from another node arrived at our radio.
class HeardSample {
  const HeardSample({
    required this.node,
    required this.at,
    required this.snr,
    this.rssi,
    this.hops,
    this.port = 0,
    this.viaMqtt = false,
  });
  final int node;
  final DateTime at;
  final double snr;
  final int? rssi;
  final int? hops;
  final int port;
  final bool viaMqtt;

  /// Heard straight from the radio, not relayed: the only kind whose
  /// strength says how close it is.
  bool get direct => hops == 0 && !viaMqtt;
}
