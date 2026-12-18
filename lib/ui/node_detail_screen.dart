import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/models.dart';
import '../mesh/proto/messages.dart';
import 'chat_screen.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
import 'find_screen.dart';
import 'format.dart';
import 'metrics_chart.dart';
import 'theme.dart';

class NodeDetailScreen extends StatefulWidget {
  const NodeDetailScreen({super.key, required this.nodeNum});
  final int nodeNum;

  @override
  State<NodeDetailScreen> createState() => _NodeDetailScreenState();
}

class _NodeDetailScreenState extends State<NodeDetailScreen> {
  bool _tracing = false;
  String? _traceResult;

  Future<void> _trace(MeshController mesh) async {
    setState(() {
      _tracing = true;
      _traceResult = null;
    });
    try {
      final r = await mesh.client.traceRoute(widget.nodeNum);
      String name(int n) => mesh.client.nodes[n]?.shortName ?? nodeIdFromNum(n);
      final there = [name(mesh.myNum), ...r.towards.map(name), name(r.destination)].join(' → ');
      final back = r.back.isEmpty ? null : [name(r.destination), ...r.back.map(name), name(mesh.myNum)].join(' → ');
      _traceResult = r.towards.isEmpty ? 'Lien direct : $there' : 'Aller : $there${back == null ? '' : '\nRetour : $back'}';
    } catch (e) {
      _traceResult = 'Échec : $e';
    }
    if (mounted) setState(() => _tracing = false);
  }

  Future<void> _run(Future<void> Function() action, String done) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
      messenger.showSnackBar(SnackBar(content: Text(done)));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Impossible : $e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final node = mesh.client.nodes[widget.nodeNum];
    if (node == null) {
      return const UpPage(title: 'Nœud', largeTitle: false, slivers: [
        SliverToBoxAdapter(child: EmptyState(icon: Icons.hub_rounded, title: 'Nœud retiré', message: 'Il n’est plus dans la liste.')),
      ]);
    }
    final isMe = node.num == mesh.myNum;
    final me = mesh.client.myNode;
    final dist = (me != null && !isMe) ? mesh.distanceBetween(me, node) : null;
    final dm = node.deviceMetrics;
    final env = node.environment;
    final pos = node.position;

    final t = UpTokens.of(context);
    Widget row(IconData icon, String label, String value) =>
        InsetRow(icon: icon, iconColor: const Color(0xFF8E8E93), title: label, value: value, chevron: false);

    final info = <Widget>[
      if (node.user != null) row(Icons.memory_rounded, 'Matériel', hardwareLabel(node.user!.hwModel)),
      if (node.user != null) row(Icons.badge_rounded, 'Rôle', deviceRoleLabels[node.user!.role] ?? '—'),
      if (!isMe) row(Icons.access_time_rounded, 'Entendu', relativeTime(node.lastHeardAt)),
      if (!isMe && node.hopsAway != null) row(Icons.call_split_rounded, 'Sauts', node.hopsAway == 0 ? 'direct' : '${node.hopsAway}'),
      if (!isMe && node.snr != 0) row(Icons.network_check_rounded, 'Signal (SNR)', '${node.snr.toStringAsFixed(1)} dB'),
      if (!isMe && node.rssi != null) row(Icons.signal_cellular_alt_rounded, 'RSSI', '${node.rssi} dBm'),
      if (dist != null) row(Icons.straighten_rounded, 'Distance', distanceLabel(dist)),
    ];
    final telemetry = <Widget>[
      if (pos != null && pos.isValid)
        row(Icons.place_rounded, 'Position', '${pos.latitude!.toStringAsFixed(4)}, ${pos.longitude!.toStringAsFixed(4)}'),
      if (pos?.altitude != null) row(Icons.terrain_rounded, 'Altitude', '${pos!.altitude} m'),
      if (dm?.batteryLevel != null)
        row(Icons.battery_std_rounded, 'Batterie', dm!.batteryLevel! > 100 ? 'secteur' : '${dm.batteryLevel} %'),
      if (dm?.voltage != null && dm!.voltage! > 0) row(Icons.bolt_rounded, 'Tension', '${dm.voltage!.toStringAsFixed(2)} V'),
      if (dm?.channelUtilization != null)
        row(Icons.waves_rounded, 'Occupation du canal', '${dm!.channelUtilization!.toStringAsFixed(1)} %'),
      if (dm?.airUtilTx != null) row(Icons.upload_rounded, 'Temps d’émission', '${dm!.airUtilTx!.toStringAsFixed(2)} %'),
      if (dm?.uptimeSeconds != null) row(Icons.timer_rounded, 'Allumé depuis', _uptime(dm!.uptimeSeconds!)),
      if (env?.temperature != null) row(Icons.thermostat_rounded, 'Température', '${env!.temperature!.toStringAsFixed(1)} °C'),
      if (env?.relativeHumidity != null) row(Icons.water_drop_rounded, 'Humidité', '${env!.relativeHumidity!.round()} %'),
      if (env?.barometricPressure != null)
        row(Icons.speed_rounded, 'Pression', '${env!.barometricPressure!.toStringAsFixed(0)} hPa'),
    ];

