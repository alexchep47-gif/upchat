import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:upchat/main.dart' as app;
import 'package:upchat/platform/background.dart';
import 'package:upchat/mesh/mesh_client.dart';
import 'package:upchat/mesh/models.dart';
import 'package:upchat/mesh/state/connection_machine.dart';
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

    // 8. Reconnect in one tap from "Mes radios".
    final saved = find.byKey(Key('saved-radio-network|$hostA'));
    await pumpUntil(tester, saved, what: 'radio A dans « Mes radios »');
    await tester.tap(saved);
    await pumpUntil(tester, find.byKey(const Key('connection-state-ready')), what: 'reconnexion depuis la liste');

    // 9. Closed app: the foreground service keeps the connection; a message
    // sent meanwhile is stored and notified.
    const platform = MethodChannel('upchat/platform');
    Future<Map<Object?, Object?>> background() async =>
        await platform.invokeMethod<Map<Object?, Object?>>('testBackgroundState') ?? const {};
    List<Map<Object?, Object?>> shown(Map<Object?, Object?> s) =>
        [for (final n in (s['notifications'] as List? ?? const [])) n as Map<Object?, Object?>];
    Future<Map<Object?, Object?>> waitBackground(bool Function(Map<Object?, Object?> s) ok, String what) async {
      final end = DateTime.now().add(const Duration(seconds: 60));
      while (DateTime.now().isBefore(end)) {
        final s = await background();
        if (ok(s)) return s;
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      throw TimeoutException('$what — état : ${await background()}');
    }

    // Real Android screenshots for people to look at: the script takes them
    // (the screen, or the notification shade pulled down) when asked.
    // With the window closed Android draws no frames, so a pump would wait
    // forever: just wait then.
    Future<void> androidShot(String name, {bool shade = false, bool windowOpen = true}) async {
      debugPrint('UPCHAT_SHOT ${shade ? 'shade' : 'screen'} $name');
      if (!windowOpen) {
        await Future<void>.delayed(const Duration(seconds: 6));
        return;
      }
      final end = DateTime.now().add(const Duration(seconds: 6));
      while (DateTime.now().isBefore(end)) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    await waitBackground(
      (s) => s['serviceRunning'] == true &&
          shown(s).any((n) => n['channel'] == 'radio_link' && n['foreground'] == true &&
              '${n['title']}'.startsWith('Connectée à')),
      'notification « Connectée à … » du service',
    );
    await androidShot('android-1-notification-connectee', shade: true);

    final mesh = BackgroundKeeper.instance!.mesh;
    await platform.invokeMethod<void>('testCloseWindow');
    final closedBy = DateTime.now().add(const Duration(seconds: 20));
    while (mesh.appInForeground && DateTime.now().isBefore(closedBy)) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    expect(mesh.appInForeground, isFalse, reason: 'fenêtre fermée');
    await Future<void>.delayed(const Duration(seconds: 3));

    final whileClosed = 'Pendant que l’app est fermée $tag';
    await bob.sendText(whileClosed);
    final gotBy = DateTime.now().add(const Duration(minutes: 2));
    final chat = ConversationKey.channel(0);
    while (!mesh.thread(chat).any((m) => m.text == whileClosed) && DateTime.now().isBefore(gotBy)) {
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
    expect(mesh.thread(chat).map((m) => m.text), contains(whileClosed), reason: 'reçu app fermée');
    expect(mesh.state, RadioConnectionState.ready);
    await waitBackground(
      (s) => shown(s).any((n) => n['channel'] == 'mesh_messages' && n['text'] == whileClosed),
      'notification du message reçu app fermée',
    );
    await waitBackground(
      (s) => shown(s).any((n) => n['channel'] == 'radio_link' && '${n['text']}'.contains('non lu')),
      'compte des non-lus dans la notification du service',
    );
    await androidShot('android-2-message-app-fermee', shade: true, windowOpen: false);

    // Back to the app (the script reopens the window when asked).
    final openBy = DateTime.now().add(const Duration(seconds: 60));
    var askedAt = DateTime(0);
    while (!mesh.appInForeground && DateTime.now().isBefore(openBy)) {
      if (DateTime.now().difference(askedAt) > const Duration(seconds: 8)) {
        debugPrint('UPCHAT_REOPEN');
        askedAt = DateTime.now();
      }
      // Android shows the reopened window only after Flutter draws a frame,
      // and in a test frames are drawn when the test pumps.
      await tester.pump(const Duration(milliseconds: 300));
    }
    expect(mesh.appInForeground, isTrue, reason: 'fenêtre rouverte');
    await settle(tester);
    expect(mesh.state, RadioConnectionState.ready, reason: 'toujours connectée, sans reconnexion');
    await androidShot('android-3-app-rouverte');

    // The background section of the radio tab.
    await tester.tap(find.byKey(const Key('tab-radio')));
    await settle(tester);
    // The list is built lazily: scroll until the switch exists.
    // (Resolved once: the button it is found by scrolls out of the tree.)
    final radioList = find.byWidget(tester.widget(
        find.ancestor(of: find.byKey(const Key('radio-disconnect')), matching: find.byType(Scrollable)).first));
    await tester.scrollUntilVisible(find.byKey(const Key('background-toggle')), 200, scrollable: radioList, maxScrolls: 40);
    await settle(tester);
    await androidShot('android-4-arriere-plan');
    // Back to the top (the list may have been rebuilt meanwhile: find it
    // again from the switch, which is on screen now).
    await tester.drag(
        find.ancestor(of: find.byKey(const Key('background-toggle')), matching: find.byType(Scrollable)).first,
        const Offset(0, 4000));
    await settle(tester);

    // 10. Disconnecting removes the service and its notification.
    await tester.tap(find.byKey(const Key('tab-radio')));
    await settle(tester);
    await tester.tap(find.byKey(const Key('radio-disconnect')));
    await pumpUntil(tester, find.byKey(const Key('connection-state-disconnected')), what: 'déconnexion finale');
    await waitBackground(
      (s) => s['serviceRunning'] == false && !shown(s).any((n) => n['channel'] == 'radio_link'),
      'service arrêté après déconnexion',
    );
  });
}
