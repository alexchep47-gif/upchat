import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/models.dart';
import 'format.dart';
import 'node_detail_screen.dart';

class NodesScreen extends StatefulWidget {
  const NodesScreen({super.key});

  @override
  State<NodesScreen> createState() => _NodesScreenState();
}

class _NodesScreenState extends State<NodesScreen> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final me = mesh.client.myNode;
    final q = _query.trim().toLowerCase();
    final nodes = mesh
        .nodesSorted()
        .where((n) => q.isEmpty || n.longName.toLowerCase().contains(q) || n.shortName.toLowerCase().contains(q) || n.id.contains(q))
        .toList();
    final now = DateTime.now();
    final online = mesh.client.nodes.values
        .where((n) => n.num != mesh.myNum && n.lastHeardAt != null && now.difference(n.lastHeardAt!).inHours < 2)
        .length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Nœuds'),
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(64),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: TextField(
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                hintText: 'Rechercher un nœud',
                prefixIcon: const Icon(Icons.search),
                fillColor: Theme.of(context).colorScheme.surface,
                isDense: true,
              ),
            ),
          ),
        ),
      ),
      body: nodes.isEmpty
          ? const Center(child: Padding(padding: EdgeInsets.all(32), child: Text('Aucun nœud entendu pour l’instant.', textAlign: TextAlign.center)))
          : ListView.builder(
              itemCount: nodes.length + 1,
              itemBuilder: (context, i) {
                if (i == 0) {
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Text(
                      '$online actif${online > 1 ? 's' : ''} ces 2 dernières heures · ${mesh.client.nodes.length} connu${mesh.client.nodes.length > 1 ? 's' : ''}',
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                  );
                }
                final n = nodes[i - 1];
                return _NodeTile(node: n, me: me, isMe: n.num == mesh.myNum, mesh: mesh);
              },
            ),
    );
  }
}

class _NodeTile extends StatelessWidget {
  const _NodeTile({required this.node, required this.me, required this.isMe, required this.mesh});
  final MeshNode node;
  final MeshNode? me;
  final bool isMe;
  final MeshController mesh;

  @override
  Widget build(BuildContext context) {
    final parts = <String>[];
    if (isMe) {
      parts.add('Ta radio');
    } else {
      parts.add(relativeTime(node.lastHeardAt));
      if (node.hopsAway != null) parts.add(node.hopsAway == 0 ? 'direct' : '${node.hopsAway} saut${node.hopsAway! > 1 ? 's' : ''}');
      if (node.snr != 0 && (node.hopsAway ?? 0) == 0) parts.add('SNR ${node.snr.toStringAsFixed(1)} dB');
      if (me != null) {
        final d = mesh.distanceBetween(me!, node);
        if (d != null) parts.add(distanceLabel(d));
      }
      if (node.viaMqtt) parts.add('via Internet');
    }
    final battery = node.deviceMetrics?.batteryLevel;
    return ListTile(
      key: Key('node-${node.num}'),
      leading: NodeBadge(label: node.shortName, seed: node.num),
      title: Row(
        children: [
          Flexible(child: Text(node.longName, maxLines: 1, overflow: TextOverflow.ellipsis)),
          if (node.isFavorite) const Padding(padding: EdgeInsets.only(left: 4), child: Icon(Icons.star, size: 16, color: Colors.amber)),
        ],
      ),
      subtitle: Text(parts.join(' · ')),
      trailing: battery == null
          ? null
          : Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(battery > 100 ? Icons.power : _batteryIcon(battery), size: 20),
                Text(battery > 100 ? 'secteur' : '$battery %', style: Theme.of(context).textTheme.labelSmall),
              ],
            ),
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => NodeDetailScreen(nodeNum: node.num))),
    );
  }

  static IconData _batteryIcon(int level) {
    if (level >= 90) return Icons.battery_full;
    if (level >= 60) return Icons.battery_5_bar;
    if (level >= 30) return Icons.battery_3_bar;
    if (level >= 10) return Icons.battery_1_bar;
    return Icons.battery_alert;
  }
}
