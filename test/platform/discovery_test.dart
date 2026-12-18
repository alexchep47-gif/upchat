import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/mesh/transport/stream_framing.dart';
import 'package:upchat/platform/ble_link.dart';
import 'package:upchat/platform/network_discovery.dart';

void main() {
  group('Bluetooth: which devices are radios', () {
    const svc = '6ba1b218-15a8-461f-9fa8-5dcae273eafd';

    test('the radio service UUID makes it a radio, whatever the name', () {
      expect(classifyBleDevice(name: '', serviceUuids: [svc]), BleMatch.radio);
      expect(classifyBleDevice(name: 'x', serviceUuids: [svc.toUpperCase()]), BleMatch.radio);
    });

    test('default radio names are recognised without the UUID (scan response dropped)', () {
      expect(classifyBleDevice(name: 'Meshtastic_1a2b', serviceUuids: const []), BleMatch.likely);
      expect(classifyBleDevice(name: 'ALEX_9F03', serviceUuids: const []), BleMatch.likely);
    });

    test('a paired device with a radio-like name is likely a radio', () {
      expect(classifyBleDevice(name: 'T-Beam', serviceUuids: const [], paired: true), BleMatch.likely);
      expect(classifyBleDevice(name: 'RAK4631', serviceUuids: const [], paired: true), BleMatch.likely);
    });

    test('headphones and watches stay in "other devices"', () {
      expect(classifyBleDevice(name: 'JBL Tune 510BT', serviceUuids: const ['0000110b-0000-1000-8000-00805f9b34fb']),
          BleMatch.other);
      expect(classifyBleDevice(name: 'Galaxy Watch', serviceUuids: const [], paired: true), BleMatch.other);
    });
  });

  group('Wi-Fi: addresses to try', () {
    test('sweeps the phone /24, router-side first, skipping the phone itself', () {
      final hosts = NetworkRadioFinder.candidateHosts([InternetAddress('192.168.1.37')]);
      expect(hosts.take(3), ['192.168.1.1', '192.168.1.2', '192.168.1.254']);
      expect(hosts, contains('192.168.1.200'));
      expect(hosts, isNot(contains('192.168.1.37')));
      expect(hosts.where((h) => h.startsWith('192.168.1.')).length, 253);
      // The radio access-point address is always tried.
      expect(hosts, contains(NetworkRadioFinder.accessPointAddress));
    });

    test('on the radio access point, its address comes first', () {
      final hosts = NetworkRadioFinder.candidateHosts([InternetAddress('192.168.42.5')]);
      expect(hosts.first, '192.168.42.1');
    });

    test('public and loopback addresses are never swept', () {
      final hosts = NetworkRadioFinder.candidateHosts([InternetAddress('8.8.4.4'), InternetAddress('127.0.0.1')]);
      expect(hosts, [NetworkRadioFinder.accessPointAddress]);
      expect(NetworkRadioFinder.isPrivate(InternetAddress('10.0.2.16')), isTrue);
      expect(NetworkRadioFinder.isPrivate(InternetAddress('172.20.0.3')), isTrue);
      expect(NetworkRadioFinder.isPrivate(InternetAddress('172.32.0.3')), isFalse);
    });
  });

  group('Wi-Fi: a host is listed only if it answers like a radio', () {
    late ServerSocket server;
    late List<int> received;

    Future<void> serve(void Function(Socket s) onClient) async {
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      received = [];
      server.listen((s) {
        // The probe hangs up as soon as it has its answer: ignore broken pipes.
        s.done.catchError((_) {});
        onClient(s);
      });
    }

    tearDown(() => server.close());

    test('real socket answering a framed FromRadio → radio', () async {
      await serve((s) {
        s.listen((data) {
          received.addAll(data);
          // FromRadio { id: 1 }, framed like the radio does.
          s.add(StreamFraming.wrap(Uint8List.fromList([0x08, 0x01])));
        });
      });
      final finder = NetworkRadioFinder();
      expect(await finder.probe('127.0.0.1', server.port), isTrue);
      // It asked for the configuration with the radio framing.
      expect(received.take(2), [StreamFraming.start1, StreamFraming.start2]);
    });

    test('a web server on that port is not a radio', () async {
      await serve((s) {
        s.listen((_) {
          s.write('HTTP/1.1 400 Bad Request\r\n\r\n');
          s.close();
        });
      });
      expect(await NetworkRadioFinder().probe('127.0.0.1', server.port), isFalse);
    });

    test('a silent port is not a radio (times out quickly)', () async {
      await serve((s) => s.listen((_) {}));
      final sw = Stopwatch()..start();
      final ok = await NetworkRadioFinder(answerTimeout: const Duration(milliseconds: 400)).probe('127.0.0.1', server.port);
      expect(ok, isFalse);
      expect(sw.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('nothing listening → not a radio', () async {
      await serve((s) {});
      final port = server.port;
      await server.close();
      expect(await NetworkRadioFinder().probe('127.0.0.1', port), isFalse);
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    });

    test('search merges mDNS names and sweep hits, once each', () async {
      await serve((s) {
        s.listen((_) => s.add(StreamFraming.wrap(Uint8List.fromList([0x08, 0x01]))));
      });
      final finder = NetworkRadioFinder(
        port: server.port,
        mdns: (_) async => [NetworkRadio(host: '127.0.0.1', port: server.port, name: 'Radio du toit', via: 'mdns')],
        localAddresses: () async => const [],
      );
      final found = await finder.search(mdnsWindow: Duration.zero).toList();
      expect(found.map((r) => r.address), ['127.0.0.1:${server.port}']);
      expect(found.single.name, 'Radio du toit');
    });
  });
}
