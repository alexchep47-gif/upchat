import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';
import 'package:upchat/app/mesh_controller.dart';
import 'package:upchat/app/settings_schema.dart';
import 'package:upchat/app/storage.dart';
import 'package:upchat/app/theme_mode.dart';
import 'package:upchat/app/update_service.dart';
import 'package:upchat/mesh/mesh_client.dart';
import 'package:upchat/mesh/models.dart';
import 'package:upchat/mesh/proto/messages.dart';
import 'package:upchat/mesh/transport/tcp_link.dart';
import 'package:upchat/platform/network_discovery.dart';
import 'package:upchat/ui/chat_screen.dart';
import 'package:upchat/ui/connect_screen.dart';
import 'package:upchat/ui/home_shell.dart';
import 'package:upchat/ui/find_screen.dart';
import 'package:upchat/ui/map_screen.dart';
import 'package:upchat/ui/node_detail_screen.dart';
import 'package:upchat/ui/waypoint_sheets.dart';
import 'package:upchat/ui/radio_settings_screen.dart';
import 'package:upchat/ui/sos.dart';
import 'package:upchat/ui/theme.dart';
import 'package:upchat/ui/update_row.dart';

/// Renders the real app screens, fed by two REAL radio firmware nodes
/// (tool/mesh_lab.sh): the conversations, messages, nodes and Wi‑Fi search
/// results come from the radios, nothing is invented. Writes PNGs to
/// $SCREENS_DIR for design review. Runs on the desktop engine so blur,
/// shadows and text render exactly as on a phone:
///
///   MESH_NODE_A=127.0.0.1:4403 MESH_NODE_B=127.0.0.1:4404 SCREENS_DIR=out \
///     xvfb-run flutter test integration_test/screens_test.dart -d linux
void main() {
  final a = Platform.environment['MESH_NODE_A'];
  final b = Platform.environment['MESH_NODE_B'];
  final out = Platform.environment['SCREENS_DIR'];
  final skip = (a == null || b == null || out == null) ? 'MESH_NODE_A / MESH_NODE_B / SCREENS_DIR manquants' : null;

  late MeshController app;
  late MeshClient bob;
  late List<NetworkRadio> found;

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

  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    if (skip != null) return;
    await loadFonts();
    appVersion = '2.4.0';
  });

  Future<void> shoot(WidgetTester tester, String name, Widget screen, {ThemeMode mode = ThemeMode.light, bool oled = false, bool night = false}) async {
    tester.view.physicalSize = const Size(1179, 2556); // 393 × 852 pt @3x
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 162, bottom: 102);
    tester.view.viewPadding = const FakeViewPadding(top: 162, bottom: 102);
    themeMode.value = mode;
    UpTokens.oled.value = oled;
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: ChangeNotifierProvider<MeshController>.value(
        value: app,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: UpTheme.light().copyWith(textTheme: UpTheme.light().textTheme.apply(fontFamily: 'Roboto')),
          darkTheme: UpTheme.dark(oled: oled).copyWith(textTheme: UpTheme.dark(oled: oled).textTheme.apply(fontFamily: 'Roboto')),
          themeMode: mode,
          builder: night ? (c, child) => ColorFiltered(colorFilter: UpTokens.nightRedFilter, child: child) : null,
          home: DefaultTextStyle.merge(style: const TextStyle(fontFamily: 'Roboto'), child: screen),
        ),
      ),
    ));
    await _settle(tester);
    await _save(tester, key, '$out/$name.png');
  }

  testWidgets('captures', (tester) async {
    await tester.runAsync(() async {
      // Real Wi‑Fi search on this machine's networks (finds the lab radios).
      // Done first: probing a radio drops the client already connected to it.
      found = await NetworkRadioFinder().search(mdnsWindow: Duration.zero).toList();
      await Future<void>.delayed(const Duration(seconds: 2));
      // Real encrypted storage, as in the app: saved radios, histories.
      final dir = await Directory.systemTemp.createTemp('upchat_screens');
      await LocalStore.instance.initForTest(dir.path);
      app = MeshController(store: LocalStore.instance);
      bob = MeshClient();
      await app.connectNetwork(a!).timeout(const Duration(seconds: 60));
      await bob.connect(() => TcpRadioLink.parse(b!)).timeout(const Duration(seconds: 60));
      // A real conversation on the shared channel, and a private message.
      Future<void> fromBob(String text) async {
        final got = app.client.messages.firstWhere((m) => m.text == text).timeout(const Duration(seconds: 60));
        await bob.sendText(text);
        await got;
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      }

      Future<MeshMessage> fromMe(String text, {MeshMessage? replyTo}) async {
        final got = bob.messages.firstWhere((m) => m.text == text).timeout(const Duration(seconds: 60));
        await app.send(ConversationKey.channel(0), text, replyTo: replyTo);
        final seen = await got;
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        return seen;
      }

      Future<void> bobReacts(MeshMessage target, String emoji) async {
        final got = app.client.messages.firstWhere((m) => m.emoji != 0 && m.text == emoji).timeout(const Duration(seconds: 60));
        await bob.sendText(emoji, replyId: target.packetId, reaction: true);
        await got;
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      }

      Future<void> bobReplies(MeshMessage target, String text) async {
        final got = app.client.messages.firstWhere((m) => m.text == text).timeout(const Duration(seconds: 60));
        await bob.sendText(text, replyId: target.packetId);
        await got;
        await Future<void>.delayed(const Duration(milliseconds: 1500));
      }

      await fromBob('Salut ! Tu me reçois depuis le toit ?');
      final mine = await fromMe('Oui, 5 sur 5. Message passé par la radio LoRa, sans réseau mobile.');
      await bobReacts(mine, '👍');
      await fromBob('Parfait. On se retrouve au marché à 16 h ?');
      final ok = await fromMe('Ça marche, à tout à l’heure.');
      await bobReplies(ok, 'Je laisse la radio allumée sur le toit pour relayer les autres.');
      await bobReacts(ok, '❤️');
      // Wait for delivery states and node info to settle.
      for (var i = 0; i < 20 && app.client.nodes[bob.myNodeNum]?.lastHeardAt == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    });
    ConnectScreen.finderFactory = () => _Found(found);

    await shoot(tester, '01-messages-clair', const HomeShell());
    await shoot(tester, '02-messages-sombre', const HomeShell(), mode: ThemeMode.dark);
    await shoot(tester, '03-discussion-clair', ChatScreen(conversation: ConversationKey.channel(0)));
    await shoot(tester, '04-discussion-sombre', ChatScreen(conversation: ConversationKey.channel(0)), mode: ThemeMode.dark);
    await shoot(tester, '05-discussion-oled', ChatScreen(conversation: ConversationKey.channel(0)), mode: ThemeMode.dark, oled: true);

    // A second radio used before (Bob's), so "Mes radios" lists two.
    final addrB = TcpRadioLink.parse(b!).address;
    await tester.runAsync(() => LocalStore.instance.setSetting('radios', [
          for (final r in app.savedRadios) r.toJson(),
          SavedRadio(
            kind: RadioKind.network,
            address: addrB,
            label: 'Wi‑Fi · $addrB',
            name: bob.myNode?.user?.longName,
            nodeNum: bob.myNodeNum,
            lastUsed: DateTime.now().subtract(const Duration(days: 1)),
          ).toJson(),
        ]));

    // Nodes and radio tabs.
    await shoot(tester, '06-noeuds-clair', const HomeShell());
    await tester.tap(find.byKey(const Key('tab-nodes')));
    await _settle(tester);
    await _save(tester, null, '$out/06-noeuds-clair.png');
    await shoot(tester, '07-radio-clair', const HomeShell());
    await tester.tap(find.byKey(const Key('tab-radio')));
    await _settle(tester);
    await _save(tester, null, '$out/07-radio-clair.png');
    await shoot(tester, '08-radio-sombre', const HomeShell(), mode: ThemeMode.dark);
    await tester.tap(find.byKey(const Key('tab-radio')));
    await _settle(tester);
    await _save(tester, null, '$out/08-radio-sombre.png');

    // Switching radios asks first while one is connected.
    await shoot(tester, '26-changer-de-radio', const HomeShell());
    await tester.tap(find.byKey(const Key('tab-radio')));
    await _settle(tester);
    await tester.ensureVisible(find.byKey(Key('saved-radio-network|$addrB')));
    await _settle(tester);
    await tester.tap(find.byKey(Key('saved-radio-network|$addrB')));
    await _settle(tester);
    await _save(tester, null, '$out/26-changer-de-radio.png');

    await shoot(tester, '09-noeud-detail', NodeDetailScreen(nodeNum: bob.myNodeNum));

    // Every radio setting, read from the real radio during the handshake.
    await shoot(tester, '21-reglages-radio', const RadioSettingsScreen());
    await shoot(tester, '22-reglages-appareil', SectionSettingsScreen(section: sectionByKey('config-1')!), mode: ThemeMode.dark);
    await tester.ensureVisible(find.byKey(const Key('settings-advanced')));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('settings-advanced')));
    await _settle(tester);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -900));
    await _settle(tester);
    await _save(tester, null, '$out/22-reglages-appareil.png');
    await shoot(tester, '23-reglages-telemetrie', SectionSettingsScreen(section: sectionByKey('module-6')!));
    await shoot(tester, '24-choix-region', SectionSettingsScreen(section: sectionByKey('config-6')!));
    await tester.tap(find.byKey(const Key('field-7')));
    await _settle(tester);
    await _save(tester, null, '$out/24-choix-region.png');
    await shoot(tester, '25-valeur', SectionSettingsScreen(section: sectionByKey('module-10')!), mode: ThemeMode.dark);
    await tester.tap(find.byKey(const Key('field-2')));
    await _settle(tester);
    await _save(tester, null, '$out/25-valeur.png');

    // Conversation tools: long press, reply in progress, details, options.
    final chat = ConversationKey.channel(0);
    final bobLast = app.thread(chat).lastWhere((m) => !m.outgoing);
    await shoot(tester, '13-reactions', ChatScreen(conversation: chat));
    await tester.longPress(find.text(bobLast.text));
    await _settle(tester);
    await _save(tester, null, '$out/13-reactions.png');
    await shoot(tester, '14-reponse', ChatScreen(conversation: chat), mode: ThemeMode.dark);
    await tester.longPress(find.text(bobLast.text));
    await _settle(tester);
    await tester.tap(find.byKey(const Key('action-reply')));
    await _settle(tester);
    await tester.enterText(find.byKey(const Key('chat-input')), 'Super, merci !');
    await _settle(tester);
    await _save(tester, null, '$out/14-reponse.png');
    final mineFirst = app.thread(chat).firstWhere((m) => m.outgoing);
    await shoot(tester, '15-details', Builder(builder: (context) {
      WidgetsBinding.instance.addPostFrameCallback((_) => showMessageDetails(context, mineFirst));
      return ChatScreen(conversation: chat);
    }));
    await _settle(tester);
    await _save(tester, null, '$out/15-details.png');
    await tester.runAsync(() => app.setWallpaper(chat, 1));
    await shoot(tester, '16-options', Builder(builder: (context) {
      WidgetsBinding.instance.addPostFrameCallback((_) => showConversationOptions(context, chat));
      return ChatScreen(conversation: chat);
    }), mode: ThemeMode.dark);
    await _settle(tester);
    await _save(tester, null, '$out/16-options.png');
    await tester.runAsync(() => app.setWallpaper(chat, 0));

    // SOS sent by Bob's radio, received as an alert; then the tools.
    await tester.runAsync(() async {
      final got = app.client.messages.firstWhere((m) => m.isAlert).timeout(const Duration(seconds: 60));
      await bob.sendText(MeshController.sosText(bob.myNode?.longName ?? 'Bob', lat: 3.86671, lon: 11.51667));
      await got;
      await Future<void>.delayed(const Duration(milliseconds: 1500));
    });
    await shoot(tester, '27-sos-recu', ChatScreen(conversation: chat));
    await shoot(tester, '28-options-sos', Builder(builder: (context) {
      WidgetsBinding.instance.addPostFrameCallback((_) => showConversationOptions(context, chat));
      return ChatScreen(conversation: chat);
    }));
    await _settle(tester);
    await _save(tester, null, '$out/28-options-sos.png');
    await shoot(tester, '29-sos-confirmer', Builder(builder: (context) {
      WidgetsBinding.instance.addPostFrameCallback((_) => confirmAndSendSos(context, chat));
      return ChatScreen(conversation: chat);
    }), mode: ThemeMode.dark);
    await _settle(tester);
    await _save(tester, null, '$out/29-sos-confirmer.png');
    await tester.tap(find.text('Annuler'));
    await _settle(tester);
    await tester.runAsync(() => app.setCheckIn(chat, 60));
    await shoot(tester, '30-check-in', Builder(builder: (context) {
      WidgetsBinding.instance.addPostFrameCallback((_) => showCheckInPicker(context, chat));
      return ChatScreen(conversation: chat);
    }));
    await _settle(tester);
    await _save(tester, null, '$out/30-check-in.png');
    await tester.runAsync(() => app.setCheckIn(chat, 0));

    // Measurement history of Bob's radio, from its real answers.
    await tester.runAsync(() async {
      for (var i = 0; i < 3; i++) {
        final before = app.client.nodes[bob.myNodeNum]!.history.length;
        final answer = app.client.heard.firstWhere((h) => h.node == bob.myNodeNum && h.port == PortNum.telemetry);
        final retry = Timer.periodic(const Duration(seconds: 20), (_) => app.client.requestTelemetry(bob.myNodeNum));
        try {
          await app.client.requestTelemetry(bob.myNodeNum);
          await answer.timeout(const Duration(seconds: 90));
        } finally {
          retry.cancel();
        }
        if (app.client.nodes[bob.myNodeNum]!.history.length == before) i--;
      }
    });
    await shoot(tester, '31-noeud-graphes', NodeDetailScreen(nodeNum: bob.myNodeNum));
    await tester.scrollUntilVisible(find.byKey(const Key('range-all')), 300, scrollable: find.byType(Scrollable).first);
    await _settle(tester);
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -260));
    await _settle(tester);
    await _save(tester, null, '$out/31-noeud-graphes.png');

    // Red night vision and the compact node list.
    await shoot(tester, '32-vision-nuit', ChatScreen(conversation: chat), mode: ThemeMode.dark, night: true);
    UpTokens.compactList.value = true;
    await shoot(tester, '33-noeuds-compacts', const HomeShell());
    await tester.tap(find.byKey(const Key('tab-nodes')));
    await _settle(tester);
    await _save(tester, null, '$out/33-noeuds-compacts.png');
    UpTokens.compactList.value = false;

    // Map points and fox hunt: real positions and points over the mesh.
    late Waypoint bobPoint;
    await tester.runAsync(() async {
      await app.client.setFixedPosition(3.8480, 11.5021);
      await bob.setFixedPosition(3.8536, 11.5103);
      await Future<void>.delayed(const Duration(seconds: 2));
      final pos = app.client.heard.firstWhere((h) => h.node == bob.myNodeNum && h.port == PortNum.position);
      await app.client.requestPosition(bob.myNodeNum);
      try {
        await pos.timeout(const Duration(seconds: 30));
      } on TimeoutException {
        // The firmware may be in its 3 min quiet time: its broadcasts will do.
      }
      final arrives = app.client.waypointUpdates.firstWhere((w) => w.name == 'Point d’eau');
      bobPoint = await bob.sendWaypoint(Waypoint(
        id: bob.newWaypointId(),
        latitudeI: 38560000,
        longitudeI: 115060000,
        name: 'Point d’eau',
        description: 'Source potable, 50 m après le pont.',
        icon: '💧'.runes.first,
        expire: DateTime.now().add(const Duration(days: 1)).millisecondsSinceEpoch ~/ 1000,
      ));
      await arrives.timeout(const Duration(seconds: 60));
      await app.saveWaypoint(latitude: 3.8450, longitude: 11.4990, name: 'Camp de base', emoji: '🏕', locked: true);
    });
    await shoot(tester, '17-carte-points', const HomeShell());
    await tester.tap(find.byKey(const Key('tab-map')));
    await _settle(tester);
    await _save(tester, null, '$out/17-carte-points.png');
    await shoot(tester, '18-point-fiche', Builder(builder: (context) {
      WidgetsBinding.instance.addPostFrameCallback((_) => showWaypointDetails(context, bobPoint));
      return const MapScreen();
    }));
    await _settle(tester);
    await _save(tester, null, '$out/18-point-fiche.png');
    await shoot(tester, '19-point-nouveau', Builder(builder: (context) {
      WidgetsBinding.instance.addPostFrameCallback((_) => showWaypointEditor(context, at: const LatLng(3.8502, 11.5060)));
      return const MapScreen();
    }), mode: ThemeMode.dark);
    await _settle(tester);
    await tester.enterText(find.byKey(const Key('wp-name')), 'Refuge');
    await tester.tap(find.byKey(const Key('wp-emoji-🏠')));
    await _settle(tester);
    await _save(tester, null, '$out/19-point-nouveau.png');
    await shoot(tester, '20-trouver', FindScreen(nodeNum: bob.myNodeNum));
    await tester.runAsync(() async {
      for (var i = 0; i < 4; i++) {
        final got = app.client.messages.firstWhere((m) => m.text == 'Bip $i').timeout(const Duration(seconds: 60));
        await bob.sendText('Bip $i');
        await got;
        await Future<void>.delayed(const Duration(milliseconds: 1200));
      }
    });
    await _settle(tester);
    await _save(tester, null, '$out/20-trouver.png');
    await tester.runAsync(() async {
      await app.client.removeFixedPosition();
      await bob.removeFixedPosition();
    });

    // Connect screen: Wi‑Fi search results (real), after disconnecting.
    await tester.runAsync(() => app.disconnect());
    await shoot(tester, '10-connexion-wifi', const ConnectScreen());
    await tester.tap(find.byKey(const Key('connect-tab-wifi')));
    await _settle(tester);
    await _save(tester, null, '$out/10-connexion-wifi.png');
    await shoot(tester, '11-connexion-bluetooth-sombre', const ConnectScreen(), mode: ThemeMode.dark);

    // Update sheet with the real latest release (installed version set
    // older on purpose so the sheet shows).
    UpdateInfo? release;
    await tester.runAsync(() async {
      HttpOverrides.global = null;
      release = await UpdateService(platform: () async => {'version': '1.9.0', 'abis': <String>['arm64-v8a']}).check();
    });
    if (release != null) {
      await shoot(tester, '12-mise-a-jour', Builder(builder: (context) {
        WidgetsBinding.instance.addPostFrameCallback((_) => showUpdateSheet(context, release!));
        return const HomeShell();
      }));
      await _settle(tester);
      await _save(tester, null, '$out/12-mise-a-jour.png');
    }

    await tester.runAsync(() async {
      await bob.dispose();
      await app.client.dispose();
    });
  }, skip: skip != null, timeout: const Timeout(Duration(minutes: 14)));
}

class _Found extends NetworkRadioFinder {
  _Found(this.list);
  final List<NetworkRadio> list;

  @override
  Stream<NetworkRadio> search({Duration mdnsWindow = const Duration(seconds: 4)}) => Stream.fromIterable(list);
}

/// Lets animations finish (frame by frame, like a real screen).
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.pump(const Duration(milliseconds: 33));
  }
}

Future<void> _save(WidgetTester tester, GlobalKey? key, String path) async {
  final boundary = key != null
      ? key.currentContext!.findRenderObject()! as RenderRepaintBoundary
      : tester.renderObject<RenderRepaintBoundary>(find.byType(RepaintBoundary).first);
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 3);
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    await File(path).create(recursive: true);
    await File(path).writeAsBytes(bytes!.buffer.asUint8List());
  });
}
