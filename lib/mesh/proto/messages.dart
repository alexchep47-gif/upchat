import 'dart:convert';
import 'dart:typed_data';

import 'wire.dart';

/// Message types of the open mesh-radio client API (protobuf), hand-written
/// for the subset UpChat uses. Field numbers follow the public protocol so
/// UpChat talks to any compatible LoRa radio firmware.

class PortNum {
  static const int unknown = 0;
  static const int textMessage = 1;
  static const int position = 3;
  static const int nodeInfo = 4;
  static const int routing = 5;
  static const int admin = 6;
  static const int waypoint = 8;
  static const int telemetry = 67;
  static const int traceroute = 70;
  static const int neighborInfo = 71;
}

/// Destination address meaning "everyone on the channel".
const int broadcastAddr = 0xFFFFFFFF;

String nodeIdFromNum(int num) =>
    '!${num.toUnsigned(32).toRadixString(16).padLeft(8, '0')}';

int? nodeNumFromId(String id) {
  final s = id.startsWith('!') ? id.substring(1) : id;
  if (s.isEmpty || s.length > 8) return null;
  return int.tryParse(s, radix: 16);
}

// ---------------------------------------------------------------------------
// Generic helpers

/// Rewrites an encoded message, replacing the given field numbers.
/// Fields not mentioned are preserved byte-for-byte, so editing one setting
/// never resets settings the app does not know about.
Uint8List patchMessage(
  Uint8List original,
  Set<int> replacedFields,
  void Function(ProtoWriter w) writeNew,
) {
  final out = BytesBuilder(copy: false);
  final w = ProtoWriter();
  for (final f in ProtoReader(original).fields()) {
    if (replacedFields.contains(f.number)) continue;
    final single = ProtoWriter();
    switch (f.wireType) {
      case WireType.varint:
        single.optionalUint(f.number, f.asInt);
      case WireType.fixed32:
        single.fixed32(f.number, f.asUint32, always: true);
      case WireType.lengthDelimited:
        single.bytes(f.number, f.asBytes, always: true);
      default:
        continue; // fixed64 is not used by the radio API
    }
    out.add(single.toBytes());
  }
  writeNew(w);
  out.add(w.toBytes());
  return out.toBytes();
}

// ---------------------------------------------------------------------------
// Data / MeshPacket

class DataPayload {
  DataPayload({
    required this.portnum,
    Uint8List? payload,
    this.wantResponse = false,
    this.dest = 0,
    this.source = 0,
    this.requestId = 0,
    this.replyId = 0,
    this.emoji = 0,
  }) : payload = payload ?? Uint8List(0);

  final int portnum;
  final Uint8List payload;
  final bool wantResponse;
  final int dest;
  final int source;
  final int requestId;
  final int replyId;
  final int emoji;

  Uint8List encode() {
    final w = ProtoWriter()
      ..uint(1, portnum)
      ..bytes(2, payload)
      ..boolean(3, wantResponse)
      ..fixed32(4, dest)
      ..fixed32(5, source)
      ..fixed32(6, requestId)
      ..fixed32(7, replyId)
      ..fixed32(8, emoji);
    return w.toBytes();
  }

  static DataPayload decode(Uint8List data) {
    var portnum = 0;
    var payload = Uint8List(0);
    var wantResponse = false;
    var dest = 0, source = 0, requestId = 0, replyId = 0, emoji = 0;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          portnum = f.asInt;
        case 2:
          payload = f.asBytes;
        case 3:
          wantResponse = f.asBool;
        case 4:
          dest = f.asUint32;
        case 5:
          source = f.asUint32;
        case 6:
          requestId = f.asUint32;
        case 7:
          replyId = f.asUint32;
        case 8:
          emoji = f.asUint32;
      }
    }
    return DataPayload(
      portnum: portnum,
      payload: payload,
      wantResponse: wantResponse,
      dest: dest,
      source: source,
      requestId: requestId,
      replyId: replyId,
      emoji: emoji,
    );
  }
}

class MeshPacket {
  MeshPacket({
    this.from = 0,
    this.to = broadcastAddr,
    this.channel = 0,
    this.decoded,
    this.encrypted,
    this.id = 0,
    this.rxTime = 0,
    this.rxSnr = 0,
    this.hopLimit = 0,
    this.wantAck = false,
    this.priority = 0,
    this.rxRssi = 0,
    this.viaMqtt = false,
    this.hopStart = 0,
    this.pkiEncrypted = false,
    this.relayNode = 0,
  });

  final int from;
  final int to;
  final int channel;
  final DataPayload? decoded;
  final Uint8List? encrypted;
  final int id;
  final int rxTime;
  final double rxSnr;
  final int hopLimit;
  final bool wantAck;
  final int priority;
  final int rxRssi;
  final bool viaMqtt;
  final int hopStart;
  final bool pkiEncrypted;
  final int relayNode;

  /// Number of hops the packet travelled, when the firmware reports it.
  int? get hopsTravelled =>
      hopStart > 0 && hopStart >= hopLimit ? hopStart - hopLimit : null;

  Uint8List encode() {
    final w = ProtoWriter()
      ..fixed32(1, from)
      ..fixed32(2, to)
      ..uint(3, channel);
    if (decoded != null) w.message(4, decoded!.encode());
    if (encrypted != null) w.bytes(5, encrypted);
    w
      ..fixed32(6, id)
      ..fixed32(7, rxTime)
      ..float32(8, rxSnr)
      ..uint(9, hopLimit)
      ..boolean(10, wantAck)
      ..uint(11, priority)
      ..int32(12, rxRssi)
      ..boolean(14, viaMqtt)
      ..uint(15, hopStart)
      ..boolean(17, pkiEncrypted)
      ..uint(19, relayNode);
    return w.toBytes();
  }

