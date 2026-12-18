@Tags(['live'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/mesh/mesh_client.dart';
import 'package:upchat/mesh/state/connection_machine.dart';
import 'package:upchat/mesh/transport/tcp_link.dart';
import 'package:upchat/platform/network_discovery.dart';

/// Wi‑Fi discovery against the two REAL radio firmware nodes of
/// tool/mesh_lab.sh. Their containers sit on a private Docker network
/// (port 4403 each): the sweep must find both, confirm them with the radio
/// protocol, and the app must then be able to connect to what it found.
void main() {
  const liveTimeout = Timeout(Duration(minutes: 3));
  final a = Platform.environment['MESH_NODE_A'];
  final b = Platform.environment['MESH_NODE_B'];
  final skip = (a == null || b == null) ? 'MESH_NODE_A / MESH_NODE_B non définis' : null;

  test('the probe recognises a real radio, and nothing else', () async {
    final finder = NetworkRadioFinder();
    final pa = TcpRadioLink.parse(a!), pb = TcpRadioLink.parse(b!);
    expect(await finder.probe(pa.host, pa.port), isTrue, reason: 'nœud A');
    expect(await finder.probe(pb.host, pb.port), isTrue, reason: 'nœud B');
    // Something listening that is not a radio.
    final web = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    web.listen((s) {
      s.done.catchError((_) {});
      s.listen((_) => s
        ..write('HTTP/1.1 400 Bad Request\r\n\r\n')
        ..close());
    });
    expect(await finder.probe('127.0.0.1', web.port), isFalse);
    await web.close();
  }, skip: skip, timeout: liveTimeout);

  test('subnet sweep finds both radios on their network, then connects', () async {
    final found = await NetworkRadioFinder().search(mdnsWindow: Duration.zero).toList();
    final docker = found.where((r) => r.via == 'scan' && r.port == 4403).toList();
    expect(docker.length, greaterThanOrEqualTo(2), reason: 'trouvées : ${found.map((r) => r.address).join(', ')}');

    final client = MeshClient();
    await client.connect(() => TcpRadioLink.parse(docker.first.address)).timeout(const Duration(seconds: 60));
    expect(client.state, RadioConnectionState.ready);
    expect(client.myNodeNum, isNot(0));
    await client.dispose();
  }, skip: skip, timeout: liveTimeout);
}
