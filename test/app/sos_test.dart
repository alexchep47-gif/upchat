import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:upchat/app/sos.dart';
import 'package:upchat/app/sos_net.dart';
import 'package:upchat/app/storage.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/phone_mesh_controller.dart';
import 'package:upchat/phone_mesh/rich.dart';

import '../phone_mesh/memory_air.dart';

/// A ntfy.sh server in memory: keeps what is published, serves polls and
/// attachments like the real one.
class FakeNtfy {
  final messages = <Map<String, Object?>>[];
  final files = <String, List<int>>{};
  var _n = 0;

  late final client = MockClient((r) async {
    final path = r.url.path;
    if (r.method == 'GET' && path.startsWith('/file/')) {
      final f = files[path];
      return f == null ? http.Response('', 404) : http.Response.bytes(f, 200);
    }
    if (r.method == 'GET' && path.endsWith('/json')) {
      final since = r.url.queryParameters['since'];
      var start = 0;
      if (since != null && since.startsWith('m')) start = int.parse(since.substring(1));
      final out = messages.skip(start).map(jsonEncode).join('\n');
      return http.Response.bytes(utf8.encode(out), 200);
    }
    final id = 'm${++_n}';
    if (r.method == 'POST') {
      messages.add({'id': id, 'event': 'message', 'message': r.body});
    } else if (r.method == 'PUT') {
      final url = '/file/$id';
      files[url] = r.bodyBytes;
      messages.add({
        'id': id,
        'event': 'message',
        'message': r.headers['Message'] ?? r.headers['message'],
        'attachment': {'url': 'https://ntfy.sh$url', 'name': r.headers['Filename']},
      });
    }
    return http.Response('{}', 200);
  });
}

List<int> _jpeg() => img.encodeJpg(img.Image(width: 320, height: 240)..clear(img.ColorRgb8(200, 30, 30)));

void main() {
  late Directory dir;

  setUpAll(() async {
    dir = await Directory.systemTemp.createTemp('upchat_sos');
  });

  test('the signed envelope is checked: a changed alert is refused', () async {
    final me = await MeshIdentity.generate('Alice');
    final a = SosAlert(id: 'x', from: me.peerHex, name: 'Alice', time: DateTime.now(), latitude: 3.8, longitude: 11.5, battery: 30);
    final env = await SosNet.signedEnvelope(a, me);
    final ok = await SosNet.parse({'message': env});
    expect(ok!.alert!.battery, 30);
    expect(ok.alert!.viaInternet, isTrue);
    final forged = env.replaceFirst(r'\"bat\":30', r'\"bat\":99');
    expect(forged, isNot(env));
    expect(await SosNet.parse({'message': forged}), isNull);
    expect(await SosNet.parse({'message': 'bonjour'}), isNull);
  });

  test('SMS text: who, map link, battery', () {
    final a = SosAlert(id: 'x', from: 'a' * 16, name: 'Alice', time: DateTime(2026, 12, 19, 9, 5), latitude: 3.848, longitude: 11.502, accuracy: 8, battery: 12);
    final t = SosController.smsText(a);
    expect(t, contains('Alice a besoin d’aide (09:05)'));
    expect(t, contains('https://maps.google.com/?q=3.848000,11.502000'));
    expect(t, contains('Batterie : 12 %'));
  });

  test('an SOS reaches the phone in reach (mesh) and the one far away (Internet), with photo; cancel reaches both', () async {
    final ntfy = FakeNtfy();
    final air = MemoryAir();
    Future<PhoneMeshController> phone(String name, String node, List<String> around) async {
      final store = LocalStore.forTest(node);
      await store.initForTest(dir.path);
      final c = PhoneMeshController(store: store, ways: (_) => [('ble', air.node(node, around))]);
      await c.load();
      await c.rename(name);
      return c;
    }

    final alice = await phone('Alice', 'A', ['B']);
    final bruno = await phone('Bruno', 'B', ['A']);
    final far = await phone('Chloé', 'C', []); // in reach of nobody
    for (final p in [alice, bruno, far]) {
      await p.start();
    }
    await air.settle();

    final sos = SosController(
      phones: alice,
      store: alice.store,
      net: SosNet(client: ntfy.client),
      takePhoto: () async => Uint8List.fromList(_jpeg()),
      locate: () async => (lat: 3.848, lon: 11.502, acc: 9),
      battery: () async => 64,
    );
    final a = await sos.trigger(granted: {'camera', 'position'});
    expect(a, isNotNull);
    await Future<void>.delayed(const Duration(seconds: 2));
    await air.settle();

    // Mesh: Bruno has it, with the photo.
    final atBruno = bruno.mesh!.alerts[a!.id]!;
    expect(atBruno.battery, 64);
    expect(atBruno.latitude, 3.848);
    expect(atBruno.hasPhoto, isTrue);
    expect(bruno.activeAlerts.single.id, a.id);

    // Internet: Chloé, far away, reads it with its photo.
    final farSos = SosController(phones: far, store: far.store, net: SosNet(client: ntfy.client));
    await farSos.pollOnce();
    final atFar = far.mesh!.alerts[a.id]!;
    expect(atFar.viaInternet, isTrue);
    expect(atFar.battery, 64);
    expect(atFar.hasPhoto, isTrue);
    expect(await far.media(SosAlert.photoKey(a.id)), isNotNull);

    await sos.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await air.settle();
    expect(bruno.mesh!.alerts[a.id]!.cancelled, isTrue);
    await farSos.pollOnce();
    expect(far.mesh!.alerts[a.id]!.cancelled, isTrue);
    expect(sos.log, contains('SOS annulé.'));

    for (final p in [alice, bruno, far]) {
      await p.stop();
    }
  });
}
