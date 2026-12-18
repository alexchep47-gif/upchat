import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/app/mesh_controller.dart';
import 'package:upchat/main.dart';
import 'package:upchat/platform/network_discovery.dart';
import 'package:upchat/ui/connect_screen.dart';

/// Wi‑Fi search that finds nothing at once (no real network in widget tests).
class _NoRadios extends NetworkRadioFinder {
  @override
  Stream<NetworkRadio> search({Duration mdnsWindow = const Duration(seconds: 4)}) => const Stream.empty();
}

void main() {
  setUp(() => ConnectScreen.finderFactory = _NoRadios.new);
  testWidgets('tabs render while no radio is connected', (tester) async {
    final controller = MeshController();
    await tester.pumpWidget(UpChatApp(controller: controller));
    await tester.pumpAndSettle();

    expect(find.text('Messages'), findsWidgets);
    expect(find.byKey(const Key('connection-banner')), findsOneWidget);

    await tester.tap(find.byKey(const Key('tab-nodes')));
    await tester.pumpAndSettle();
    expect(find.text('Aucun nœud entendu pour l’instant.'), findsOneWidget);

    await tester.tap(find.byKey(const Key('tab-radio')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('connection-state-disconnected')), findsOneWidget);
  });

  testWidgets('Wi-Fi connect form rejects an invalid address', (tester) async {
    final controller = MeshController();
    await tester.pumpWidget(UpChatApp(controller: controller));
    await tester.tap(find.byKey(const Key('tab-radio')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('radio-connect')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('connect-tab-wifi')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('wifi-none')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('tcp-host')), 'pas une adresse:99999');
    await tester.tap(find.byKey(const Key('tcp-connect')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('tcp-error')), findsOneWidget);
  });
}
