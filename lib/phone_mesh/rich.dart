import 'dart:convert';
import 'dart:typed_data';

/// The kinds of file the mesh carries besides voice messages. Each is a
/// FilePacket with one of these MIME types; older UpChat versions relay
/// them without showing them.
class RichMime {
  /// A photo in a conversation (the JPEG).
  static const photo = 'image/jpeg';

  /// A phone's profile picture (small JPEG), for everyone.
  static const avatar = 'image/x-upchat-avatar';

  /// A contact sent in a conversation (JSON: name, phone, UpChat id).
  static const contact = 'application/x-upchat-contact+json';

  /// A reaction to a message (JSON: message id, emoji, or none to remove).
  static const reaction = 'application/x-upchat-reaction+json';

  /// A place on the map (JSON), for everyone.
  static const place = 'application/x-upchat-place+json';

  /// A distress alert (JSON), for everyone, relayed in clear.
  static const sos = 'application/x-upchat-sos+json';

  /// Name of the photo and voice files of a distress alert (their
  /// FilePacket id is the alert's id).
  static const sosPhotoName = 'sos.jpg';
  static const sosVoicePrefix = 'sos-';

  static Uint8List json(Map<String, Object?> j) => Uint8List.fromList(utf8.encode(jsonEncode(j)));

  static Map<String, Object?>? parse(Uint8List bytes) {
    try {
      final j = jsonDecode(utf8.decode(bytes));
      return j is Map<String, Object?> ? j : null;
    } catch (_) {
      return null;
    }
  }
}

/// A photo's description (the JPEG is in the media store, under the
/// message id).
class PhotoNote {
  const PhotoNote({required this.size, this.width = 0, this.height = 0});
  final int size;
  final int width;
  final int height;

  Map<String, Object?> toJson() => {'size': size, if (width > 0) 'w': width, if (height > 0) 'h': height};
  static PhotoNote? fromJson(Object? j) =>
      j is Map ? PhotoNote(size: j['size'] as int? ?? 0, width: j['w'] as int? ?? 0, height: j['h'] as int? ?? 0) : null;
}

/// A contact sent in a conversation.
class ContactCard {
  const ContactCard({required this.name, this.phone, this.upchatId});
  final String name;
  final String? phone;

  /// When the contact is an UpChat phone: its id, to write to it.
  final String? upchatId;

  Map<String, Object?> toJson() => {'name': name, if (phone != null) 'phone': phone, if (upchatId != null) 'id': upchatId};

  static ContactCard? fromJson(Object? j) {
    if (j is! Map) return null;
    final name = j['name'];
    if (name is! String || name.trim().isEmpty) return null;
    final phone = j['phone'];
    final id = j['id'];
    return ContactCard(
      name: name.trim().substring(0, name.trim().length.clamp(0, 80)),
      phone: phone is String && phone.trim().isNotEmpty ? phone.trim() : null,
      upchatId: id is String && RegExp(r'^[0-9a-f]{16}$').hasMatch(id) ? id : null,
    );
  }
}

/// Categories of places on the map.
class PlaceCategory {
  const PlaceCategory(this.id, this.label, this.emoji);
  final String id;
  final String label;
  final String emoji;

  static const all = [
    PlaceCategory('water', 'Point d’eau', '💧'),
    PlaceCategory('hospital', 'Hôpital', '🏥'),
    PlaceCategory('pharmacy', 'Pharmacie', '💊'),
    PlaceCategory('doctor', 'Médecin', '🩺'),
    PlaceCategory('bakery', 'Boulangerie', '🥖'),
    PlaceCategory('food', 'Alimentation', '🛒'),
    PlaceCategory('restaurant', 'Restaurant', '🍽️'),
    PlaceCategory('fuel', 'Station‑service', '⛽'),
    PlaceCategory('charge', 'Recharge électrique', '🔌'),
    PlaceCategory('bus', 'Gare / arrêt', '🚉'),
    PlaceCategory('police', 'Police', '👮'),
    PlaceCategory('fire', 'Pompiers', '🚒'),
    PlaceCategory('shelter', 'Abri', '⛺'),
    PlaceCategory('toilets', 'Toilettes', '🚻'),
    PlaceCategory('wifi', 'Wi‑Fi / réseau', '📶'),
    PlaceCategory('atm', 'Distributeur', '🏧'),
    PlaceCategory('hotel', 'Hébergement', '🛏️'),
    PlaceCategory('parking', 'Parking', '🅿️'),
    PlaceCategory('school', 'École', '🏫'),
    PlaceCategory('worship', 'Lieu de culte', '🛐'),
    PlaceCategory('meeting', 'Point de rendez‑vous', '📍'),
    PlaceCategory('danger', 'Danger', '⚠️'),
    PlaceCategory('other', 'Autre', '⭐'),
  ];

  static PlaceCategory of(String id) => all.firstWhere((c) => c.id == id, orElse: () => all.last);
}

/// A place someone put on the map and shared.
class Place {
  Place({
    required this.id,
    required this.author,
    required this.authorName,
    required this.category,
    required this.name,
    this.note = '',
    required this.latitude,
    required this.longitude,
    required this.time,
    this.deleted = false,
  });

  final String id;
  final String author;
  String authorName;
  final String category;
  final String name;
  final String note;
  final double latitude;
  final double longitude;
  final DateTime time;
  bool deleted;

  PlaceCategory get kind => PlaceCategory.of(category);

  /// What goes on the air (the author is the packet's sender).
  Map<String, Object?> toWire() => deleted
      ? {'id': id, 'del': true}
      : {'id': id, 'cat': category, 'name': name, if (note.isNotEmpty) 'note': note, 'lat': latitude, 'lon': longitude};

