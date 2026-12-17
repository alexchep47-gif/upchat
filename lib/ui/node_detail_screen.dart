import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/models.dart';
import '../mesh/proto/messages.dart';
import 'chat_screen.dart';
import 'format.dart';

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
      return Scaffold(appBar: AppBar(), body: const Center(child: Text('Nœud retiré')));
    }
    final isMe = node.num == mesh.myNum;
    final me = mesh.client.myNode;
    final dist = (me != null && !isMe) ? mesh.distanceBetween(me, node) : null;
    final dm = node.deviceMetrics;
    final env = node.environment;
    final pos = node.position;

    Widget row(IconData icon, String label, String value) => ListTile(
          dense: true,
          leading: Icon(icon),
          title: Text(label),
          trailing: Text(value, style: const TextStyle(fontWeight: FontWeight.w600)),
        );

    return Scaffold(
      appBar: AppBar(title: Text(node.longName)),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          const SizedBox(height: 20),
          Center(child: NodeBadge(label: node.shortName, seed: node.num, size: 80)),
          const SizedBox(height: 8),
          Center(child: Text(node.id, style: Theme.of(context).textTheme.bodySmall)),
          const SizedBox(height: 16),
          if (!isMe)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  FilledButton.icon(
                    icon: const Icon(Icons.lock_outline),
                    label: const Text('Message privé'),
                    onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => ChatScreen(conversation: ConversationKey.direct(node.num)),
                    )),
                  ),
                  OutlinedButton.icon(
                    icon: _tracing
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.route),
                    label: const Text('Tracer la route'),
                    onPressed: _tracing || !mesh.isReady ? null : () => _trace(mesh),
                  ),
                  OutlinedButton.icon(
                    icon: Icon(node.isFavorite ? Icons.star : Icons.star_border),
                    label: Text(node.isFavorite ? 'Favori' : 'Ajouter aux favoris'),
                    onPressed: !mesh.isReady
                        ? null
                        : () => _run(() => mesh.client.setFavorite(node.num, !node.isFavorite), 'Favoris mis à jour'),
                  ),
                ],
              ),
            ),
          if (_traceResult != null)
            Card(
              margin: const EdgeInsets.all(16),
              child: Padding(padding: const EdgeInsets.all(14), child: Text(_traceResult!)),
            ),
          const Divider(),
          if (node.user != null) row(Icons.memory, 'Matériel', hardwareLabel(node.user!.hwModel)),
          if (node.user != null) row(Icons.badge_outlined, 'Rôle', deviceRoleLabels[node.user!.role] ?? '—'),
          if (!isMe) row(Icons.access_time, 'Entendu', relativeTime(node.lastHeardAt)),
          if (!isMe && node.hopsAway != null) row(Icons.call_split, 'Sauts', node.hopsAway == 0 ? 'direct' : '${node.hopsAway}'),
          if (!isMe && node.snr != 0) row(Icons.network_check, 'Signal (SNR)', '${node.snr.toStringAsFixed(1)} dB'),
          if (!isMe && node.rssi != null) row(Icons.signal_cellular_alt, 'RSSI', '${node.rssi} dBm'),
          if (dist != null) row(Icons.straighten, 'Distance', distanceLabel(dist)),
          if (pos != null && pos.isValid)
            row(Icons.place_outlined, 'Position', '${pos.latitude!.toStringAsFixed(5)}, ${pos.longitude!.toStringAsFixed(5)}'),
          if (pos?.altitude != null) row(Icons.terrain, 'Altitude', '${pos!.altitude} m'),
          if (dm?.batteryLevel != null)
            row(Icons.battery_std, 'Batterie', dm!.batteryLevel! > 100 ? 'secteur' : '${dm.batteryLevel} %'),
          if (dm?.voltage != null && dm!.voltage! > 0) row(Icons.bolt, 'Tension', '${dm.voltage!.toStringAsFixed(2)} V'),
          if (dm?.channelUtilization != null)
            row(Icons.waves, 'Occupation du canal', '${dm!.channelUtilization!.toStringAsFixed(1)} %'),
          if (dm?.airUtilTx != null) row(Icons.upload, 'Temps d’émission', '${dm!.airUtilTx!.toStringAsFixed(2)} %'),
          if (dm?.uptimeSeconds != null) row(Icons.timer_outlined, 'Allumé depuis', _uptime(dm!.uptimeSeconds!)),
          if (env?.temperature != null) row(Icons.thermostat, 'Température', '${env!.temperature!.toStringAsFixed(1)} °C'),
          if (env?.relativeHumidity != null) row(Icons.water_drop_outlined, 'Humidité', '${env!.relativeHumidity!.round()} %'),
          if (env?.barometricPressure != null)
            row(Icons.speed, 'Pression', '${env!.barometricPressure!.toStringAsFixed(0)} hPa'),
          if (!isMe) ...[
            const Divider(),
            ListTile(
              leading: const Icon(Icons.delete_outline),
              title: const Text('Retirer de la liste'),
              subtitle: const Text('Il réapparaîtra s’il est entendu à nouveau.'),
              enabled: mesh.isReady,
              onTap: () async {
                final nav = Navigator.of(context);
                await _run(() => mesh.removeNode(node.num), 'Nœud retiré');
                if (mounted) nav.pop();
              },
            ),
          ],
        ],
      ),
    );
  }

  static String _uptime(int s) {
    final d = Duration(seconds: s);
    if (d.inDays > 0) return '${d.inDays} j ${d.inHours % 24} h';
    if (d.inHours > 0) return '${d.inHours} h ${d.inMinutes % 60} min';
    return '${d.inMinutes} min';
  }
}