  static MeshPacket decode(Uint8List data) {
    var from = 0, to = 0, channel = 0, id = 0, rxTime = 0;
    var hopLimit = 0, priority = 0, rxRssi = 0, hopStart = 0, relayNode = 0;
    var rxSnr = 0.0;
    var wantAck = false, viaMqtt = false, pki = false;
    DataPayload? decoded;
    Uint8List? encrypted;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          from = f.asUint32;
        case 2:
          to = f.asUint32;
        case 3:
          channel = f.asInt;
        case 4:
          decoded = DataPayload.decode(f.asBytes);
        case 5:
          encrypted = f.asBytes;
        case 6:
          id = f.asUint32;
        case 7:
          rxTime = f.asUint32;
        case 8:
          rxSnr = f.asFloat;
        case 9:
          hopLimit = f.asInt;
        case 10:
          wantAck = f.asBool;
        case 11:
          priority = f.asInt;
        case 12:
          rxRssi = f.asInt32;
        case 14:
          viaMqtt = f.asBool;
        case 15:
          hopStart = f.asInt;
        case 17:
          pki = f.asBool;
        case 19:
          relayNode = f.asInt;
      }
    }
    return MeshPacket(
      from: from,
      to: to,
      channel: channel,
      decoded: decoded,
      encrypted: encrypted,
      id: id,
      rxTime: rxTime,
      rxSnr: rxSnr,
      hopLimit: hopLimit,
      wantAck: wantAck,
      priority: priority,
      rxRssi: rxRssi,
      viaMqtt: viaMqtt,
      hopStart: hopStart,
      pkiEncrypted: pki,
      relayNode: relayNode,
    );
  }
}

class PacketPriority {
  static const int reliable = 70;
}

// ---------------------------------------------------------------------------
// User / Position / Node info

class MeshUser {
  MeshUser({
    this.id = '',
    this.longName = '',
    this.shortName = '',
    Uint8List? macaddr,
    this.hwModel = 0,
    this.isLicensed = false,
    this.role = 0,
    Uint8List? publicKey,
    this.isUnmessagable = false,
  })  : macaddr = macaddr ?? Uint8List(0),
        publicKey = publicKey ?? Uint8List(0);

  final String id;
  final String longName;
  final String shortName;
  final Uint8List macaddr;
  final int hwModel;
  final bool isLicensed;
  final int role;
  final Uint8List publicKey;
  final bool isUnmessagable;

  MeshUser copyWith({String? longName, String? shortName}) => MeshUser(
        id: id,
        longName: longName ?? this.longName,
        shortName: shortName ?? this.shortName,
        macaddr: macaddr,
        hwModel: hwModel,
        isLicensed: isLicensed,
        role: role,
        publicKey: publicKey,
        isUnmessagable: isUnmessagable,
      );

  Uint8List encode() {
    final w = ProtoWriter()
      ..string(1, id)
      ..string(2, longName)
      ..string(3, shortName)
      ..bytes(4, macaddr)
      ..uint(5, hwModel)
      ..boolean(6, isLicensed)
      ..uint(7, role)
      ..bytes(8, publicKey)
      ..boolean(9, isUnmessagable);
    return w.toBytes();
  }

  static MeshUser decode(Uint8List data) {
    var id = '', longName = '', shortName = '';
    var mac = Uint8List(0), pk = Uint8List(0);
    var hw = 0, role = 0;
    var licensed = false, unmessagable = false;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          id = f.asString;
        case 2:
          longName = f.asString;
        case 3:
          shortName = f.asString;
        case 4:
          mac = f.asBytes;
        case 5:
          hw = f.asInt;
        case 6:
          licensed = f.asBool;
        case 7:
          role = f.asInt;
        case 8:
          pk = f.asBytes;
        case 9:
          unmessagable = f.asBool;
      }
    }
    return MeshUser(
      id: id,
      longName: longName,
      shortName: shortName,
      macaddr: mac,
      hwModel: hw,
      isLicensed: licensed,
      role: role,
      publicKey: pk,
      isUnmessagable: unmessagable,
    );
  }
}

class MeshPosition {
  MeshPosition({
    this.latitudeI,
    this.longitudeI,
    this.altitude,
    this.time = 0,
    this.satsInView = 0,
    this.precisionBits = 0,
    this.groundSpeed,
  });

  final int? latitudeI;
  final int? longitudeI;
  final int? altitude;
  final int time;
  final int satsInView;
  final int precisionBits;

  /// How far the real spot may be from this one, in metres, when the sender
  /// shared a rounded position (precision bits 1–31); null when exact or
  /// unknown. The firmware snaps to a grid of 2^(32 − bits) × 1e-7 degrees.
  double? get uncertaintyMeters {
    if (precisionBits <= 0 || precisionBits >= 32) return null;
    final cellDegrees = (1 << (32 - precisionBits)) * 1e-7;
    return cellDegrees * 111320 / 2;
  }
  final int? groundSpeed;

  double? get latitude => latitudeI == null ? null : latitudeI! * 1e-7;
  double? get longitude => longitudeI == null ? null : longitudeI! * 1e-7;

  /// A position is usable on a map only if both coordinates are set and
  /// not the (0,0) placeholder sent by radios without a GPS fix.
  bool get isValid =>
      latitudeI != null &&
      longitudeI != null &&
      !(latitudeI == 0 && longitudeI == 0) &&
      latitude!.abs() <= 90 &&
      longitude!.abs() <= 180;

  static MeshPosition fromDegrees(double lat, double lon, {int? altitude, int? time}) =>
      MeshPosition(
        latitudeI: (lat * 1e7).round(),
        longitudeI: (lon * 1e7).round(),
        altitude: altitude,
        time: time ?? 0,
      );

  Uint8List encode() {
    final w = ProtoWriter();
    if (latitudeI != null) w.sfixed32(1, latitudeI, always: true);
    if (longitudeI != null) w.sfixed32(2, longitudeI, always: true);
    if (altitude != null) w.optionalUint(3, altitude! < 0 ? altitude!.toUnsigned(64) : altitude);
    w.fixed32(4, time);
    if (groundSpeed != null) w.optionalUint(15, groundSpeed);
    w
      ..uint(19, satsInView)
      ..uint(23, precisionBits);
    return w.toBytes();
  }

