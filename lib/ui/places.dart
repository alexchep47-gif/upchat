import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

import '../phone_mesh/phone_mesh_controller.dart';
import '../phone_mesh/rich.dart';
import 'format.dart';
import 'theme.dart';

/// Puts a place at [at]: category, name, note. Shared with everyone.
Future<void> addPlaceDialog(BuildContext context, PhoneMeshController p, LatLng at) async {
  final messenger = ScaffoldMessenger.of(context);
  final result = await showModalBottomSheet<(String, String, String)>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (c) => _AddPlaceSheet(at: at),
  );
  if (result == null) return;
  final (cat, name, note) = result;
  try {
    await p.addPlace(category: cat, name: name, note: note, latitude: at.latitude, longitude: at.longitude);
    messenger.showSnackBar(SnackBar(content: Text('« ${name.isEmpty ? PlaceCategory.of(cat).label : name} » partagé avec les téléphones proches.')));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Impossible : $e')));
  }
}

class _AddPlaceSheet extends StatefulWidget {
  const _AddPlaceSheet({required this.at});
  final LatLng at;

  @override
  State<_AddPlaceSheet> createState() => _AddPlaceSheetState();
}

class _AddPlaceSheetState extends State<_AddPlaceSheet> {
  String _cat = 'water';
  final _name = TextEditingController();
  final _note = TextEditingController();

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Nouveau point', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: t.text)),
              Text(
                '${widget.at.latitude.toStringAsFixed(5)}, ${widget.at.longitude.toStringAsFixed(5)}',
                style: TextStyle(color: t.textSecondary, fontSize: 13),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final c in PlaceCategory.all)
                    ChoiceChip(
                      key: Key('place-cat-${c.id}'),
                      label: Text('${c.emoji} ${c.label}'),
                      selected: _cat == c.id,
                      onSelected: (_) => setState(() => _cat = c.id),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('place-name'),
                controller: _name,
                maxLength: 60,
                decoration: InputDecoration(labelText: 'Nom (facultatif)', hintText: PlaceCategory.of(_cat).label),
              ),
              TextField(
                key: const Key('place-note'),
                controller: _note,
                maxLength: 300,
                maxLines: 3,
                minLines: 1,
                decoration: const InputDecoration(labelText: 'Précisions (horaires, état…)'),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  key: const Key('place-save'),
                  onPressed: () => Navigator.pop(context, (_cat, _name.text.trim(), _note.text.trim())),
                  icon: const Icon(Icons.add_location_alt_rounded),
                  label: const Text('Partager ce point'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A place: what, who shared it, how far; remove it.
Future<void> showPlaceSheet(BuildContext context, PhoneMeshController p, Place pl, {LatLng? me}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (c) {
      final t = UpTokens.of(c);
      final mine = pl.author == p.myId;
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(pl.kind.emoji, style: const TextStyle(fontSize: 34)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(pl.name.isEmpty ? pl.kind.label : pl.name,
                            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: t.text)),
                        Text(pl.kind.label, style: TextStyle(color: t.textSecondary)),
                      ],
                    ),
                  ),
                ],
              ),
              if (pl.note.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(pl.note, style: TextStyle(fontSize: 16, color: t.text))),
              const SizedBox(height: 10),
              Text(
                [
                  mine ? 'Partagé par moi' : 'Partagé par ${p.aliases[pl.author] ?? pl.authorName}',
                  relativeTime(pl.time),
                  if (me != null) 'à ${distanceLabel(haversine(me.latitude, me.longitude, pl.latitude, pl.longitude))}',
                ].join(' · '),
                style: TextStyle(color: t.textSecondary, fontSize: 13),
              ),
              const SizedBox(height: 12),
              TextButton.icon(
                key: const Key('place-delete'),
                onPressed: () {
                  Navigator.pop(c);
                  p.deletePlace(pl);
                },
                icon: const Icon(Icons.delete_outline_rounded, color: UpTokens.danger),
                label: Text(mine ? 'Retirer pour tout le monde' : 'Masquer sur ce téléphone', style: const TextStyle(color: UpTokens.danger)),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Every place, nearest first, by category.
Future<void> showPlacesList(BuildContext context, PhoneMeshController p, {LatLng? me, required void Function(Place) onShow}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (c) => _PlacesList(p: p, me: me, onShow: onShow),
  );
}

class _PlacesList extends StatefulWidget {
  const _PlacesList({required this.p, required this.me, required this.onShow});
  final PhoneMeshController p;
  final LatLng? me;
  final void Function(Place) onShow;

  @override
  State<_PlacesList> createState() => _PlacesListState();
}

class _PlacesListState extends State<_PlacesList> {
  String? _cat;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final me = widget.me;
    double dist(Place x) => me == null ? 0 : haversine(me.latitude, me.longitude, x.latitude, x.longitude);
    final all = widget.p.places;
    final cats = {for (final x in all) x.category};
    final shown = [for (final x in all) if (_cat == null || x.category == _cat) x]..sort((a, b) => dist(a).compareTo(dist(b)));
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.7,
      child: Column(
        children: [
          Text('Points partagés', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: t.text)),
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(label: const Text('Tous'), selected: _cat == null, onSelected: (_) => setState(() => _cat = null)),
                ),
                for (final c in PlaceCategory.all)
                  if (cats.contains(c.id))
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: ChoiceChip(
                        label: Text('${c.emoji} ${c.label}'),
                        selected: _cat == c.id,
                        onSelected: (_) => setState(() => _cat = c.id),
                      ),
                    ),
              ],
            ),
          ),
          Expanded(
            child: shown.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text('Aucun point. Appui long sur la carte pour en ajouter un.',
                          textAlign: TextAlign.center, style: TextStyle(color: t.textSecondary)),
                    ),
                  )
                : ListView(
                    children: [
                      for (final x in shown)
                        ListTile(
                          key: Key('places-row-${x.id}'),
                          leading: Text(x.kind.emoji, style: const TextStyle(fontSize: 26)),
                          title: Text(x.name.isEmpty ? x.kind.label : x.name),
                          subtitle: Text([
                            x.kind.label,
                            if (me != null) distanceLabel(dist(x)),
                            x.author == widget.p.myId ? 'moi' : (widget.p.aliases[x.author] ?? x.authorName),
                          ].join(' · ')),
                          onTap: () {
                            Navigator.pop(context);
                            widget.onShow(x);
                          },
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
