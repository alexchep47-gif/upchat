import 'package:flutter/material.dart';

import 'glass.dart';
import 'tokens.dart';

/// iOS-style page: large title that shrinks into a frosted bar as the list
/// scrolls under it. Content is given as slivers.
class UpPage extends StatefulWidget {
  const UpPage({
    super.key,
    required this.title,
    required this.slivers,
    this.actions = const [],
    this.leading,
    this.bottom,
    this.largeTitle = true,
    this.controller,
  });

  final String title;
  final List<Widget> slivers;
  final List<Widget> actions;
  final Widget? leading;

  /// Widget under the large title (a search field, segmented control…).
  final Widget? bottom;
  final bool largeTitle;
  final ScrollController? controller;

  @override
  State<UpPage> createState() => _UpPageState();
}

class _UpPageState extends State<UpPage> {
  late final ScrollController _scroll = widget.controller ?? ScrollController();
  final _collapsed = ValueNotifier<bool>(false);

  @override
  void initState() {
    super.initState();
    _collapsed.value = !widget.largeTitle;
    _scroll.addListener(_onScroll);
  }

  void _onScroll() {
    final c = !widget.largeTitle || (_scroll.hasClients && _scroll.offset > 34);
    if (c != _collapsed.value) _collapsed.value = c;
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    if (widget.controller == null) _scroll.dispose();
    _collapsed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final top = MediaQuery.paddingOf(context).top;
    final canPop = Navigator.of(context).canPop();
    return Scaffold(
      backgroundColor: t.background,
      body: CustomScrollView(
        controller: _scroll,
        physics: const BouncingScrollPhysics(parent: AlwaysScrollableScrollPhysics()),
        slivers: [
          SliverPersistentHeader(
            pinned: true,
            delegate: _BarDelegate(
              height: top + 52,
              collapsed: _collapsed,
              title: widget.title,
              leading: widget.leading ?? (canPop ? const UpBackButton() : null),
              actions: widget.actions,
            ),
          ),
          if (widget.largeTitle)
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
                child: Text(widget.title, style: Theme.of(context).textTheme.headlineLarge?.copyWith(color: t.text)),
              ),
            ),
          if (widget.bottom != null)
            SliverToBoxAdapter(
              child: Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 8), child: widget.bottom),
            ),
          ...widget.slivers,
          SliverToBoxAdapter(child: SizedBox(height: MediaQuery.paddingOf(context).bottom + 24)),
        ],
      ),
    );
  }
}

class _BarDelegate extends SliverPersistentHeaderDelegate {
  _BarDelegate({
    required this.height,
    required this.collapsed,
    required this.title,
    required this.leading,
    required this.actions,
  });

  final double height;
  final ValueNotifier<bool> collapsed;
  final String title;
  final Widget? leading;
  final List<Widget> actions;

  @override
  double get minExtent => height;
  @override
  double get maxExtent => height;

  @override
  Widget build(BuildContext context, double shrinkOffset, bool overlapsContent) {
    final t = UpTokens.of(context);
    return ValueListenableBuilder<bool>(
      valueListenable: collapsed,
      builder: (context, c, _) {
        final bar = Padding(
          padding: EdgeInsets.only(top: MediaQuery.paddingOf(context).top),
          child: NavigationToolbar(
            leading: leading,
            middle: AnimatedOpacity(
              opacity: c ? 1 : 0,
              duration: UpTokens.fast,
              child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).appBarTheme.titleTextStyle),
            ),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: actions),
            middleSpacing: 8,
          ),
        );
        return AnimatedContainer(
          duration: UpTokens.fast,
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: c ? t.separator : Colors.transparent, width: 0.5)),
          ),
          child: c
              ? Glass(radius: 0, highlight: false, child: SizedBox(height: height, child: bar))
              : ColoredBox(color: t.background, child: SizedBox(height: height, child: bar)),
        );
      },
    );
  }

  @override
  bool shouldRebuild(_BarDelegate old) =>
      old.title != title || old.height != height || old.actions != actions || old.leading != leading;
}

