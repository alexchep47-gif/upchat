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

  /// Measurements received over time, oldest first, for the graphs.
  final List<MetricSample> history = [];

  /// Keeps the current measurements as a point of [history], taken at
  /// [time] (unix seconds). A point at the same time replaces the previous.
  void recordMetrics(int time) {
    if (time <= 0) return;
    final dm = deviceMetrics;
    final env = environment;
    final s = MetricSample(
      time: time,
      battery: dm?.batteryLevel,
      voltage: dm?.voltage,
      channelUtil: dm?.channelUtilization,
      airUtil: dm?.airUtilTx,
      temperature: env?.temperature,
      humidity: env?.relativeHumidity,
    );
    if (s.isEmpty) return;
    if (history.isNotEmpty && history.last.time >= time) {
      if (history.last.time == time) history[history.length - 1] = s;
      return;
    }
    history.add(s);
    if (history.length > maxHistory) history.removeRange(0, history.length - maxHistory);
  }

  /// Adds older points (from storage) in front of the ones received since.
  void mergeHistory(List<MetricSample> older) {
    final first = history.isEmpty ? null : history.first.time;
    final keep = [for (final s in older) if (first == null || s.time < first) s];
    history.insertAll(0, keep);
    if (history.length > maxHistory) history.removeRange(0, history.length - maxHistory);
  }

  static const maxHistory = 500;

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
        'hist': [for (final h in history) h.toJson()],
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
    final hist = j['hist'];
    if (hist is List) {
      for (final h in hist) {
        final s = MetricSample.fromJson(h);
        if (s != null) n.history.add(s);
      }
    }
    return n;
  }
}

/// Bell character: marks a message as an alert on Meshtastic radios.
const alertBell = '\u0007';

/// One point of a node's measurement history.
class MetricSample {
  const MetricSample({
    required this.time,
    this.battery,
    this.voltage,
    this.channelUtil,
    this.airUtil,
    this.temperature,
    this.humidity,
  });

  final int time; // unix seconds
  final int? battery;
  final double? voltage;
  final double? channelUtil;
  final double? airUtil;
  final double? temperature;
  final double? humidity;

  bool get isEmpty =>
      battery == null && voltage == null && channelUtil == null && airUtil == null && temperature == null && humidity == null;

  DateTime get at => DateTime.fromMillisecondsSinceEpoch(time * 1000);

  List<Object?> toJson() => [time, battery, voltage, channelUtil, airUtil, temperature, humidity];

  static MetricSample? fromJson(Object? raw) {
    if (raw is! List || raw.length < 7 || raw[0] is! int) return null;
    return MetricSample(
      time: raw[0] as int,
      battery: raw[1] as int?,
      voltage: _toDouble(raw[2]),
      channelUtil: _toDouble(raw[3]),
      airUtil: _toDouble(raw[4]),
      temperature: _toDouble(raw[5]),
      humidity: _toDouble(raw[6]),
    );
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
    this.viaInternet = false,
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

  /// Reached our radio through an Internet bridge (MQTT), not over the air.
  final bool viaInternet;

  bool get isDirect => to != broadcastAddr;

  /// Carries the bell character: an alert (SOS) that also rings radios
  /// with a buzzer set up for alerts.
  bool get isAlert => text.contains(alertBell);

  /// The text as shown, without the bell character.
  String get display => isAlert ? text.replaceAll(alertBell, '').trim() : text;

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
        if (viaInternet) 'net': true,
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
      viaInternet: j['net'] == true,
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
