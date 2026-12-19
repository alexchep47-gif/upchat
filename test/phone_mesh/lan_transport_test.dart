import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/lan_transport.dart';
import 'package:upchat/phone_mesh/multi_transport.dart';
import 'package:upchat/phone_mesh/phone_mesh.dart';

/// Real sockets on this computer: UDP hellos, TCP links, the mesh on top.
/// Same code as on the phones (dart:io); only the addresses differ.
Future<void> until(bool Function() ok, {Duration timeout = const Duration(seconds: 20)}) async {
  final end = DateTime.now().add(timeout);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) throw TestFailure('délai dépassé');
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
}

void main() {
  final loopback = [InternetAddress.loopbackIPv4];

  test('two phones find each other by hello and chat, voice included', () async {
    // Each phone has its own hello port here (one computer); on a network
    // they all use the same one.
    final ta = LanTransport(discoveryPort: 47911, targets: () => loopback, helloEvery: const Duration(milliseconds: 300));
    final tb = LanTransport(discoveryPort: 47911, targets: () => loopback, helloEvery: const Duration(milliseconds: 300));
    final a = PhoneMesh(identity: await MeshIdentity.generate('Alice'), transport: MultiTransport([('lan', ta)]));
    final b = PhoneMesh(identity: await MeshIdentity.generate('Bruno'), transport: MultiTransport([('lan', tb)]));
    await a.start();
    await b.start();
    addTearDown(() async {
      await a.stop();
      await b.stop();
    });
    await until(() => a.activePeers.any((p) => p.id == b.myId) && b.activePeers.any((p) => p.id == a.myId));
    expect(ta.linkCount, 1, reason: 'one link between two phones, not two');
    expect(a.peers[b.myId]!.via, 'lan');
    await a.send('Salut par le Wi-Fi');
    await until(() => b.messages.any((m) => m.text == 'Salut par le Wi-Fi'));
    final r = Random(3);
    final sound = Uint8List.fromList(List.generate(40000, (_) => r.nextInt(256)));
    await b.sendPrivateVoice(a.myId, sound, mime: 'audio/mp4', durationMs: 15000);
    await until(() => a.messages.any((m) => m.voice != null));
    final got = a.messages.firstWhere((m) => m.voice != null);
    expect(await a.audio.get(got.id), sound);
  }, skip: !_reusePortWorks() ? 'SO_REUSEPORT indisponible' : null);

  test('hellos by real broadcast on this computer’s networks', () async {
    final ta = LanTransport(discoveryPort: 47951, helloEvery: const Duration(milliseconds: 500));
    final tb = LanTransport(discoveryPort: 47951, helloEvery: const Duration(milliseconds: 500));
    await ta.start(Uint8List.fromList(List.filled(8, 1)));
    await tb.start(Uint8List.fromList(List.filled(8, 2)));
    addTearDown(() async {
      await ta.stop();
      await tb.stop();
    });
    await until(() => ta.linkCount == 1 && tb.linkCount == 1);
  }, skip: !_reusePortWorks() ? 'SO_REUSEPORT indisponible' : null);

  test('a phone added by address links without hellos', () async {
    final ta = LanTransport(discoveryPort: 47921, targets: () => const []);
    final tb = LanTransport(discoveryPort: 47922, listenPort: 47923, targets: () => const []);
    final a = PhoneMesh(identity: await MeshIdentity.generate('Alice'), transport: ta);
    final b = PhoneMesh(identity: await MeshIdentity.generate('Bruno'), transport: tb);
    await a.start();
    await b.start();
    addTearDown(() async {
      await a.stop();
      await b.stop();
    });
    ta.addManual('127.0.0.1', 47923);
    await until(() => a.activePeers.any((p) => p.id == b.myId) && b.activePeers.any((p) => p.id == a.myId));
    await b.sendPrivate(a.myId, 'trouvé par adresse');
    await until(() => a.messages.any((m) => m.text == 'trouvé par adresse'));
    // The link survives the other side's dedup and is not dialled again.
    await Future<void>.delayed(const Duration(seconds: 4));
    expect(ta.linkCount, 1);
  });

  test('a phone that goes away is dropped, and found again', () async {
    final ta = LanTransport(discoveryPort: 47931, targets: () => const []);
    final tb = LanTransport(discoveryPort: 47932, listenPort: 47933, targets: () => const []);
    final idA = Uint8List.fromList(List.filled(8, 1));
    final idB = Uint8List.fromList(List.filled(8, 2));
    final counts = <int>[];
    ta.links.listen(counts.add);
    await ta.start(idA);
    await tb.start(idB);
    ta.addManual('127.0.0.1', 47933);
    await until(() => ta.linkCount == 1);
    await tb.stop();
    await until(() => ta.linkCount == 0);
    await tb.start(idB);
    await until(() => ta.linkCount == 1);
    await ta.stop();
    await tb.stop();
    expect(counts, containsAllInOrder([1, 0, 1]));
  });

  test('garbage on the port is dropped', () async {
    final tb = LanTransport(discoveryPort: 47942, listenPort: 47943, targets: () => const []);
    await tb.start(Uint8List.fromList(List.filled(8, 2)));
    final s = await Socket.connect('127.0.0.1', 47943);
    s.add(List.filled(40, 0x41));
    await s.flush();
    await s.done.timeout(const Duration(seconds: 3)).catchError((Object _) => s);
    expect(tb.linkCount, 0);
    await tb.stop();
  });
}

bool _reusePortWorks() => Platform.isLinux || Platform.isMacOS;

