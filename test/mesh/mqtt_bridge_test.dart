import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/mesh/mqtt/broker.dart';
import 'package:upchat/mesh/mqtt/mqtt_bridge.dart';
import 'package:upchat/mesh/proto/config_fields.dart';
import 'package:upchat/mesh/proto/messages.dart';
import 'package:upchat/mesh/proto/wire.dart';

/// Expected bytes come from the official protobuf bindings
/// (meshtastic.protobuf.mesh_pb2), so the radio reads what we write.
void main() {
  String hex(Uint8List b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
  Uint8List unhex(String s) =>
      Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

  group('MQTT client proxy messages', () {
    test('ToRadio.mqttProxy matches the official encoding', () {
      final m = MqttProxyMessage(
          topic: 'upchat/2/e/LongFast/!04036593', data: Uint8List.fromList([1, 2, 0, 255]), retained: true);
      expect(hex(ToRadio.mqttProxy(m).encode()),
          '32270a1d7570636861742f322f652f4c6f6e67466173742f2130343033363539331204010200ff2001');
    });

    test('FromRadio field 14 decodes to a proxy message', () {
      final f = FromRadio.decode(unhex('0807721b0a156d73682f322f652f504b492f21616162626363646412020a00'));
      expect(f.kind, FromRadioKind.mqttProxy);
      expect(f.mqttProxy!.topic, 'msh/2/e/PKI/!aabbccdd');
      expect(f.mqttProxy!.data, [0x0a, 0x00]);
      expect(f.mqttProxy!.retained, isFalse);
    });

    test('text payloads (JSON topics) arrive as UTF-8 bytes', () {
      final f = FromRadio.decode(unhex('080872160a0c6d73682f322f6a736f6e2f781a0668c3a96c6c6f'));
      expect(f.kind, FromRadioKind.mqttProxy);
      expect(utf8.decode(f.mqttProxy!.data), 'héllo');
    });

    test('an empty payload is still written', () {
      final m = MqttProxyMessage(topic: 't', data: Uint8List(0));
      final back = MqttProxyMessage.decode(m.encode());
      expect(back.topic, 't');
      expect(back.data, isEmpty);
    });
  });

  group('server address', () {
    test('host alone takes the MQTT default port', () {
      expect(BrokerSettings.parseAddress('mqtt.meshtastic.org'), ('mqtt.meshtastic.org', 1883));
      expect(BrokerSettings.parseAddress('mqtt.meshtastic.org', tls: true), ('mqtt.meshtastic.org', 8883));
    });

    test('host:port is split', () {
      expect(BrokerSettings.parseAddress(' 10.0.2.2:1884 '), ('10.0.2.2', 1884));
    });

    test('a bad port is not taken as one', () {
      expect(BrokerSettings.parseAddress('host:99999'), ('host:99999', 1883));
      expect(BrokerSettings.parseAddress('host:abc'), ('host:abc', 1883));
    });
  });

  group('radio MQTT settings', () {
    test('fields are read where the firmware puts them', () {
      final raw = (ProtoWriter()
            ..boolean(1, true)
            ..string(2, 'broker.local:1884')
            ..string(3, 'u')
            ..string(4, 'p')
            ..boolean(5, true)
            ..boolean(7, false)
            ..string(8, 'upchat')
            ..boolean(9, true))
          .toBytes();
      final s = MqttModuleSettings(ConfigFields(raw));
      expect(s.enabled, isTrue);
      expect(s.address, 'broker.local:1884');
      expect(s.username, 'u');
      expect(s.password, 'p');
      expect(s.encryption, isTrue);
      expect(s.tls, isFalse);
      expect(s.root, 'upchat');
      expect(s.proxyToClient, isTrue);
    });
  });

  group('channel names on the server', () {
    MeshChannel ch(String name) => MeshChannel(index: 0, role: ChannelRole.primary, settings: ChannelSettings(name: name));

    test('a named channel keeps its name', () {
      expect(MqttBridge.channelId(ch('Famille'), null), 'Famille');
    });

    test('the default channel is named after its preset, like the firmware', () {
      expect(MqttBridge.presetNames[0], 'LongFast');
      expect(MqttBridge.presetNames[4], 'MediumFast');
      expect(MqttBridge.channelId(ch(''), null), 'Custom');
      final medium = LoRaConfig((ProtoWriter()
            ..boolean(1, true)
            ..uint(2, 4))
          .toBytes());
      expect(MqttBridge.channelId(ch(''), medium), 'MediumFast');
    });

    test('uplink / downlink switches match the official encoding', () {
      final s = ChannelSettings(name: 'Famille').copyWith(uplinkEnabled: true, downlinkEnabled: true);
      expect(hex(s.encode()), '1a0746616d696c6c6528013001');
      final back = ChannelSettings.decode(s.encode());
      expect(back.uplinkEnabled, isTrue);
      expect(back.downlinkEnabled, isTrue);
    });
  });
}
