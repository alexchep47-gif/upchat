import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:provider/provider.dart';

import '../app/sos.dart';
import '../phone_mesh/phone_mesh_controller.dart';
import '../platform/permissions.dart';
import 'chat_extras.dart';
import 'places.dart';
import 'sos_screen.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
import 'format.dart';
import 'phone_chat_screen.dart';
import 'settings_screen.dart' show setPositionSharing;
import 'theme.dart';

/// Map of the phones around that share their position (sent over
/// Bluetooth or Wi‑Fi, no Internet needed), and of this phone. Tiles come
/// from OpenStreetMap; the ones already seen stay available offline for 30
/// days (see main.dart).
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
      reason: 'Pour te placer sur la carte, à côté des téléphones proches.',
      alternative: 'Sans position, la carte montre quand même les téléphones qui partagent la leur.',
    );
    if (!ok) return;
    setState(() => _locating = true);
    try {
      final p = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 20)),
      );
      _phone = LatLng(p.latitude, p.longitude);
      _map.move(_phone!, 15);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Position introuvable. Active la localisation du téléphone et réessaie.')),
        );
      }
    }
    if (mounted) setState(() => _locating = false);
  }

  LatLng? get _here {
    final mine = context.read<PhoneMeshController>().mesh?.myPosition;
    return _phone ?? (mine == null ? null : LatLng(mine.latitude, mine.longitude));
  }

  Future<void> _addAt(LatLng at) async {
    final p = context.read<PhoneMeshController>();
    if (!p.running) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Active UpChat pour partager un point.')));
      return;
    }
    await addPlaceDialog(context, p, at);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.watch<PhoneMeshController>();
    final places = p.places;
    final alerts = [for (final a in p.alerts) if (a.hasPosition && a.active) a];
    final t = UpTokens.of(context);
    final pad = MediaQuery.paddingOf(context);
    final located = [for (final x in p.knownPeers) if (x.position != null) x];
    final mine = p.mesh?.myPosition;
    final me = _phone ?? (mine == null ? null : LatLng(mine.latitude, mine.longitude));
    final points = [for (final x in located) LatLng(x.position!.latitude, x.position!.longitude)];
    final framed = [...points, ?me];
    final activeIds = {for (final x in p.peers) x.id};
    return Scaffold(
      body: Stack(
        children: [
          FlutterMap(
            mapController: _map,
            options: MapOptions(
              initialCenter: framed.isNotEmpty ? framed.first : const LatLng(3.848, 11.502),
              initialZoom: framed.isEmpty ? 5 : 15,
              initialCameraFit: framed.length > 1
                  ? CameraFit.coordinates(coordinates: framed, padding: const EdgeInsets.all(80), maxZoom: 17)
                  : null,
              onLongPress: (_, at) => _addAt(at),
            ),
            children: [
              TileLayer(
                urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                userAgentPackageName: 'com.upchat.app',
                // Offline, unseen tiles are simply blank: no error spam.
                tileProvider: NetworkTileProvider(silenceExceptions: true),
                maxZoom: 19,
              ),
              if (me != null && mine != null && _phone == null && mine.accuracy > 15)
                CircleLayer(circles: [
                  CircleMarker(
                    point: me,
                    radius: mine.accuracy.toDouble(),
                    useRadiusInMeter: true,
                    color: UpTokens.accent.withValues(alpha: 0.12),
                    borderColor: UpTokens.accent.withValues(alpha: 0.4),
                    borderStrokeWidth: 1,
                  ),
                ]),
              MarkerLayer(
                markers: [
                  for (final pl in places)
                    Marker(
                      point: LatLng(pl.latitude, pl.longitude),
                      width: 120,
                      height: 58,
                      child: GestureDetector(
                        key: Key('map-place-${pl.id}'),
                        onTap: () => showPlaceSheet(context, p, pl, me: _here),
                        child: Column(
                          children: [
                            Container(
                              width: 34,
                              height: 34,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: Colors.white,
                                shape: BoxShape.circle,
                                border: Border.all(color: UpTokens.accent, width: 2),
                                boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 4)],
                              ),
                              child: Text(pl.kind.emoji, style: const TextStyle(fontSize: 18)),
                            ),
                            Container(
                              margin: const EdgeInsets.only(top: 2),
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(6)),
                              child: Text(
                                pl.name.isEmpty ? pl.kind.label : pl.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 10),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  for (final a in alerts)
                    Marker(
                      point: LatLng(a.latitude!, a.longitude!),
                      width: 140,
                      height: 64,
                      child: GestureDetector(
                        key: Key('map-sos-${a.id}'),
                        onTap: () => a.from == p.myId
                            ? (SosController.instance == null ? null : openSosScreen(context, SosController.instance!))
                            : openAlert(Navigator.of(context), p, a.id),
                        child: Column(
                          children: [
                            const Icon(Icons.sos_rounded, color: UpTokens.danger, size: 40),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(color: UpTokens.danger, borderRadius: BorderRadius.circular(6)),
                              child: Text(
                                a.from == p.myId ? 'Mon SOS' : 'SOS ${p.aliases[a.from] ?? a.name}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  for (final x in located)
                    Marker(
                      point: LatLng(x.position!.latitude, x.position!.longitude),
                      width: 170,
                      height: 66,
                      child: GestureDetector(
                        key: Key('map-peer-${x.id}'),
                        onTap: () => openPhoneChat(Navigator.of(context), p, peer: x.id),
                        child: Column(
                          children: [
                            Opacity(
                              opacity: activeIds.contains(x.id) ? 1 : 0.55,
                              child: PeerAvatar(phones: p, peer: x.id, name: p.peerName(x.id), size: 36),
                            ),
                            Container(
                              margin: const EdgeInsets.only(top: 2),
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(6)),
                              child: Text(
                                [
                                  p.peerName(x.id),
                                  relativeTime(x.position!.time),
                                  if (me != null)
                                    distanceLabel(haversine(me.latitude, me.longitude, x.position!.latitude, x.position!.longitude)),
                                ].join(' · '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 10),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (me != null)
                    Marker(
                      point: me,
                      width: 22,
                      height: 22,
                      child: Container(
                        key: const Key('map-me'),
                        decoration: BoxDecoration(
                          color: UpTheme.signal,
                          shape: BoxShape.circle,
                          border: Border.all(color: Colors.white, width: 3),
                          boxShadow: const [BoxShadow(color: Colors.black26, blurRadius: 6)],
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
                        Text('Carte', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: t.text)),
                        Flexible(
                          child: Text(
                            '  ·  ${located.length} téléphone${located.length > 1 ? 's' : ''} · ${places.length} point${places.length > 1 ? 's' : ''}',
                            key: const Key('map-counts'),
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 15, color: t.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                if (located.isEmpty && places.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Glass(
                      radius: 18,
                      padding: const EdgeInsets.all(14),
                      child: Text(
                        p.running
                            ? 'Aucun téléphone proche ne partage sa position pour l’instant. Appui long sur la carte pour ajouter un point '
                                '(point d’eau, hôpital, boulangerie, station…) : il est partagé avec tous.'
                            : 'Active UpChat pour voir les téléphones proches et les points partagés.',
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
            bottom: pad.bottom + 12,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Lifted(
                radius: 26,
                child: Glass(
                  radius: 26,
                  padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.share_location_rounded, size: 20, color: p.sharingPosition ? UpTokens.accent : t.textSecondary),
                      const SizedBox(width: 8),
                      Flexible(child: Text('Partager ma position', style: TextStyle(fontSize: 15, color: t.text))),
                      Switch.adaptive(
                        key: const Key('map-share'),
                        value: p.sharingPosition,
                        onChanged: (v) => setPositionSharing(context, p, v),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          if (SosController.instance != null)
            Positioned(
              right: 14,
              top: pad.top + 64,
              child: SosButton(sos: SosController.instance!, size: 58),
            ),
          Positioned(
            right: 16,
            bottom: pad.bottom + 140,
            child: Lifted(
              radius: 26,
              child: Glass(
                radius: 26,
                child: SizedBox(
                  width: 52,
                  height: 52,
                  child: UpIconButton(
                    key: const Key('map-places'),
                    icon: Icons.list_alt_rounded,
                    tooltip: 'Liste des points',
                    onTap: () => showPlacesList(context, p, me: _here, onShow: (pl) => _map.move(LatLng(pl.latitude, pl.longitude), 17)),
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            right: 16,
            bottom: pad.bottom + 76,
            child: Lifted(
              radius: 26,
              child: Glass(
                radius: 26,
                child: SizedBox(
                  width: 52,
                  height: 52,
                  child: UpIconButton(
                    key: const Key('map-add-place'),
                    icon: Icons.add_location_alt_rounded,
                    tooltip: 'Ajouter un point ici',
                    onTap: () => _addAt(_here ?? _map.camera.center),
                  ),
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