/// Chevron back button, iOS style, in the accent colour.
class UpBackButton extends StatelessWidget {
  const UpBackButton({super.key, this.label});
  final String? label;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: 'Retour',
      child: Pressable(
        key: const Key('up-back'),
        onTap: () => Navigator.of(context).maybePop(),
        child: SizedBox(
          height: 44,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(width: 4),
              Icon(Icons.arrow_back_ios_new_rounded, size: 22, color: Theme.of(context).colorScheme.primary),
              if (label != null)
                Text(label!, style: TextStyle(fontSize: 17, color: Theme.of(context).colorScheme.primary)),
              const SizedBox(width: 8),
            ],
          ),
        ),
      ),
    );
  }
}

/// Round icon button sized for a finger (44 pt).
class UpIconButton extends StatelessWidget {
  const UpIconButton({super.key, required this.icon, required this.onTap, required this.tooltip, this.color});
  final IconData icon;
  final VoidCallback? onTap;
  final String tooltip;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Pressable(
        onTap: onTap,
        scale: 0.88,
        child: SizedBox(
          width: 44,
          height: 44,
          child: Icon(icon, color: onTap == null ? Theme.of(context).disabledColor : color ?? Theme.of(context).colorScheme.primary),
        ),
      ),
    );
  }
}

/// iOS inset grouped section: an optional header, rows on one rounded
/// card separated by inset hairlines, and an optional footer note.
class InsetGroup extends StatelessWidget {
  const InsetGroup({super.key, this.header, this.footer, required this.children});
  final String? header;
  final String? footer;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      rows.add(children[i]);
      if (i < children.length - 1) {
        rows.add(Padding(padding: const EdgeInsets.only(left: 60), child: Divider(height: 0.5, color: t.separator)));
      }
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (header != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
              child: Text(header!.toUpperCase(),
                  style: TextStyle(fontSize: 13, color: t.textSecondary, letterSpacing: 0.2)),
            ),
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: Material(color: t.surface, child: Column(children: rows)),
          ),
          if (footer != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
              child: Text(footer!, style: TextStyle(fontSize: 13, color: t.textSecondary)),
            ),
        ],
      ),
    );
  }
}

/// A row of an [InsetGroup]: coloured rounded icon, title, optional
/// subtitle, and a value or chevron on the right.
class InsetRow extends StatelessWidget {
  const InsetRow({
    super.key,
    required this.title,
    this.icon,
    this.iconColor,
    this.subtitle,
    this.value,
    this.trailing,
    this.onTap,
    this.destructive = false,
    this.chevron,
    this.leading,
    this.dense = false,
  });

  /// Tighter row, for long lists.
  final bool dense;
  final String title;
  final IconData? icon;
  final Color? iconColor;
  final String? subtitle;
  final String? value;
  final Widget? trailing;
  final Widget? leading;
  final VoidCallback? onTap;
  final bool destructive;
  final bool? chevron;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final showChevron = chevron ?? (onTap != null && trailing == null);
    final titleColor = destructive ? UpTokens.danger : t.text;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: dense ? 40 : 52),
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, dense ? 4 : 8, 12, dense ? 4 : 8),
          child: Row(
            children: [
              if (leading != null) ...[leading!, const SizedBox(width: 14)]
              else if (icon != null) ...[
                IconTile(icon: icon!, color: destructive ? UpTokens.danger : iconColor ?? UpTokens.accent),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(title, style: TextStyle(fontSize: 17, color: titleColor, letterSpacing: -0.2)),
                    if (subtitle != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(subtitle!, style: TextStyle(fontSize: 13.5, color: t.textSecondary, height: 1.25)),
                      ),
                  ],
                ),
              ),
              if (value != null)
                Padding(
                  padding: const EdgeInsets.only(left: 8),
                  child: Text(value!, style: TextStyle(fontSize: 16, color: t.textSecondary)),
                ),
              if (trailing != null) Padding(padding: const EdgeInsets.only(left: 8), child: trailing!),
              if (showChevron)
                Padding(
                  padding: const EdgeInsets.only(left: 6),
                  child: Icon(Icons.chevron_right_rounded, color: t.textSecondary.withValues(alpha: 0.6)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// White glyph on a small rounded coloured square (iOS Settings icons).
class IconTile extends StatelessWidget {
  const IconTile({super.key, required this.icon, required this.color, this.size = 30});
  final IconData icon;
  final Color color;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.27),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color.lerp(color, Colors.white, 0.18)!, color],
        ),
      ),
      child: Icon(icon, color: Colors.white, size: size * 0.6),
    );
  }
}

