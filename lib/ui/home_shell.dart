import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../app/calls.dart';
import '../app/notifications.dart';
import '../app/update_service.dart';
import '../phone_mesh/phone_mesh_controller.dart';
import 'activate.dart';
import 'call_screen.dart';
import 'conversations_screen.dart';
import 'design/glass.dart';
import 'design/widgets.dart';
import 'map_screen.dart';
import 'peers_screen.dart';
import 'phone_chat_screen.dart';
import 'settings_screen.dart';
import 'sos_screen.dart';
import 'theme.dart';
import 'update_row.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, this.notifier});

  /// Opens what a tapped notification is about.
  final MessageNotifier? notifier;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;
  static const _barHeight = 64.0;

  @override
  void initState() {
    super.initState();
    widget.notifier?.onOpen = _open;
    _watchCalls();
  }

  /// A call coming in: the call screen, over whatever is shown.
  void _watchCalls() {
    CallController.onIncoming = (calls) {
      if (!mounted) return;
      showCallScreen(Navigator.of(context), calls, context.read<PhoneMeshController>());
    };
  }

  /// A notification was tapped: a new version, the public room, a private
  /// conversation, an alert or a call.
  void _open(String payload) {
    if (!mounted) return;
    final nav = Navigator.of(context);
    nav.popUntil((r) => r.isFirst);
    if (payload == MessageNotifier.updatePayload) {
      setState(() => _tab = 3);
      final info = latestRelease.value;
      if (info != null && info.isNewer) showUpdateSheet(context, info);
      return;
    }
    if (payload.startsWith('call:')) {
      final calls = CallController.instance;
      if (calls != null && calls.session != null) showCallScreen(nav, calls, context.read<PhoneMeshController>());
      return;
    }
    if (payload.startsWith('sos:')) {
      openAlert(nav, context.read<PhoneMeshController>(), payload.substring(4));
      return;
    }
    const prefix = PhoneMeshController.conversation;
    if (!payload.startsWith(prefix)) return;
    final phones = context.read<PhoneMeshController>();
    setState(() => _tab = 0);
    final peer = payload.length > prefix.length + 1 ? payload.substring(prefix.length + 1) : null;
    openPhoneChat(nav, phones, peer: peer);
  }

  @override
  Widget build(BuildContext context) {
    final phones = context.watch<PhoneMeshController>();
    final mq = MediaQuery.of(context);
    final bottomInset = mq.padding.bottom;
    final banner = !phones.running;
    // Pages scroll under the floating bar: give them room at the bottom.
    final pageInsets = mq.padding.copyWith(bottom: bottomInset + _barHeight + 20 + (banner ? 52 : 0));
    const pages = [ConversationsScreen(), PeersScreen(), MapScreen(), SettingsScreen()];
    return Scaffold(
      extendBody: true,
      body: Stack(
        children: [
          MediaQuery(
            data: mq.copyWith(padding: pageInsets, viewPadding: pageInsets),
            child: IndexedStack(index: _tab, children: pages),
          ),
          if (phones.activeAlerts.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: SafeArea(bottom: false, child: AlertBanner(phones: phones)),
            ),
          Positioned(
            left: 12,
            right: 12,
            bottom: bottomInset + 10,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (banner) const OffBanner(),
                ValueListenableBuilder<UpdateInfo?>(
                  valueListenable: latestRelease,
                  builder: (context, info, _) => _TabBar(
                    index: _tab,
                    unread: phones.unread,
                    update: info != null && info.isNewer,
                    onSelect: (i) => setState(() => _tab = i),
                    height: _barHeight,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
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
  const _TabBar({required this.index, required this.unread, required this.update, required this.onSelect, required this.height});
  final int index;
  final int unread;
  final bool update;
  final ValueChanged<int> onSelect;
  final double height;

  static const _items = [
    _TabItem('tab-messages', Icons.chat_bubble_outline_rounded, Icons.chat_bubble_rounded, 'Messages'),
    _TabItem('tab-peers', Icons.people_alt_outlined, Icons.people_alt_rounded, 'Proches'),
    _TabItem('tab-map', Icons.map_outlined, Icons.map_rounded, 'Carte'),
    _TabItem('tab-settings', Icons.settings_outlined, Icons.settings_rounded, 'Réglages'),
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
          child: LayoutBuilder(
            builder: (context, c) {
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
                            badge: i == 0 ? unread : (i == 3 && update ? 1 : 0),
                            onTap: () => onSelect(i),
                          ),
                        ),
                    ],
                  ),
                ],
              );
            },
          ),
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
            Text(
              item.label,
              style: TextStyle(fontSize: 11, fontWeight: selected ? FontWeight.w600 : FontWeight.w500, color: color),
            ),
          ],
        ),
      ),
    );
  }
}

/// Small capsule above the tab bar while UpChat is off: tap to switch on.
class OffBanner extends StatelessWidget {
  const OffBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final p = context.watch<PhoneMeshController>();
    final busy = p.starting;
    final color = p.error != null ? UpTheme.danger : const Color(0xFF5B6B7C);
    final text = busy
        ? 'Activation…'
        : p.error != null
        ? p.error!
        : 'UpChat est éteint · toucher pour activer';
    return Padding(
      key: const Key('off-banner'),
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        button: true,
        label: text,
        excludeSemantics: true,
        child: Pressable(
          onTap: busy ? null : () => activatePhones(context, p),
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
                  const Icon(Icons.power_settings_new_rounded, color: Colors.white, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    text,
                    style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600, fontSize: 14),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
