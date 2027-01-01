import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_motion.dart';

class SendStopButton extends StatefulWidget {
  const SendStopButton({
    required this.onSend,
    required this.enabled,
    this.onStop,
    this.canStop = false,
    this.sending = false,
    this.background,
    this.foreground,
    this.size = 40,
    super.key,
  });

  final VoidCallback onSend;
  final bool enabled;
  final VoidCallback? onStop;
  final bool canStop;
  final bool sending;
  final Color? background;
  final Color? foreground;
  final double size;

  @override
  State<SendStopButton> createState() => _SendStopButtonState();
}

class _SendStopButtonState extends State<SendStopButton> {
  bool _pressed = false;
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final bg = widget.background ?? scheme.primary;
    final fg = widget.foreground ?? scheme.onPrimary;
    final stopping = widget.canStop && widget.onStop != null;
    final active = stopping || (widget.enabled && !widget.sending);
    final reduceMotion = AppMotion.reduce(context);
    final duration = AppMotion.duration(context, AppMotion.fast);

    final Widget iconChild = stopping
        ? Stack(
            key: const ValueKey('stop'),
            alignment: Alignment.center,
            children: [
              SizedBox(
                width: widget.size - 6,
                height: widget.size - 6,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: fg,
                  backgroundColor: fg.withValues(alpha: 0.25),
                  value: reduceMotion ? 0.75 : null,
                ),
              ),
              Icon(Icons.stop_rounded, size: widget.size * 0.42, color: fg),
            ],
          )
        : widget.sending
            ? SizedBox(
                key: const ValueKey('sending'),
                width: widget.size * 0.5,
                height: widget.size * 0.5,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: fg,
                  value: reduceMotion ? 0.6 : null,
                ),
              )
            : Icon(
                Icons.arrow_upward_rounded,
                key: const ValueKey('send'),
                size: widget.size * 0.53,
                color: active ? fg : fg.withValues(alpha: 0.55),
              );

    return Semantics(
      button: true,
      enabled: active,
      label: stopping ? 'Stop generating' : 'Send message',
      child: Tooltip(
        message: stopping ? 'Stop generating' : 'Send message',
        child: MouseRegion(
          cursor: active ? SystemMouseCursors.click : SystemMouseCursors.basic,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: Listener(
            onPointerDown: active ? (_) => setState(() => _pressed = true) : null,
            onPointerUp: active ? (_) => setState(() => _pressed = false) : null,
            onPointerCancel: active ? (_) => setState(() => _pressed = false) : null,
            child: AnimatedScale(
              scale: active && _pressed ? 0.90 : (active && _hovered ? 1.04 : 1.0),
              duration: duration,
              curve: AppMotion.easeOut,
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: stopping
                      ? () {
                          HapticFeedback.lightImpact();
                          widget.onStop!();
                        }
                      : (widget.enabled && !widget.sending
                          ? () {
                              HapticFeedback.selectionClick();
                              widget.onSend();
                            }
                          : null),
                  borderRadius: BorderRadius.circular(widget.size / 2),
                  child: AnimatedContainer(
                    duration: duration,
                    curve: AppMotion.easeOut,
                    width: widget.size,
                    height: widget.size,
                    decoration: BoxDecoration(
                      color: active ? bg : bg.withValues(alpha: 0.32),
                      shape: BoxShape.circle,
                      boxShadow: active && _hovered
                          ? [
                              BoxShadow(
                                color: bg.withValues(alpha: 0.35),
                                blurRadius: 12,
                                offset: const Offset(0, 3),
                              ),
                            ]
                          : const <BoxShadow>[],
                    ),
                    alignment: Alignment.center,
                    child: AnimatedSwitcher(
                      duration: duration,
                      transitionBuilder: (child, anim) => ScaleTransition(scale: anim, child: child),
                      child: iconChild,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
