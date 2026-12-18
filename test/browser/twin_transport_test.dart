@TestOn('browser')
library;


import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/phone_mesh.dart';
import 'package:upchat/phone_mesh/twin/twin_transport.dart';

/// The two-phone web page (web/twin.html): two real PhoneMesh instances
/// linked by the browser's BroadcastChannel in place of Bluetooth.
void main() {
  Future<void> until(bool Function() ok, String what) async {
    final end = DateTime.now().add(const Duration(seconds: 20));
    while (!ok()) {
      if (DateTime.now().isAfter(end)) fail('pas vu à temps : $what');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  test('two phones find each other, chat, and exchange an encrypted private message', () async {
    final a = PhoneMesh(identity: await MeshIdentity.generate('Awa'), transport: makeTwinTransport('a')!);
    final b = PhoneMesh(identity: await MeshIdentity.generate('Bakary'), transport: makeTwinTransport('b')!);
    await a.start();
    await b.start();
    await until(() => a.peers.containsKey(b.myId) && b.peers.containsKey(a.myId), 'les deux téléphones se voient');

    await a.send('Bonjour le groupe');
    await until(() => b.messages.any((m) => m.text == 'Bonjour le groupe' && !m.mine), 'message de groupe');

    final sent = await a.sendPrivate(b.myId, 'Message privé');
    await until(() => b.messages.any((m) => m.peer == a.myId && m.text == 'Message privé'), 'message privé reçu');
    await until(() => sent.status == PrivateStatus.delivered, 'accusé de réception');
    await b.markPrivateRead(a.myId);
    await until(() => sent.status == PrivateStatus.read, 'accusé de lecture');

    await a.stop();
    await b.stop();
  });
}