  static MeshPosition decode(Uint8List data) {
    int? lat, lon, alt, speed;
    var time = 0, sats = 0, precision = 0;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          lat = f.asSfixed32;
        case 2:
          lon = f.asSfixed32;
        case 3:
          alt = f.asInt32;
        case 4:
          time = f.asUint32;
        case 15:
          speed = f.asInt;
        case 19:
          sats = f.asInt;
        case 23:
          precision = f.asInt;
      }
    }
    return MeshPosition(
      latitudeI: lat,
      longitudeI: lon,
      altitude: alt,
      time: time,
      satsInView: sats,
      precisionBits: precision,
      groundSpeed: speed,
    );
  }
}

class DeviceMetrics {
  DeviceMetrics({
    this.batteryLevel,
    this.voltage,
    this.channelUtilization,
    this.airUtilTx,
    this.uptimeSeconds,
  });

  final int? batteryLevel;
  final double? voltage;
  final double? channelUtilization;
  final double? airUtilTx;
  final int? uptimeSeconds;

  Uint8List encode() {
    final w = ProtoWriter()
      ..optionalUint(1, batteryLevel)
      ..optionalFloat(2, voltage)
      ..optionalFloat(3, channelUtilization)
      ..optionalFloat(4, airUtilTx)
      ..optionalUint(5, uptimeSeconds);
    return w.toBytes();
  }

  static DeviceMetrics decode(Uint8List data) {
    int? battery, uptime;
    double? voltage, chUtil, airUtil;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          battery = f.asInt;
        case 2:
          voltage = f.asFloat;
        case 3:
          chUtil = f.asFloat;
        case 4:
          airUtil = f.asFloat;
        case 5:
          uptime = f.asInt;
      }
    }
    return DeviceMetrics(
      batteryLevel: battery,
      voltage: voltage,
      channelUtilization: chUtil,
      airUtilTx: airUtil,
      uptimeSeconds: uptime,
    );
  }
}

class EnvironmentMetrics {
  EnvironmentMetrics({this.temperature, this.relativeHumidity, this.barometricPressure});
  final double? temperature;
  final double? relativeHumidity;
  final double? barometricPressure;

  static EnvironmentMetrics decode(Uint8List data) {
    double? t, h, p;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          t = f.asFloat;
        case 2:
          h = f.asFloat;
        case 3:
          p = f.asFloat;
      }
    }
    return EnvironmentMetrics(temperature: t, relativeHumidity: h, barometricPressure: p);
  }
}

class Telemetry {
  Telemetry({this.time = 0, this.deviceMetrics, this.environmentMetrics});
  final int time;
  final DeviceMetrics? deviceMetrics;
  final EnvironmentMetrics? environmentMetrics;

  Uint8List encode() {
    final w = ProtoWriter()..fixed32(1, time);
    if (deviceMetrics != null) w.message(2, deviceMetrics!.encode());
    return w.toBytes();
  }

  static Telemetry decode(Uint8List data) {
    var time = 0;
    DeviceMetrics? dm;
    EnvironmentMetrics? em;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          time = f.asUint32;
        case 2:
          dm = DeviceMetrics.decode(f.asBytes);
        case 3:
          em = EnvironmentMetrics.decode(f.asBytes);
      }
    }
    return Telemetry(time: time, deviceMetrics: dm, environmentMetrics: em);
  }
}

class NodeInfo {
  NodeInfo({
    required this.num,
    this.user,
    this.position,
    this.snr = 0,
    this.lastHeard = 0,
    this.deviceMetrics,
    this.channel = 0,
    this.viaMqtt = false,
    this.hopsAway,
    this.isFavorite = false,
    this.isIgnored = false,
  });

  final int num;
  final MeshUser? user;
  final MeshPosition? position;
  final double snr;
  final int lastHeard;
  final DeviceMetrics? deviceMetrics;
  final int channel;
  final bool viaMqtt;
  final int? hopsAway;
  final bool isFavorite;
  final bool isIgnored;

  Uint8List encode() {
    final w = ProtoWriter()..uint(1, num);
    if (user != null) w.message(2, user!.encode());
    if (position != null) w.message(3, position!.encode());
    w
      ..float32(4, snr)
      ..fixed32(5, lastHeard);
    if (deviceMetrics != null) w.message(6, deviceMetrics!.encode());
    w
      ..uint(7, channel)
      ..boolean(8, viaMqtt)
      ..optionalUint(9, hopsAway)
      ..boolean(10, isFavorite)
      ..boolean(11, isIgnored);
    return w.toBytes();
  }

  static NodeInfo decode(Uint8List data) {
    var num = 0, lastHeard = 0, channel = 0;
    int? hops;
    var snr = 0.0;
    MeshUser? user;
    MeshPosition? pos;
    DeviceMetrics? dm;
    var mqtt = false, fav = false, ignored = false;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          num = f.asUint32;
        case 2:
          user = MeshUser.decode(f.asBytes);
        case 3:
          pos = MeshPosition.decode(f.asBytes);
        case 4:
          snr = f.asFloat;
        case 5:
          lastHeard = f.asUint32;
        case 6:
          dm = DeviceMetrics.decode(f.asBytes);
        case 7:
          channel = f.asInt;
        case 8:
          mqtt = f.asBool;
        case 9:
          hops = f.asInt;
        case 10:
          fav = f.asBool;
        case 11:
          ignored = f.asBool;
      }
    }
    return NodeInfo(
      num: num,
      user: user,
      position: pos,
      snr: snr,
      lastHeard: lastHeard,
      deviceMetrics: dm,
      channel: channel,
      viaMqtt: mqtt,
      hopsAway: hops,
      isFavorite: fav,
      isIgnored: ignored,
    );
  }
}

class MyNodeInfo {
  MyNodeInfo({
    required this.myNodeNum,
    this.rebootCount = 0,
    this.minAppVersion = 0,
    this.pioEnv = '',
    this.nodedbCount = 0,
  });
  final int myNodeNum;
  final int rebootCount;
  final int minAppVersion;
  final String pioEnv;
  final int nodedbCount;

