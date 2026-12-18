import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';

import 'tokens.dart';

/// Frosted "liquid glass" surface: blurred backdrop, a translucent tint,
/// a thin light edge on top and a soft inner highlight, like light caught
/// in the thickness of a pane. Falls back to an opaque surface when blur is
/// off (low-data / accessibility), as the design guide asks.
class Glass extends StatelessWidget {
  const Glass({
    super.key,
    required this.child,
    this.radius = 22,
    this.blur = 24,
    this.padding,
    this.tint,
    this.shape,
    this.highlight = true,
  });

  final Widget child;
  final double radius;
  final double blur;
  final EdgeInsetsGeometry? padding;
  final Color? tint;
  final BorderRadius? shape;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final t = UpTokens.of(context);
    final br = shape ?? BorderRadius.circular(radius);
    final dark = t.dark;
    final fill = tint ?? t.glass;
    final edge = dark ? Colors.white.withValues(alpha: 0.10) : Colors.white.withValues(alpha: 0.70);
    final body = DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: br,
        color: UpTokens.blurEnabled.value ? fill : t.surfaceElevated,
        border: Border.all(color: edge, width: 0.6),
        gradient: highlight && UpTokens.blurEnabled.value
            ? LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  Colors.white.withValues(alpha: dark ? 0.07 : 0.35),
                  fill,
                  fill,
                ],
                stops: const [0, 0.45, 1],
              )
            : null,
      ),
      child: padding == null ? child : Padding(padding: padding!, child: child),
    );
    if (!UpTokens.blurEnabled.value) return ClipRRect(borderRadius: br, child: body);
    return ClipRRect(
      borderRadius: br,
      child: BackdropFilter(filter: ImageFilter.blur(sigmaX: blur, sigmaY: blur), child: body),
    );
  }
}

/// Soft shadow under floating glass so it reads as lifted.
class Lifted extends StatelessWidget {
  const Lifted({super.key, required this.child, this.radius = 22});
  final Widget child;
  final double radius;

  @override
  Widget build(BuildContext context) {
    final dark = UpTokens.of(context).dark;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.35 : 0.10),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: child,
    );
  }
}

/// Press feedback the Apple way: the control shrinks a little under the
/// finger with a critically damped spring, and comes back when released.
/// Interruptible: a new touch starts from wherever the spring is.
class Pressable extends StatefulWidget {
  const Pressable({super.key, required this.child, this.onTap, this.onLongPress, this.scale = 0.96});
  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final double scale;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController.unbounded(vsync: this, value: 1);
  static const _spring = SpringDescription(mass: 1, stiffness: 420, damping: 41); // ≈ damping ratio 1.0

  void _to(double target) {
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _c.value = target;
      return;
    }
    _c.animateWith(SpringSimulation(_spring, _c.value, target, _c.velocity));
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null || widget.onLongPress != null;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: enabled ? (_) => _to(widget.scale) : null,
      onTapUp: enabled ? (_) => _to(1) : null,
      onTapCancel: enabled ? () => _to(1) : null,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress == null
          ? null
          : () {
              _to(1);
              widget.onLongPress!();
            },
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, child) => Transform.scale(scale: _c.value, child: child),
        child: widget.child,
      ),
    );
  }
}