    return UpPage(
      title: node.longName,
      largeTitle: false,
      slivers: [
        SliverList.list(children: [
          const SizedBox(height: 8),
          Center(child: NodeBadge(label: node.shortName, seed: node.num, size: 96)),
          const SizedBox(height: 12),
          Text(node.longName,
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 26, fontWeight: FontWeight.w700, color: t.text, letterSpacing: -0.4)),
          const SizedBox(height: 2),
          Text(isMe ? '${node.id} · ta radio' : node.id,
              textAlign: TextAlign.center, style: TextStyle(color: t.textSecondary, fontSize: 15)),
          const SizedBox(height: 18),
          if (!isMe)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  _ActionTile(
                    icon: Icons.chat_bubble_rounded,
                    label: 'Message',
                    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => ChatScreen(conversation: ConversationKey.direct(node.num)),
                    )),
                  ),
                  _ActionTile(
                    icon: Icons.route_rounded,
                    label: 'Route',
                    busy: _tracing,
                    onTap: _tracing || !mesh.isReady ? null : () => _trace(mesh),
                  ),
                  _ActionTile(
                    key: const Key('node-find'),
                    icon: Icons.explore_rounded,
                    label: 'Trouver',
                    onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => FindScreen(nodeNum: node.num),
                    )),
                  ),
                  _ActionTile(
                    icon: node.isFavorite ? Icons.star_rounded : Icons.star_border_rounded,
                    label: node.isFavorite ? 'Favori' : 'Favoris',
                    onTap: !mesh.isReady
                        ? null
                        : () => _run(() => mesh.client.setFavorite(node.num, !node.isFavorite), 'Favoris mis à jour'),
                  ),
                ],
              ),
            ),
          if (_traceResult != null)
            InsetGroup(header: 'Route', children: [
              Padding(padding: const EdgeInsets.all(16), child: Text(_traceResult!, style: TextStyle(color: t.text, fontSize: 15))),
            ]),
          if (info.isNotEmpty) InsetGroup(header: 'Liaison', children: info),
          if (telemetry.isNotEmpty) InsetGroup(header: 'Mesures', children: telemetry),
          if (!isMe)
            InsetGroup(
              footer: 'La radio de ce nœud répond avec sa batterie et l’occupation du canal ; chaque réponse s’ajoute à l’historique.',
              children: [
                InsetRow(
                  key: const Key('node-telemetry'),
                  icon: Icons.monitor_heart_rounded,
                  iconColor: const Color(0xFF34C759),
                  title: 'Demander ses mesures',
                  chevron: false,
                  onTap: !mesh.isReady
                      ? null
                      : () => _run(() => mesh.client.requestTelemetry(node.num), 'Demande envoyée'),
                ),
              ],
            ),
          MetricsCharts(history: node.history),
          if (!isMe)
            InsetGroup(
              footer: 'Il réapparaîtra s’il est entendu à nouveau.',
              children: [
                InsetRow(
                  icon: Icons.delete_rounded,
                  title: 'Retirer de la liste',
                  destructive: true,
                  chevron: false,
                  onTap: !mesh.isReady
                      ? null
                      : () async {
                          final nav = Navigator.of(context);
                          await _run(() => mesh.removeNode(node.num), 'Nœud retiré');
                          if (mounted) nav.pop();
                        },
                ),
              ],
            ),
        ]),
      ],
    );
  }

  static String _uptime(int s) {
    final d = Duration(seconds: s);
    if (d.inDays > 0) return '${d.inDays} j ${d.inHours % 24} h';
    if (d.inHours > 0) return '${d.inHours} h ${d.inMinutes % 60} min';
    return '${d.inMinutes} min';
  }
}

/// Round action tile under the avatar (message, route, favourite).
class _ActionTile extends StatelessWidget {
  const _ActionTile({super.key, required this.icon, required this.label, required this.onTap, this.busy = false});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final color = onTap == null ? t.textSecondary : UpTokens.accent;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Pressable(
          onTap: onTap,
          child: Container(
            height: 64,
            decoration: BoxDecoration(color: t.surface, borderRadius: BorderRadius.circular(14)),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                busy
                    ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(icon, color: color, size: 24),
                const SizedBox(height: 4),
                Text(label, style: TextStyle(color: color, fontSize: 12.5, fontWeight: FontWeight.w500)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