  static MyNodeInfo decode(Uint8List data) {
    var num = 0, reboot = 0, minApp = 0, count = 0;
    var env = '';
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          num = f.asUint32;
        case 8:
          reboot = f.asInt;
        case 11:
          minApp = f.asInt;
        case 13:
          env = f.asString;
        case 15:
          count = f.asInt;
      }
    }
    return MyNodeInfo(
      myNodeNum: num,
      rebootCount: reboot,
      minAppVersion: minApp,
      pioEnv: env,
      nodedbCount: count,
    );
  }
}

class DeviceMetadata {
  DeviceMetadata({
    this.firmwareVersion = '',
    this.hasWifi = false,
    this.hasBluetooth = false,
    this.hasEthernet = false,
    this.role = 0,
    this.hasPKC = false,
  });
  final String firmwareVersion;
  final bool hasWifi;
  final bool hasBluetooth;
  final bool hasEthernet;
  final int role;
  final bool hasPKC;

  static DeviceMetadata decode(Uint8List data) {
    var fw = '';
    var wifi = false, bt = false, eth = false, pkc = false;
    var role = 0;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          fw = f.asString;
        case 4:
          wifi = f.asBool;
        case 5:
          bt = f.asBool;
        case 6:
          eth = f.asBool;
        case 7:
          role = f.asInt;
        case 11:
          pkc = f.asBool;
      }
    }
    return DeviceMetadata(
      firmwareVersion: fw,
      hasWifi: wifi,
      hasBluetooth: bt,
      hasEthernet: eth,
      role: role,
      hasPKC: pkc,
    );
  }
}

// ---------------------------------------------------------------------------
// Routing

class RoutingError {
  static const int none = 0;
  static const int noRoute = 1;
  static const int gotNak = 2;
  static const int timeout = 3;
  static const int noInterface = 4;
  static const int maxRetransmit = 5;
  static const int noChannel = 6;
  static const int tooLarge = 7;
  static const int noResponse = 8;
  static const int dutyCycleLimit = 9;
  static const int badRequest = 32;
  static const int notAuthorized = 33;
  static const int pkiFailed = 34;
  static const int pkiUnknownPubkey = 35;
  static const int rateLimitExceeded = 38;

  static String describe(int code) => switch (code) {
        none => 'Reçu',
        noRoute => 'Aucune route vers ce nœud',
        gotNak => 'Refusé par le destinataire',
        timeout => 'Délai dépassé',
        noInterface => 'Aucune interface radio',
        maxRetransmit => 'Pas d’accusé après plusieurs essais',
        noChannel => 'Le destinataire n’a pas pu déchiffrer (canal ou clé différents)',
        tooLarge => 'Message trop long',
        noResponse => 'Pas de réponse',
        dutyCycleLimit => 'Limite d’occupation radio atteinte, réessaie plus tard',
        badRequest => 'Requête invalide',
        notAuthorized => 'Non autorisé',
        pkiFailed => 'Échec du chiffrement direct',
        pkiUnknownPubkey => 'Clé publique du destinataire inconnue',
        rateLimitExceeded => 'Trop de messages, patiente un instant',
        _ => 'Erreur radio $code',
      };
}

class RouteDiscovery {
  RouteDiscovery({
    List<int>? route,
    List<int>? snrTowards,
    List<int>? routeBack,
    List<int>? snrBack,
  })  : route = route ?? const [],
        snrTowards = snrTowards ?? const [],
        routeBack = routeBack ?? const [],
        snrBack = snrBack ?? const [];

  final List<int> route;
  final List<int> snrTowards;
  final List<int> routeBack;
  final List<int> snrBack;

  Uint8List encode() {
    final w = ProtoWriter();
    for (final r in route) {
      w.fixed32(1, r, always: true);
    }
    for (final r in routeBack) {
      w.fixed32(3, r, always: true);
    }
    return w.toBytes();
  }

  static RouteDiscovery decode(Uint8List data) {
    final route = <int>[], towards = <int>[], back = <int>[], snrBack = <int>[];
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          route.addAll(readRepeatedFixed32(f));
        case 2:
          towards.addAll(readRepeatedInt32(f));
        case 3:
          back.addAll(readRepeatedFixed32(f));
        case 4:
          snrBack.addAll(readRepeatedInt32(f));
      }
    }
    return RouteDiscovery(route: route, snrTowards: towards, routeBack: back, snrBack: snrBack);
  }
}

class Routing {
  Routing({this.errorReason, this.routeRequest, this.routeReply});
  final int? errorReason;
  final RouteDiscovery? routeRequest;
  final RouteDiscovery? routeReply;

  Uint8List encode() {
    final w = ProtoWriter();
    if (routeRequest != null) w.message(1, routeRequest!.encode());
    if (routeReply != null) w.message(2, routeReply!.encode());
    if (errorReason != null) w.optionalUint(3, errorReason);
    return w.toBytes();
  }

  static Routing decode(Uint8List data) {
    int? err;
    RouteDiscovery? req, rep;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          req = RouteDiscovery.decode(f.asBytes);
        case 2:
          rep = RouteDiscovery.decode(f.asBytes);
        case 3:
          err = f.asInt;
      }
    }
    // An empty Routing message is an ACK (error_reason defaults to NONE).
    if (err == null && req == null && rep == null) err = RoutingError.none;
    return Routing(errorReason: err, routeRequest: req, routeReply: rep);
  }
}

class QueueStatus {
  QueueStatus({this.res = 0, this.free = 0, this.maxlen = 0, this.meshPacketId = 0});
  final int res;
  final int free;
  final int maxlen;
  final int meshPacketId;

  static QueueStatus decode(Uint8List data) {
    var res = 0, free = 0, maxlen = 0, id = 0;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          res = f.asInt32;
        case 2:
          free = f.asInt;
        case 3:
          maxlen = f.asInt;
        case 4:
          id = f.asUint32;
      }
    }
    return QueueStatus(res: res, free: free, maxlen: maxlen, meshPacketId: id);
  }
}

// ---------------------------------------------------------------------------
// Channels

class ChannelRole {
  static const int disabled = 0;
  static const int primary = 1;
  static const int secondary = 2;
}

