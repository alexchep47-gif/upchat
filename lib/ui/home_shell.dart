import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/mesh_controller.dart';
import '../meshcore/meshcore_controller.dart';
import '../mesh/proto/messages.dart';
import '../mesh/state/connection_machine.dart';
import 'conversations_screen.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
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
  static const _barHeight = 64.0;

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    final mc = MeshCoreController.instance;
    if (mc != null) {
      return ListenableBuilder(listenable: mc, builder: (context, _) => _shell(context, mesh, mc));
    }
    return _shell(context, mesh, null);
  }

  Widget _shell(BuildContext context, MeshController mesh, MeshCoreController? mc) {
    final mq = MediaQuery.of(context);
    final bottomInset = mq.padding.bottom;
    // Pages scroll under the floating bar: give them room at the bottom.
    final pageInsets = mq.padding.copyWith(bottom: bottomInset + _barHeight + 20 + (_bannerVisible(mesh) ? 52 : 0));
    final pages = const [ConversationsScreen(), NodesScreen(), MapScreen(), RadioScreen()];
    return Scaffold(
      extendBody: true,
      body: Stack(
        children: [
          MediaQuery(
            data: mq.copyWith(padding: pageInsets, viewPadding: pageInsets),
            child: IndexedStack(index: _tab, children: pages),
          ),
          Positioned(
            left: 12,
            right: 12,
            bottom: bottomInset + 10,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ConnectionBanner(onOpenRadio: () => setState(() => _tab = 3)),
                _TabBar(
                  index: _tab,
                  unread: mesh.totalUnread + (mc?.totalUnread ?? 0),
                  onSelect: (i) => setState(() => _tab = i),
                  height: _barHeight,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  static bool _bannerVisible(MeshController mesh) {
    if (meshCoreOnly(mesh)) return false;
    if (mesh.state != RadioConnectionState.ready) return true;
    final lora = mesh.client.configs[ConfigSection.lora]?.lora;
    return lora != null && lora.region == 0;
  }
}

class _TabItem {
  const _TabItem(this.key, this.icon, this.selectedIcon, this.label);
  final String key;
  final IconData icon;
  final IconData selectedIcon;
  final String label;
}

/// Floating frosted tab bar with a sliding highlight under the active tab.
class _TabBar extends StatelessWidget {
  const _TabBar({required this.index, required this.unread, required this.onSelect, required this.height});
  final int index;
  final int unread;
  final ValueChanged<int> onSelect;
  final double height;

  static const _items = [
    _TabItem('tab-messages', Icons.chat_bubble_outline_rounded, Icons.chat_bubble_rounded, 'Messages'),
    _TabItem('tab-nodes', Icons.hub_outlined, Icons.hub_rounded, 'Nœuds'),
    _TabItem('tab-map', Icons.map_outlined, Icons.map_rounded, 'Carte'),
    _TabItem('tab-radio', Icons.settings_input_antenna_rounded, Icons.settings_input_antenna_rounded, 'Radio'),
  ];

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return Lifted(
      radius: height / 2,
      child: Glass(
        radius: height / 2,
        child: SizedBox(
          height: height,
          child: LayoutBuilder(builder: (context, c) {
            final w = (c.maxWidth - 12) / _items.length;
            return Stack(
              children: [
                AnimatedPositioned(
                  duration: reduce ? Duration.zero : const Duration(milliseconds: 380),
                  curve: Curves.easeOutBack,
                  left: 6 + w * index,
                  top: 6,
                  width: w,
                  height: height - 12,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular((height - 12) / 2),
                      color: t.dark ? Colors.white.withValues(alpha: 0.10) : UpTokens.accent.withValues(alpha: 0.12),
                    ),
                  ),
                ),
                Row(
                  children: [
                    const SizedBox(width: 6),
                    for (var i = 0; i < _items.length; i++)
                      SizedBox(
                        width: w,
                        child: _TabButton(
                          item: _items[i],
                          selected: i == index,
                          badge: i == 0 ? unread : 0,
                          onTap: () => onSelect(i),
                        ),
                      ),
                  ],
                ),
              ],
            );
          }),
        ),
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  const _TabButton({required this.item, required this.selected, required this.badge, required this.onTap});
  final _TabItem item;
  final bool selected;
  final int badge;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final color = selected ? UpTokens.accent : t.textSecondary;
    return Semantics(
      selected: selected,
      button: true,
      label: badge > 0 ? '${item.label}, $badge non lus' : item.label,
      excludeSemantics: true,
      child: Pressable(
        key: Key(item.key),
        onTap: onTap,
        scale: 0.9,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                AnimatedSwitcher(
                  duration: UpTokens.fast,
                  child: Icon(selected ? item.selectedIcon : item.icon, key: ValueKey(selected), color: color, size: 25),
                ),
                if (badge > 0) Positioned(right: -14, top: -6, child: CountPill(badge)),
              ],
            ),
            const SizedBox(height: 2),
            Text(item.label,
                style: TextStyle(fontSize: 11, fontWeight: selected ? FontWeight.w600 : FontWeight.w500, color: color)),
          ],
        ),
      ),
    );
  }
}

/// Radio link state as a small capsule above the tab bar, always visible
/// while something needs attention, never blocking.
/// Only a MeshCore radio is connected: no banner about the other radio.
bool meshCoreOnly(MeshController mesh) =>
    (MeshCoreController.instance?.connected ?? false) &&
    (mesh.state == RadioConnectionState.disconnected || mesh.state == RadioConnectionState.disconnecting);

class ConnectionBanner extends StatelessWidget {
  const ConnectionBanner({super.key, required this.onOpenRadio});
  final VoidCallback onOpenRadio;

  @override
  Widget build(BuildContext context) {
    final mesh = context.watch<MeshController>();
    if (meshCoreOnly(mesh)) return const SizedBox.shrink();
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
          icon = Icons.public_off_rounded;
          text = 'Choisis la région radio pour pouvoir émettre';
        } else {
          return const SizedBox.shrink();
        }
      case RadioConnectionState.connecting:
      case RadioConnectionState.configuring:
        color = UpTheme.signal;
        icon = Icons.sync_rounded;
        text = s == RadioConnectionState.connecting ? 'Connexion à la radio…' : 'Lecture de la configuration…';
        busy = true;
      case RadioConnectionState.failed:
        color = UpTheme.danger;
        icon = Icons.link_off_rounded;
        text = mesh.error ?? 'Radio déconnectée';
      case RadioConnectionState.disconnecting:
      case RadioConnectionState.disconnected:
        color = const Color(0xFF5B6B7C);
        icon = Icons.portable_wifi_off_rounded;
        text = mesh.savedRadioLabel == null ? 'Aucune radio connectée' : 'Radio déconnectée';
    }
    return Padding(
      key: const Key('connection-banner'),
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        button: true,
        label: '$text. Ouvrir l’onglet Radio',
        excludeSemantics: true,
        child: Pressable(
          onTap: onOpenRadio,
          child: Container(
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(22),
              boxShadow: [BoxShadow(color: color.withValues(alpha: 0.35), blurRadius: 16, offset: const Offset(0, 6))],
            ),
            child: Row(
              children: [
                if (busy)
                  const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                else
                  Icon(icon, color: Colors.white, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(text,
                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis),
                ),
                const Icon(Icons.chevron_right_rounded, color: Colors.white),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
