import 'dart:convert';
import 'dart:typed_data';

/// The MeshCore companion protocol: the frames a phone app exchanges with a
/// MeshCore radio running the companion firmware. Taken from the firmware
/// itself (examples/companion_radio/MyMesh.cpp). Integers are little-endian,
/// strings UTF-8.
///
/// Over Bluetooth one notification or write carries one frame. Over a
/// serial port or TCP, frames to the radio are prefixed with '<' and a
/// 16-bit length, frames from it with '>' ([McStreamFramer]).
abstract final class McCmd {
  static const appStart = 1;
  static const sendTxtMsg = 2;
  static const sendChannelTxtMsg = 3;
  static const getContacts = 4;
  static const getDeviceTime = 5;
  static const setDeviceTime = 6;
  static const sendSelfAdvert = 7;
  static const setAdvertName = 8;
  static const syncNextMessage = 10;
  static const resetPath = 13;
  static const setAdvertLatLon = 14;
  static const removeContact = 15;
  static const getBattAndStorage = 20;
  static const deviceQuery = 22;
  static const getChannel = 31;
  static const setChannel = 32;
  static const setOtherParams = 38;
}

abstract final class McResp {
  static const ok = 0;
  static const err = 1;
  static const contactsStart = 2;
  static const contact = 3;
  static const endOfContacts = 4;
  static const selfInfo = 5;
  static const sent = 6;
  static const contactMsgRecv = 7;
  static const channelMsgRecv = 8;
  static const currTime = 9;
  static const noMoreMessages = 10;
  static const battAndStorage = 12;
  static const deviceInfo = 13;
  static const contactMsgRecvV3 = 16;
  static const channelMsgRecvV3 = 17;
  static const channelInfo = 18;
}

abstract final class McPush {
  static const advert = 0x80;
  static const pathUpdated = 0x81;
  static const sendConfirmed = 0x82;
  static const msgWaiting = 0x83;
  static const newAdvert = 0x8A;
  static const contactDeleted = 0x8F;
  static const contactsFull = 0x90;

  static bool isPush(int code) => code >= 0x80;
}

abstract final class McErr {
  static const unsupportedCmd = 1;
  static const notFound = 2;
  static const tableFull = 3;
  static const badState = 4;
  static const fileIo = 5;
  static const illegalArg = 6;

  static String describe(int code) => switch (code) {
        unsupportedCmd => 'commande non prise en charge par cette radio',
        notFound => 'introuvable',
        tableFull => 'file pleine, réessaie dans un instant',
        badState => 'radio occupée',
        fileIo => 'erreur d’écriture dans la radio',
        illegalArg => 'valeur refusée',
        _ => 'erreur $code',
      };
}

/// Kinds of node a contact can be.
abstract final class McAdvType {
  static const none = 0;
  static const chat = 1;
  static const repeater = 2;
  static const room = 3;
  static const sensor = 4;

  static String label(int t) => switch (t) {
        chat => 'Personne',
        repeater => 'Répéteur',
        room => 'Salon',
        sensor => 'Capteur',
        _ => 'Nœud',
      };
}

/// Text kinds inside a message.
abstract final class McTxtType {
  static const plain = 0;
  static const cliData = 1;
  static const signedPlain = 2;
}

/// Protocol version this app understands (asked in DEVICE_QUERY).
const mcAppProtocolVersion = 3;
const mcPubKeySize = 32;
const mcMaxPathSize = 64;
const mcMaxFrameSize = 176;

/// Key of the built-in public channel, the same on every MeshCore radio.
final mcPublicChannelSecret = base64.decode('izOH6cXN6mrJ5e26oRXNcg==');

String mcHex(List<int> b) => b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

class _Reader {
  _Reader(this.b);
  final Uint8List b;
  int i = 0;
  late final ByteData _d = ByteData.sublistView(b);

  int get remaining => b.length - i;
  void need(int n) {
    if (remaining < n) throw const FormatException('trame MeshCore trop courte');
  }

