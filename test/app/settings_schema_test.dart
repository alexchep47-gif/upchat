import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/app/settings_schema.dart';

/// test/fixtures/settings_schema.json comes from the official protobufs
/// (see tool/gen_fixtures.py): the French schema must match it exactly.
void main() {
  final official = jsonDecode(File('test/fixtures/settings_schema.json').readAsStringSync()) as Map<String, dynamic>;
  const compatible = {
    FieldKind.toggle: 'bool',
    FieldKind.number: 'uint',
    FieldKind.signed: 'int',
    FieldKind.decimal: 'float',
    FieldKind.text: 'string',
    FieldKind.secret: 'string',
    FieldKind.choice: 'enum',
  };
  // Official sections deliberately left out: session key (no settings) and the
  // touch-screen UI (set from the radio itself).
  const skippedSections = {'config-9', 'config-10'};

  for (final section in [...radioSections, ...moduleSections]) {
    test('${section.title}: every field matches the official definition', () {
      final known = official[section.key] as Map<String, dynamic>?;
      expect(known, isNotNull, reason: '${section.key} absent des protobufs officiels');
      final fields = known!['fields'] as Map<String, dynamic>;
      final seen = <int>{};
      for (final f in section.fields) {
        expect(seen.add(f.number), isTrue, reason: '${section.title} : champ ${f.number} en double');
        final o = fields['${f.number}'] as Map<String, dynamic>?;
        expect(o, isNotNull, reason: '${section.title} : champ ${f.number} inconnu');
        expect(o!['deprecated'], isFalse, reason: '${section.title} : ${o['name']} est obsolète, la radio l’ignore');
        expect(o['kind'], compatible[f.kind], reason: '${section.title} : ${o['name']} n’est pas ${f.kind}');
        if (f.kind == FieldKind.choice) {
          final values = (o['values'] as List).cast<int>().toSet();
          for (final c in f.choices) {
            expect(values, contains(c.value), reason: '${section.title} : ${o['name']} n’a pas la valeur ${c.value}');
          }
        }
        expect(f.label.trim(), isNotEmpty);
      }
    });

    test('${section.title}: no current official setting is forgotten', () {
      final fields = (official[section.key] as Map<String, dynamic>)['fields'] as Map<String, dynamic>;
      final covered = section.fields.map((f) => f.number).toSet();
      final missing = [
        for (final e in fields.entries)
          if (e.value['kind'] != 'other' && e.value['deprecated'] != true && !covered.contains(int.parse(e.key))) e.value['name'],
      ];
      expect(missing, isEmpty, reason: '${section.title} : réglages absents $missing');
    });
  }

  test('every official section is offered, except the two left out on purpose', () {
    final offered = [...radioSections, ...moduleSections].map((s) => s.key).toSet();
    expect(offered.length, radioSections.length + moduleSections.length);
    expect(official.keys.toSet().difference(offered), skippedSections);
  });
}
