import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/proto/messages.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
import 'find_screen.dart';
import 'format.dart';
import 'theme.dart';

/// Icons offered for a map point (any emoji received from others shows too).
const waypointEmojis = ['📍', '🏕', '🏠', '💧', '⚠️', '🚗', '⛽', '🏥', '🍴', '📻', '🚩', '🆘'];

/// How long a new point stays on everyone's map.
const waypointLifetimes = <(String, Duration?)>[
  ('1 h', Duration(hours: 1)),
  ('24 h', Duration(hours: 24)),
  ('7 jours', Duration(days: 7)),
  ('Toujours', null),
];

/// Refuses input past [maxBytes] of UTF-8: the firmware limits names to 30
/// bytes and descriptions to 100, and accents or emoji take more than one.
class Utf8LengthLimiter extends TextInputFormatter {
  Utf8LengthLimiter(this.maxBytes);
  final int maxBytes;

  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) =>
      utf8.encode(newValue.text).length <= maxBytes ? newValue : oldValue;
}

/// Sheet to create a point at [at], or edit [existing].
Future<void> showWaypointEditor(BuildContext context, {required LatLng at, Waypoint? existing}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (c) => _WaypointEditor(at: at, existing: existing),
  );
}

class _WaypointEditor extends StatefulWidget {
  const _WaypointEditor({required this.at, this.existing});
  final LatLng at;
  final Waypoint? existing;

  @override
  State<_WaypointEditor> createState() => _WaypointEditorState();
}

