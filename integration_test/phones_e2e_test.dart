import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:image/image.dart' as img;
import 'package:upchat/app/calls.dart';
import 'package:upchat/app/sos.dart';
import 'package:upchat/app/voice.dart';
import 'package:upchat/phone_mesh/rich.dart';
import 'package:upchat/platform/safety.dart';
import 'package:upchat/main.dart' as app;
import 'package:upchat/phone_mesh/phone_mesh_controller.dart';

/// Drives the real Android app in the emulator against another phone that
/// runs on the CI machine (test/host/e2e_peer_test.dart), over a real
/// network link: the app is given the other phone's address, as a user
/// does when a network blocks the automatic discovery.
///
///   flutter test integration_test/phones_e2e_test.dart -d emulator-5554 \
///     --dart-define=PEER_ADDRESS=10.0.2.2:47860 --dart-define=VOICE_B64=… --dart-define=VOICE_MS=3000
const peerAddress = String.fromEnvironment('PEER_ADDRESS');
const voiceB64 = String.fromEnvironment('VOICE_B64');
const voiceMs = int.fromEnvironment('VOICE_MS', defaultValue: 3000);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> until(WidgetTester tester, bool Function() ok, String what, {Duration timeout = const Duration(seconds: 90)}) async {
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      await tester.pump();
      if (ok()) return;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    final texts = find
        .byType(Text)
        .evaluate()
        .map((e) => (e.widget as Text).data)
        .whereType<String>()
        .where((t) => t.trim().isNotEmpty)
        .take(40)
        .join(' | ');
    throw TimeoutException('Pas à temps : $what — à l’écran : $texts');
  }

  Future<void> shot(WidgetTester tester, String name, {bool shade = false}) async {
    await settle(tester);
    // tool/e2e_android.sh takes the real screenshot.
    debugPrint('UPCHAT_SHOT ${shade ? 'shade' : 'screen'} $name');
    await Future<void>.delayed(Duration(seconds: shade ? 5 : 2));
    await settle(tester);
  }

  Future<void> tapKey(WidgetTester tester, Key key) async {
    await tester.ensureVisible(find.byKey(key));
    await settle(tester);
    await tester.tap(find.byKey(key));
    await settle(tester);
  }

  testWidgets('deux téléphones sur un réseau : texte, vocal, privé chiffré, notifications', (tester) async {
    expect(peerAddress, isNotEmpty, reason: 'PEER_ADDRESS manquant');
    final tag = DateTime.now().millisecondsSinceEpoch.toRadixString(36);

    await app.main();
    await settle(tester);
    final p = PhoneMeshController.instance!;
    expect(find.byKey(const Key('off-banner')), findsOneWidget);

    // 1. Settings: no Bluetooth on the emulator, the other phone by address.
    await tester.tap(find.byKey(const Key('tab-settings')));
    await settle(tester);
    if (PhoneMeshController.hasBluetooth && p.useBluetooth) {
      await tester.tap(find.descendant(of: find.byKey(const Key('way-bluetooth')), matching: find.byType(Switch)));
      await until(tester, () => !p.useBluetooth, 'Bluetooth désactivé');
    }
    await tapKey(tester, const Key('address-add'));
    await tester.enterText(find.byKey(const Key('address-input')), peerAddress);
    await tester.tap(find.byKey(const Key('address-save')));
    await settle(tester);
    expect(p.addresses, contains(peerAddress));

    // 2. Switch UpChat on, the other phone shows up.
    await tester.scrollUntilVisible(
      find.byKey(const Key('phone-mesh-switch')),
      -300,
      scrollable: find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first,
    );
    await tester.tap(find.byKey(const Key('phone-mesh-switch')));
    await until(tester, () => p.running, 'UpChat actif');
    await until(tester, () => p.peers.isNotEmpty, 'l’autre téléphone trouvé', timeout: const Duration(minutes: 2));
    final bruno = p.peers.first;
    expect(bruno.nickname, 'Bruno');
    expect(bruno.via, 'lan');
    await shot(tester, 'e2e-1-reglages');

    await tester.tap(find.byKey(const Key('tab-peers')));
    await settle(tester);
    expect(find.byKey(Key('phone-peer-${bruno.id}')), findsOneWidget);
    expect(find.textContaining('Wi‑Fi'), findsWidgets);
    await shot(tester, 'e2e-2-proches');

    // 3. His voice message arrives while the room is closed: a notification.
    await tester.tap(find.byKey(const Key('tab-messages')));
    await until(tester, () => p.messages.any((m) => m.voice != null), 'vocal de Bruno reçu');
    await until(tester, () => p.messages.any((m) => m.text == 'Voici un message vocal de Bruno'), 'texte de Bruno');
    expect(p.unread, greaterThanOrEqualTo(2));
    await shot(tester, 'e2e-3-notification', shade: true);

    // 4. The public room: play his voice message, write to him.
    await tester.tap(find.byKey(const Key('conv-phones')));
    await settle(tester);
    final voice = p.messages.firstWhere((m) => m.voice != null);
    expect(voice.voice!.durationMs, voiceMs);
    final sound = await p.sound(voice.id);
    expect(sound, isNotNull);
    expect(sound!.length, voice.voice!.size);
    await tester.tap(find.byKey(Key('phone-play-${voice.id}')));
    await until(
      tester,
      () => VoicePlayer.instance.playing == voice.id || VoicePlayer.instance.error != null,
      'lecture lancée',
      timeout: const Duration(seconds: 10),
    );
    expect(VoicePlayer.instance.error, isNull, reason: 'le son reçu doit se lire');
    await until(
      tester,
      () => VoicePlayer.instance.position > Duration.zero || VoicePlayer.instance.playing == null,
      'son en cours',
      timeout: const Duration(seconds: 10),
    );
    await shot(tester, 'e2e-4-salon-vocal');

    await tester.enterText(find.byKey(const Key('phone-input')), 'ping $tag');
    await settle(tester);
    await tester.tap(find.byKey(const Key('phone-send')));
    await until(tester, () => find.text('Bien reçu : ping $tag').evaluate().isNotEmpty, 'réponse de Bruno');

    // 5. A voice message from this phone (a real AAC recording made on the
    //    CI machine: the emulator has no microphone).
    if (voiceB64.isNotEmpty) {
      final bytes = base64Decode(voiceB64);
      await p.sendVoice(Recording(bytes, 'audio/mp4', voiceMs));
      await until(tester, () => find.text('Vocal reçu : ${bytes.length} octets, audio/mp4').evaluate().isNotEmpty, 'Bruno a reçu mon vocal');
    }
    await shot(tester, 'e2e-5-salon');

    // 6. Private, end-to-end encrypted.
    Navigator.of(tester.element(find.byKey(const Key('phone-messages')))).pop();
    await settle(tester);
    await tester.tap(find.byKey(const Key('tab-peers')));
    await settle(tester);
    await tester.tap(find.byKey(Key('phone-peer-${bruno.id}')));
    await settle(tester);
    await tester.enterText(find.byKey(const Key('phone-input')), 'secret $tag');
    await settle(tester);
    await tester.tap(find.byKey(const Key('phone-send')));
    await until(tester, () => find.text('Privé reçu : secret $tag').evaluate().isNotEmpty, 'réponse privée de Bruno');
    // Encrypted end to end (Noise session, or sealed for him alone): only
    // he could answer it, and the answer comes back private.
    expect(p.thread(bruno.id).where((m) => !m.mine && m.text == 'Privé reçu : secret $tag'), hasLength(1));
    expect(p.messages.where((m) => m.text.contains('secret $tag')), isEmpty, reason: 'jamais dans le salon public');
    await shot(tester, 'e2e-6-prive');

    // 7. Bruno's photo, place and SOS (with its photo) came in.
    await until(tester, () => p.messages.any((m) => m.photo != null && !m.mine), 'photo de Bruno');
    final hisPhoto = p.messages.firstWhere((m) => m.photo != null && !m.mine);
    expect(hisPhoto.text, 'Photo de Bruno');
    expect((await p.media(hisPhoto.id))!.length, hisPhoto.photo!.size);
    await until(tester, () => p.places.any((x) => x.name == 'Source de Bruno'), 'point de Bruno');
    await until(tester, () => p.activeAlerts.any((a) => a.from == bruno.id && a.hasPhoto), 'SOS de Bruno avec photo');
    final hisSos = p.activeAlerts.firstWhere((a) => a.from == bruno.id);
    expect(hisSos.battery, 42);
    expect(hisSos.latitude, closeTo(3.8667, 1e-6));
    await shot(tester, 'e2e-7-sos-notification', shade: true);
    Navigator.of(tester.element(find.byKey(const Key('phone-messages')))).pop();
    await settle(tester);
    expect(find.byKey(const Key('alert-banner')), findsOneWidget);
    await tester.tap(find.byKey(const Key('alert-banner')));
    await settle(tester);
    expect(find.byKey(const Key('alert-photo')), findsOneWidget);
    await shot(tester, 'e2e-8-sos-recu');
    Navigator.of(tester.element(find.byKey(const Key('alert-state')))).pop();
    await settle(tester);

    // 8. My photo, contact and reaction reach him.
    await tester.tap(find.byKey(const Key('tab-messages')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('conv-phones')));
    await settle(tester);
    final jpeg = Uint8List.fromList(img.encodeJpg(img.Image(width: 480, height: 320)..clear(img.ColorRgb8(30, 120, 200)), quality: 80));
    await p.sendPhoto(jpeg, caption: 'Vue du marché $tag');
    await until(tester, () => p.messages.any((m) => m.text.startsWith('Photo reçue : ${jpeg.length} octets')), 'Bruno a reçu ma photo');
    await p.sendContact(const ContactCard(name: 'Dr Essomba', phone: '+237 699 11 22 33'));
    await until(tester, () => p.messages.any((m) => m.text == 'Contact reçu : Dr Essomba +237 699 11 22 33'), 'Bruno a reçu le contact');
    final hisText = p.messages.lastWhere((m) => !m.mine && m.text.startsWith('Bien reçu'));
    await p.react(hisText, '👍');
    await until(tester, () => p.messages.any((m) => m.text == 'Réaction reçue : 👍'), 'Bruno a vu la réaction');
    await settle(tester);
    await shot(tester, 'e2e-9-photo-contact-reaction');

    // 9. A place on the map, shared.
    await p.addPlace(category: 'hospital', name: 'Hôpital $tag', latitude: 3.8650, longitude: 11.5200);
    await until(tester, () => p.messages.any((m) => m.text == 'Point reçu : Hôpital $tag 🏥'), 'Bruno a reçu le point');
    Navigator.of(tester.element(find.byKey(const Key('phone-messages')))).pop();
    await settle(tester);
    await tester.tap(find.byKey(const Key('tab-map')));
    await settle(tester);
    final source = p.places.firstWhere((x) => x.name == 'Source de Bruno');
    expect(find.byKey(Key('map-place-${source.id}')), findsOneWidget);
    expect(find.byKey(Key('map-sos-${hisSos.id}')), findsOneWidget);
    await shot(tester, 'e2e-10-carte');

    // 10. My SOS: real camera and micro of the emulator (granted by the CI
    //     script), Bruno in reach so no SMS.
    final sos = SosController.instance!;
    // Test alert: never on the public Internet topic real users listen to.
    await sos.setInternet(false);
    debugPrint('UPCHAT_GRANT');
    await Future<void>.delayed(const Duration(seconds: 8));
    final mine = await sos.trigger(granted: const {'camera', 'micro'});
    expect(mine, isNotNull);
    await until(tester, () => p.messages.any((m) => m.text.startsWith('SOS reçu : batterie')), 'Bruno a reçu mon SOS');
    // The emulator's virtual back camera takes the photo.
    await until(tester, () => sos.log.any((l) => l.startsWith('Photo ')), 'photo SOS prise', timeout: const Duration(seconds: 60));
    debugPrint('SOS photo : ${sos.log.where((l) => l.startsWith('Photo ')).join(' / ')}');
    expect(sos.log, contains('Photo prise et envoyée.'));
    await until(
      tester,
      () => p.messages.any((m) => m.text.startsWith('Photo SOS reçue') && !m.text.contains(': 0 ')),
      'photo SOS reçue par Bruno',
      timeout: const Duration(seconds: 60),
    );
    // The recorder (the CI emulator runs without sound card: it may refuse).
    await until(
      tester,
      () => sos.log.any(
        (l) => l.startsWith('Enregistrement de') || l.contains('impossible') && l.startsWith('Enregistrement') || l == 'Micro indisponible.',
      ),
      'fin de l’enregistrement SOS',
      timeout: const Duration(seconds: 60),
    );
    final recorded = sos.log.any((l) => l.startsWith('Enregistrement de'));
    debugPrint('SOS enregistrement : ${recorded ? 'envoyé' : 'refusé par l’émulateur'}');
    if (recorded) {
      await until(
        tester,
        () => p.messages.any((m) => m.text.startsWith('Enregistrement SOS reçu')),
        'enregistrement SOS reçu par Bruno',
        timeout: const Duration(seconds: 60),
      );
    }
    expect(sos.log.where((l) => l.contains('SMS')), isEmpty, reason: 'Bruno est à portée : pas de SMS');
    await sos.cancel();
    await until(tester, () => p.messages.any((m) => m.text == 'SOS annulé reçu'), 'annulation reçue');

    // 11. A real WebRTC call on the emulator (two ends in this app: the
    //     media and network stack of Android, without a second device).
    for (final video in [false, true]) {
      late CallSession a, b;
      a = CallSession(
        id: 'x',
        peer: 'b',
        video: video,
        outgoing: true,
        signal: (m) async {
          if (m['t'] == 'offer') {
            await b.accept(m['sdp']! as String);
          } else {
            await b.onSignal(m);
          }
        },
      );
      b = CallSession(id: 'x', peer: 'a', video: video, outgoing: false, signal: (m) async => a.onSignal(m));
      await a.start();
      await until(
        tester,
        () => a.connection == RTCPeerConnectionState.RTCPeerConnectionStateConnected && b.remote != null && a.remote != null,
        'appel ${video ? 'vidéo' : 'vocal'} connecté',
        timeout: const Duration(seconds: 40),
      );
      expect(b.remote!.getAudioTracks(), isNotEmpty);
      if (video) expect(b.remote!.getVideoTracks(), isNotEmpty);
      await a.close();
      await b.close();
    }
    expect(CallController.instance, isNotNull);

    // 12. Locking the screen (device admin set by the CI script).
    expect(await Safety.battery(), isNotNull);

    // 13. Update notification.
    await p.notifier?.showUpdate('99.0.0');
    await shot(tester, 'e2e-11-mise-a-jour', shade: true);

    await p.send('fin');
    await Future<void>.delayed(const Duration(seconds: 3));
    await p.stop();
    if (const bool.fromEnvironment('LOCK_TEST')) {
      expect(await Safety.lockAllowed(), isTrue);
      expect(await sos.lock(), isTrue, reason: 'écran verrouillé');
    }
  });
}
