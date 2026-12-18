import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/models.dart';
import 'conversations_screen.dart';
import 'design/widgets.dart';
import 'format.dart';
import 'theme.dart';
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

    final t = UpTokens.of(context);
    return UpPage(
      title: 'Nœuds',
      bottom: SearchField(hint: 'Rechercher un nœud', onChanged: (v) => setState(() => _query = v)),
      slivers: [
        if (nodes.isEmpty)
          const SliverToBoxAdapter(
            child: EmptyState(
              icon: Icons.hub_rounded,
              title: 'Aucun nœud entendu pour l’instant.',
              message: 'Les radios du maillage apparaissent ici dès qu’elles se manifestent.',
            ),
          )
        else ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(32, 0, 16, 0),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '$online ACTIF${online > 1 ? 'S' : ''} CES 2 DERNIÈRES HEURES · ${mesh.client.nodes.length} CONNU${mesh.client.nodes.length > 1 ? 'S' : ''}',
                      style: TextStyle(fontSize: 13, color: t.textSecondary, letterSpacing: 0.2),
                    ),
                  ),
                  ValueListenableBuilder(
                    valueListenable: UpTokens.compactList,
                    builder: (c, compact, _) => IconButton(
                      key: const Key('nodes-density'),
                      tooltip: compact ? 'Liste détaillée' : 'Liste compacte',
                      icon: Icon(compact ? Icons.view_agenda_rounded : Icons.view_headline_rounded, color: UpTokens.accent),
                      onPressed: () => UpTokens.setCompactList(!compact),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: ValueListenableBuilder(
              valueListenable: UpTokens.compactList,
              builder: (c, compact, _) => InsetGroup(
                children: [
                  for (final n in nodes) _NodeTile(node: n, me: me, isMe: n.num == mesh.myNum, mesh: mesh, compact: compact),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _NodeTile extends StatelessWidget {
  const _NodeTile({required this.node, required this.me, required this.isMe, required this.mesh, this.compact = false});
  final bool compact;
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
      if (!compact && node.snr != 0 && (node.hopsAway ?? 0) == 0) parts.add('SNR ${node.snr.toStringAsFixed(1)} dB');
      if (me != null) {
        final d = mesh.distanceBetween(me!, node);
        if (d != null) parts.add(distanceLabel(d));
      }
      if (!compact && node.viaMqtt) parts.add('via Internet');
    }
    final battery = node.deviceMetrics?.batteryLevel;
    final t = UpTokens.of(context);
    return InsetRow(
      key: Key('node-${node.num}'),
      dense: compact,
      leading: NodeBadge(label: node.shortName, seed: node.num, size: compact ? 28 : 40),
      title: node.longName,
      subtitle: parts.join(' · '),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (node.isFavorite) const Padding(
            padding: EdgeInsets.only(right: 8),
            child: Icon(Icons.star_rounded, size: 20, color: Color(0xFFF5B82E), semanticLabel: 'favori'),
          ),
          if (battery != null && compact)
            Text(battery > 100 ? 'secteur' : '$battery %', style: TextStyle(fontSize: 13, color: t.textSecondary))
          else if (battery != null)
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(battery > 100 ? Icons.power_rounded : _batteryIcon(battery), size: 20, color: t.textSecondary),
                Text(battery > 100 ? 'secteur' : '$battery %', style: TextStyle(fontSize: 12, color: t.textSecondary)),
              ],
            ),
        ],
      ),
      chevron: true,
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