class _WaypointEditorState extends State<_WaypointEditor> {
  late final _name = TextEditingController(text: widget.existing?.name ?? '');
  late final _desc = TextEditingController(text: widget.existing?.description ?? '');
  late String _emoji = widget.existing?.emoji ?? waypointEmojis.first;
  late int _life = widget.existing != null && widget.existing!.expire == 0 ? 3 : 1;
  late bool _locked = (widget.existing?.lockedTo ?? 0) != 0;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _desc.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final mesh = context.read<MeshController>();
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    setState(() => _busy = true);
    try {
      await mesh.saveWaypoint(
        id: widget.existing?.id,
        latitude: widget.at.latitude,
        longitude: widget.at.longitude,
        name: _name.text,
        description: _desc.text,
        emoji: _emoji,
        lifetime: waypointLifetimes[_life].$2,
        locked: _locked,
      );
      nav.pop();
      messenger.showSnackBar(const SnackBar(content: Text('Point partagé sur le maillage')));
    } catch (e) {
      if (mounted) setState(() => _busy = false);
      messenger.showSnackBar(SnackBar(content: Text('Impossible de partager le point : $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final mesh = context.watch<MeshController>();
    final canSave = mesh.isReady && _name.text.trim().isNotEmpty && !_busy;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    InputDecoration field(String hint) => InputDecoration(
      hintText: hint,
      filled: true,
      fillColor: t.surface,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12), borderSide: BorderSide.none),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    );

    return Padding(
      padding: EdgeInsets.only(bottom: keyboard),
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Glass(
            key: const Key('waypoint-editor'),
            radius: 22,
            tint: t.surfaceElevated.withValues(alpha: 0.97),
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.existing == null ? 'Nouveau point' : 'Modifier le point',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: t.text),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${widget.at.latitude.toStringAsFixed(5)}, ${widget.at.longitude.toStringAsFixed(5)} · visible par tout le canal principal',
                    style: TextStyle(color: t.textSecondary, fontSize: 13),
                  ),
                  const SizedBox(height: 14),
                  SizedBox(
                    height: 46,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      children: [
                        for (final e in {...waypointEmojis, _emoji})
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: Pressable(
                              key: Key('wp-emoji-$e'),
                              onTap: () => setState(() => _emoji = e),
                              child: AnimatedContainer(
                                duration: UpTokens.fast,
                                width: 46,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: e == _emoji ? UpTokens.accent.withValues(alpha: 0.18) : t.surface,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: e == _emoji ? UpTokens.accent : Colors.transparent,
                                    width: 2,
                                  ),
                                ),
                                child: Text(e, style: const TextStyle(fontSize: 22)),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    key: const Key('wp-name'),
                    controller: _name,
                    autofocus: widget.existing == null,
                    textCapitalization: TextCapitalization.sentences,
                    inputFormatters: [Utf8LengthLimiter(30)],
                    onChanged: (_) => setState(() {}),
                    style: TextStyle(color: t.text, fontSize: 17),
                    decoration: field('Nom (ex. Point d’eau)'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    key: const Key('wp-desc'),
                    controller: _desc,
                    minLines: 1,
                    maxLines: 3,
                    textCapitalization: TextCapitalization.sentences,
                    inputFormatters: [Utf8LengthLimiter(100)],
                    style: TextStyle(color: t.text, fontSize: 15),
                    decoration: field('Description (facultatif)'),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    'Reste sur la carte',
                    style: TextStyle(color: t.textSecondary, fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      for (var i = 0; i < waypointLifetimes.length; i++)
                        Expanded(
                          child: Padding(
                            padding: EdgeInsets.only(right: i == waypointLifetimes.length - 1 ? 0 : 6),
                            child: Pressable(
                              key: Key('wp-life-$i'),
                              onTap: () => setState(() => _life = i),
                              child: AnimatedContainer(
                                duration: UpTokens.fast,
                                height: 36,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: i == _life ? UpTokens.accent : t.surface,
                                  borderRadius: BorderRadius.circular(10),
                                ),
                                child: Text(
                                  waypointLifetimes[i].$1,
                                  style: TextStyle(
                                    color: i == _life ? Colors.white : t.text,
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Verrouiller', style: TextStyle(color: t.text, fontSize: 16)),
                            Text(
                              'Seule ta radio pourra le modifier ou le supprimer.',
                              style: TextStyle(color: t.textSecondary, fontSize: 13),
                            ),
                          ],
                        ),
                      ),
                      Switch.adaptive(
                        key: const Key('wp-lock'),
                        value: _locked,
                        onChanged: (v) => setState(() => _locked = v),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  if (!mesh.isReady)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 8),
                      child: Text(
                        'Connecte ta radio pour partager un point.',
                        style: TextStyle(color: UpTokens.warn, fontSize: 14),
                      ),
                    ),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      key: const Key('wp-save'),
                      onPressed: canSave ? _save : null,
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: _busy
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : Text(widget.existing == null ? 'Partager le point' : 'Mettre à jour'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Sheet describing a shared point, with directions and actions.
Future<void> showWaypointDetails(BuildContext context, Waypoint w, {LatLng? from}) {
  final t = UpTokens.of(context);
  final mesh = context.read<MeshController>();
  final author = mesh.client.waypointAuthors[w.id];
  final authorName = author == null
      ? null
      : author == mesh.myNum
      ? 'toi'
      : mesh.client.nodes[author]?.longName ?? nodeIdFromNum(author);
  final mine = mesh.client.myNode?.position;
  final origin = from ?? ((mine != null && mine.isValid) ? LatLng(mine.latitude!, mine.longitude!) : null);
  String? where;
  if (origin != null && w.hasPosition) {
    final d = haversine(origin.latitude, origin.longitude, w.latitude!, w.longitude!);
    final b = bearingDegrees(origin.latitude, origin.longitude, w.latitude!, w.longitude!);
    where = '${distanceLabel(d)} · ${compassPoint(b)} (${b.round()}°) ${from != null ? 'de toi' : 'de ta radio'}';
  }
  final expires = w.expire == 0
      ? 'Sans limite'
      : 'Jusqu’au ${_dateLabel(DateTime.fromMillisecondsSinceEpoch(w.expire * 1000))}';
  final canEdit = mesh.canEditWaypoint(w);

  Widget fact(IconData icon, String text) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: t.textSecondary),
        const SizedBox(width: 10),
        Expanded(
          child: Text(text, style: TextStyle(color: t.text, fontSize: 15)),
        ),
      ],
    ),
  );

  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (c) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Glass(
          key: const Key('waypoint-details'),
          radius: 22,
          tint: t.surfaceElevated.withValues(alpha: 0.97),
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 52,
                    height: 52,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(color: t.surface, shape: BoxShape.circle),
                    child: Text(w.emoji ?? '📍', style: const TextStyle(fontSize: 28)),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          w.name.isEmpty ? 'Point sans nom' : w.name,
                          style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: t.text),
                        ),
                        if (authorName != null)
                          Text('Partagé par $authorName', style: TextStyle(color: t.textSecondary, fontSize: 14)),
                      ],
                    ),
                  ),
                ],
              ),
              if (w.description.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(w.description, style: TextStyle(color: t.text, fontSize: 16)),
                ),
              const SizedBox(height: 6),
              if (where != null) fact(Icons.near_me_rounded, where),
              if (w.hasPosition)
                fact(Icons.place_rounded, '${w.latitude!.toStringAsFixed(5)}, ${w.longitude!.toStringAsFixed(5)}'),
              fact(Icons.timer_outlined, expires),
              if (w.lockedTo != 0)
                fact(
                  Icons.lock_rounded,
                  w.lockedTo == mesh.myNum ? 'Verrouillé par ta radio' : 'Verrouillé : seul son auteur peut le changer',
                ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      key: const Key('wp-find'),
                      onPressed: () {
                        Navigator.pop(c);
                        Navigator.of(
                          context,
                        ).push(MaterialPageRoute<void>(builder: (_) => FindScreen(waypointId: w.id)));
                      },
                      icon: const Icon(Icons.explore_rounded),
                      label: const Text('Y aller'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size.fromHeight(46),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                    ),
                  ),
                  if (canEdit) ...[
                    const SizedBox(width: 8),
                    UpIconButton(
                      key: const Key('wp-edit'),
                      icon: Icons.edit_rounded,
                      tooltip: 'Modifier',
                      onTap: () {
                        Navigator.pop(c);
                        showWaypointEditor(context, at: LatLng(w.latitude!, w.longitude!), existing: w);
                      },
                    ),
                    UpIconButton(
                      key: const Key('wp-delete'),
                      icon: Icons.delete_outline_rounded,
                      tooltip: 'Supprimer pour tous',
                      onTap: () async {
                        final messenger = ScaffoldMessenger.of(context);
                        final ok = await showDialog<bool>(
                          context: c,
                          builder: (d) => AlertDialog(
                            title: const Text('Supprimer ce point ?'),
                            content: const Text('Il disparaîtra de la carte de tous ceux qui l’ont reçu.'),
                            actions: [
                              TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Annuler')),
                              FilledButton(
                                key: const Key('wp-delete-confirm'),
                                onPressed: () => Navigator.pop(d, true),
                                child: const Text('Supprimer'),
                              ),
                            ],
                          ),
                        );
                        if (ok != true || !c.mounted) return;
                        Navigator.pop(c);
                        try {
                          await mesh.deleteWaypoint(w.id);
                          messenger.showSnackBar(const SnackBar(content: Text('Point supprimé pour tous')));
                        } catch (e) {
                          messenger.showSnackBar(SnackBar(content: Text('Suppression impossible : $e')));
                        }
                      },
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

String _dateLabel(DateTime d) {
  const months = ['janv.', 'févr.', 'mars', 'avr.', 'mai', 'juin', 'juil.', 'août', 'sept.', 'oct.', 'nov.', 'déc.'];
  final hh = d.hour.toString().padLeft(2, '0');
  final mm = d.minute.toString().padLeft(2, '0');
  return '${d.day} ${months[d.month - 1]} à $hh:$mm';
}
