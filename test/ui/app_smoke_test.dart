import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/app/storage.dart';
import 'package:upchat/main.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/phone_mesh.dart';
import 'package:upchat/phone_mesh/phone_mesh_controller.dart';

import '../phone_mesh/memory_air.dart';

/// The whole app with its real mesh; only the link between phones is in
/// memory (widget tests have no Bluetooth or network).
void main() {
  late MemoryAir air;
  late PhoneMeshController me;
  late PhoneMesh bruno;

  Future<void> boot(WidgetTester tester) async {
    // The map keeps its tiles in the app's cache folder.
    final cache = Directory.systemTemp.createTempSync('upchat_tiles');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => cache.path,
    );
    // A tall phone: the whole settings page fits.
    tester.view.physicalSize = const Size(900, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      if (!LocalStore.instance.isOpen) {
        LocalStore.memoryOnly = true;
        await LocalStore.instance.init();
      }
      air = MemoryAir();
      final mine = air.node('A', ['B']);
      me = PhoneMeshController(store: LocalStore.instance, ways: (_) => [('ble', mine)]);
      await me.load();
      bruno = PhoneMesh(identity: await MeshIdentity.generate('Bruno'), transport: air.node('B', ['A']));
    });
    await tester.pumpWidget(UpChatApp(phones: me));
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> settleMesh(WidgetTester tester, Future<void> Function() step) async {
    await tester.runAsync(() async {
      await step();
      await air.settle();
    });
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('tabs render while UpChat is off, without any radio', (tester) async {
    await boot(tester);
    expect(find.text('Messages'), findsWidgets);
    expect(find.byKey(const Key('off-banner')), findsOneWidget);
    expect(find.textContaining('adio'), findsNothing);

    await tester.tap(find.byKey(const Key('tab-peers')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('UpChat est éteint'), findsOneWidget);

    await tester.tap(find.byKey(const Key('tab-map')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const Key('map-share')), findsOneWidget);

    await tester.tap(find.byKey(const Key('tab-settings')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const Key('identity-card')), findsOneWidget);
    expect(find.byKey(const Key('way-wifi')), findsOneWidget);
    expect(find.textContaining('adio'), findsNothing);
    await tester.scrollUntilVisible(find.byKey(const Key('relay-toggle')), 200, scrollable: _page);
    expect(find.byKey(const Key('relay-toggle')), findsOneWidget);
  });

  testWidgets('a phone address that is not one is refused', (tester) async {
    await boot(tester);
    await tester.tap(find.byKey(const Key('tab-settings')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.scrollUntilVisible(find.byKey(const Key('address-add')), 200, scrollable: _page);
    await tester.tap(find.byKey(const Key('address-add')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(find.byKey(const Key('address-input')), 'pas une adresse:99:1');
    await tester.tap(find.byKey(const Key('address-save')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Adresse non reconnue.'), findsOneWidget);
    expect(me.addresses, isEmpty);
    // Let the message go away.
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(seconds: 1));

    await tester.tap(find.byKey(const Key('address-add')));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.enterText(find.byKey(const Key('address-input')), '192.168.43.1');
    await tester.tap(find.byKey(const Key('address-save')));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const Key('address-192.168.43.1:47852')), findsOneWidget);
  });

  testWidgets('switched on, a text and a voice message from a nearby phone arrive', (tester) async {
    await boot(tester);
    await settleMesh(tester, () async {
      await me.start();
      await bruno.start();
    });
    expect(me.running, isTrue);
    expect(find.byKey(const Key('off-banner')), findsNothing);

    await settleMesh(tester, () => bruno.send('Salut, tu me reçois ?'));
    final sound = Uint8List.fromList(List.generate(6000, (i) => i % 251));
    await settleMesh(tester, () => bruno.sendVoice(sound, mime: 'audio/mp4', durationMs: 4300));
    expect(me.unread, 2);
    expect(find.textContaining('Message vocal (0:04)'), findsOneWidget);

    await tester.tap(find.byKey(const Key('conv-phones')));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.byKey(const Key('phone-messages')), findsOneWidget);
    expect(find.text('Salut, tu me reçois ?'), findsOneWidget);
    final voice = me.messages.firstWhere((m) => m.voice != null);
    expect(find.byKey(Key('phone-voice-${voice.id}')), findsOneWidget);
    expect(await tester.runAsync(() => me.sound(voice.id)), sound);
    expect(me.unread, 0);
    // Nothing typed: the microphone is offered.
    expect(find.byKey(const Key('phone-record')), findsOneWidget);

    await tester.runAsync(() async {
      await me.stop();
      await bruno.stop();
    });
  });
}

/// The page's own (vertical) scroll view, not the horizontal lists in it.
final _page = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;