  int u8() {
    need(1);
    return b[i++];
  }

  int i8() {
    need(1);
    return _d.getInt8(i++);
  }

  int u32() {
    need(4);
    final v = _d.getUint32(i, Endian.little);
    i += 4;
    return v;
  }

  int i32() {
    need(4);
    final v = _d.getInt32(i, Endian.little);
    i += 4;
    return v;
  }

  Uint8List bytes(int n) {
    need(n);
    final v = Uint8List.fromList(b.sublist(i, i + n));
    i += n;
    return v;
  }

  /// A NUL-padded string field of [n] bytes.
  String fixedString(int n) {
    final raw = bytes(n);
    final end = raw.indexOf(0);
    return utf8.decode(end < 0 ? raw : raw.sublist(0, end), allowMalformed: true);
  }

  String rest() {
    final v = utf8.decode(b.sublist(i), allowMalformed: true);
    i = b.length;
    return v;
  }
}

class _Writer {
  final _b = BytesBuilder();
  void u8(int v) => _b.addByte(v & 0xff);
  void u32(int v) => _b.add((ByteData(4)..setUint32(0, v & 0xffffffff, Endian.little)).buffer.asUint8List());
  void i32(int v) => _b.add((ByteData(4)..setInt32(0, v, Endian.little)).buffer.asUint8List());
  void bytes(List<int> v) => _b.add(v);
  void fixedString(String s, int n) {
    final raw = utf8.encode(s);
    final out = Uint8List(n);
    out.setRange(0, raw.length > n - 1 ? n - 1 : raw.length, raw);
    _b.add(out);
  }

  Uint8List done() => _b.toBytes();
}

/// Frames the app sends.
abstract final class McCommands {
  static Uint8List appStart(String appName) => (_Writer()
        ..u8(McCmd.appStart)
        ..bytes(List.filled(7, 0))
        ..bytes(utf8.encode(appName)))
      .done();

  static Uint8List deviceQuery() => Uint8List.fromList([McCmd.deviceQuery, mcAppProtocolVersion]);

  static Uint8List setDeviceTime(DateTime t) => (_Writer()
        ..u8(McCmd.setDeviceTime)
        ..u32(t.millisecondsSinceEpoch ~/ 1000))
      .done();

  static Uint8List getDeviceTime() => Uint8List.fromList([McCmd.getDeviceTime]);

  /// All contacts, or those changed since [since] (unix seconds).
  static Uint8List getContacts({int? since}) {
    final w = _Writer()..u8(McCmd.getContacts);
    if (since != null) w.u32(since);
    return w.done();
  }

  static Uint8List getChannel(int index) => Uint8List.fromList([McCmd.getChannel, index]);

  static Uint8List setChannel(int index, String name, List<int> secret) {
    if (secret.length != 16) throw ArgumentError('une clé de canal fait 16 octets');
    return (_Writer()
          ..u8(McCmd.setChannel)
          ..u8(index)
          ..fixedString(name, 32)
          ..bytes(secret))
        .done();
  }

  static Uint8List syncNextMessage() => Uint8List.fromList([McCmd.syncNextMessage]);

  /// A direct message to the contact whose public key starts with [keyPrefix].
  static Uint8List sendText(List<int> keyPrefix, String text, DateTime at, {int attempt = 0}) => (_Writer()
        ..u8(McCmd.sendTxtMsg)
        ..u8(McTxtType.plain)
        ..u8(attempt)
        ..u32(at.millisecondsSinceEpoch ~/ 1000)
        ..bytes(keyPrefix.sublist(0, 6))
        ..bytes(utf8.encode(text)))
      .done();

  static Uint8List sendChannelText(int channel, String text, DateTime at) => (_Writer()
        ..u8(McCmd.sendChannelTxtMsg)
        ..u8(McTxtType.plain)
        ..u8(channel)
        ..u32(at.millisecondsSinceEpoch ~/ 1000)
        ..bytes(utf8.encode(text)))
      .done();