  static Place? fromWire(Map<String, Object?> j, {required String author, required String authorName, required DateTime time}) {
    final id = j['id'];
    if (id is! String || id.isEmpty || id.length > 64) return null;
    if (j['del'] == true) {
      return Place(id: id, author: author, authorName: authorName, category: 'other', name: '', latitude: 0, longitude: 0, time: time, deleted: true);
    }
    final lat = j['lat'];
    final lon = j['lon'];
    final name = j['name'];
    if (lat is! num || lon is! num || lat.abs() > 90 || lon.abs() > 180) return null;
    final note = j['note'];
    final cat = j['cat'];
    return Place(
      id: id,
      author: author,
      authorName: authorName,
      category: cat is String ? PlaceCategory.of(cat).id : 'other',
      name: name is String ? _cut(name, 60) : '',
      note: note is String ? _cut(note, 300) : '',
      latitude: lat.toDouble(),
      longitude: lon.toDouble(),
      time: time,
    );
  }

  Map<String, Object?> toJson() => {
        ...toWire(),
        'author': author,
        'authorName': authorName,
        't': time.millisecondsSinceEpoch,
        if (deleted) 'del': true,
      };

  static Place? fromJson(Object? j) {
    if (j is! Map<String, Object?>) return null;
    final author = j['author'];
    final t = j['t'];
    if (author is! String || t is! int) return null;
    return Place.fromWire(j, author: author, authorName: j['authorName'] as String? ?? author, time: DateTime.fromMillisecondsSinceEpoch(t));
  }
}

String _cut(String s, int n) => s.trim().length <= n ? s.trim() : s.trim().substring(0, n);

/// A distress alert: where, the battery left, and whether its photo and
/// recording came; or its cancellation.
class SosAlert {
  SosAlert({
    required this.id,
    required this.from,
    required this.name,
    required this.time,
    this.latitude,
    this.longitude,
    this.accuracy,
    this.battery,
    this.cancelled = false,
    this.hops = 0,
    this.viaInternet = false,
  });

  final String id;
  final String from;
  String name;
  final DateTime time;
  double? latitude;
  double? longitude;
  int? accuracy;

  /// Percent, if known.
  int? battery;
  bool cancelled;
  int hops;
  bool viaInternet;
  bool hasPhoto = false;
  bool hasVoice = false;
  int voiceMs = 0;
  String voiceMime = 'audio/mp4';

  bool get hasPosition => latitude != null && longitude != null;

  /// Still worth carrying to the phones that come in reach.
  bool get active => !cancelled && DateTime.now().difference(time) < const Duration(hours: 6);

  Map<String, Object?> toWire() => cancelled
      ? {'id': id, 'cancel': true}
      : {
          'id': id,
          if (latitude != null) 'lat': latitude,
          if (longitude != null) 'lon': longitude,
          if (accuracy != null) 'acc': accuracy,
          if (battery != null) 'bat': battery,
        };

  static SosAlert? fromWire(Map<String, Object?> j, {required String from, required String name, required DateTime time}) {
    final id = j['id'];
    if (id is! String || id.isEmpty || id.length > 64) return null;
    final lat = j['lat'];
    final lon = j['lon'];
    final hasPos = lat is num && lon is num && lat.abs() <= 90 && lon.abs() <= 180;
    final acc = j['acc'];
    final bat = j['bat'];
    return SosAlert(
      id: id,
      from: from,
      name: name,
      time: time,
      latitude: hasPos ? lat.toDouble() : null,
      longitude: hasPos ? lon.toDouble() : null,
      accuracy: acc is num ? acc.round() : null,
      battery: bat is num ? bat.round().clamp(0, 100) : null,
      cancelled: j['cancel'] == true,
    );
  }

  Map<String, Object?> toJson() => {
        ...toWire(),
        'from': from,
        'name': name,
        't': time.millisecondsSinceEpoch,
        if (cancelled) 'cancel': true,
        'hops': hops,
        if (viaInternet) 'net': true,
        if (hasPhoto) 'photo': true,
        if (hasVoice) 'voice': voiceMs,
        if (hasVoice) 'vmime': voiceMime,
      };

  static SosAlert? fromJson(Object? j) {
    if (j is! Map<String, Object?>) return null;
    final from = j['from'];
    final t = j['t'];
    if (from is! String || t is! int) return null;
    final a = SosAlert.fromWire(j, from: from, name: j['name'] as String? ?? from, time: DateTime.fromMillisecondsSinceEpoch(t));
    if (a == null) return null;
    final v = j['voice'];
    return a
      ..hops = j['hops'] as int? ?? 0
      ..viaInternet = j['net'] == true
      ..hasPhoto = j['photo'] == true
      ..hasVoice = v is int
      ..voiceMs = v is int ? v : 0
      ..voiceMime = j['vmime'] as String? ?? 'audio/mp4';
  }

  /// Keys of its photo and recording in the media store.
  static String photoKey(String id) => 'sos-photo:$id';
  static String voiceKey(String id) => 'sos-voice:$id';

  /// One line for notifications and SMS.
  String summary() {
    final parts = <String>[
      if (hasPosition) 'Position ${latitude!.toStringAsFixed(5)}, ${longitude!.toStringAsFixed(5)}${accuracy != null ? ' (±$accuracy m)' : ''}',
      if (battery != null) 'Batterie $battery %',
    ];
    return parts.isEmpty ? 'Position inconnue' : parts.join(' · ');
  }

  /// A map link anyone can open (SMS).
  String? get mapLink => hasPosition ? 'https://maps.google.com/?q=${latitude!.toStringAsFixed(6)},${longitude!.toStringAsFixed(6)}' : null;
}

/// Reactions offered on a message.
const reactionEmojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];
