import 'package:flutter/material.dart';

import 'design/widgets.dart';

String relativeTime(DateTime? t, {DateTime? now}) {
  if (t == null) return 'jamais';
  final n = now ?? DateTime.now();
  final d = n.difference(t);
  if (d.inSeconds < 60) return 'à l’instant';
  if (d.inMinutes < 60) return 'il y a ${d.inMinutes} min';
  if (d.inHours < 24) return 'il y a ${d.inHours} h';
  if (d.inDays < 7) return 'il y a ${d.inDays} j';
  return '${t.day.toString().padLeft(2, '0')}/${t.month.toString().padLeft(2, '0')}/${t.year}';
}

String clock(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

String distanceLabel(double meters) =>
    meters < 1000 ? '${meters.round()} m' : '${(meters / 1000).toStringAsFixed(meters < 10000 ? 1 : 0)} km';

/// Round badge with the 1–4 character short name of a node.
class NodeBadge extends StatelessWidget {
  const NodeBadge({super.key, required this.label, required this.seed, this.size = 44});
  final String label;
  final int seed;
  final double size;

  @override
  Widget build(BuildContext context) => Avatar(label: label, seed: seed, size: size);
}

/// Time shown in a conversation list: hour today, weekday this week,
/// date otherwise.
String listTime(DateTime t, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(t.year, t.month, t.day);
  final diff = today.difference(day).inDays;
  if (diff <= 0) return clock(t);
  if (diff == 1) return 'hier';
  if (diff < 7) return const ['lun.', 'mar.', 'mer.', 'jeu.', 'ven.', 'sam.', 'dim.'][t.weekday - 1];
  return '${t.day.toString().padLeft(2, '0')}/${t.month.toString().padLeft(2, '0')}/${t.year % 100}';
}

/// Label of the date separator in a chat.
String dayLabel(DateTime t, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final today = DateTime(n.year, n.month, n.day);
  final diff = today.difference(DateTime(t.year, t.month, t.day)).inDays;
  if (diff <= 0) return 'Aujourd’hui';
  if (diff == 1) return 'Hier';
  const months = ['janvier', 'février', 'mars', 'avril', 'mai', 'juin', 'juillet', 'août', 'septembre', 'octobre', 'novembre', 'décembre'];
  return t.year == n.year ? '${t.day} ${months[t.month - 1]}' : '${t.day} ${months[t.month - 1]} ${t.year}';
}