  /// Announces this radio; [flood] sends it across the whole mesh instead of
  /// only to radios in direct range.
  static Uint8List sendSelfAdvert({bool flood = true}) => Uint8List.fromList([McCmd.sendSelfAdvert, flood ? 1 : 0]);

  static Uint8List setAdvertName(String name) => (_Writer()
        ..u8(McCmd.setAdvertName)
        ..bytes(utf8.encode(name)))
      .done();

  static Uint8List setAdvertLatLon(double lat, double lon) => (_Writer()
        ..u8(McCmd.setAdvertLatLon)
        ..i32((lat * 1e6).round())
        ..i32((lon * 1e6).round())
        ..i32(0))
      .done();

  /// Contact, telemetry and advert options; [advertLocationPolicy] 1 puts
  /// the radio's position in its adverts.
  static Uint8List setOtherParams({
    required int manualAddContacts,
    required int telemetryModes,
    required int advertLocationPolicy,
    required int multiAcks,
  }) =>
      Uint8List.fromList([McCmd.setOtherParams, manualAddContacts, telemetryModes, advertLocationPolicy, multiAcks]);

  static Uint8List removeContact(List<int> publicKey) => (_Writer()
        ..u8(McCmd.removeContact)
        ..bytes(publicKey))
      .done();

  static Uint8List resetPath(List<int> publicKey) => (_Writer()
        ..u8(McCmd.resetPath)
        ..bytes(publicKey))
      .done();

  static Uint8List getBattAndStorage() => Uint8List.fromList([McCmd.getBattAndStorage]);
}

/// SELF_INFO: who the connected radio is.
class McSelfInfo {
  McSelfInfo({
    required this.type,
    required this.txPower,
    required this.maxTxPower,
    required this.publicKey,
    required this.latitude,
    required this.longitude,
    required this.frequencyKhz,
    required this.bandwidthHz,
    required this.spreadingFactor,
    required this.codingRate,
    required this.name,
    this.multiAcks = 0,
    this.advertLocationPolicy = 0,
    this.telemetryModes = 0,
    this.manualAddContacts = 0,
  });

  final int type;
  final int txPower;
  final int maxTxPower;
  final Uint8List publicKey;
  final double latitude;
  final double longitude;
  final int frequencyKhz;
  final int bandwidthHz;
  final int spreadingFactor;
  final int codingRate;
  final String name;
  final int multiAcks;

  /// 0: adverts carry no position; 1: they carry this radio's position.
  final int advertLocationPolicy;
  final int telemetryModes;
  final int manualAddContacts;

  bool get sharesLocation => advertLocationPolicy != 0;

  static McSelfInfo decode(Uint8List f) {
    final r = _Reader(f)..u8();
    final type = r.u8();
    final tx = r.i8();
    final maxTx = r.i8();
    final key = r.bytes(mcPubKeySize);
    final lat = r.i32() / 1e6;
    final lon = r.i32() / 1e6;
    final multiAcks = r.u8();
    final locPolicy = r.u8();
    final telemetry = r.u8();
    final manualAdd = r.u8();
    final freq = r.u32();
    final bw = r.u32();
    final sf = r.u8();
    final cr = r.u8();
    return McSelfInfo(
      type: type,
      txPower: tx,
      maxTxPower: maxTx,
      publicKey: key,
      latitude: lat,
      longitude: lon,
      frequencyKhz: freq,
      bandwidthHz: bw,
      spreadingFactor: sf,
      codingRate: cr,
      name: r.rest(),
      multiAcks: multiAcks,
      advertLocationPolicy: locPolicy,
      telemetryModes: telemetry,
      manualAddContacts: manualAdd,
    );
  }
}

/// DEVICE_INFO: firmware and limits.
class McDeviceInfo {
  McDeviceInfo({
    required this.firmwareCode,
    required this.maxContacts,
    required this.maxChannels,
    required this.buildDate,
    required this.manufacturer,
    required this.firmwareVersion,
  });

