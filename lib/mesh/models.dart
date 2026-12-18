import 'proto/messages.dart';
import 'state/message_status.dart';

double? _toDouble(Object? v) => v is int ? v.toDouble() : v as double?;

/// A node of the mesh as known by the app.
class MeshNode {
  MeshNode(this.num);

  final int num;
  MeshUser? user;
  MeshPosition? position;
  DeviceMetrics? deviceMetrics;
  EnvironmentMetrics? environment;
  int lastHeard = 0; // unix seconds
  double snr = 0;
  int? rssi;
  int? hopsAway;
  bool viaMqtt = false;
  bool isFavorite = false;

  String get id => user?.id.isNotEmpty == true ? user!.id : nodeIdFromNum(num);

  String get longName {
    final n = user?.longName.trim() ?? '';
    return n.isNotEmpty ? n : 'Nœud ${id.substring(id.length - 4)}';
  }

  String get shortName {
    final n = user?.shortName.trim() ?? '';
    return n.isNotEmpty ? n : id.substring(id.length - 4);
  }

  DateTime? get lastHeardAt =>
      lastHeard > 0 ? DateTime.fromMillisecondsSinceEpoch(lastHeard * 1000) : null;

  Map<String, Object?> toJson() => {
        'num': num,
        'id': user?.id,
        'longName': user?.longName,
        'shortName': user?.shortName,
        'hwModel': user?.hwModel,
        'role': user?.role,
        'lat': position?.latitudeI,
        'lon': position?.longitudeI,
        'alt': position?.altitude,
        'posTime': position?.time,
        'battery': deviceMetrics?.batteryLevel,
        'voltage': deviceMetrics?.voltage,
        'chUtil': deviceMetrics?.channelUtilization,
        'airUtil': deviceMetrics?.airUtilTx,
        'uptime': deviceMetrics?.uptimeSeconds,
        'lastHeard': lastHeard,
        'snr': snr,
        'rssi': rssi,
        'hops': hopsAway,
        'mqtt': viaMqtt,
        'fav': isFavorite,
      };

  static MeshNode fromJson(Map<dynamic, dynamic> j) {
    final n = MeshNode(j['num'] as int);
    if (j['id'] != null || j['longName'] != null) {
      n.user = MeshUser(
        id: (j['id'] as String?) ?? '',
        longName: (j['longName'] as String?) ?? '',
        shortName: (j['shortName'] as String?) ?? '',
        hwModel: (j['hwModel'] as int?) ?? 0,
        role: (j['role'] as int?) ?? 0,
      );
    }
    if (j['lat'] != null && j['lon'] != null) {
      n.position = MeshPosition(
        latitudeI: j['lat'] as int,
        longitudeI: j['lon'] as int,
        altitude: j['alt'] as int?,
        time: (j['posTime'] as int?) ?? 0,
      );
    }
    if (j['battery'] != null || j['voltage'] != null) {
      n.deviceMetrics = DeviceMetrics(
        batteryLevel: j['battery'] as int?,
        voltage: _toDouble(j['voltage']),
        channelUtilization: _toDouble(j['chUtil']),
        airUtilTx: _toDouble(j['airUtil']),
        uptimeSeconds: j['uptime'] as int?,
      );
    }
    n
      ..lastHeard = (j['lastHeard'] as int?) ?? 0
      ..snr = _toDouble(j['snr']) ?? 0
      ..rssi = j['rssi'] as int?
      ..hopsAway = j['hops'] as int?
      ..viaMqtt = (j['mqtt'] as bool?) ?? false
      ..isFavorite = (j['fav'] as bool?) ?? false;
    return n;
  }
}

/// Conversation identifiers: a channel (broadcast) or a direct thread.
class ConversationKey {
  static String channel(int index) => 'ch:$index';
  static String direct(int nodeNum) => 'dm:$nodeNum';

  static bool isDirect(String key) => key.startsWith('dm:');
  static int value(String key) => int.parse(key.substring(3));
}

class MeshMessage {
  MeshMessage({
    required this.packetId,
    required this.from,
    required this.to,
    required this.channel,
    required this.text,
    required this.time,
    required this.outgoing,
    required this.status,
    this.error,
    this.snr,
    this.rssi,
    this.hops,
    this.replyId = 0,
    this.emoji = 0,
  });

  final int packetId;
  final int from;
  final int to;
  final int channel;
  final String text;
  final DateTime time;
  final bool outgoing;
  MessageStatus status;
  String? error;
  final double? snr;
  final int? rssi;
  final int? hops;
  final int replyId;
  final int emoji;

  bool get isDirect => to != broadcastAddr;

  /// An emoji reaction to the message [replyId] (not a bubble of its own).
  bool get isReaction => emoji != 0 && replyId != 0;

  /// Conversation this message belongs to, seen from [myNum].
  String conversation(int myNum) {
    if (!isDirect) return ConversationKey.channel(channel);
    return ConversationKey.direct(outgoing || from == myNum ? to : from);
  }

  /// Unique key: same packet id may legitimately come from different nodes.
  String get key => '$from:$packetId';

  Map<String, Object?> toJson() => {
        'id': packetId,
        'from': from,
        'to': to,
        'ch': channel,
        'text': text,
        'time': time.millisecondsSinceEpoch,
        'out': outgoing,
        'status': status.name,
        'err': error,
        'snr': snr,
        'rssi': rssi,
        'hops': hops,
        'reply': replyId,
        'emoji': emoji,
      };

  static MeshMessage fromJson(Map<dynamic, dynamic> j) {
    var status = MessageStatus.values.firstWhere(
      (s) => s.name == j['status'],
      orElse: () => MessageStatus.failed,
    );
    var error = j['err'] as String?;
    // A message still in flight when the app stopped cannot get its ACK
    // any more: show it as failed so the user can resend it.
    if (status == MessageStatus.queued || status == MessageStatus.sent) {
      status = MessageStatus.failed;
      error ??= 'Envoi interrompu';
    }
    return MeshMessage(
      packetId: j['id'] as int,
      from: j['from'] as int,
      to: j['to'] as int,
      channel: j['ch'] as int,
      text: j['text'] as String,
      time: DateTime.fromMillisecondsSinceEpoch(j['time'] as int),
      outgoing: j['out'] as bool,
      status: status,
      error: error,
      snr: _toDouble(j['snr']),
      rssi: j['rssi'] as int?,
      hops: j['hops'] as int?,
      replyId: (j['reply'] as int?) ?? 0,
      emoji: (j['emoji'] as int?) ?? 0,
    );
  }
}

class TraceRouteResult {
  TraceRouteResult({required this.destination, required this.towards, required this.back});
  final int destination;

  /// Intermediate hops from us to the destination.
  final List<int> towards;

  /// Intermediate hops on the way back (empty on old firmware).
  final List<int> back;
}