class ChannelSettings {
  ChannelSettings({
    this.channelNum = 0,
    Uint8List? psk,
    this.name = '',
    this.id = 0,
    this.uplinkEnabled = false,
    this.downlinkEnabled = false,
    this.positionPrecision = 0,
    this.isMuted = false,
  }) : psk = psk ?? Uint8List(0);

  final int channelNum;
  final Uint8List psk;
  final String name;
  final int id;
  final bool uplinkEnabled;
  final bool downlinkEnabled;
  final int positionPrecision;
  final bool isMuted;

  /// PSK of a single byte 0x01 is the publicly-known default key.
  bool get usesDefaultKey => psk.length == 1 && psk[0] == 1;
  bool get isEncrypted => psk.isNotEmpty;

  ChannelSettings copyWith({
    String? name,
    Uint8List? psk,
    int? positionPrecision,
    bool? uplinkEnabled,
    bool? downlinkEnabled,
  }) =>
      ChannelSettings(
        channelNum: channelNum,
        psk: psk ?? this.psk,
        name: name ?? this.name,
        id: id,
        uplinkEnabled: uplinkEnabled ?? this.uplinkEnabled,
        downlinkEnabled: downlinkEnabled ?? this.downlinkEnabled,
        positionPrecision: positionPrecision ?? this.positionPrecision,
        isMuted: isMuted,
      );

  Uint8List encode() {
    final w = ProtoWriter()
      ..uint(1, channelNum)
      ..bytes(2, psk)
      ..string(3, name)
      ..fixed32(4, id)
      ..boolean(5, uplinkEnabled)
      ..boolean(6, downlinkEnabled);
    if (positionPrecision != 0 || isMuted) {
      final m = ProtoWriter()
        ..uint(1, positionPrecision)
        ..boolean(2, isMuted);
      w.message(7, m.toBytes());
    }
    return w.toBytes();
  }

  static ChannelSettings decode(Uint8List data) {
    var num = 0, id = 0, precision = 0;
    var psk = Uint8List(0);
    var name = '';
    var up = false, down = false, muted = false;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          num = f.asInt;
        case 2:
          psk = f.asBytes;
        case 3:
          name = f.asString;
        case 4:
          id = f.asUint32;
        case 5:
          up = f.asBool;
        case 6:
          down = f.asBool;
        case 7:
          for (final m in ProtoReader(f.asBytes).fields()) {
            if (m.number == 1) precision = m.asInt;
            if (m.number == 2) muted = m.asBool;
          }
      }
    }
    return ChannelSettings(
      channelNum: num,
      psk: psk,
      name: name,
      id: id,
      uplinkEnabled: up,
      downlinkEnabled: down,
      positionPrecision: precision,
      isMuted: muted,
    );
  }
}

class MeshChannel {
  MeshChannel({required this.index, ChannelSettings? settings, this.role = ChannelRole.disabled})
      : settings = settings ?? ChannelSettings();

  final int index;
  final ChannelSettings settings;
  final int role;

  bool get isEnabled => role != ChannelRole.disabled;

  Uint8List encode() {
    final w = ProtoWriter()
      ..int32(1, index)
      ..message(2, settings.encode())
      ..uint(3, role);
    return w.toBytes();
  }

  static MeshChannel decode(Uint8List data) {
    var index = 0, role = 0;
    ChannelSettings? settings;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          index = f.asInt32;
        case 2:
          settings = ChannelSettings.decode(f.asBytes);
        case 3:
          role = f.asInt;
      }
    }
    return MeshChannel(index: index, settings: settings, role: role);
  }
}

// ---------------------------------------------------------------------------
// Config. Sub-configs keep their raw bytes so unknown fields survive edits.

class ConfigSection {
  static const int device = 1;
  static const int position = 2;
  static const int power = 3;
  static const int network = 4;
  static const int display = 5;
  static const int lora = 6;
  static const int bluetooth = 7;
  static const int security = 8;
}

class LoRaConfig {
  LoRaConfig(this.raw) {
    for (final f in ProtoReader(raw).fields()) {
      switch (f.number) {
        case 1:
          usePreset = f.asBool;
        case 2:
          modemPreset = f.asInt;
        case 7:
          region = f.asInt;
        case 8:
          hopLimit = f.asInt;
        case 9:
          txEnabled = f.asBool;
        case 10:
          txPower = f.asInt32;
        case 11:
          channelNum = f.asInt;
      }
    }
  }

  final Uint8List raw;
  bool usePreset = false;
  int modemPreset = 0;
  int region = 0;
  int hopLimit = 0;
  bool txEnabled = false;
  int txPower = 0;
  int channelNum = 0;

  LoRaConfig patch({int? region, int? modemPreset, int? hopLimit, bool? usePreset, bool? txEnabled}) {
    final fields = <int>{};
    if (usePreset != null) fields.add(1);
    if (modemPreset != null) fields.add(2);
    if (region != null) fields.add(7);
    if (hopLimit != null) fields.add(8);
    if (txEnabled != null) fields.add(9);
    return LoRaConfig(patchMessage(raw, fields, (w) {
      if (usePreset != null) w.boolean(1, usePreset);
      if (modemPreset != null) w.uint(2, modemPreset);
      if (region != null) w.uint(7, region);
      if (hopLimit != null) w.uint(8, hopLimit);
      if (txEnabled != null) w.boolean(9, txEnabled);
    }));
  }
}

class DeviceConfig {
  DeviceConfig(this.raw) {
    for (final f in ProtoReader(raw).fields()) {
      switch (f.number) {
        case 1:
          role = f.asInt;
        case 6:
          rebroadcastMode = f.asInt;
        case 7:
          nodeInfoBroadcastSecs = f.asInt;
      }
    }
  }
  final Uint8List raw;
  int role = 0;
  int rebroadcastMode = 0;
  int nodeInfoBroadcastSecs = 0;

  DeviceConfig patch({int? role}) => DeviceConfig(patchMessage(raw, {if (role != null) 1}, (w) {
        if (role != null) w.uint(1, role);
      }));
}

