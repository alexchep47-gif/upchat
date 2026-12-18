import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:upchat/app/mesh_controller.dart';
import 'package:upchat/app/settings_schema.dart';
import 'package:upchat/mesh/proto/config_fields.dart';
import 'package:upchat/mesh/proto/messages.dart';
import 'package:upchat/ui/radio_settings_screen.dart';
import 'package:upchat/ui/theme.dart';

void main() {
  Widget app(MeshController mesh, Widget home) => ChangeNotifierProvider<MeshController>.value(
        value: mesh,
        child: MaterialApp(theme: UpTheme.light(), home: home),
      );

  testWidgets('lists every radio section and module', (tester) async {
    final mesh = MeshController();
    await tester.pumpWidget(app(mesh, const RadioSettingsScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Aucune radio connectée'), findsOneWidget);
    for (final s in [...radioSections, ...moduleSections]) {
      await tester.scrollUntilVisible(find.byKey(Key('settings-${s.key}')), 200, scrollable: find.byType(Scrollable).first);
      expect(find.text(s.title), findsWidgets);
    }
  });

  testWidgets('edits a section without touching unknown settings', (tester) async {
    final mesh = MeshController();
    // Neighbor info as the radio sent it, plus a field number no schema knows.
    final raw = (ConfigFields(Uint8List(0))
          ..setBool(1, true)
          ..setUint(2, 14400)
          ..setString(99, 'futur'))
        .encode();
    mesh.client.moduleConfigs[10] = MeshConfig(10, raw);
    final section = sectionByKey('module-10')!;
    await tester.pumpWidget(app(mesh, SectionSettingsScreen(section: section)));
    await tester.pumpAndSettle();

    expect(find.text('4 h'), findsOneWidget);
    final save = find.byKey(const Key('settings-save'));
    expect(tester.widget<TextButton>(save).onPressed, isNull, reason: 'nothing changed yet');

    // A value too large is refused, a good one is kept.
    await tester.tap(find.byKey(const Key('field-2')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('setting-value')), 'abc');
    await tester.pump();
    expect(find.text('abc'), findsNothing, reason: 'digits only');
    await tester.enterText(find.byKey(const Key('setting-value')), '99999999999');
    await tester.tap(find.byKey(const Key('setting-ok')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Maximum'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('setting-value')), '21600');
    await tester.tap(find.byKey(const Key('setting-ok')));
    await tester.pumpAndSettle();
    expect(find.text('6 h'), findsOneWidget);

    await tester.tap(find.byKey(const Key('field-1')));
    await tester.pumpAndSettle();

    // Changed, but no radio is connected: nothing can be sent.
    expect(tester.widget<TextButton>(save).onPressed, isNull);

    // Leaving asks first.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Abandonner les changements ?'), findsOneWidget);
    await tester.tap(find.text('Continuer'));
    await tester.pumpAndSettle();
    expect(find.text('6 h'), findsOneWidget);
  });

  testWidgets('choices open a sheet and keep the official values', (tester) async {
    final mesh = MeshController();
    mesh.client.configs[6] = MeshConfig(6, (ConfigFields(Uint8List(0))..setUint(7, 3)).encode());
    await tester.pumpWidget(app(mesh, SectionSettingsScreen(section: sectionByKey('config-6')!)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Europe et Afrique (868 MHz)'), findsOneWidget);
    await tester.tap(find.byKey(const Key('field-7')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.byKey(const Key('choice-26')), 200, scrollable: find.byType(Scrollable).last);
    await tester.tap(find.byKey(const Key('choice-26')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Brésil'), findsOneWidget);
  });

  test('validation of typed values', () {
    const text = SettingField(1, FieldKind.text, 'Nom', '', maxBytes: 4);
    expect(validateSettingValue(text, 'abcd'), isNull);
    expect(validateSettingValue(text, 'abcé'), isNotNull, reason: 'é takes two bytes');
    const signed = SettingField(1, FieldKind.signed, 'Puissance', '');
    expect(validateSettingValue(signed, '-3'), isNull);
    expect(validateSettingValue(signed, 'x'), isNotNull);
    const decimal = SettingField(1, FieldKind.decimal, 'Décalage', '');
    expect(validateSettingValue(decimal, '-1,5'), isNull);
  });
}
