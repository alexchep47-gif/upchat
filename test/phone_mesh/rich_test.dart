import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/phone_mesh/file_packet.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/phone_mesh.dart';
import 'package:upchat/phone_mesh/rich.dart';

import 'memory_air.dart';

Uint8List _bytes(int n, [int seed = 3]) {
  final r = Random(seed);
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

void main() {
  test('file packet carries a caption', () {
    final f = FilePacket(name: 'photo.jpg', mime: RichMime.photo, content: _bytes(100), text: 'Le pont est coupé');
    expect(FilePacket.decode(f.encode()!)!.text, 'Le pont est coupé');
  });

  test('places and alerts survive storage', () {
    final pl = Place(
        id: 'x', author: 'a' * 16, authorName: 'Alice', category: 'water', name: 'Source', latitude: 4.05, longitude: 9.7, time: DateTime(2026));
    final back = Place.fromJson(pl.toJson())!;
    expect(back.kind.label, 'Point d’eau');
    expect(back.latitude, 4.05);
    final a = SosAlert(id: 's', from: 'b' * 16, name: 'Bruno', time: DateTime(2026), latitude: 1, longitude: 2, accuracy: 9, battery: 37)
      ..hasPhoto = true
      ..hasVoice = true
      ..voiceMs = 9000;
    final a2 = SosAlert.fromJson(a.toJson())!;
    expect(a2.battery, 37);
    expect(a2.hasPhoto && a2.hasVoice, isTrue);
    expect(a2.voiceMs, 9000);
    expect(a2.summary(), contains('Batterie 37 %'));
    expect(a2.mapLink, contains('1.000000,2.000000'));
  });

  group('over the mesh (A — B — C)', () {
    late MemoryAir air;
    late PhoneMesh a, b, c;

    setUp(() async {
      air = MemoryAir();
      a = PhoneMesh(identity: await MeshIdentity.generate('Alice'), transport: air.node('A', ['B']));
      b = PhoneMesh(identity: await MeshIdentity.generate('Bruno'), transport: air.node('B', ['A', 'C']));
      c = PhoneMesh(identity: await MeshIdentity.generate('Chloé'), transport: air.node('C', ['B']));
      for (final m in [a, b, c]) {
        await m.start();
      }
      await air.settle();
    });

    tearDown(() async {
      for (final m in [a, b, c]) {
        await m.stop();
      }
    });

    test('a photo with its caption reaches everyone, through a relay', () async {
      final jpeg = _bytes(30000);
      final sent = await a.sendPhoto(jpeg, caption: 'Regardez');
      await air.settle();
      final got = c.messages.singleWhere((m) => m.photo != null);
      expect(got.id, sent.id);
      expect(got.text, 'Regardez');
      expect(got.preview, 'Photo · Regardez');
      expect(await c.audio.get(got.id), jpeg);
    });

    test('a private photo and contact reach only the recipient', () async {
      await a.sendPhoto(_bytes(20000), peer: c.myId);
      await a.sendContact(const ContactCard(name: 'Dr Mbarga', phone: '+237 699 00 00 00'), peer: c.myId);
      await air.settle();
      final thread = c.messages.where((m) => m.peer == a.myId).toList();
      expect(thread.where((m) => m.photo != null), hasLength(1));
      expect(thread.singleWhere((m) => m.contact != null).contact!.phone, '+237 699 00 00 00');
      expect(b.messages.where((m) => m.photo != null || m.contact != null), isEmpty);
    });

    test('reactions, public and private, can be changed and removed', () async {
      final m = await a.send('On se retrouve à 18 h ?');
      await air.settle();
      final atC = c.messages.singleWhere((x) => x.id == m.id);
      await c.react(atC, '👍');
      await b.react(b.messages.singleWhere((x) => x.id == m.id), '❤️');
      await air.settle();
      expect(a.messages.singleWhere((x) => x.id == m.id).reactions, {c.myId: '👍', b.myId: '❤️'});
      await c.react(atC, null);
      await air.settle();
      expect(a.messages.singleWhere((x) => x.id == m.id).reactions, {b.myId: '❤️'});

      final pm = await a.sendPrivate(c.myId, 'secret');
      await air.settle();
      await c.react(c.messages.singleWhere((x) => x.id == pm.id && x.peer == a.myId), '😂');
      await air.settle();
      expect(a.messages.singleWhere((x) => x.id == pm.id).reactions, {c.myId: '😂'});
    });

    test('profile picture and places reach everyone; a place can be removed', () async {
      final pic = _bytes(5000);
      await a.setAvatar(pic);
      final pl = await a.addPlace(category: 'hospital', name: 'Hôpital Laquintinie', latitude: 4.05, longitude: 9.70);
      await air.settle();
      expect(await c.audio.get(PhoneMesh.avatarKey(a.myId)), pic);
      final atC = c.places.values.single;
      expect(atC.name, 'Hôpital Laquintinie');
      expect(atC.author, a.myId);
      expect(atC.kind.emoji, '🏥');
      await a.deletePlace(pl);
      await air.settle();
      expect(c.places, isEmpty);
    });

    test('a distress alert, its photo and recording reach everyone; it can be cancelled', () async {
      final heard = <SosAlert>[];
      c.alertsReceived.listen(heard.add);
      final sos = await a.sendSos(latitude: 3.86, longitude: 11.52, accuracy: 12, battery: 41);
      await a.sendSosPhoto(sos, _bytes(25000));
      await a.sendSosVoice(sos, _bytes(20000), mime: 'audio/mp4', durationMs: 10000);
      await air.settle();
      final atC = c.alerts[sos.id]!;
      expect(atC.from, a.myId);
      expect(atC.battery, 41);
      expect(atC.hasPhoto, isTrue);
      expect(atC.hasVoice, isTrue);
      expect(atC.voiceMs, 10000);
      expect(atC.hops, 1);
      expect(await c.audio.get(SosAlert.voiceKey(sos.id)), hasLength(20000));
      expect(heard, isNotEmpty);
      await a.cancelSos(sos);
      await air.settle();
      expect(c.alerts[sos.id]!.cancelled, isTrue);
    });
  });

  test('an alert is handed to a phone that comes in reach later', () async {
    final air = MemoryAir();
    final a = PhoneMesh(identity: await MeshIdentity.generate('Alice'), transport: air.node('A', ['B']));
    final b = PhoneMesh(identity: await MeshIdentity.generate('Bruno'), transport: air.node('B', ['A', 'C']));
    final c = PhoneMesh(identity: await MeshIdentity.generate('Chloé'), transport: air.node('C', ['B']));
    await a.start();
    await b.start();
    await air.settle();
    final sos = await a.sendSos(latitude: 3.86, longitude: 11.52, battery: 20);
    await a.sendSosPhoto(sos, _bytes(15000));
    await air.settle();
    // Alice leaves; Chloé arrives next to Bruno only.
    await a.stop();
    await c.start();
    await air.settle();
    final atC = c.alerts[sos.id];
    expect(atC, isNotNull, reason: 'Bruno carried the alert');
    expect(atC!.hasPhoto, isTrue);
    expect(atC.battery, 20);
    await b.stop();
    await c.stop();
  });
}