class PositionConfig {
  PositionConfig(this.raw) {
    for (final f in ProtoReader(raw).fields()) {
      switch (f.number) {
        case 1:
          positionBroadcastSecs = f.asInt;
        case 2:
          smartEnabled = f.asBool;
        case 3:
          fixedPosition = f.asBool;
        case 13:
          gpsMode = f.asInt;
      }
    }
  }
  final Uint8List raw;
  int positionBroadcastSecs = 0;
  bool smartEnabled = false;
  bool fixedPosition = false;
  int gpsMode = 0;

  PositionConfig patch({int? positionBroadcastSecs}) => PositionConfig(
        patchMessage(raw, {if (positionBroadcastSecs != null) 1}, (w) {
          if (positionBroadcastSecs != null) w.uint(1, positionBroadcastSecs);
        }),
      );
}

class NetworkConfig {
  NetworkConfig(this.raw) {
    for (final f in ProtoReader(raw).fields()) {
      switch (f.number) {
        case 1:
          wifiEnabled = f.asBool;
        case 3:
          wifiSsid = f.asString;
        case 10:
          enabledProtocols = f.asInt;
      }
    }
  }
  final Uint8List raw;
  bool wifiEnabled = false;
  String wifiSsid = '';
  int enabledProtocols = 0;

  NetworkConfig patch({int? enabledProtocols}) => NetworkConfig(
        patchMessage(raw, {if (enabledProtocols != null) 10}, (w) {
          if (enabledProtocols != null) w.uint(10, enabledProtocols);
        }),
      );
}

/// One `Config` message: exactly one section is set.
class MeshConfig {
  MeshConfig(this.section, this.raw);
  final int section;
  final Uint8List raw;

  LoRaConfig get lora => LoRaConfig(raw);
  DeviceConfig get device => DeviceConfig(raw);
  PositionConfig get position => PositionConfig(raw);
  NetworkConfig get network => NetworkConfig(raw);

  Uint8List encode() => (ProtoWriter()..message(section, raw)).toBytes();

  static MeshConfig? decode(Uint8List data) {
    for (final f in ProtoReader(data).fields()) {
      if (f.wireType == WireType.lengthDelimited) {
        return MeshConfig(f.number, f.asBytes);
      }
    }
    return null;
  }
}

// ---------------------------------------------------------------------------
// Admin messages (sent to the local radio)

class AdminMessage {
  AdminMessage._(this._encoded);
  final Uint8List _encoded;
  Uint8List encode() => _encoded;

  static AdminMessage _one(void Function(ProtoWriter w) write) {
    final w = ProtoWriter();
    write(w);
    return AdminMessage._(w.toBytes());
  }

  static AdminMessage getChannel(int index) => _one((w) => w.optionalUint(1, index + 1));
  static AdminMessage getOwner() => _one((w) => w.optionalUint(3, 1));
  static AdminMessage getConfig(int configType) => _one((w) => w.optionalUint(5, configType));
  static AdminMessage setOwner(MeshUser user) => _one((w) => w.message(32, user.encode()));
  static AdminMessage setChannel(MeshChannel ch) => _one((w) => w.message(33, ch.encode()));
  static AdminMessage setConfig(MeshConfig cfg) => _one((w) => w.message(34, cfg.encode()));

  /// [moduleType] is ModuleConfigType: the ModuleConfig member number - 1.
  static AdminMessage getModuleConfig(int moduleType) => _one((w) => w.optionalUint(7, moduleType));
  static AdminMessage setModuleConfig(MeshConfig cfg) => _one((w) => w.message(35, cfg.encode()));
  static AdminMessage removeNode(int num) => _one((w) => w.optionalUint(38, num));
  static AdminMessage setFavorite(int num) => _one((w) => w.optionalUint(39, num));
  static AdminMessage removeFavorite(int num) => _one((w) => w.optionalUint(40, num));
  static AdminMessage setFixedPosition(MeshPosition p) =>
      _one((w) => w.message(41, p.encode()));
  static AdminMessage removeFixedPosition() => _one((w) => w.optionalUint(42, 1));
  static AdminMessage setTimeOnly(int unixSeconds) =>
      _one((w) => w.fixed32(43, unixSeconds, always: true));
  static AdminMessage beginEditSettings() => _one((w) => w.optionalUint(64, 1));
  static AdminMessage commitEditSettings() => _one((w) => w.optionalUint(65, 1));
  static AdminMessage rebootSeconds(int s) => _one((w) => w.optionalUint(97, s));

  /// Config type enum used by get_config_request is section number - 1.
  static int configTypeForSection(int section) => section - 1;
}

/// Decoded admin response coming back from the radio.
class AdminResponse {
  AdminResponse({this.channel, this.owner, this.config, this.moduleConfig});
  final MeshChannel? channel;
  final MeshUser? owner;
  final MeshConfig? config;

  /// A ModuleConfig: [MeshConfig.section] is the ModuleConfig member number.
  final MeshConfig? moduleConfig;

  static AdminResponse decode(Uint8List data) {
    MeshChannel? ch;
    MeshUser? owner;
    MeshConfig? cfg;
    MeshConfig? module;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 2:
          ch = MeshChannel.decode(f.asBytes);
        case 4:
          owner = MeshUser.decode(f.asBytes);
        case 6:
          cfg = MeshConfig.decode(f.asBytes);
        case 8:
          module = MeshConfig.decode(f.asBytes);
      }
    }
    return AdminResponse(channel: ch, owner: owner, config: cfg, moduleConfig: module);
  }
}

// ---------------------------------------------------------------------------
// ToRadio / FromRadio

class ToRadio {
  ToRadio._(this._encoded);
  final Uint8List _encoded;
  Uint8List encode() => _encoded;

  static ToRadio packet(MeshPacket p) => ToRadio._((ProtoWriter()..message(1, p.encode())).toBytes());
  static ToRadio wantConfig(int nonce) =>
      ToRadio._((ProtoWriter()..optionalUint(3, nonce)).toBytes());
  static ToRadio disconnect() => ToRadio._((ProtoWriter()..optionalUint(4, 1)).toBytes());
  static ToRadio mqttProxy(MqttProxyMessage m) => ToRadio._((ProtoWriter()..message(6, m.encode())).toBytes());
  static ToRadio heartbeat([int nonce = 0]) {
    final hb = ProtoWriter()..uint(1, nonce);
    return ToRadio._((ProtoWriter()..message(7, hb.toBytes())).toBytes());
  }
}

