import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../mesh/proto/messages.dart';
import '../mesh/state/connection_machine.dart';
import 'conversations_screen.dart';
import 'map_screen.dart';
import 'nodes_screen.dart';
import 'radio_screen.dart';
import 'theme.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final pages = const [ConversationsScreen(), NodesScreen(), MapScreen(), RadioScreen()];
    return Scaffold(
      body: Column(
        children: [
          Expanded(child: IndexedStack(index: _tab, children: pages)),
          ConnectionBanner(onOpenRadio: () => setState(() => _tab = 3)),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: [
          NavigationDestination(
            key: const Key('tab-messages'),
            icon: Badge(
              isLabelVisible: mesh.totalUnread > 0,
              label: Text('${mesh.totalUnread}'),
              child: const Icon(Icons.forum_outlined),
            ),
            selectedIcon: const Icon(Icons.forum),
            label: 'Messages',
          ),
          const NavigationDestination(
            key: Key('tab-nodes'),
            icon: Icon(Icons.hub_outlined),
            selectedIcon: Icon(Icons.hub),
            label: 'Nœuds',
          ),
          const NavigationDestination(
            key: Key('tab-map'),
            icon: Icon(Icons.map_outlined),
            selectedIcon: Icon(Icons.map),
            label: 'Carte',
          ),
          const NavigationDestination(
            key: Key('tab-radio'),
            icon: Icon(Icons.settings_input_antenna),
            label: 'Radio',
          ),
        ],
      ),
    );
  }
}

/// Thin strip showing the radio link state, always visible, never blocking.
class ConnectionBanner extends StatelessWidget {
  const ConnectionBanner({super.key, required this.onOpenRadio});
  final VoidCallback onOpenRadio;

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final s = mesh.state;
    final lora = mesh.client.configs[ConfigSection.lora]?.lora;
    late final Color color;
    late final String text;
    late final IconData icon;
    var busy = false;
    switch (s) {
      case RadioConnectionState.ready:
        if (lora != null && lora.region == 0) {
          color = UpTheme.warn;
          icon = Icons.public_off;
          text = 'Choisis la région radio pour pouvoir émettre';
        } else {
          return const SizedBox.shrink();
        }
      case RadioConnectionState.connecting:
      case RadioConnectionState.configuring:
        color = UpTheme.signal;
        icon = Icons.sync;
        text = s == RadioConnectionState.connecting ? 'Connexion à la radio…' : 'Lecture de la configuration…';
        busy = true;
      case RadioConnectionState.failed:
        color = UpTheme.danger;
        icon = Icons.link_off;
        text = mesh.error ?? 'Radio déconnectée';
      case RadioConnectionState.disconnecting:
      case RadioConnectionState.disconnected:
        color = Colors.blueGrey;
        icon = Icons.portable_wifi_off;
        text = mesh.savedRadioLabel == null ? 'Aucune radio connectée' : 'Radio déconnectée';
    }
    return Material(
      key: const Key('connection-banner'),
      color: color,
      child: InkWell(
        onTap: onOpenRadio,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              if (busy)
                const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              else
                Icon(icon, color: Colors.white, size: 18),
              const SizedBox(width: 10),
              Expanded(
                child: Text(text, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600), maxLines: 2),
              ),
              const Icon(Icons.chevron_right, color: Colors.white),
            ],
          ),
        ),
      ),
    );
  }
}
