import 'broker.dart';

bool get brokerSupported => false;

Future<BrokerConnection> connectBroker(BrokerSettings settings) =>
    Future.error(UnsupportedError('Le pont Internet n’est pas disponible dans le navigateur'));
