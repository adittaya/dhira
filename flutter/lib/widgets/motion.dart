import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_motion.dart';
import '../theme/app_theme.dart';

/// Tactile press-scale wrapper that gives buttons, pills, and cards crisp
/// micro-feedback on tap and pointer down while respecting reduced motion.
class PressableScale extends StatefulWidget {
  const PressableScale({
    required this.child,
    this.onTap,
    this.scale = 0.97,
    this.haptic = false,
    this.enabled = true,
    super.key,
  });

  final Widget child;
  final VoidCallback? onTap;
  final double scale;
  final bool haptic;
  final bool enabled;

  @override
  State<PressableScale> createState() => _PressableScaleState();
}

class _PressableScaleState extends State<PressableScale> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed == value) return;
    if (!mounted) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.enabled && widget.onTap != null;
    final targetScale = active && _pressed ? widget.scale : 1.0;
    return Listener(
      onPointerDown: active ? (_) => _setPressed(true) : null,
      onPointerUp: active ? (_) => _setPressed(false) : null,
      onPointerCancel: active ? (_) => _setPressed(false) : null,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: active
            ? () {
                if (widget.haptic) HapticFeedback.selectionClick();
                widget.onTap?.call();
              }
            : null,
        child: AnimatedScale(
          scale: targetScale,
          duration: AppMotion.duration(context, AppMotion.fast),
          curve: AppMotion.easeOut,
          child: widget.child,
        ),
      ),
    );
  }
}

/// Production-grade interactive card with subtle hover border highlight,
/// press scale, and consistent corner radius.
class InteractiveSurfaceCard extends StatefulWidget {
  const InteractiveSurfaceCard({
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(16),
    this.radius = 18,
    this.color,
    this.borderColor,
    this.hoverBorderColor,
    super.key,
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? color;
  final Color? borderColor;
  final Color? hoverBorderColor;

  @override
  State<InteractiveSurfaceCard> createState() => _InteractiveSurfaceCardState();
}

class _InteractiveSurfaceCardState extends State<InteractiveSurfaceCard> {
  bool _hovered = false;
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final interactive = widget.onTap != null;
    final baseColor = widget.color ?? scheme.surface;
    final baseBorder = widget.borderColor ?? scheme.outline;
    final activeBorder = widget.hoverBorderColor ?? AppColors.accent.withValues(alpha: 0.55);
    final duration = AppMotion.duration(context, AppMotion.fast);

    return MouseRegion(
      cursor: interactive ? SystemMouseCursors.click : SystemMouseCursors.basic,
      onEnter: interactive ? (_) => setState(() => _hovered = true) : null,
      onExit: interactive ? (_) => setState(() => _hovered = false) : null,
      child: Listener(
        onPointerDown: interactive ? (_) => setState(() => _pressed = true) : null,
        onPointerUp: interactive ? (_) => setState(() => _pressed = false) : null,
        onPointerCancel: interactive ? (_) => setState(() => _pressed = false) : null,
        child: AnimatedScale(
          scale: interactive && _pressed ? 0.985 : 1.0,
          duration: duration,
          curve: AppMotion.easeOut,
          child: AnimatedContainer(
            duration: duration,
            curve: AppMotion.easeOut,
            decoration: BoxDecoration(
              color: baseColor,
              borderRadius: BorderRadius.circular(widget.radius),
              border: Border.all(
                color: interactive && _hovered ? activeBorder : baseBorder,
              ),
              boxShadow: interactive && _hovered
                  ? [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.22),
                        blurRadius: 16,
                        offset: const Offset(0, 6),
                      ),
                    ]
                  : const <BoxShadow>[],
            ),
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(widget.radius),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: widget.onTap,
                borderRadius: BorderRadius.circular(widget.radius),
                child: Padding(
                  padding: widget.padding,
                  child: widget.child,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Smooth fade + upward slide entrance animation that respects reduced motion.
class SmoothReveal extends StatelessWidget {
  const SmoothReveal({
    required this.child,
    this.delay = Duration.zero,
    this.offsetY = 10,
    super.key,
  });

  final Widget child;
  final Duration delay;
  final double offsetY;

  @override
  Widget build(BuildContext context) {
    if (AppMotion.reduce(context)) return child;
    return TweenAnimationBuilder<double>(
      tween: Tween<double>(begin: 0, end: 1),
      duration: AppMotion.medium + delay,
      curve: AppMotion.easeOut,
      builder: (context, value, builtChild) {
        return Opacity(
          opacity: value.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, (1 - value) * offsetY),
            child: builtChild,
          ),
        );
      },
      child: child,
    );
  }
}

/// Centered max-width container for secondary and desktop screens so cards
/// maintain a balanced reading width on wide viewports.
class ResponsivePageBody extends StatelessWidget {
  const ResponsivePageBody({
    required this.child,
    this.maxWidth = 1040,
    this.padding = const EdgeInsets.all(16),
    super.key,
  });

  final Widget child;
  final double maxWidth;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}
