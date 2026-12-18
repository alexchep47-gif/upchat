import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/mesh/proto/messages.dart';
import 'package:upchat/mesh/proto/wire.dart';

/// Fixtures were serialised by the official protobuf bindings
/// (tool/gen_fixtures.py). Decoding them proves wire compatibility;
/// re-encoding to the same bytes proves our encoder matches too.
void main() {
  final fixtures = (jsonDecode(File('test/fixtures/proto_fixtures.json').readAsStringSync()) as Map)
      .map((k, v) => MapEntry(k as String, _hex(v as String)));

  Uint8List fx(String name) => fixtures[name]!;
  String hex(Uint8List b) => b.map((e) => e.toRadixString(16).padLeft(2, '0')).join();

  group('MeshPacket', () {
    test('decodes and re-encodes a text packet byte for byte', () {
      final p = MeshPacket.decode(fx('packet_text'));
      expect(p.from, 0x33445501);
      expect(p.to, broadcastAddr);
      expect(p.channel, 1);
      expect(p.id, 0x9DE36DFA);
      expect(p.rxTime, 1765970000);
      expect(p.rxSnr, -7.25);
      expect(p.hopLimit, 2);
      expect(p.hopStart, 3);
      expect(p.hopsTravelled, 1);
      expect(p.wantAck, isTrue);
      expect(p.priority, 70);
      expect(p.rxRssi, -112);
      expect(p.decoded!.portnum, PortNum.textMessage);
      expect(utf8.decode(p.decoded!.payload), "Salut 👋 l'équipe");
      expect(p.decoded!.replyId, 0xDEADBEEF);
      expect(hex(p.encode()), hex(fx('packet_text')));
    });

    test('ToRadio variants match official encoding', () {
      final p = MeshPacket.decode(fx('packet_text'));
      expect(hex(ToRadio.packet(p).encode()), hex(fx('to_radio_packet')));
      expect(hex(ToRadio.wantConfig(123456789).encode()), hex(fx('to_radio_want_config')));
      expect(hex(ToRadio.heartbeat().encode()), hex(fx('to_radio_heartbeat')));
    });
  });

  group('User / Position / NodeInfo', () {
    test('user round trip', () {
      final u = MeshUser.decode(fx('user'));
      expect(u.id, '!3d82140c');
      expect(u.longName, 'Base Yaoundé');
      expect(u.shortName, 'BY1');
      expect(u.hwModel, 9);
      expect(u.publicKey.length, 32);
      expect(hex(u.encode()), hex(fx('user')));
    });

    test('positions with negative coordinates and altitude', () {
      final p = MeshPosition.decode(fx('position'));
      expect(p.latitude, closeTo(3.8483, 1e-9));
      expect(p.longitude, closeTo(11.502, 1e-9));
      expect(p.altitude, 726);
      expect(p.satsInView, 9);
      expect(p.isValid, isTrue);
      expect(hex(p.encode()), hex(fx('position')));

      final n = MeshPosition.decode(fx('position_negative'));
      expect(n.latitude, closeTo(-33.9, 1e-9));
      expect(n.longitude, closeTo(-70.1, 1e-9));
      expect(n.altitude, -12);
      expect(hex(n.encode()), hex(fx('position_negative')));
    });

    test('zero position is not shown on the map', () {
      expect(MeshPosition(latitudeI: 0, longitudeI: 0).isValid, isFalse);
      expect(MeshPosition().isValid, isFalse);
    });

    test('FromRadio node_info', () {
      final m = FromRadio.decode(fx('from_radio_node_info'));
      expect(m.kind, FromRadioKind.nodeInfo);
      expect(m.id, 7);
      final n = m.nodeInfo!;
      expect(n.num, 0x3D82140C);
      expect(n.user!.longName, 'Base Yaoundé');
      expect(n.snr, 6.5);
      expect(n.lastHeard, 1765970001);
      expect(n.deviceMetrics!.batteryLevel, 87);
      expect(n.deviceMetrics!.voltage, closeTo(4.01, 1e-5));
      expect(n.deviceMetrics!.uptimeSeconds, 3600);
      expect(n.hopsAway, 0);
      expect(n.isFavorite, isTrue);
      expect(hex(n.encode()), hex(_inner(fx('from_radio_node_info'), 4)));
    });
  });

  group('waypoints', () {
    test('decode and re-encode exactly like the official bindings', () {
      final w = Waypoint.decode(fx('waypoint'));
      expect(w.id, 0x1A2B3C4D);
      expect(w.latitude, closeTo(3.8483, 1e-9));
      expect(w.longitude, closeTo(-11.502, 1e-9));
      expect(w.expire, 1766000000);
      expect(w.lockedTo, 0x3D82140C);
      expect(w.name, 'Refuge');
      expect(w.description, 'Point d\'eau à 200 m');
      expect(w.emoji, '🏕');
      expect(hex(w.encode()), hex(fx('waypoint')));
    });

    test('a deletion carries only the id and a past expiry', () {
      final w = Waypoint.decode(fx('waypoint_delete'));
      expect(w.hasPosition, isFalse);
      expect(w.isExpired(DateTime(2026)), isTrue);
      expect(hex(Waypoint(id: 0x1A2B3C4D, expire: 1).encode()), hex(fx('waypoint_delete')));
    });
  });

  group('handshake frames', () {
    test('my_info and config_complete', () {
      final my = FromRadio.decode(fx('from_radio_my_info'));
      expect(my.kind, FromRadioKind.myInfo);
      expect(my.myInfo!.myNodeNum, 0x3D82140C);
      expect(my.myInfo!.nodedbCount, 12);
      expect(my.myInfo!.pioEnv, 'native');
      final done = FromRadio.decode(fx('from_radio_config_complete'));
      expect(done.kind, FromRadioKind.configComplete);
      expect(done.configCompleteId, 123456789);
    });

    test('channel', () {
      final m = FromRadio.decode(fx('from_radio_channel'));
      final ch = m.channel!;
      expect(ch.index, 1);
      expect(ch.role, ChannelRole.secondary);
      expect(ch.settings.name, 'Famille');
      expect(ch.settings.psk.length, 32);
      expect(ch.settings.id, 0x01020304);
      expect(ch.settings.positionPrecision, 13);
      expect(hex(ch.encode()), hex(_inner(fx('from_radio_channel'), 10)));
    });

    test('lora config keeps unknown fields when patched', () {
      final m = FromRadio.decode(fx('from_radio_config_lora'));
      expect(m.config!.section, ConfigSection.lora);
      final lora = m.config!.lora;
      expect(lora.usePreset, isTrue);
      expect(lora.region, 3);
      expect(lora.hopLimit, 3);
      expect(lora.txEnabled, isTrue);
      expect(lora.txPower, 27);

      final patched = lora.patch(region: 1, hopLimit: 5);
      expect(patched.region, 1);
      expect(patched.hopLimit, 5);
      expect(patched.txPower, 27);
      // Fields UpChat does not model (rx boosted gain = 13, ignore list =
      // 103) must survive the edit.
      final numbers = ProtoReader(patched.raw).fields().map((f) => f.number).toList();
      expect(numbers, containsAll(<int>[13, 103]));
    });

    test('queue status', () {
      final q = FromRadio.decode(fx('from_radio_queue_status')).queueStatus!;
      expect(q.res, 0);
      expect(q.free, 15);
      expect(q.meshPacketId, 0x9DE36DFA);
    });
  });

  group('routing and telemetry', () {
    test('ack, nak and empty routing', () {
      expect(Routing.decode(fx('routing_ack')).errorReason, RoutingError.none);
      expect(Routing.decode(fx('routing_nak')).errorReason, RoutingError.maxRetransmit);
      expect(Routing.decode(Uint8List(0)).errorReason, RoutingError.none);
    });

    test('route discovery with packed repeated fields', () {
      final r = RouteDiscovery.decode(fx('route_discovery'));
      expect(r.route, [0x11111111, 0x22222222]);
      expect(r.snrTowards, [24, -8, 12]);
      expect(r.routeBack, [0x33333333]);
      expect(r.snrBack, [-4]);
    });

    test('telemetry', () {
      final d = Telemetry.decode(fx('telemetry_device'));
      expect(d.deviceMetrics!.batteryLevel, 101);
      final e = Telemetry.decode(fx('telemetry_env'));
      expect(e.environmentMetrics!.temperature, 21.5);
      expect(e.environmentMetrics!.relativeHumidity, 48.0);
      expect(e.environmentMetrics!.barometricPressure, 1013.25);
    });
  });

  group('admin messages match official encoding', () {
    test('simple requests', () {
      expect(hex(AdminMessage.beginEditSettings().encode()), hex(fx('admin_begin_edit')));
      expect(hex(AdminMessage.commitEditSettings().encode()), hex(fx('admin_commit_edit')));
      expect(hex(AdminMessage.getChannel(2).encode()), hex(fx('admin_get_channel_2')));
      expect(hex(AdminMessage.getConfig(AdminMessage.configTypeForSection(ConfigSection.lora)).encode()),
          hex(fx('admin_get_config_lora')));
    });

    test('set owner / channel / position / config', () {
      final owner = MeshUser(id: '!3d82140c', longName: 'Alpha', shortName: 'ALF');
      expect(hex(AdminMessage.setOwner(owner).encode()), hex(fx('admin_set_owner')));
      final ch = FromRadio.decode(fx('from_radio_channel')).channel!;
      expect(hex(AdminMessage.setChannel(ch).encode()), hex(fx('admin_set_channel')));
      final pos = MeshPosition(latitudeI: 38483000, longitudeI: 115020000, time: 1765970000);
      expect(hex(AdminMessage.setFixedPosition(pos).encode()), hex(fx('admin_set_fixed_position')));
      final cfg = FromRadio.decode(fx('from_radio_config_lora')).config!;
      expect(hex(AdminMessage.setConfig(cfg).encode()), hex(fx('admin_set_config_lora')));
    });
  });

  group('channel share link', () {
    test('decodes official ChannelSet and round-trips through a URL', () {
      final set = ChannelSet.decode(fx('channel_set'));
      expect(set.settings, hasLength(2));
      expect(set.settings[0].usesDefaultKey, isTrue);
      expect(set.settings[1].name, 'Equipe');
      expect(set.settings[1].psk.length, 16);
      expect(set.loraConfig!.region, 3);
      expect(hex(set.encode()), hex(fx('channel_set')));

      final url = set.toUrl();
      expect(url, startsWith('https://'));
      expect(url, isNot(contains('=')));
      final back = ChannelSet.fromUrl(url);
      expect(hex(back.encode()), hex(fx('channel_set')));
      // Bare fragment and trailing query are accepted too.
      expect(ChannelSet.fromUrl('${url.split('#').last}?add=true').settings, hasLength(2));
    });

    test('rejects garbage', () {
      expect(() => ChannelSet.fromUrl('https://example.com/#'), throwsA(anything));
      expect(() => ChannelSet.fromUrl('%%%'), throwsA(anything));
    });
  });

  group('robustness', () {
    test('truncated frames throw a format error, never crash', () {
      final full = fx('from_radio_node_info');
      for (var i = 1; i < full.length; i++) {
        try {
          FromRadio.decode(Uint8List.sublistView(full, 0, i));
        } on ProtoFormatException {
          // expected for most cut points
        }
      }
    });

    test('unknown fields are skipped', () {
      final w = ProtoWriter()
        ..uint(200, 5)
        ..bytes(201, [1, 2, 3])
        ..optionalUint(7, 42);
      final m = FromRadio.decode(w.toBytes());
      expect(m.kind, FromRadioKind.configComplete);
      expect(m.configCompleteId, 42);
    });

    test('node id helpers', () {
      expect(nodeIdFromNum(0x3D82140C), '!3d82140c');
      expect(nodeNumFromId('!3d82140c'), 0x3D82140C);
      expect(nodeNumFromId('3d82140c'), 0x3D82140C);
      expect(nodeNumFromId('!zz'), isNull);
    });
  });
}

Uint8List _hex(String s) =>
    Uint8List.fromList([for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16)]);

/// Extracts the embedded message stored in [field] of [outer].
Uint8List _inner(Uint8List outer, int field) =>
    ProtoReader(outer).fields().firstWhere((f) => f.number == field).asBytes;