  final int firmwareCode;
  final int maxContacts;
  final int maxChannels;
  final String buildDate;
  final String manufacturer;
  final String firmwareVersion;

  static McDeviceInfo decode(Uint8List f) {
    final r = _Reader(f)..u8();
    final code = r.u8();
    if (r.remaining < 2 + 4 + 12) {
      // Before protocol v3: only the firmware code.
      return McDeviceInfo(firmwareCode: code, maxContacts: 0, maxChannels: 1, buildDate: '', manufacturer: '', firmwareVersion: '');
    }
    final contacts = r.u8() * 2;
    final channels = r.u8();
    r.u32(); // BLE pin: never shown
    final date = r.fixedString(12);
    final maker = r.remaining >= 40 ? r.fixedString(40) : '';
    final version = r.remaining >= 20 ? r.fixedString(20) : '';
    return McDeviceInfo(
      firmwareCode: code,
      maxContacts: contacts,
      maxChannels: channels,
      buildDate: date,
      manufacturer: maker,
      firmwareVersion: version,
    );
  }
}

/// A contact known to the radio (another radio heard through its advert).
class McContact {
  McContact({
    required this.publicKey,
    required this.type,
    required this.flags,
    required this.pathLength,
    required this.name,
    required this.lastAdvert,
    required this.latitude,
    required this.longitude,
    required this.lastModified,
  });

  final Uint8List publicKey;
  final int type;
  final int flags;

  /// Hops of the known route, or -1 when unknown (messages then flood).
  final int pathLength;
  final String name;
  final int lastAdvert; // unix seconds, the sender's clock
  final double latitude;
  final double longitude;
  final int lastModified;

  String get id => mcHex(publicKey);
  String get shortId => mcHex(publicKey.sublist(0, 6));
  bool get hasPosition => latitude != 0 || longitude != 0;

  static McContact decode(Uint8List f) {
    final r = _Reader(f)..u8();
    final key = r.bytes(mcPubKeySize);
    final type = r.u8();
    final flags = r.u8();
    final pathLen = r.u8();
    r.bytes(mcMaxPathSize);
    final name = r.fixedString(32);
    final lastAdvert = r.u32();
    final lat = r.remaining >= 8 ? r.i32() / 1e6 : 0.0;
    final lon = r.remaining >= 4 ? r.i32() / 1e6 : 0.0;
    final mod = r.remaining >= 4 ? r.u32() : 0;
    return McContact(
      publicKey: key,
      type: type,
      flags: flags,
      pathLength: pathLen == 0xff ? -1 : pathLen,
      name: name,
      lastAdvert: lastAdvert,
      latitude: lat,
      longitude: lon,
      lastModified: mod,
    );
  }
}

/// CHANNEL_INFO: one channel slot.
class McChannel {
  McChannel({required this.index, required this.name, required this.secret});
  final int index;
  final String name;
  final Uint8List secret;

  /// An unused slot: no name and an all-zero key.
  bool get isEmpty => name.isEmpty && secret.every((b) => b == 0);
  bool get isPublic => _sameBytes(secret, mcPublicChannelSecret);

  static McChannel decode(Uint8List f) {
    final r = _Reader(f)..u8();
    final idx = r.u8();
    final name = r.fixedString(32);
    final secret = r.bytes(16);
    return McChannel(index: idx, name: name, secret: secret);
  }
}

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// A received message, direct or in a channel.
class McReceived {
  McReceived({
    required this.isChannel,
    required this.channel,
    required this.senderPrefix,
    required this.pathLength,
    required this.textType,
    required this.timestamp,
    required this.text,
    this.snr,
  });

  final bool isChannel;
  final int channel;

  /// First 6 bytes of the sender's public key (direct messages only).
  final Uint8List? senderPrefix;

  /// Hops travelled, or -1 when it came over a known direct route.
  final int pathLength;
  final int textType;
  final int timestamp; // unix seconds, sender's clock
  final String text;
  final double? snr;