/// A message the radio and the phone pass to each other when the phone
/// carries the radio's Internet link (MQTT "client proxy").
class MqttProxyMessage {
  MqttProxyMessage({required this.topic, required this.data, this.retained = false});
  final String topic;
  final Uint8List data;
  final bool retained;

  Uint8List encode() {
    final w = ProtoWriter()
      ..string(1, topic)
      ..bytes(2, data, always: true)
      ..boolean(4, retained);
    return w.toBytes();
  }

  static MqttProxyMessage decode(Uint8List raw) {
    var topic = '';
    var data = Uint8List(0);
    var retained = false;
    for (final f in ProtoReader(raw).fields()) {
      switch (f.number) {
        case 1:
          topic = f.asString;
        case 2:
          data = f.asBytes;
        case 3:
          data = Uint8List.fromList(utf8.encode(f.asString));
        case 4:
          retained = f.asBool;
      }
    }
    return MqttProxyMessage(topic: topic, data: data, retained: retained);
  }
}

class ClientNotification {
  ClientNotification({this.replyId = 0, this.level = 0, this.message = ''});
  final int replyId;
  final int level;
  final String message;

  static ClientNotification decode(Uint8List data) {
    var reply = 0, level = 0;
    var msg = '';
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          reply = f.asUint32;
        case 3:
          level = f.asInt;
        case 4:
          msg = f.asString;
      }
    }
    return ClientNotification(replyId: reply, level: level, message: msg);
  }
}

enum FromRadioKind {
  packet,
  myInfo,
  nodeInfo,
  config,
  logRecord,
  configComplete,
  rebooted,
  moduleConfig,
  channel,
  queueStatus,
  metadata,
  clientNotification,
  mqttProxy,
  other,
}

class FromRadio {
  FromRadio._({
    required this.kind,
    this.id = 0,
    this.packet,
    this.myInfo,
    this.nodeInfo,
    this.config,
    this.moduleConfig,
    this.configCompleteId = 0,
    this.channel,
    this.queueStatus,
    this.metadata,
    this.notification,
    this.mqttProxy,
  });

  final FromRadioKind kind;
  final int id;
  final MeshPacket? packet;
  final MyNodeInfo? myInfo;
  final NodeInfo? nodeInfo;
  final MeshConfig? config;
  final MeshConfig? moduleConfig;
  final int configCompleteId;
  final MeshChannel? channel;
  final QueueStatus? queueStatus;
  final DeviceMetadata? metadata;
  final ClientNotification? notification;
  final MqttProxyMessage? mqttProxy;

  static FromRadio decode(Uint8List data) {
    var id = 0;
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          id = f.asUint32;
        case 2:
          return FromRadio._(kind: FromRadioKind.packet, id: id, packet: MeshPacket.decode(f.asBytes));
        case 3:
          return FromRadio._(kind: FromRadioKind.myInfo, id: id, myInfo: MyNodeInfo.decode(f.asBytes));
        case 4:
          return FromRadio._(kind: FromRadioKind.nodeInfo, id: id, nodeInfo: NodeInfo.decode(f.asBytes));
        case 5:
          return FromRadio._(kind: FromRadioKind.config, id: id, config: MeshConfig.decode(f.asBytes));
        case 6:
          return FromRadio._(kind: FromRadioKind.logRecord, id: id);
        case 7:
          return FromRadio._(kind: FromRadioKind.configComplete, id: id, configCompleteId: f.asUint32);
        case 8:
          return FromRadio._(kind: FromRadioKind.rebooted, id: id);
        case 9:
          return FromRadio._(kind: FromRadioKind.moduleConfig, id: id, moduleConfig: MeshConfig.decode(f.asBytes));
        case 10:
          return FromRadio._(kind: FromRadioKind.channel, id: id, channel: MeshChannel.decode(f.asBytes));
        case 11:
          return FromRadio._(kind: FromRadioKind.queueStatus, id: id, queueStatus: QueueStatus.decode(f.asBytes));
        case 13:
          return FromRadio._(kind: FromRadioKind.metadata, id: id, metadata: DeviceMetadata.decode(f.asBytes));
        case 14:
          return FromRadio._(kind: FromRadioKind.mqttProxy, id: id, mqttProxy: MqttProxyMessage.decode(f.asBytes));
        case 16:
          return FromRadio._(
            kind: FromRadioKind.clientNotification,
            id: id,
            notification: ClientNotification.decode(f.asBytes),
          );
      }
    }
    return FromRadio._(kind: FromRadioKind.other, id: id);
  }
}

// ---------------------------------------------------------------------------
// Channel share link (ChannelSet), compatible with the community URL format.

class ChannelSet {
  ChannelSet({required this.settings, this.loraConfig});
  final List<ChannelSettings> settings;
  final LoRaConfig? loraConfig;

  Uint8List encode() {
    final w = ProtoWriter();
    for (final s in settings) {
      w.message(1, s.encode());
    }
    if (loraConfig != null) w.message(2, loraConfig!.raw);
    return w.toBytes();
  }

  static ChannelSet decode(Uint8List data) {
    final settings = <ChannelSettings>[];
    LoRaConfig? lora;
    for (final f in ProtoReader(data).fields()) {
      if (f.number == 1) settings.add(ChannelSettings.decode(f.asBytes));
      if (f.number == 2) lora = LoRaConfig(f.asBytes);
    }
    return ChannelSet(settings: settings, loraConfig: lora);
  }

  /// URL fragment payload: unpadded base64url.
  String toUrl() {
    final b64 = base64Url.encode(encode()).replaceAll('=', '');
    return 'https://meshtastic.org/e/#$b64';
  }

