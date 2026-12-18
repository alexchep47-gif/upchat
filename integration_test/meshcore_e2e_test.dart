import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:upchat/app/storage.dart';
import 'package:upchat/main.dart' as app;
import 'package:upchat/meshcore/links.dart';
import 'package:upchat/meshcore/meshcore_client.dart';
import 'package:upchat/meshcore/meshcore_controller.dart';
import 'package:upchat/meshcore/protocol.dart';

/// Drives the real Android app against two MeshCore companion radios running
/// the official MeshCore firmware (tool/meshcore_lab.sh). The app finds radio
/// A on the network and talks to it through its UI; a client in this test
/// plays "the other person" on radio B.
///
///   flutter test integration_test/meshcore_e2e_test.dart -d emulator-5554 \
///     --dart-define=MESHCORE_NODE_A=10.0.2.2:5000 --dart-define=MESHCORE_NODE_B=10.0.2.2:5001
const nodeA = String.fromEnvironment('MESHCORE_NODE_A');
const nodeB = String.fromEnvironment('MESHCORE_NODE_B');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpUntil(WidgetTester tester, bool Function() ok,
      {Duration timeout = const Duration(seconds: 90), required String what}) async {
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
    throw TimeoutException('Pas vu à temps : $what — écran : $texts');
  }

  Future<void> pumpFor(WidgetTester tester, Finder f, {Duration timeout = const Duration(seconds: 90), String? what}) =>
      pumpUntil(tester, () => f.evaluate().isNotEmpty, timeout: timeout, what: what ?? '$f');

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> tap(WidgetTester tester, Finder f) async {
    await tester.ensureVisible(f);
    await settle(tester);
    await tester.tap(f);
    await settle(tester);
  }

  // Real Android screenshots, taken by tool/e2e_android.sh when asked.
  Future<void> shot(WidgetTester tester, String name) async {
    debugPrint('UPCHAT_SHOT screen $name');
    final end = DateTime.now().add(const Duration(seconds: 5));
    while (DateTime.now().isBefore(end)) {
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  testWidgets('find a MeshCore radio on the network, chat with another MeshCore radio', (tester) async {
    expect(nodeA, isNotEmpty, reason: 'MESHCORE_NODE_A manquant');
    expect(nodeB, isNotEmpty, reason: 'MESHCORE_NODE_B manquant');
    final tag = Random().nextInt(1 << 30).toRadixString(36);

    if (Platform.isLinux) {
      // A desktop without a keyring (CI, xvfb): plain test storage.
      await LocalStore.instance.initForTest(Directory.systemTemp.createTempSync('upchat-e2e').path);
    }
    await app.main();
    await settle(tester);

    // 1. The app finds radio A by itself (sweep of the emulator network,
    // confirmed with the MeshCore companion protocol) and connects to it.
    await tap(tester, find.byKey(const Key('tab-radio')));
    await tap(tester, find.byKey(const Key('radio-connect')));
    await tap(tester, find.byKey(const Key('connect-tab-wifi')));
    final hostA = MeshCoreTcpLink.parse(nodeA);
    if (hostA.host == '127.0.0.1' || hostA.host == 'localhost') {
      // On a desktop the radios are on this machine, which the search skips:
      // type the address, as a person would.
      await tap(tester, find.byKey(const Key('tcp-meshcore-switch')));
      await tester.enterText(find.byKey(const Key('tcp-host')), nodeA);
      await tap(tester, find.byKey(const Key('tcp-connect')));
    } else {
      final foundA = find.byKey(Key('wifi-meshcore-${hostA.port == MeshCoreTcpLink.defaultPort ? hostA.host : nodeA}'));
      await pumpFor(tester, foundA, timeout: const Duration(minutes: 3), what: 'radio MeshCore A trouvée sur le réseau');
      await shot(tester, 'mc-01-decouverte');
      await tap(tester, foundA);
    }
    final mc = MeshCoreController.instance!;
    await pumpUntil(tester, () => mc.connected, timeout: const Duration(seconds: 60), what: 'radio A connectée');
    await pumpFor(tester, find.byKey(const Key('mc-radio')), what: 'groupe Radio MeshCore');

    // The other person, on radio B. Connected only now: the network search
    // asks every radio it finds who it is, which takes a companion over.
    final bob = MeshCoreClient();
    await bob.connect(MeshCoreTcpLink.parse(nodeB)).timeout(const Duration(seconds: 60));
    addTearDown(bob.dispose);
    await bob.rename('Bravo $tag');
    final bobId = mcHex(bob.self!.publicKey);
    final bobShort = bobId.substring(0, 12);

    // 2. Rename radio A from the app, then announce it until radio B knows it.
    await tap(tester, find.byKey(const Key('mc-radio')));
    await pumpFor(tester, find.byKey(const Key('mc-rename')), what: 'écran de la radio MeshCore');
    await tap(tester, find.byKey(const Key('mc-rename')));
    await tester.enterText(find.byKey(const Key('mc-name-input')), 'Alpha $tag');
    await tap(tester, find.byKey(const Key('mc-dialog-ok')));
    await pumpUntil(tester, () => mc.client.myName == 'Alpha $tag', what: 'nom de la radio A changé');
    final aliceId = mcHex(mc.client.self!.publicKey);
    bool bobKnowsAlice() => bob.contacts[aliceId]?.name == 'Alpha $tag';
    for (var i = 0; i < 8 && !bobKnowsAlice(); i++) {
      await tap(tester, find.byKey(const Key('mc-advertise')));
      await bob.changes.firstWhere((_) => bobKnowsAlice()).timeout(const Duration(seconds: 8), onTimeout: () {});
      if (!bobKnowsAlice()) await bob.refreshContacts();
    }
    expect(bobKnowsAlice(), isTrue, reason: 'la radio B n’a pas entendu l’annonce faite depuis l’app');

    // 3. Radio B announces itself: it shows up in the app's contacts.
    final bobRow = find.byKey(Key('mc-contact-$bobShort'));
    for (var i = 0; i < 8 && (bobRow.evaluate().isEmpty || mc.client.contacts[bobId]?.name != 'Bravo $tag'); i++) {
      await bob.advertise();
      try {
        await pumpUntil(tester, () => mc.client.contacts[bobId]?.name == 'Bravo $tag',
            timeout: const Duration(seconds: 8), what: 'contact B');
      } on TimeoutException {
        await tap(tester, find.byKey(const Key('mc-refresh-contacts')));
      }
      await settle(tester);
    }
    await pumpFor(tester, find.descendant(of: bobRow, matching: find.text('Bravo $tag')), what: 'contact B dans l’app');
    await shot(tester, 'mc-02-radio');

    // 4. A private message from the app, confirmed by radio B.
    await tap(tester, bobRow);
    await pumpFor(tester, find.byKey(const Key('mc-input')), what: 'conversation avec B');
    final text = 'Bonjour MeshCore $tag';
    final received = bob.messages.firstWhere((m) => !m.outgoing && m.text == text).timeout(const Duration(seconds: 90));
    await tester.enterText(find.byKey(const Key('mc-input')), text);
    await tap(tester, find.byKey(const Key('mc-send')));
    final got = await received;
    expect(got.senderName, 'Alpha $tag');
    expect(got.conversation, McMessage.directKey(aliceId));
    final mine = mc.thread(McMessage.directKey(bobId)).lastWhere((m) => m.outgoing && m.text == text);
    final status = find.byKey(Key('mc-status-${mine.localId}'));
    await pumpUntil(
        tester, () => status.evaluate().isNotEmpty && ((status.evaluate().first.widget as Text).data ?? '').contains('reçu'),
        what: 'accusé de réception de la radio B');

    // 5. Radio B answers: the reply appears in the same conversation.
    final reply = 'Bien reçu $tag';
    await bob.sendDirect(bob.contacts[aliceId]!, reply);
    await pumpFor(tester, find.text(reply), what: 'réponse de B dans la conversation');
    await shot(tester, 'mc-03-conversation');

    // 6. The Messages tab lists the conversation; the public channel works too.
    final nav = tester.state<NavigatorState>(find.byType(Navigator).first);
    nav.popUntil((r) => r.isFirst);
    await settle(tester);
    await tap(tester, find.byKey(const Key('tab-messages')));
    final dmTile = find.byKey(Key('mc-conv-${McMessage.directKey(bobId)}'));
    await pumpFor(tester, dmTile, what: 'conversation MeshCore dans Messages');
    final publicTile = find.byKey(Key('mc-conv-${McMessage.channelKey(0)}'));
    await pumpFor(tester, publicTile, what: 'canal public MeshCore dans Messages');
    await shot(tester, 'mc-04-messages');
    await tap(tester, publicTile);
    await pumpFor(tester, find.byKey(const Key('mc-input')), what: 'canal public');
    final channelText = 'Canal public $tag';
    final onChannel = bob.messages.firstWhere((m) => !m.outgoing && m.text == channelText).timeout(const Duration(seconds: 90));
    await tester.enterText(find.byKey(const Key('mc-input')), channelText);
    await tap(tester, find.byKey(const Key('mc-send')));
    final ch = await onChannel;
    expect(ch.conversation, McMessage.channelKey(0));
    expect(ch.senderName, 'Alpha $tag');
    final fromBob = 'Salut le canal $tag';
    await bob.sendChannel(0, fromBob);
    await pumpFor(tester, find.text(fromBob), what: 'message de B sur le canal public');
    await shot(tester, 'mc-05-canal');

    nav.popUntil((r) => r.isFirst);
    await settle(tester);
    await mc.forget();
    await settle(tester);
  }, timeout: const Timeout(Duration(minutes: 12)));
}
