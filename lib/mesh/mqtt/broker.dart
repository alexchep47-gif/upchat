import 'dart:async';
import 'dart:typed_data';

import 'broker_stub.dart' if (dart.library.io) 'broker_io.dart' as impl;

/// Where and how to reach the Internet server (MQTT broker) a radio uses.
class BrokerSettings {
  const BrokerSettings({
    required this.host,
    required this.port,
    this.username = '',
    this.password = '',
    this.tls = false,
    required this.clientId,
  });

  final String host;
  final int port;
  final String username;
  final String password;
  final bool tls;
  final String clientId;

  /// "host", "host:port" (default port 1883, or 8883 with TLS).
  static (String, int) parseAddress(String address, {bool tls = false}) {
    final a = address.trim();
    final i = a.lastIndexOf(':');
    if (i > 0 && !a.substring(0, i).contains(':')) {
      final port = int.tryParse(a.substring(i + 1));
      if (port != null && port > 0 && port < 65536) return (a.substring(0, i), port);
    }
    return (a, tls ? 8883 : 1883);
  }

  String get signature => '$host|$port|$username|$password|$tls';
}

/// A message received from the server.
class BrokerMessage {
  BrokerMessage(this.topic, this.data, {this.retained = false});
  final String topic;
  final Uint8List data;
  final bool retained;
}

/// One live connection to the server.
abstract class BrokerConnection {
  Stream<BrokerMessage> get messages;

  /// Completes when the connection is lost or closed.
  Future<void> get closed;
  void subscribe(String topic);
  void publish(String topic, Uint8List data, {bool retained = false});
  Future<void> close();
}

typedef BrokerConnector = Future<BrokerConnection> Function(BrokerSettings settings);

/// Connects with the platform's network stack (not available in a browser:
/// a web page cannot open the server's TCP port).
Future<BrokerConnection> connectBroker(BrokerSettings settings) => impl.connectBroker(settings);

bool get brokerSupported => impl.brokerSupported;