  /// Accepts a full share URL, or the bare fragment.
  static ChannelSet fromUrl(String input) {
    var s = input.trim();
    final hash = s.indexOf('#');
    if (hash >= 0) s = s.substring(hash + 1);
    final q = s.indexOf('?');
    if (q >= 0) s = s.substring(0, q);
    s = s.replaceAll('-', '+').replaceAll('_', '/');
    while (s.length % 4 != 0) {
      s += '=';
    }
    final decoded = ChannelSet.decode(base64.decode(s));
    if (decoded.settings.isEmpty) {
      throw const FormatException('Aucun canal dans ce lien');
    }
    return decoded;
  }
}

/// Region and preset labels shown in settings.
const Map<int, String> regionLabels = {
  0: 'Non défini',
  1: 'États-Unis (915 MHz)',
  2: 'Europe 433 MHz',
  3: 'Europe 868 MHz',
  4: 'Chine',
  5: 'Japon',
  6: 'Australie / NZ',
  7: 'Corée',
  8: 'Taïwan',
  9: 'Russie',
  10: 'Inde',
  11: 'Nouvelle-Zélande 865 MHz',
  12: 'Thaïlande',
  13: '2,4 GHz',
  14: 'Ukraine 433 MHz',
  15: 'Ukraine 868 MHz',
  16: 'Malaisie 433 MHz',
  17: 'Malaisie 919 MHz',
  18: 'Singapour 923 MHz',
  19: 'Philippines 433 MHz',
  20: 'Philippines 868 MHz',
  21: 'Philippines 915 MHz',
  22: 'Australie 433 MHz',
  23: 'Kazakhstan 433 MHz',
  24: 'Kazakhstan 863 MHz',
  25: 'Népal 865 MHz',
  26: 'Brésil 902 MHz',
};

const Map<int, String> modemPresetLabels = {
  0: 'Longue portée – rapide',
  1: 'Longue portée – lent',
  2: 'Très longue portée – très lent',
  3: 'Moyenne portée – lent',
  4: 'Moyenne portée – rapide',
  5: 'Courte portée – lent',
  6: 'Courte portée – rapide',
  7: 'Longue portée – modéré',
  8: 'Courte portée – turbo',
  9: 'Longue portée – turbo',
};

const Map<int, String> deviceRoleLabels = {
  0: 'Client',
  1: 'Client silencieux',
  2: 'Routeur',
  4: 'Répéteur',
  5: 'Traceur',
  6: 'Capteur',
  8: 'Client caché',
  9: 'Objet perdu',
  11: 'Routeur tardif',
  12: 'Client base',
};

const Map<int, String> hardwareLabels = {
  4: 'T-Beam',
  7: 'T-Echo',
  9: 'RAK4631',
  37: 'Linux (meshtasticd)',
  43: 'Heltec V3',
  48: 'Heltec Wireless Tracker',
  50: 'T-Deck',
  69: 'Heltec T114',
  71: 'Tracker T1000-E',
  110: 'Heltec V4',
};

String hardwareLabel(int model) => hardwareLabels[model] ?? 'Modèle $model';

// ---------------------------------------------------------------------------
// Waypoint (WAYPOINT_APP)

/// A shared map point. Sending one again with the same [id] updates it;
/// an [expire] time in the past deletes it on every radio and app.
class Waypoint {
  Waypoint({
    required this.id,
    this.latitudeI,
    this.longitudeI,
    this.expire = 0,
    this.lockedTo = 0,
    this.name = '',
    this.description = '',
    this.icon = 0,
  });

  final int id;
  final int? latitudeI;
  final int? longitudeI;

  /// Unix seconds after which the point disappears; 0 = never.
  final int expire;

  /// Node allowed to edit it; 0 = anyone.
  final int lockedTo;
  final String name;
  final String description;

  /// Unicode code point of the emoji shown on the map; 0 = default pin.
  final int icon;

  double? get latitude => latitudeI == null ? null : latitudeI! * 1e-7;
  double? get longitude => longitudeI == null ? null : longitudeI! * 1e-7;
  bool get hasPosition => latitudeI != null && longitudeI != null && !(latitudeI == 0 && longitudeI == 0);
  String? get emoji => icon == 0 ? null : String.fromCharCode(icon);

  bool isExpired(DateTime now) => expire != 0 && expire * 1000 <= now.millisecondsSinceEpoch;

  Uint8List encode() {
    final w = ProtoWriter()..uint(1, id);
    if (latitudeI != null) w.sfixed32(2, latitudeI, always: true);
    if (longitudeI != null) w.sfixed32(3, longitudeI, always: true);
    w
      ..uint(4, expire)
      ..uint(5, lockedTo)
      ..string(6, name)
      ..string(7, description)
      ..fixed32(8, icon);
    return w.toBytes();
  }

  static Waypoint decode(Uint8List data) {
    var id = 0, expire = 0, locked = 0, icon = 0;
    int? lat, lon;
    var name = '', description = '';
    for (final f in ProtoReader(data).fields()) {
      switch (f.number) {
        case 1:
          id = f.asUint32;
        case 2:
          lat = f.asSfixed32;
        case 3:
          lon = f.asSfixed32;
        case 4:
          expire = f.asUint32;
        case 5:
          locked = f.asUint32;
        case 6:
          name = f.asString;
        case 7:
          description = f.asString;
        case 8:
          icon = f.asUint32;
      }
    }
    return Waypoint(
      id: id,
      latitudeI: lat,
      longitudeI: lon,
      expire: expire,
      lockedTo: locked,
      name: name,
      description: description,
      icon: icon,
    );
  }

  Map<String, Object?> toJson() => {
        'id': id,
        'lat': latitudeI,
        'lon': longitudeI,
        'expire': expire,
        'locked': lockedTo,
        'name': name,
        'desc': description,
        'icon': icon,
      };

  static Waypoint fromJson(Map<dynamic, dynamic> j) => Waypoint(
        id: j['id'] as int,
        latitudeI: j['lat'] as int?,
        longitudeI: j['lon'] as int?,
        expire: (j['expire'] as int?) ?? 0,
        lockedTo: (j['locked'] as int?) ?? 0,
        name: (j['name'] as String?) ?? '',
        description: (j['desc'] as String?) ?? '',
        icon: (j['icon'] as int?) ?? 0,
      );
}