  /// In a channel the sender's name comes first, as "Name: text".
  (String?, String) get channelSenderAndText {
    final i = text.indexOf(': ');
    if (!isChannel || i <= 0) return (null, text);
    return (text.substring(0, i), text.substring(i + 2));
  }

  static McReceived decode(Uint8List f) {
    final code = f[0];
    final v3 = code == McResp.contactMsgRecvV3 || code == McResp.channelMsgRecvV3;
    final isChannel = code == McResp.channelMsgRecv || code == McResp.channelMsgRecvV3;
    final r = _Reader(f)..u8();
    double? snr;
    if (v3) {
      snr = r.i8() / 4;
      r
        ..u8()
        ..u8();
    }
    Uint8List? prefix;
    var channel = 0;
    if (isChannel) {
      channel = r.u8();
    } else {
      prefix = r.bytes(6);
    }
    final pathLen = r.u8();
    final type = r.u8();
    final ts = r.u32();
    // Signed messages carry 4 more bytes (the author's key prefix).
    if (type == McTxtType.signedPlain) r.bytes(4);
    return McReceived(
      isChannel: isChannel,
      channel: channel,
      senderPrefix: prefix,
      pathLength: pathLen == 0xff ? -1 : pathLen,
      textType: type,
      timestamp: ts,
      text: r.rest(),
      snr: snr,
    );
  }
}

/// SENT: the radio took a direct message.
class McSent {
  McSent({required this.flood, required this.expectedAck, required this.timeoutMs});
  final bool flood;

  /// Code the recipient's confirmation will carry (0: none expected).
  final int expectedAck;
  final int timeoutMs;

  static McSent decode(Uint8List f) {
    final r = _Reader(f)..u8();
    return McSent(flood: r.u8() == 1, expectedAck: r.u32(), timeoutMs: r.u32());
  }
}

/// SEND_CONFIRMED: the recipient confirmed a direct message.
class McConfirmed {
  McConfirmed({required this.ack, required this.roundTripMs});
  final int ack;
  final int roundTripMs;

  static McConfirmed decode(Uint8List f) {
    final r = _Reader(f)..u8();
    return McConfirmed(ack: r.u32(), roundTripMs: r.u32());
  }
}

/// BATT_AND_STORAGE.
class McBattery {
  McBattery({required this.millivolts});
  final int millivolts;

  static McBattery decode(Uint8List f) {
    final r = _Reader(f)..u8();
    final mv = r.remaining >= 2 ? (r.u8() | (r.u8() << 8)) : 0;
    return McBattery(millivolts: mv);
  }
}

/// Splits a byte stream from a serial port or TCP into frames ('>' + LE16
/// length + frame), and frames what the app sends ('<' + LE16 length).
class McStreamFramer {
  final _buf = BytesBuilder(copy: false);
  Uint8List _pending = Uint8List(0);

  static Uint8List wrap(Uint8List frame) {
    final out = Uint8List(frame.length + 3);
    out[0] = 0x3c; // '<'
    out[1] = frame.length & 0xff;
    out[2] = frame.length >> 8;
    out.setRange(3, out.length, frame);
    return out;
  }

  /// Feeds received bytes; returns the whole frames now available.
  List<Uint8List> add(List<int> data) {
    _buf
      ..add(_pending)
      ..add(data);
    var b = _buf.takeBytes();
    final out = <Uint8List>[];
    var i = 0;
    while (true) {
      while (i < b.length && b[i] != 0x3e) {
        i++; // skip bytes outside a frame ('>')
      }
      if (b.length - i < 3) break;
      final len = b[i + 1] | (b[i + 2] << 8);
      if (len == 0 || len > mcMaxFrameSize) {
        i++;
        continue;
      }
      if (b.length - i - 3 < len) break;
      out.add(Uint8List.fromList(b.sublist(i + 3, i + 3 + len)));
      i += 3 + len;
    }
    _pending = Uint8List.fromList(b.sublist(i));
    b = Uint8List(0);
    return out;
  }
}
