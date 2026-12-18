import 'dart:async';
import 'dart:typed_data';

import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';
import 'package:typed_data/typed_data.dart' as typed;

import 'broker.dart';

bool get brokerSupported => true;

Future<BrokerConnection> connectBroker(BrokerSettings s) async {
  final c = MqttServerClient.withPort(s.host, s.clientId, s.port)
    ..secure = s.tls
    ..keepAlivePeriod = 30
    ..connectTimeoutPeriod = 10000
    ..autoReconnect = false
    ..logging(on: false);
  c.connectionMessage = MqttConnectMessage().withClientIdentifier(s.clientId).startClean();
  final conn = _Connection(c);
  c.onDisconnected = conn._lost;
  try {
    final status = await c.connect(s.username.isEmpty ? null : s.username, s.password.isEmpty ? null : s.password);
    if (status?.state != MqttConnectionState.connected) {
      c.disconnect();
      throw StateError('Serveur refusé (${status?.returnCode?.name ?? 'sans réponse'})');
    }
  } catch (e) {
    c.disconnect();
    rethrow;
  }
  conn._listen();
  return conn;
}

class _Connection implements BrokerConnection {
  _Connection(this._c);
  final MqttServerClient _c;
  final _messages = StreamController<BrokerMessage>.broadcast();
  final _closed = Completer<void>();
  StreamSubscription<List<MqttReceivedMessage<MqttMessage>>>? _sub;

  void _listen() {
    _sub = _c.updates?.listen((list) {
      for (final r in list) {
        final p = r.payload;
        if (p is! MqttPublishMessage) continue;
        _messages.add(BrokerMessage(r.topic, Uint8List.fromList(p.payload.message), retained: p.header?.retain ?? false));
      }
    });
  }

  void _lost() {
    if (!_closed.isCompleted) _closed.complete();
  }

  @override
  Stream<BrokerMessage> get messages => _messages.stream;

  @override
  Future<void> get closed => _closed.future;

  @override
  void subscribe(String topic) => _c.subscribe(topic, MqttQos.atLeastOnce);

  @override
  void publish(String topic, Uint8List data, {bool retained = false}) {
    final buf = typed.Uint8Buffer()..addAll(data);
    _c.publishMessage(topic, MqttQos.atLeastOnce, buf, retain: retained);
  }

  @override
  Future<void> close() async {
    await _sub?.cancel();
    _c.disconnect();
    _lost();
    await _messages.close();
  }
}
