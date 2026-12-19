import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/lan_transport.dart';
import 'package:upchat/phone_mesh/phone_mesh.dart';
import 'package:upchat/phone_mesh/rich.dart';

/// "The other phone" of the Android end-to-end test, run on the CI machine
/// while the app runs in the emulator. Same mesh code as the app, on real
/// TCP sockets: the app reaches it at `10.0.2.2:PORT` (the emulator's way
/// to the host). It answers what it receives so the app's test can check
/// each way:
///
///   UPCHAT_PEER_PORT=47860 VOICE_FILE=voice.m4a VOICE_MS=3000 \
///     flutter test test/host/e2e_peer_test.dart
///
/// Skipped unless UPCHAT_PEER_PORT is set.
void main() {
  final port = int.tryParse(Platform.environment['UPCHAT_PEER_PORT'] ?? '');
  final voiceFile = Platform.environment['VOICE_FILE'];
  final voiceMs = int.tryParse(Platform.environment['VOICE_MS'] ?? '') ?? 3000;

  test('pair hôte pour le test Android', skip: port == null ? 'UPCHAT_PEER_PORT absent' : false, timeout: const Timeout(Duration(minutes: 40)), () async {
    final lan = LanTransport(listenPort: port!);
    final mesh = PhoneMesh(identity: await MeshIdentity.generate('Bruno'), transport: lan);
    await mesh.start();
    stdout.writeln('PAIR prêt sur le port ${lan.port}, id ${mesh.myId}');
    final done = Completer<void>();
    var voiceSent = false;
    final checks = <String>[];

    mesh.addListener(() {
      if (voiceSent || mesh.activePeers.isEmpty) return;
      voiceSent = true;
      stdout.writeln('PAIR téléphone vu : ${mesh.activePeers.map((p) => '${p.nickname} via ${p.via}').join(', ')}');
      Timer(const Duration(seconds: 3), () async {
        if (voiceFile == null) return;
        final bytes = await File(voiceFile).readAsBytes();
        await mesh.sendVoice(bytes, mime: 'audio/mp4', durationMs: voiceMs);
        await mesh.send('Voici un message vocal de Bruno');
        stdout.writeln('PAIR vocal envoyé (${bytes.length} octets)');
        final photo = Platform.environment['PHOTO_FILE'];
        if (photo != null) {
          final jpeg = await File(photo).readAsBytes();
          await mesh.sendPhoto(jpeg, caption: 'Photo de Bruno');
          stdout.writeln('PAIR photo envoyée (${jpeg.length} octets)');
          await mesh.addPlace(category: 'water', name: 'Source de Bruno', latitude: 3.8667, longitude: 11.5167);
          final sos = await mesh.sendSos(latitude: 3.8667, longitude: 11.5167, accuracy: 15, battery: 42);
          await mesh.sendSosPhoto(sos, jpeg);
          stdout.writeln('PAIR point et SOS envoyés');
        }
      });
    });

    final reacted = <String>{};
    mesh.addListener(() {
      for (final m in mesh.messages.where((m) => m.mine && m.reactions.isNotEmpty)) {
        for (final e in m.reactions.entries) {
          if (reacted.add('${m.id}${e.key}${e.value}')) {
            checks.add('réaction ok');
            unawaited(mesh.send('Réaction reçue : ${e.value}'));
          }
        }
      }
    });
    final placesSeen = <String>{};
    mesh.addListener(() {
      for (final pl in mesh.places.values.where((p) => p.author != mesh.myId)) {
        if (placesSeen.add(pl.id)) {
          checks.add('point ok');
          unawaited(mesh.send('Point reçu : ${pl.name} ${pl.kind.emoji}'));
        }
      }
    });
    final sosSeen = <String>{};
    mesh.alertsReceived.listen((a) async {
      stdout.writeln('PAIR SOS de ${a.name} : ${a.summary()} photo=${a.hasPhoto} vocal=${a.hasVoice} annulé=${a.cancelled}');
      if (a.cancelled) {
        if (sosSeen.add('${a.id}-cancel')) await mesh.send('SOS annulé reçu');
        return;
      }
      if (sosSeen.add(a.id)) {
        checks.add('sos ok');
        await mesh.send('SOS reçu : batterie ${a.battery} %');
      }
      if (a.hasPhoto && sosSeen.add('${a.id}-photo')) {
        final jpeg = await mesh.audio.get(SosAlert.photoKey(a.id));
        await mesh.send('Photo SOS reçue : ${jpeg?.length ?? 0} octets');
      }
      if (a.hasVoice && sosSeen.add('${a.id}-voice')) {
        await mesh.send('Enregistrement SOS reçu : ${(a.voiceMs / 1000).round()} s');
      }
    });

    mesh.received.listen((m) async {
      stdout.writeln('PAIR reçu de ${m.nickname} (${m.isPrivate ? 'privé' : 'public'}) : ${m.preview}');
      if (m.voice != null) {
        final sound = await mesh.audio.get(m.id);
        final ok = sound != null && sound.length == m.voice!.size && sound.length > 1000;
        checks.add('vocal ${ok ? 'ok' : 'KO'}');
        final reply = 'Vocal reçu : ${sound?.length ?? 0} octets, ${m.voice!.mime}';
        m.isPrivate ? await mesh.sendPrivate(m.from, reply) : await mesh.send(reply);
        return;
      }
      if (m.photo != null) {
        final jpeg = await mesh.audio.get(m.id);
        final ok = jpeg != null && jpeg.length == m.photo!.size && jpeg.length > 1000 && jpeg[0] == 0xFF && jpeg[1] == 0xD8;
        checks.add('photo ${ok ? 'ok' : 'KO'}');
        final reply = 'Photo reçue : ${jpeg?.length ?? 0} octets${m.text.isEmpty ? '' : ', « ${m.text} »'}';
        m.isPrivate ? await mesh.sendPrivate(m.from, reply) : await mesh.send(reply);
        return;
      }
      if (m.contact != null) {
        checks.add('contact ok');
        final reply = 'Contact reçu : ${m.contact!.name} ${m.contact!.phone ?? ''}'.trim();
        m.isPrivate ? await mesh.sendPrivate(m.from, reply) : await mesh.send(reply);
        return;
      }
      if (m.isPrivate) {
        checks.add('privé ok');
        await mesh.sendPrivate(m.from, 'Privé reçu : ${m.text}');
        return;
      }
      if (m.text == 'fin') {
        if (!done.isCompleted) done.complete();
        return;
      }
      checks.add('public ok');
      await mesh.send('Bien reçu : ${m.text}');
    });

    await done.future;
    stdout.writeln('PAIR fin : ${checks.join(', ')}');
    // Let the last packets leave.
    await Future<void>.delayed(const Duration(seconds: 2));
    await mesh.stop();
    expect(checks, containsAll(['public ok', 'vocal ok', 'privé ok']));
    if (Platform.environment['PHOTO_FILE'] != null) {
      expect(checks, containsAll(['photo ok', 'contact ok', 'réaction ok', 'point ok', 'sos ok']));
    }
  });
}
