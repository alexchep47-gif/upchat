import 'package:flutter/material.dart';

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

/// Coloured round badge with the 1–4 character short name of a node.
class NodeBadge extends StatelessWidget {
  const NodeBadge({super.key, required this.label, required this.seed, this.size = 44});
  final String label;
  final int seed;
  final double size;

  static const _palette = [
    Color(0xFF0C6FA8),
    Color(0xFF2E9E5B),
    Color(0xFF8E5BD6),
    Color(0xFFD9822B),
    Color(0xFF1C8C8C),
    Color(0xFFC2416B),
    Color(0xFF5A6B7D),
  ];

  @override
  Widget build(BuildContext context) {
    final color = _palette[seed.abs() % _palette.length];
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
      child: Text(
        label,
        maxLines: 1,
        style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: size * (label.length > 2 ? 0.28 : 0.36)),
      ),
    );
  }
}
