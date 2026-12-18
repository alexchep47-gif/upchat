@Tags(['live'])
library;

import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/app/mesh_controller.dart';
import 'package:upchat/app/storage.dart';
import 'package:upchat/mesh/models.dart';
import 'package:upchat/mesh/state/connection_machine.dart';
import 'package:upchat/mesh/transport/tcp_link.dart';

/// Switching between two REAL radios in the app, with real storage: each
/// radio keeps its own discussions, nodes and settings.
///
///   MESH_NODE_A=127.0.0.1:4403 MESH_NODE_B=127.0.0.1:4404 flutter test --tags live test/live
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final a = Platform.environment['MESH_NODE_A'];
  final b = Platform.environment['MESH_NODE_B'];
  final skip = (a == null || b == null) ? 'MESH_NODE_A / MESH_NODE_B non définis' : null;
  final tag = Random().nextInt(1 << 30).toRadixString(36);

  test('switch from one radio to another and back', () async {
    final dir = await Directory.systemTemp.createTemp('upchat_multi');
    addTearDown(() => dir.delete(recursive: true));
    await LocalStore.instance.initForTest(dir.path);
    final mesh = MeshController(store: LocalStore.instance);
    addTearDown(mesh.client.dispose);

    await mesh.connectNetwork(a!).timeout(const Duration(seconds: 60));
    final numA = mesh.myNum;
    final key = ConversationKey.channel(0);
    final sent = await mesh.send(key, 'Sur la radio A $tag');
    expect(mesh.thread(key).map((m) => m.text), contains(sent.text));
    final channelsA = mesh.client.channels.length;
    expect(mesh.client.configs, isNotEmpty);

    // Switch: the radio, its node list, settings and discussions change.
    // Saved as the app writes them (the default port 4403 is left out).
    final addrA = TcpRadioLink.parse(a).address;
    final addrB = TcpRadioLink.parse(b!).address;
    final radioB = mesh.savedRadios.where((r) => r.address == addrB).firstOrNull;
    expect(radioB, isNull, reason: 'B not used yet');
    await mesh.connectNetwork(b).timeout(const Duration(seconds: 60));
    expect(mesh.state, RadioConnectionState.ready);
    final numB = mesh.myNum;
    expect(numB, isNot(numA));
    expect(mesh.client.myNode?.num, numB);
    for (var i = 0; i < 150 && mesh.historyRadio != numB; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(mesh.historyRadio, numB, reason: 'B’s discussions are loaded');
    // B may have heard A's message over the mesh: then only as received from A,
    // never as one of B's own sent messages.
    for (final m in mesh.thread(key).where((m) => m.text == sent.text)) {
      expect(m.outgoing, isFalse, reason: 'A’s sent messages stay in A’s history');
      expect(m.from, numA);
    }
    expect(mesh.client.configs, isNotEmpty);

    // The entry gets the radio's number and name right after it is ready.
    for (var i = 0; i < 150 && mesh.savedRadios.first.nodeNum != numB; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final saved = mesh.savedRadios;
    expect(saved.map((r) => r.address), [addrB, addrA], reason: 'most recent first');
    expect(saved.first.nodeNum, numB);
    expect(saved.last.nodeNum, numA);
    expect(saved.first.name, isNotEmpty, reason: 'the radio’s own name is kept');

    // And back, from the saved list.
    await mesh.connectSaved(saved.last).timeout(const Duration(seconds: 60));
    expect(mesh.myNum, numA);
    // A's history is read from storage right after the radio is ready.
    for (var i = 0; i < 150 && !mesh.thread(key).any((m) => m.text == sent.text && m.outgoing); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(
      mesh.thread(key).where((m) => m.text == sent.text && m.outgoing),
      isNotEmpty,
      reason: 'A’s history is back, with the message A sent',
    );
    expect(mesh.client.channels.length, channelsA);
    expect(mesh.currentRadioId, 'network|$addrA');
    await mesh.disconnect();
  }, skip: skip, timeout: const Timeout(Duration(minutes: 3)));
}
