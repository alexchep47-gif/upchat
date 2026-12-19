import 'phone_mesh.dart';
import 'lan_stub.dart' if (dart.library.io) 'lan_transport.dart' as impl;

/// The local network way (same Wi-Fi or a phone's hotspot), where there is
/// one (not in a browser).
PhoneMeshTransport? makeLanTransport({Future<void> Function(bool on)? onLock}) => impl.makeLan(onLock: onLock);

/// Adds a phone by address on the network way, if [t] is one.
void addLanAddress(PhoneMeshTransport t, String host, int port) => impl.addLanAddress(t, host, port);

/// This phone's network addresses and link port, if [t] is the network way.
Future<(List<String>, int?)> lanInfo(PhoneMeshTransport t) => impl.lanInfo(t);
