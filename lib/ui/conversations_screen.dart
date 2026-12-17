import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/models.dart';
import 'chat_screen.dart';
import 'format.dart';

class ConversationsScreen extends StatelessWidget {
  const ConversationsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final list = mesh.conversations();
    return Scaffold(
      appBar: AppBar(title: const Text('Messages')),
      body: list.isEmpty
          ? _Empty(connected: mesh.isReady)
          : ListView.separated(
              itemCount: list.length,
              separatorBuilder: (_, _) => const Divider(height: 1, indent: 72),
              itemBuilder: (context, i) {
                final c = list[i];
                final direct = ConversationKey.isDirect(c.key);
                final node = direct ? mesh.client.nodes[ConversationKey.value(c.key)] : null;
                return ListTile(
                  key: Key('conv-${c.key}'),
                  leading: direct
                      ? NodeBadge(label: node?.shortName ?? '?', seed: ConversationKey.value(c.key))
                      : CircleAvatar(
                          radius: 22,
                          backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                          child: Icon(Icons.tag, color: Theme.of(context).colorScheme.onPrimaryContainer),
                        ),
                  title: Text(c.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    c.last == null
                        ? (direct ? 'Message privé' : 'Canal partagé · aucun message')
                        : '${c.last!.outgoing ? 'Moi : ' : ''}${c.last!.text}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (c.last != null) Text(clock(c.last!.time), style: Theme.of(context).textTheme.labelSmall),
                      if (c.unread > 0) ...[
                        const SizedBox(height: 4),
                        Badge(label: Text('${c.unread}')),
                      ],
                    ],
                  ),
                  onTap: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(builder: (_) => ChatScreen(conversation: c.key)),
                  ),
                );
              },
            ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.connected});
  final bool connected;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cell_tower, size: 64, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 16),
            Text(
              connected ? 'Aucun canal actif sur ta radio' : 'Discute sans réseau mobile',
              style: Theme.of(context).textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              connected
                  ? 'Ajoute un canal dans l’onglet Radio.'
                  : 'Relie une radio LoRa dans l’onglet Radio : tes messages voyagent de radio en radio, sur plusieurs kilomètres, sans Internet.',
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
