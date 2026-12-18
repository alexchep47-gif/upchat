import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:upchat/main.dart' as app;
import 'package:upchat/mesh/mesh_client.dart';
import 'package:upchat/mesh/transport/tcp_link.dart';

/// Drives the real Android app on a device/emulator against two real radio
/// firmware nodes (tool/mesh_lab.sh). The app talks to node A through its
/// UI; a second client in this test plays "the other person" on node B.
///
///   flutter test integration_test -d emulator-5554 \
///     --dart-define=MESH_NODE_A=10.0.2.2:4403 --dart-define=MESH_NODE_B=10.0.2.2:4404
const nodeA = String.fromEnvironment('MESH_NODE_A');
const nodeB = String.fromEnvironment('MESH_NODE_B');

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> pumpUntil(WidgetTester tester, Finder f, {Duration timeout = const Duration(seconds: 90), String? what}) async {
    final end = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(end)) {
      await tester.pump();
      if (f.evaluate().isNotEmpty) return;
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    throw TimeoutException('Pas trouvé à temps : ${what ?? f}');
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// Long-presses [bubble] until its action sheet shows [action]: on a small
  /// screen the bubble may first need scrolling into view, and a previous
  /// sheet may still be closing.
  Future<void> openActions(WidgetTester tester, Finder bubble, Key action) async {
    for (var attempt = 0; attempt < 4; attempt++) {
      // Centre it: aligned to the top it would sit under the glass header.
      await Scrollable.ensureVisible(tester.element(bubble), alignment: 0.5);
      await settle(tester);
      // Hold like a finger: on a slow emulator the 0.6 s of tester.longPress
      // can end before the long-press timer fires.
      final finger = await tester.startGesture(tester.getCenter(bubble));
      for (var i = 0; i < 15; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      await finger.up();
      try {
        await pumpUntil(tester, find.byKey(action), timeout: const Duration(seconds: 5));
        await settle(tester);
        return;
      } on TimeoutException {
        await settle(tester);
      }
    }
    // Say what is on screen, to tell a closed sheet from a sheet without
    // that action.
    final texts = find
        .byType(Text)
        .evaluate()
        .map((e) => (e.widget as Text).data)
        .whereType<String>()
        .where((t) => t.trim().isNotEmpty)
        .take(60)
        .join(' | ');
    final sheet = find.byType(BottomSheet).evaluate().length;
    final centre = tester.getCenter(bubble);
    final hit = tester
        .hitTestOnBinding(centre)
        .path
        .map((e) => e.target)
        .whereType<RenderObject>()
        .map((r) => r.debugCreator?.toString().split('←').first.trim() ?? r.runtimeType.toString())
        .take(14)
        .join(' > ');
    debugPrint('Bulle ${tester.getRect(bubble)} écran ${tester.view.physicalSize / tester.view.devicePixelRatio}');
    debugPrint('Touché : $hit');
    throw TimeoutException('Menu de la bulle introuvable (feuilles: $sheet, détails: '
        '${find.byKey(const Key('action-details')).evaluate().length}, bulle: ${bubble.evaluate().length}) — $texts');
  }

  testWidgets('connect over Wi-Fi, exchange messages with another radio', (tester) async {
    expect(nodeA, isNotEmpty, reason: 'MESH_NODE_A manquant');
    expect(nodeB, isNotEmpty, reason: 'MESH_NODE_B manquant');
    final tag = Random().nextInt(1 << 30).toRadixString(36);

    // The other person, on radio B.
    final bob = MeshClient();
    await bob.connect(() => TcpRadioLink.parse(nodeB)).timeout(const Duration(seconds: 90));
    addTearDown(bob.dispose);

    await app.main();
    await settle(tester);

    // 1. Connect the app to radio A through the UI.
    await tester.tap(find.byKey(const Key('tab-radio')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('radio-connect')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('connect-tab-wifi')));
    await settle(tester);
    // The app finds radio A by itself on the emulator network (sweep of
    // 10.0.2.0/24, confirmed with the radio protocol), nothing typed.
    final hostA = TcpRadioLink.parse(nodeA).address;
    final foundA = find.byKey(Key('wifi-radio-$hostA'));
    await pumpUntil(tester, foundA, timeout: const Duration(minutes: 2), what: 'radio A trouvée sur le réseau');
    await tester.ensureVisible(foundA);
    await settle(tester);
    await tester.tap(foundA);
    await pumpUntil(tester, find.byKey(const Key('connection-state-ready')), what: 'radio connectée');
    // Let the connect screen finish sliding away before touching the tab bar.
    await settle(tester);
    final myName = find.byKey(const Key('owner-tile'));
    expect(myName, findsOneWidget);

    // 2. Radio B is listed in the nodes tab (heard over the mesh).
    await tester.tap(find.byKey(const Key('tab-nodes')));
    await pumpUntil(tester, find.byKey(Key('node-${bob.myNodeNum}')), timeout: const Duration(minutes: 3), what: 'nœud B');

    // 3. Send on the primary channel from the UI; B must really receive it.
    await tester.tap(find.byKey(const Key('tab-messages')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('conv-ch:0')));
    await settle(tester);
    final outgoing = 'UpChat e2e $tag aller';
    final bobGot = bob.messages.firstWhere((m) => m.text == outgoing).timeout(const Duration(minutes: 2));
    await tester.enterText(find.byKey(const Key('chat-input')), outgoing);
    await settle(tester);
    final sendButton = tester.widget<IconButton>(find.byKey(const Key('chat-send')));
    expect(sendButton.onPressed, isNotNull, reason: 'bouton Envoyer actif');
    await tester.tap(find.byKey(const Key('chat-send')));
    await settle(tester);
    // The input is cleared and the text now lives in a message bubble.
    await pumpUntil(
      tester,
      find.descendant(of: find.byKey(const Key('chat-list')), matching: find.text(outgoing)),
      what: 'bulle du message envoyé',
    );
    expect(tester.widget<TextField>(find.byKey(const Key('chat-input'))).controller!.text, isEmpty);
    final received = await bobGot;
    expect(received.channel, 0);

    // The bubble leaves the "queued" state once the radio took it.
    await pumpUntil(
      tester,
      find.byWidgetPredicate((w) =>
          w is Icon && (w.key == const Key('status-sent') || w.key == const Key('status-relayed') || w.key == const Key('status-delivered'))),
      what: 'statut envoyé',
    );

    // 4. B answers; the message shows up in the open conversation.
    final incoming = 'UpChat e2e $tag retour';
    await Future<void>.delayed(const Duration(seconds: 3));
    await bob.sendText(incoming);
    await pumpUntil(tester, find.text(incoming), timeout: const Duration(minutes: 2), what: 'réponse de B');
    await settle(tester);

    // 5. React to B's message with a long press: B gets a real reaction
    //    pointing at its message, and the chip shows under the bubble.
    final bobMsg = find.text(incoming);
    final bobReaction = bob.messages
        .firstWhere((m) => m.emoji != 0 && m.from != bob.myNodeNum)
        .timeout(const Duration(minutes: 2));
    await openActions(tester, bobMsg, const Key('react-👍'));
    await tester.tap(find.byKey(const Key('react-👍')));
    await settle(tester);
    final reaction = await bobReaction;
    expect(reaction.text, '👍');
    expect(reaction.isReaction, isTrue);
    await pumpUntil(
      tester,
      find.descendant(of: find.byKey(const Key('chat-list')), matching: find.text('👍')),
      what: 'réaction sous la bulle',
    );

    // 6. Answer B's message by swiping its bubble left (the other way to
    //    reply; the menu was used above): B receives a reply quoting it.
    await Future<void>.delayed(const Duration(seconds: 3));
    await tester.timedDrag(bobMsg, const Offset(-110, 0), const Duration(milliseconds: 500));
    await pumpUntil(tester, find.byKey(const Key('reply-preview')), timeout: const Duration(seconds: 10), what: 'réponse en cours');
    await settle(tester);
    final answer = 'UpChat e2e $tag réponse citée';
    final bobGotAnswer = bob.messages.firstWhere((m) => m.text == answer).timeout(const Duration(minutes: 2));
    await tester.enterText(find.byKey(const Key('chat-input')), answer);
    await settle(tester);
    await tester.tap(find.byKey(const Key('chat-send')));
    await settle(tester);
    final quoted = await bobGotAnswer;
    expect(quoted.replyId, isNot(0));
    expect(quoted.replyId, reaction.replyId, reason: 'la réponse cite le même message que la réaction');
    expect(find.byKey(const Key('reply-preview')), findsNothing);

    // 7. Disconnect cleanly from the UI.
    await tester.tap(find.byKey(const Key('up-back')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('tab-radio')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('radio-disconnect')));
    await pumpUntil(tester, find.byKey(const Key('connection-state-disconnected')), what: 'déconnexion');
  });
}