/// Round avatar with initials on a soft two-tone gradient. The hue comes
/// from [seed] so a node keeps its colour everywhere. No green hues.
class Avatar extends StatelessWidget {
  const Avatar({super.key, required this.label, required this.seed, this.size = 52, this.icon});
  final String label;
  final int seed;
  final double size;
  final IconData? icon;

  static const _pairs = [
    [Color(0xFF72D5FD), Color(0xFF2A9EF1)], // blue
    [Color(0xFFA695F7), Color(0xFF6C5CE7)], // violet
    [Color(0xFFFF8E86), Color(0xFFE8505B)], // red
    [Color(0xFFFFCD6A), Color(0xFFF59E2E)], // amber
    [Color(0xFF7FD3F5), Color(0xFF3B83D6)], // sky
    [Color(0xFFF58FC0), Color(0xFFD9468C)], // pink
    [Color(0xFF8E9EF7), Color(0xFF4A5FD6)], // indigo
  ];

  @override
  Widget build(BuildContext context) {
    final pair = _pairs[seed.abs() % _pairs.length];
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: pair),
      ),
      child: icon != null
          ? Icon(icon, color: Colors.white, size: size * 0.48)
          : Text(
              label,
              maxLines: 1,
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: size * (label.characters.length > 2 ? 0.3 : 0.38),
              ),
            ),
    );
  }
}

/// Unread counter pill, accent blue.
class CountPill extends StatelessWidget {
  const CountPill(this.count, {super.key, this.muted = false});
  final int count;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return Container(
      constraints: const BoxConstraints(minWidth: 22),
      height: 22,
      padding: const EdgeInsets.symmetric(horizontal: 7),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: muted ? t.textSecondary.withValues(alpha: 0.5) : UpTokens.accent,
        borderRadius: BorderRadius.circular(11),
      ),
      child: Text(count > 999 ? '999+' : '$count',
          style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600)),
    );
  }
}

/// Centered empty state: a soft glyph, one line of title and a hint.
class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, required this.message, this.action});
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(32, 40, 32, 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 96,
            height: 96,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [UpTokens.accent.withValues(alpha: 0.22), UpTokens.indigo.withValues(alpha: 0.18)],
              ),
            ),
            child: Icon(icon, size: 44, color: UpTokens.accent),
          ),
          const SizedBox(height: 20),
          Text(title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          Text(message, textAlign: TextAlign.center, style: TextStyle(color: t.textSecondary, fontSize: 15, height: 1.35)),
          if (action != null) ...[const SizedBox(height: 20), action!],
        ],
      ),
    );
  }
}

/// iOS-style segmented control.
class Segmented extends StatelessWidget {
  const Segmented({super.key, required this.index, required this.onChanged, required this.segments});
  final int index;
  final ValueChanged<int> onChanged;
  final List<(Key, IconData, String)> segments;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    return Container(
      height: 40,
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: t.dark ? t.surfaceElevated : const Color(0x1F767680),
        borderRadius: BorderRadius.circular(11),
      ),
      child: LayoutBuilder(
        builder: (context, c) {
          final w = c.maxWidth / segments.length;
          return Stack(
            children: [
              AnimatedPositioned(
                duration: const Duration(milliseconds: 300),
                curve: UpTokens.ease,
                left: w * index,
                width: w,
                top: 0,
                bottom: 0,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: t.dark ? const Color(0xFF3A4A5C) : Colors.white,
                    borderRadius: BorderRadius.circular(8),
                    boxShadow: [
                      BoxShadow(color: Colors.black.withValues(alpha: 0.12), blurRadius: 6, offset: const Offset(0, 2)),
                    ],
                  ),
                ),
              ),
              Positioned.fill(
                child: Row(
                  children: [
                    for (var i = 0; i < segments.length; i++)
                      Expanded(
                        child: Semantics(
                          selected: i == index,
                          button: true,
                          child: GestureDetector(
                            key: segments[i].$1,
                            behavior: HitTestBehavior.opaque,
                            onTap: () => onChanged(i),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(segments[i].$2, size: 17, color: t.text),
                                const SizedBox(width: 6),
                                Text(
                                  segments[i].$3,
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: t.text,
                                    fontWeight: i == index ? FontWeight.w600 : FontWeight.w500,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
