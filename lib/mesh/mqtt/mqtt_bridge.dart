import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../mesh_client.dart';
import '../proto/config_fields.dart';
import '../proto/messages.dart';
import '../state/connection_machine.dart';
import 'broker.dart';

/// MQTT settings of a radio (ModuleConfig.mqtt), read from its raw fields.
class MqttModuleSettings {
  MqttModuleSettings(this.fields);
  final ConfigFields fields;

  static const section = 1;

  bool get enabled => fields.boolean(1);
  String get address => fields.string(2);
  String get username => fields.string(3);
  String get password => fields.string(4);
  bool get encryption => fields.boolean(5);
  bool get tls => fields.boolean(7);
  String get root => fields.string(8);
  bool get proxyToClient => fields.boolean(9);

  /// The firmware's default server and its public credentials.
  static const defaultAddress = 'mqtt.meshtastic.org';
  static const defaultUsername = 'meshdev';
  static const defaultPassword = 'large4cats';
}

enum BridgeState {
  /// The radio does not ask the phone to carry its Internet link.
  off,

  /// Waiting for the radio to be connected.
  noRadio,
  connecting,
  connected,

  /// Last attempt failed; a new one is scheduled.
  retrying,
}

/// Carries a radio's Internet link (MQTT "client proxy", the firmware's
/// standard mode for radios without network): what the radio publishes goes
/// to the server, and what the server sends on the radio's channels goes to
/// the radio. The radio encrypts and decrypts; the phone only relays.
class MqttBridge extends ChangeNotifier {
  MqttBridge(
    this.radio, {
    BrokerConnector? connector,
    this.retryMin = const Duration(seconds: 3),
    this.retryMax = const Duration(minutes: 1),
  }) : _connector = connector ?? connectBroker {
    _subs = [
      radio.changes.listen((_) => _reconcile()),
      radio.stateChanges.listen((_) => _reconcile()),
      radio.mqttProxyOut.listen(_fromRadio),
    ];
    _reconcile();
  }

  final MeshClient radio;
  final BrokerConnector _connector;
  final Duration retryMin;
  final Duration retryMax;

  late final List<StreamSubscription<Object?>> _subs;
  BridgeState state = BridgeState.off;
  String? error;
  int sent = 0;
  int received = 0;
  DateTime? connectedSince;

  /// Set while the server is reachable: what we subscribed for.
  List<String> topics = const [];

  BrokerConnection? _conn;
  StreamSubscription<BrokerMessage>? _connSub;
  String? _target; // settings + subscriptions the live connection was made for
  Timer? _retry;
  Duration _delay = Duration.zero;
  int _attempt = 0;
  bool _disposed = false;

  /// Messages the radio published while the server was out of reach.
  final _pending = <MqttProxyMessage>[];
  static const maxPending = 64;

  MqttModuleSettings? get settings {
    final c = radio.moduleConfigs[MqttModuleSettings.section];
    return c == null ? null : MqttModuleSettings(ConfigFields(c.raw));
  }

  /// True when the radio is set to send its MQTT traffic through the phone.
  bool get wanted {
    final s = settings;
    return s != null && s.enabled && s.proxyToClient;
  }

  /// Name of a channel on the server, as the firmware computes it.
  static String channelId(MeshChannel ch, LoRaConfig? lora) {
    if (ch.settings.name.isNotEmpty) return ch.settings.name;
    if (lora == null || !lora.usePreset) return 'Custom';
    return presetNames[lora.modemPreset] ?? 'Invalid';
  }

  static const presetNames = {
    0: 'LongFast',
    1: 'LongSlow',
    3: 'MediumSlow',
    4: 'MediumFast',
    5: 'ShortSlow',
    6: 'ShortFast',
    7: 'LongMod',
    8: 'ShortTurbo',
    9: 'LongTurbo',
  };

  /// The topics the radio wants (the firmware's own list in direct mode).
  List<String> wantedTopics() {
    final s = settings;
    if (s == null) return const [];
    final root = '${s.root.isEmpty ? 'msh' : s.root}/2/e/';
    final lora = radio.configs[ConfigSection.lora]?.lora;
    final out = <String>[];
    for (final ch in radio.channels.values.toList()..sort((a, b) => a.index.compareTo(b.index))) {
      if (!ch.isEnabled || !ch.settings.downlinkEnabled) continue;
      out.add('$root${channelId(ch, lora)}/+');
    }
    if (out.isNotEmpty) out.add('${root}PKI/+');
    return out;
  }

  BrokerSettings? _brokerSettings() {
    final s = settings!;
    final address = s.address.isEmpty ? MqttModuleSettings.defaultAddress : s.address;
    final (host, port) = BrokerSettings.parseAddress(address, tls: s.tls);
    final isDefault = host == MqttModuleSettings.defaultAddress;
    final me = radio.myNodeNum;
    return BrokerSettings(
      host: host,
      port: port,
      username: s.username.isEmpty && isDefault ? MqttModuleSettings.defaultUsername : s.username,
      password: s.password.isEmpty && isDefault ? MqttModuleSettings.defaultPassword : s.password,
      tls: s.tls,
      // Its own id: the radio's direct link (if any) keeps working.
      clientId: '${nodeIdFromNum(me)}-upchat-${Random().nextInt(1 << 20).toRadixString(36)}',
    );
  }

