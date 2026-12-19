import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/lan_transport.dart';
import 'package:upchat/phone_mesh/phone_mesh.dart';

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
      });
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
  });
}
