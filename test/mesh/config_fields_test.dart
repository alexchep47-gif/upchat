import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/mesh/proto/config_fields.dart';
import 'package:upchat/mesh/proto/messages.dart';

/// Settings editing checked against bytes made by the official Python library
/// (tool/gen_fixtures.py).
void main() {
  final fixtures = (jsonDecode(File('test/fixtures/proto_fixtures.json').readAsStringSync()) as Map)
      .map((k, v) => MapEntry(k as String, v as String));
  Uint8List fx(String name) {
    final h = fixtures[name]!;
    return Uint8List.fromList([for (var i = 0; i < h.length; i += 2) int.parse(h.substring(i, i + 2), radix: 16)]);
  }

  String hex(Uint8List b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

  test('module config requests and replies match the official encoding', () {
    expect(hex(AdminMessage.getModuleConfig(0).encode()), fixtures['admin_get_module_mqtt']);
    expect(hex(AdminMessage.getModuleConfig(9).encode()), fixtures['admin_get_module_neighbor']);

    final telemetry = MeshConfig.decode(fx('module_telemetry'))!;
    expect(telemetry.section, 6);
    expect(hex(AdminMessage.setModuleConfig(telemetry).encode()), fixtures['admin_set_module_telemetry']);
    final t = ConfigFields(telemetry.raw);
    expect(t.uint(1), 900);
    expect(t.boolean(3), isTrue);
    expect(t.boolean(10), isTrue);

    final neighbor = AdminResponse.decode(fx('admin_response_module_neighbor')).moduleConfig!;
    expect(neighbor.section, 10);
    final n = ConfigFields(neighbor.raw);
    expect([n.boolean(1), n.uint(2), n.boolean(3)], [true, 14400, true]);

    final mqtt = FromRadio.decode(fx('fromradio_module_mqtt'));
    expect(mqtt.kind, FromRadioKind.moduleConfig);
    expect(mqtt.moduleConfig!.section, 1);
    final m = ConfigFields(mqtt.moduleConfig!.raw);
    expect(m.string(2), 'mqtt.example.org');
    expect(m.boolean(5), isTrue);
    expect(m.has(11), isTrue, reason: 'map report settings (a message) are kept');
  });

  test('unchanged settings come back byte for byte, unknown fields included', () {
    for (final name in ['config_position', 'config_lora_negative_power', 'module_telemetry', 'fromradio_module_mqtt']) {
      final raw = name.startsWith('fromradio')
          ? FromRadio.decode(fx(name)).moduleConfig!.raw
          : MeshConfig.decode(fx(name))!.raw;
      expect(hex(ConfigFields(raw).encode()), hex(raw), reason: name);
    }
  });

  test('edits give exactly the bytes of the official library', () {
    final position = MeshConfig.decode(fx('config_position'))!;
    final f = ConfigFields(position.raw)
      ..setUint(1, 1800) // broadcast interval
      ..setUint(13, 0) // gps_mode DISABLED: proto3 leaves it out
      ..setBool(3, true); // fixed_position: new field, goes in number order
    expect(hex(MeshConfig(2, f.encode()).encode()), fixtures['config_position_edited']);
  });

  test('negative values (transmit power, frequency offset) survive reading and writing', () {
    final lora = MeshConfig.decode(fx('config_lora_negative_power'))!;
    final f = ConfigFields(lora.raw);
    expect(f.int32(10), -3);
    expect(f.float(6), -1.5);
    f
      ..setInt32(10, 5)
      ..setInt32(10, -3)
      ..setFloat(6, 0)
      ..setFloat(6, -1.5);
    expect(hex(f.encode()), hex(lora.raw));
    f.setInt32(10, -0x80000000);
    expect(ConfigFields(f.encode()).int32(10), -0x80000000);
  });

  test('strings, limits and removal', () {
    final f = ConfigFields(Uint8List(0))
      ..setString(2, 'héhé')
      ..setUint(5, 0xFFFFFFFF);
    final again = ConfigFields(f.encode());
    expect(again.string(2), 'héhé');
    expect(again.uint(5), 0xFFFFFFFF);
    again
      ..setString(2, '')
      ..setUint(5, 0);
    expect(again.encode(), isEmpty);
    expect(() => again.setUint(1, -1), throwsRangeError);
    expect(() => again.setInt32(1, 0x80000000), throwsRangeError);
  });
}
