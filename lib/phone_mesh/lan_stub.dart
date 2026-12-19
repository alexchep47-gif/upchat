import 'phone_mesh.dart';

PhoneMeshTransport? makeLan({Future<void> Function(bool on)? onLock}) => null;
void addLanAddress(PhoneMeshTransport t, String host, int port) {}
Future<(List<String>, int?)> lanInfo(PhoneMeshTransport t) async => (const <String>[], null);
