import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:provider/provider.dart';
import 'package:upchat/app/mesh_controller.dart';
import 'package:upchat/app/storage.dart';
import 'package:upchat/app/theme_mode.dart';
import 'package:upchat/phone_mesh/identity.dart';
import 'package:upchat/phone_mesh/phone_mesh.dart';
import 'package:upchat/phone_mesh/phone_mesh_controller.dart';
import 'package:upchat/ui/conversations_screen.dart';
import 'package:upchat/ui/phone_chat_screen.dart';
import 'package:upchat/ui/theme.dart';

import '../test/phone_mesh/memory_air.dart';

/// Screens of the phone-to-phone chat. Three phones in a line
/// (this one — Bruno — Chloé): the mesh, its signatures, relaying and
/// encrypted storage are the real ones; only the Bluetooth radio is replaced
/// by links in memory (the desktop has none). Writes PNGs to $SCREENS_DIR:
///
///   SCREENS_DIR=out xvfb-run flutter test integration_test/phone_screens_test.dart -d linux
void main() {
  final out = Platform.environment['SCREENS_DIR'];
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> loadFonts() async {
    final dir = '${Platform.environment['FLUTTER_ROOT'] ?? '/opt/flutter'}/bin/cache/artifacts/material_fonts';
    final roboto = FontLoader('Roboto');
    for (final w in ['Regular', 'Medium', 'Bold']) {
      roboto.addFont(Future.value(ByteData.sublistView(File('$dir/Roboto-$w.ttf').readAsBytesSync())));
    }
    await roboto.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(Future.value(ByteData.sublistView(File('$dir/MaterialIcons-Regular.otf').readAsBytesSync())));
    await icons.load();
  }

  testWidgets('captures téléphones proches', skip: out == null, (tester) async {
    late PhoneMeshController me;
    late PhoneMesh bruno, chloe;
    late MemoryAir air;
    late MeshController radio;
    await tester.runAsync(() async {
      await loadFonts();
      final dir = await Directory.systemTemp.createTemp('upchat_phones');
      await LocalStore.instance.initForTest(dir.path);
      radio = MeshController(store: LocalStore.instance);
      air = MemoryAir();
      final mine = air.node('A', ['B']);
      me = PhoneMeshController(store: LocalStore.instance, transport: () => mine);
      PhoneMeshController.instance = me;
      await me.load();
      await me.rename('Alex');
      bruno = PhoneMesh(identity: await MeshIdentity.generate('Bruno'), transport: air.node('B', ['A', 'C']));
      chloe = PhoneMesh(identity: await MeshIdentity.generate('Chloé'), transport: air.node('C', ['B']));
    });

    final key = GlobalKey();
    Future<void> show(Widget screen, {ThemeMode mode = ThemeMode.light}) async {
      tester.view.physicalSize = const Size(1179, 2556);
      tester.view.devicePixelRatio = 3;
      tester.view.padding = const FakeViewPadding(top: 162, bottom: 102);
      tester.view.viewPadding = const FakeViewPadding(top: 162, bottom: 102);
      themeMode.value = mode;
      await tester.pumpWidget(RepaintBoundary(
        key: key,
        child: MultiProvider(
          providers: [
            ChangeNotifierProvider<MeshController>.value(value: radio),
            ChangeNotifierProvider<PhoneMeshController>.value(value: me),
          ],
          // A new app each time: no route or sheet left from the last one.
          child: MaterialApp(
            key: UniqueKey(),
            debugShowCheckedModeBanner: false,
            theme: UpTheme.light().copyWith(textTheme: UpTheme.light().textTheme.apply(fontFamily: 'Roboto')),
            darkTheme: UpTheme.dark().copyWith(textTheme: UpTheme.dark().textTheme.apply(fontFamily: 'Roboto')),
            themeMode: mode,
            home: DefaultTextStyle.merge(style: const TextStyle(fontFamily: 'Roboto'), child: screen),
          ),
        ),
      ));
      await settle(tester);
    }

    Future<void> shot(String name) async {
      await settle(tester);
      final boundary = key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 3);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await File('$out/$name.png').create(recursive: true);
        await File('$out/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
      });
    }

    Future<void> mesh(Future<void> Function() step) async {
      await tester.runAsync(() async {
        await step();
        await air.settle();
      });
      await settle(tester);
    }

    // 1. Before switching it on.
    await show(const PhoneChatScreen());
    await shot('phones-1-activer');

    // 2. The conversations list, with the pinned row.
    await mesh(() async {
      await me.start();
      await bruno.start();
      await chloe.start();
    });
    await mesh(() => bruno.send('Salut ! Quelqu’un capte ici ? Plus de réseau mobile depuis le col.'));
    await show(const ConversationsScreen());
    await shot('phones-2-liste');

    // 3. The chat: Bruno is next to me, Chloé two phones away (relayed by Bruno).
    await show(const PhoneChatScreen());
    await tester.enterText(find.byKey(const Key('phone-input')), 'Oui, je te reçois. Je suis au refuge, on t’attend.');
    await settle(tester);
    await tester.runAsync(() async {
      await me.send('Oui, je te reçois. Je suis au refuge, on t’attend.');
      await air.settle();
    });
    await tester.enterText(find.byKey(const Key('phone-input')), '');
    await mesh(() => chloe.send('Je suis 200 m plus bas, j’arrive dans 10 minutes 👍'));
    await mesh(() => bruno.send('Parfait, je vous rejoins.'));
    await shot('phones-3-discussion');

    // 4. Who is around.
    await tester.tap(find.byKey(const Key('phone-peers')));
    await settle(tester);
    await shot('phones-4-a-portee');
    // Close the sheet (tap above it).
    await tester.tapAt(const Offset(200, 120));
    await settle(tester);

    // 5. Dark mode.
    await show(const PhoneChatScreen(), mode: ThemeMode.dark);
    await shot('phones-5-discussion-sombre');

    // 6. Private conversation with Chloé (two phones away): tap her in the list.
    await show(const PhoneChatScreen());
    await tester.tap(find.byKey(const Key('phone-peers')));
    await settle(tester);
    await tester.tap(find.byKey(Key('phone-peer-${chloe.myId}')));
    await settle(tester);
    await mesh(() async {
      await me.sendPrivate(chloe.myId, 'Tu peux prendre la trousse de secours en passant ?');
      await air.settle();
    });
    await mesh(() => chloe.markPrivateRead(me.mesh!.myId));
    await mesh(() async {
      await chloe.sendPrivate(me.mesh!.myId, 'Oui, je l’ai. Code du cadenas : 4821');
      await air.settle();
    });
    await mesh(() => me.sendPrivate(chloe.myId, 'Merci 🙏'));
    await shot('phones-6-prive');

    // 7. The keys, to compare in person.
    await tester.tap(find.byKey(const Key('phone-keys')));
    await settle(tester);
    await shot('phones-7-empreintes');

    // 8. The conversations list with the private conversation.
    await show(const ConversationsScreen(), mode: ThemeMode.light);
    await shot('phones-8-liste-prive');

    expect(chloe.messages.where((m) => m.isPrivate && m.text.startsWith('Tu peux prendre')), hasLength(1));
    expect(bruno.messages.where((m) => m.isPrivate), isEmpty, reason: 'Bruno relaie sans lire');

    expect(me.messages.where((m) => m.nickname == 'Chloé').single.hops, 1, reason: 'relayé par Bruno');
    expect(chloe.messages.where((m) => m.text.startsWith('Oui, je te reçois')).single.hops, 1);

    await tester.runAsync(() async {
      await me.stop();
      await bruno.stop();
      await chloe.stop();
    });
    await tester.pumpWidget(const SizedBox());
  });
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 33));
  }
}
