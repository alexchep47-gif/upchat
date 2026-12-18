import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../platform/permissions.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
import 'format.dart';
import 'node_detail_screen.dart';
import 'theme.dart';
import 'waypoint_sheets.dart';

/// Map of every node that shared its position and of the points shared on
/// the mesh. Tiles come from OpenStreetMap; the ones already seen stay
/// available offline for 30 days (see main.dart). Long-press to share a point.
class MapScreen extends StatefulWidget {
  const MapScreen({super.key});

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  final _map = MapController();
  LatLng? _phone;
  bool _locating = false;

  Future<void> _locate() async {
    final ok = await Permissions.location(
      context,
      reason: 'Pour te placer sur la carte, à côté des radios.',
      alternative: 'Sans position, la carte montre quand même les radios qui partagent la leur.',
    );
    if (!ok) return;
    setState(() => _locating = true);
    try {
      final p = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 20)),
      );
      _phone = LatLng(p.latitude, p.longitude);
      _map.move(_phone!, 14);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Position introuvable. Active la localisation du téléphone et réessaie.')),
        );
      }
    }
    if (mounted) setState(() => _locating = false);
  }

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final located = mesh.client.nodes.values.where((n) => n.position?.isValid ?? false).toList();
    final points = [for (final n in located) LatLng(n.position!.latitude!, n.position!.longitude!)];
    final initial = points.isNotEmpty ? points.first : const LatLng(3.848, 11.502);
    final wps = mesh.waypoints().where((w) => w.hasPosition).toList();
    final framed = [...points, for (final w in wps) LatLng(w.latitude!, w.longitude!)];
    // Nodes at almost the same spot (often rounded positions) would hide each
    // other: fan them out sideways.
    final spread = <int, int>{};
    for (var i = 0; i < located.length; i++) {
      var k = 0;
      for (var j = 0; j < i; j++) {
        if (haversine(points[i].latitude, points[i].longitude, points[j].latitude, points[j].longitude) < 150) k++;
      }
      spread[located[i].num] = k;
    }

    final t = UpTokens.of(context);
    final pad = MediaQuery.paddingOf(context);
    return Scaffold(
      body: Stack(
        children: [
          FlutterMap(
            mapController: _map,
            options: MapOptions(
              initialCenter: initial,
              initialZoom: framed.isEmpty ? 5 : 12,
              initialCameraFit: framed.length > 1
                  ? CameraFit.coordinates(coordinates: framed, padding: const EdgeInsets.all(70), maxZoom: 15)
                  : null,
              onLongPress: (_, at) {
                HapticFeedback.mediumImpact();
                showWaypointEditor(context, at: at);
              },
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.upchat.app',
                // Offline, unseen tiles are simply blank: no error spam.
                tileProvider: NetworkTileProvider(silenceExceptions: true),
                maxZoom: 19,
              ),
              MarkerLayer(
                markers: [
                  for (final w in wps)
                    Marker(
                      point: LatLng(w.latitude!, w.longitude!),
                      width: 130,
                      height: 70,
                      child: GestureDetector(
                        key: Key('wp-marker-${w.id}'),
                        onTap: () => showWaypointDetails(context, w, from: _phone),
                        child: Column(
                          children: [
                            Container(
                              width: 42,
                              height: 42,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: t.surfaceElevated,
                                shape: BoxShape.circle,
                                border: Border.all(color: UpTokens.accent, width: 2.5),
                                boxShadow: const [
                                  BoxShadow(color: Colors.black26, blurRadius: 8, offset: Offset(0, 3)),
                                ],
                              ),
                              child: Text(w.emoji ?? '📍', style: const TextStyle(fontSize: 22)),
                            ),
                            if (w.name.isNotEmpty)
                              Container(
                                margin: const EdgeInsets.only(top: 3),
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.black54,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  w.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  for (final n in located)
                    Marker(
                      point: LatLng(n.position!.latitude!, n.position!.longitude!),
                      width: 170,
                      height: 64,
                      child: Transform.translate(
                        offset: Offset((spread[n.num] ?? 0) * 70.0, (spread[n.num] ?? 0) * 26.0),
                        child: GestureDetector(
                          onTap: () => Navigator.of(
                            context,
                          ).push(MaterialPageRoute<void>(builder: (_) => NodeDetailScreen(nodeNum: n.num))),
                          child: Column(
                            children: [
                              NodeBadge(label: n.shortName, seed: n.num, size: 36),
                              Container(
                                margin: const EdgeInsets.only(top: 2),
                                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                decoration: BoxDecoration(
                                  color: Colors.black54,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Text(
                                  n.num == mesh.myNum
                                      ? 'Ma radio'
                                      : [
                                          relativeTime(n.lastHeardAt),
                                          if (n.position!.uncertaintyMeters != null)
                                            '± ${distanceLabel(n.position!.uncertaintyMeters!)}',
                                        ].join(' · '),
                                  style: const TextStyle(color: Colors.white, fontSize: 10),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (_phone != null)
                    Marker(
                      point: _phone!,
                      width: 22,
                      height: 22,
                      child: Container(
                        decoration: BoxDecoration(
                          color: UpTheme.signal,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 3),
                        ),
                      ),
                    ),
                ],
              ),
              SimpleAttributionLayer.singleLink(text: '© contributeurs OpenStreetMap'),
            ],
          ),
          Positioned(
            left: 16,
            right: 16,
            top: pad.top + 8,
            child: Column(
              children: [
                Lifted(
                  child: Glass(
                    radius: 22,
                    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.map_rounded, color: UpTokens.accent, size: 20),
                        const SizedBox(width: 8),
                        Text(
                          'Carte',
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: t.text),
                        ),
                        Flexible(
                          child: Text(
                            '  ·  ${located.length} nœud${located.length > 1 ? 's' : ''}'
                            '${wps.isEmpty ? '' : '  ·  ${wps.length} point${wps.length > 1 ? 's' : ''}'}',
                            key: const Key('map-counts'),
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 15, color: t.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (located.isEmpty && wps.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Glass(
                      radius: 18,
                      padding: const EdgeInsets.all(14),
                      child: Text(
                        mesh.isReady
                            ? 'Aucune radio n’a encore partagé sa position. Elles apparaîtront ici dès qu’elles l’envoient.'
                            : 'Connecte ta radio pour voir les nœuds du maillage sur la carte.',
                        textAlign: TextAlign.center,
                        style: TextStyle(color: t.text, fontSize: 15),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Positioned(
            left: 16,
            right: 84,
            bottom: pad.bottom + 18,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Glass(
                radius: 14,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                child: Text(
                  'Appui long pour partager un point · zones vues gardées hors-ligne',
                  style: TextStyle(fontSize: 12.5, color: t.text),
                ),
              ),
            ),
          ),
          Positioned(
            right: 16,
            bottom: pad.bottom + 12,
            child: Lifted(
              radius: 26,
              child: Glass(
                radius: 26,
                child: SizedBox(
                  width: 52,
                  height: 52,
                  child: _locating
                      ? const Padding(padding: EdgeInsets.all(15), child: CircularProgressIndicator(strokeWidth: 2.4))
                      : UpIconButton(icon: Icons.near_me_rounded, tooltip: 'Me localiser', onTap: _locate),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