  void _set(BridgeState s, {String? error}) {
    if (_disposed) return;
    state = s;
    this.error = error;
    notifyListeners();
  }

  void _reconcile() {
    if (_disposed) return;
    if (!wanted) {
      _pending.clear();
      _drop();
      _attempt = 0;
      if (state != BridgeState.off) _set(BridgeState.off);
      return;
    }
    if (radio.state != RadioConnectionState.ready) {
      // Keep the server link: the radio is often back within seconds.
      if (_conn == null && state != BridgeState.noRadio) {
        _retry?.cancel();
        _set(BridgeState.noRadio);
      }
      return;
    }
    final b = _brokerSettings()!;
    final target = '${b.signature}#${wantedTopics().join(',')}';
    if (target == _target && (_conn != null || state == BridgeState.connecting || state == BridgeState.retrying)) {
      return;
    }
    _drop();
    _target = target;
    _attempt = 0;
    unawaited(_open(b, target));
  }

  Future<void> _open(BrokerSettings b, String target) async {
    _retry?.cancel();
    _set(BridgeState.connecting);
    final attempt = ++_attempt;
    try {
      final conn = await _connector(b);
      if (_disposed || target != _target || attempt != _attempt) {
        await conn.close();
        return;
      }
      _conn = conn;
      _delay = Duration.zero;
      topics = wantedTopics();
      for (final t in topics) {
        conn.subscribe(t);
      }
      _connSub = conn.messages.listen(_fromServer);
      connectedSince = DateTime.now();
      _set(BridgeState.connected);
      // Whatever the radio published while offline.
      final queued = List.of(_pending);
      _pending.clear();
      for (final m in queued) {
        _publish(m);
      }
      unawaited(conn.closed.then((_) {
        if (!identical(_conn, conn) || _disposed) return;
        _conn = null;
        _connSub?.cancel();
        _scheduleRetry(target, 'Connexion au serveur perdue');
      }));
    } catch (e) {
      if (_disposed || target != _target || attempt != _attempt) return;
      _scheduleRetry(target, _describe(e));
    }
  }

  void _scheduleRetry(String target, String why) {
    _delay = _delay == Duration.zero
        ? retryMin
        : Duration(milliseconds: min(retryMax.inMilliseconds, _delay.inMilliseconds * 2));
    _set(BridgeState.retrying, error: why);
    _retry?.cancel();
    _retry = Timer(_delay, () {
      if (_disposed || target != _target || !wanted) return;
      if (radio.state != RadioConnectionState.ready) {
        _set(BridgeState.noRadio);
        _target = null;
        return;
      }
      unawaited(_open(_brokerSettings()!, target));
    });
  }

  /// Seconds until the next attempt, for the screen.
  Duration get retryDelay => _delay;

  static String _describe(Object e) {
    final s = '$e';
    if (s.contains('SocketException') || s.contains('Failed host lookup') || s.contains('Connection refused')) {
      return 'Serveur injoignable (pas d’Internet ?)';
    }
    if (s.contains('notAuthorized') || s.contains('badUsernameOrPassword')) return 'Identifiants refusés par le serveur';
    if (s.contains('TimeoutException') || s.contains('timed out')) return 'Le serveur ne répond pas';
    return s.replaceFirst('Bad state: ', '');
  }

  void _drop() {
    _retry?.cancel();
    _connSub?.cancel();
    _connSub = null;
    final c = _conn;
    _conn = null;
    _target = null;
    topics = const [];
    connectedSince = null;
    if (c != null) unawaited(c.close());
  }

  void _fromRadio(MqttProxyMessage m) {
    if (!wanted) return;
    if (_conn == null) {
      if (_pending.length >= maxPending) _pending.removeAt(0);
      _pending.add(m);
      return;
    }
    _publish(m);
  }

  void _publish(MqttProxyMessage m) {
    try {
      _conn!.publish(m.topic, m.data, retained: m.retained);
      sent++;
      notifyListeners();
    } catch (_) {
      if (_pending.length < maxPending) _pending.add(m);
    }
  }

  void _fromServer(BrokerMessage m) {
    if (radio.state != RadioConnectionState.ready) return;
    // Our own radio's messages come back from the server: it would drop them.
    if (m.topic.endsWith('/${nodeIdFromNum(radio.myNodeNum)}')) return;
    received++;
    notifyListeners();
    unawaited(radio
        .sendMqttProxy(MqttProxyMessage(topic: m.topic, data: m.data, retained: m.retained))
        .catchError((Object _) {}));
  }

  @override
  void dispose() {
    _disposed = true;
    for (final s in _subs) {
      s.cancel();
    }
    _drop();
    super.dispose();
  }
}
