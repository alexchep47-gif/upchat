import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/meshcore/protocol.dart';

/// Frame layouts as written by the MeshCore companion firmware
/// (examples/companion_radio/MyMesh.cpp). The live tests check the same
/// against the real firmware; these pin the byte offsets.
void main() {
  Uint8List le32(int v) => (ByteData(4)..setUint32(0, v & 0xffffffff, Endian.little)).buffer.asUint8List();
  Uint8List lei32(int v) => (ByteData(4)..setInt32(0, v, Endian.little)).buffer.asUint8List();
  Uint8List padded(String s, int n) => Uint8List(n)..setRange(0, utf8.encode(s).length, utf8.encode(s));
  final key = Uint8List.fromList(List.generate(32, (i) => i + 1));

  group('commands', () {
    test('APP_START: code, 7 reserved bytes, app name', () {
      expect(McCommands.appStart('UpChat'), [1, 0, 0, 0, 0, 0, 0, 0, ...utf8.encode('UpChat')]);
    });

    test('DEVICE_QUERY asks for protocol 3', () {
      expect(McCommands.deviceQuery(), [22, 3]);
    });

    test('SEND_TXT_MSG: type, attempt, time, 6-byte key prefix, text', () {
      final at = DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000);
      expect(McCommands.sendText(key, 'salut', at, attempt: 2),
          [2, 0, 2, ...le32(1700000000), 1, 2, 3, 4, 5, 6, ...utf8.encode('salut')]);
    });

    test('SEND_CHANNEL_TXT_MSG: type, channel, time, text', () {
      final at = DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000);
      expect(McCommands.sendChannelText(3, 'tous', at), [3, 0, 3, ...le32(1700000000), ...utf8.encode('tous')]);
    });

    test('GET_CONTACTS with and without "since"', () {
      expect(McCommands.getContacts(), [4]);
      expect(McCommands.getContacts(since: 0x01020304), [4, 4, 3, 2, 1]);
    });

    test('SET_ADVERT_LATLON in millionths of a degree, signed', () {
      expect(McCommands.setAdvertLatLon(-4.5, 9.25), [14, ...lei32(-4500000), ...lei32(9250000), ...lei32(0)]);
    });

    test('SET_CHANNEL: index, 32-byte name, 16-byte key', () {
      final f = McCommands.setChannel(1, 'Équipe', List.filled(16, 7));
      expect(f.length, 1 + 1 + 32 + 16);
      expect(f.sublist(0, 2), [32, 1]);
      expect(utf8.decode(f.sublist(2, 2 + utf8.encode('Équipe').length)), 'Équipe');
      expect(f.sublist(34), List.filled(16, 7));
      expect(() => McCommands.setChannel(1, 'x', [1, 2]), throwsArgumentError);
    });

    test('SET_OTHER_PARAMS keeps the order the firmware reads', () {
      expect(McCommands.setOtherParams(manualAddContacts: 1, telemetryModes: 5, advertLocationPolicy: 1, multiAcks: 0),
          [38, 1, 5, 1, 0]);
    });

    test('SEND_SELF_ADVERT flood flag', () {
      expect(McCommands.sendSelfAdvert(), [7, 1]);
      expect(McCommands.sendSelfAdvert(flood: false), [7, 0]);
    });
  });

  group('responses', () {
    test('SELF_INFO', () {
      final f = Uint8List.fromList([
        5, 1, 22, 30, ...key, ...lei32(4051100), ...lei32(-9767900), //
        1, 1, 0x15, 0, ...le32(869525), ...le32(250000), 11, 5, ...utf8.encode('Base Douala'),
      ]);
      final s = McSelfInfo.decode(f);
      expect(s.type, McAdvType.chat);
      expect(s.txPower, 22);
      expect(s.maxTxPower, 30);
      expect(s.publicKey, key);
      expect(s.latitude, closeTo(4.0511, 1e-9));
      expect(s.longitude, closeTo(-9.7679, 1e-9));
      expect(s.multiAcks, 1);
      expect(s.sharesLocation, isTrue);
      expect(s.telemetryModes, 0x15);
      expect(s.frequencyKhz, 869525);
      expect(s.bandwidthHz, 250000);
      expect(s.spreadingFactor, 11);
      expect(s.codingRate, 5);
      expect(s.name, 'Base Douala');
    });

    test('DEVICE_INFO v3 and the short pre-v3 form', () {
      final f = Uint8List.fromList([
        13, 14, 175, 40, ...le32(123456), ...padded('3 Dec 2026', 12), ...padded('Heltec V3', 40), ...padded('v1.19.0', 20),
      ]);
      final d = McDeviceInfo.decode(f);
      expect(d.firmwareCode, 14);
      expect(d.maxContacts, 350);
      expect(d.maxChannels, 40);
      expect(d.buildDate, '3 Dec 2026');
      expect(d.manufacturer, 'Heltec V3');
      expect(d.firmwareVersion, 'v1.19.0');
      expect(McDeviceInfo.decode(Uint8List.fromList([13, 2])).maxChannels, 1);
    });

    test('CONTACT, unknown route', () {
      final f = Uint8List.fromList([
        3, ...key, McAdvType.repeater, 0, 0xff, ...List.filled(64, 0), ...padded('Relais Bonabéri', 32),
        ...le32(1700000123), ...lei32(4000000), ...lei32(9700000), ...le32(1700000200),
      ]);
      final c = McContact.decode(f);
      expect(c.name, 'Relais Bonabéri');
      expect(c.type, McAdvType.repeater);
      expect(c.pathLength, -1);
      expect(c.lastAdvert, 1700000123);
      expect(c.hasPosition, isTrue);
      expect(c.latitude, 4.0);
      expect(c.lastModified, 1700000200);
      expect(c.id, mcHex(key));
      expect(c.shortId, '010203040506');
    });

    test('CHANNEL_INFO: the public channel and an empty slot', () {
      final pub = McChannel.decode(Uint8List.fromList([18, 0, ...padded('Public', 32), ...mcPublicChannelSecret]));
      expect(pub.isPublic, isTrue);
      expect(pub.isEmpty, isFalse);
      final empty = McChannel.decode(Uint8List.fromList([18, 5, ...Uint8List(32), ...Uint8List(16)]));
      expect(empty.isEmpty, isTrue);
    });

    test('direct message V3 with SNR, hops and a signed message', () {
      final f = Uint8List.fromList([16, -26 & 0xff, 0, 0, 1, 2, 3, 4, 5, 6, 2, 0, ...le32(1700000300), ...utf8.encode('ça va ?')]);
      final m = McReceived.decode(f);
      expect(m.isChannel, isFalse);
      expect(m.snr, -6.5);
      expect(m.senderPrefix, [1, 2, 3, 4, 5, 6]);
      expect(m.pathLength, 2);
      expect(m.text, 'ça va ?');
      final signed = McReceived.decode(
          Uint8List.fromList([7, 1, 2, 3, 4, 5, 6, 0xff, 2, ...le32(1), 9, 9, 9, 9, ...utf8.encode('signé')]));
      expect(signed.snr, isNull);
      expect(signed.pathLength, -1);
      expect(signed.text, 'signé');
    });

    test('channel message: sender name is split from the text', () {
      final m = McReceived.decode(Uint8List.fromList([17, 40, 0, 0, 2, 1, 0, ...le32(5), ...utf8.encode('Awa: on arrive')]));
      expect(m.isChannel, isTrue);
      expect(m.channel, 2);
      expect(m.snr, 10);
      expect(m.channelSenderAndText, ('Awa', 'on arrive'));
    });

    test('SENT, SEND_CONFIRMED, BATT_AND_STORAGE', () {
      final s = McSent.decode(Uint8List.fromList([6, 1, ...le32(0xdeadbeef), ...le32(5400)]));
      expect(s.flood, isTrue);
      expect(s.expectedAck, 0xdeadbeef);
      expect(s.timeoutMs, 5400);
      final c = McConfirmed.decode(Uint8List.fromList([0x82, ...le32(0xdeadbeef), ...le32(812)]));
      expect(c.ack, 0xdeadbeef);
      expect(c.roundTripMs, 812);
      expect(McBattery.decode(Uint8List.fromList([12, 0x04, 0x10, ...le32(10), ...le32(100)])).millivolts, 4100);
    });

    test('a truncated frame is a FormatException, not a crash', () {
      expect(() => McContact.decode(Uint8List.fromList([3, 1, 2])), throwsFormatException);
    });
  });

  group('serial / TCP framing', () {
    test('wrap', () {
      expect(McStreamFramer.wrap(Uint8List.fromList([22, 3])), [0x3c, 2, 0, 22, 3]);
    });

    test('split frames across reads, skipping noise', () {
      final fr = McStreamFramer();
      expect(fr.add([0x00, 0x3e, 3, 0, 5]), isEmpty);
      expect(fr.add([1, 2, 0x3e, 1]), [
        [5, 1, 2]
      ]);
      expect(fr.add([0, 0x83]), [
        [0x83]
      ]);
    });
  });
}
