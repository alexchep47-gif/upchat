import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../platform/permissions.dart';
import 'format.dart';
import 'node_detail_screen.dart';
import 'theme.dart';

/// Map of every node that shared its position. Tiles come from
/// OpenStreetMap and need Internet; markers work offline on a blank grid.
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

    return Scaffold(
      appBar: AppBar(title: Text('Carte · ${located.length} nœud${located.length > 1 ? 's' : ''} placé${located.length > 1 ? 's' : ''}')),
      body: Stack(
        children: [
          FlutterMap(
            mapController: _map,
            options: MapOptions(
              initialCenter: initial,
              initialZoom: points.isEmpty ? 5 : 12,
              initialCameraFit: points.length > 1
                  ? CameraFit.coordinates(coordinates: points, padding: const EdgeInsets.all(60), maxZoom: 15)
                  : null,
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.upchat.app',
                maxZoom: 19,
              ),
              MarkerLayer(
                markers: [
                  for (final n in located)
                    Marker(
                      point: LatLng(n.position!.latitude!, n.position!.longitude!),
                      width: 120,
                      height: 64,
                      child: GestureDetector(
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(builder: (_) => NodeDetailScreen(nodeNum: n.num)),
                        ),
                        child: Column(
                          children: [
                            NodeBadge(label: n.shortName, seed: n.num, size: 36),
                            Container(
                              margin: const EdgeInsets.only(top: 2),
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(6)),
                              child: Text(
                                n.num == mesh.myNum ? 'Ma radio' : relativeTime(n.lastHeardAt),
                                style: const TextStyle(color: Colors.white, fontSize: 10),
                              ),
                            ),
                          ],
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
          if (located.isEmpty)
            Positioned(
              left: 16,
              right: 16,
              top: 16,
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(14),
                  child: Text(
                    mesh.isReady
                        ? 'Aucune radio n’a encore partagé sa position. Elles apparaîtront ici dès qu’elles l’envoient.'
                        : 'Connecte ta radio pour voir les nœuds du maillage sur la carte.',
                  ),
                ),
              ),
            ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: 'Me localiser',
        onPressed: _locating ? null : _locate,
        child: _locating ? const CircularProgressIndicator() : const Icon(Icons.my_location),
      ),
    );
  }
}
