# Flutter Animation Architecture — Reference

Target: smooth 60 fps mobile interactions in the dhira Flutter app.
Conventions used here match the existing codebase (`lib/theme/app_motion.dart`, `lib/widgets/motion.dart`, `lib/widgets/run_activity_timeline.dart`).

---

## 1. AnimationController architecture for bottom sheets (enter 400 ms / exit 280 ms)

Material's `showModalBottomSheet` drives its own internal controller (~250–300 ms) and does **not** expose separate enter/exit durations. When you need precise, asymmetric timing, drive a custom sheet with explicit `AnimationController`s:

- One controller for **enter** (400 ms, `Curves.easeOutCubic`)
- One controller for **exit** (280 ms, `Curves.easeInCubic`)
- Parent owns a `visible` bool; widget stays mounted while exit plays, then shrinks to `SizedBox.shrink()`.

```dart
import 'package:flutter/material.dart';

/// Bottom sheet with independent enter/exit durations.
/// Enter: 400 ms ease-out-cubic. Exit: 280 ms ease-in-cubic.
class MotionBottomSheet extends StatefulWidget {
  const MotionBottomSheet({
    super.key,
    required this.child,
    required this.visible, // parent toggles this
  });

  final Widget child;
  final bool visible;

  @override
  State<MotionBottomSheet> createState() => _MotionBottomSheetState();
}

class _MotionBottomSheetState extends State<MotionBottomSheet>
    with TickerProviderStateMixin {
  static const _enterMs = 400;
  static const _exitMs = 280;

  late final AnimationController _enterController;
  late final AnimationController _exitController;

  late final Animation<double> _enterFade;
  late final Animation<Offset> _enterSlide;
  late final Animation<double> _exitFade;
  late final Animation<Offset> _exitSlide;

  @override
  void initState() {
    super.initState();
    _enterController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: _enterMs),
    );
    _exitController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: _exitMs),
    );

    final enterCurve = CurvedAnimation(parent: _enterController, curve: Curves.easeOutCubic);
    final exitCurve = CurvedAnimation(parent: _exitController, curve: Curves.easeInCubic);

    _enterFade = Tween<double>(begin: 0.0, end: 1.0).animate(enterCurve);
    _enterSlide = Tween<Offset>(begin: const Offset(0, 0.34), end: Offset.zero).animate(enterCurve);

    _exitFade = Tween<double>(begin: 1.0, end: 0.0).animate(exitCurve);
    _exitSlide = Tween<Offset>(begin: Offset.zero, end: const Offset(0, 0.34)).animate(exitCurve);
  }

  @override
  void didUpdateWidget(MotionBottomSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible && !oldWidget.visible) {
      _exitController.stop();
      _enterController.forward();
    } else if (!widget.visible && oldWidget.visible) {
      _enterController.stop();
      _exitController.forward();
    }
  }

  @override
  void dispose() {
    _enterController.dispose();
    _exitController.dispose();
    super.dispose();
  }

  /// True while the sheet is visible or either direction is still playing.
  bool get _showing => widget.visible ||
      _enterController.status == AnimationStatus.forward ||
      _exitController.status == AnimationStatus.forward;

  Animation<double> get _fade => widget.visible ? _enterFade : _exitFade;
  Animation<Offset> get _slide => widget.visible ? _enterSlide : _exitSlide;

  @override
  Widget build(BuildContext context) {
    if (!_showing) return const SizedBox.shrink(); // parent should Offstage/remove after exit

    return FadeTransition(
      opacity: _fade,
      child: SlideTransition(position: _slide, child: child),
    );
  }
}
```

Usage in a screen:

```dart
bool _sheetOpen = false;

showSheet() => setState(() => _sheetOpen = true);
hideSheet() => setState(() => _sheetOpen = false);

MotionBottomSheet(
  visible: _sheetOpen,
  child: ConstrainedBox(
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.62),
    child: SheetContent(),
  ),
)
```

**If the sheet must float above navigation bars / persistent overlays**, render it via an `OverlayEntry` driven by the same `AnimationController` pair instead of `showModalBottomSheet`.

**Material shortcut**: keep using `showModalBottomSheet(isScrollControlled: true, ...)` for standard sheets; its built-in duration is fine unless a product spec requires 400/280 ms exactly.

---

## 2. Staggered animations for timeline events

Stagger = each timeline row starts slightly after the previous one. Two patterns:

### A) Per-item controller (best for static/initial entrance)

Each row owns an `AnimationController` with `TickerProviderStateMixin`. Delay each row by `index * stagger`.

```dart
class StaggeredTimelineItem extends StatefulWidget {
  const StaggeredTimelineItem({
    super.key,
    required this.child,
    this.delay = Duration.zero,
  });

  final Widget child;
  final Duration delay;

  @override
  State<StaggeredTimelineItem> createState() => _StaggeredTimelineItemState();
}

class _StaggeredTimelineItemState extends State<StaggeredTimelineItem>
    with TickerProviderStateMixin {
  static const _duration = 450;

  late final AnimationController _controller;
  late final Animation<double> _fade;
  late final Animation<Offset> _slide;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(milliseconds: _duration));

    // Fade finishes early; slide continues — creates the staggered feel.
    _fade = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: _controller, curve: const Interval(0.0, 0.5, curve: Curves.easeOut)),
    );
    _slide = Tween<Offset>(begin: const Offset(0, 14), end: Offset.zero).animate(
      CurvedAnimation(parent: _controller, curve: const Interval(0.2, 1.0, curve: Curves.easeOutCubic)),
    );

    Future.delayed(widget.delay, () {
      if (mounted) _controller.forward();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      child: widget.child, // static subtree rebuilt once, not every frame
      builder: (context, child) {
        return FadeTransition(
          opacity: _fade,
          child: SlideTransition(position: _slide, child: child),
        );
      },
    );
  }
}
```

Parent timeline:

```dart
class StaggeredTimeline extends StatelessWidget {
  final List<Widget> items;
  const StaggeredTimeline({super.key, required this.items});

  @override
  Widget build(BuildContext context) {
    return ListView.builder(
      itemCount: items.length,
      itemBuilder: (context, index) {
        // 60 ms stagger between rows; adjust to taste (40–100 ms).
        return StaggeredTimelineItem(
          delay: Duration(milliseconds: 60 * index),
          child: items[index],
        );
      },
    );
  }
}
```

### B) Single shared controller + `Interval` (best for coordinated replay)

One `AnimationController`, each item maps its progress through a `CurveInterval` slice of the total range. Good when the whole timeline should animate together on refresh.

```dart
class TimelineEntry extends AnimatedWidget {
  const TimelineEntry({
    super.key,
    required this.animation,
    required this.index,
    required this.child,
  }) : super(listenable: animation);

  final Animation<double> animation;
  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final progress = CurvedAnimation(
      parent: animation,
      curve: Interval(
        (index / 10).clamp(0.0, 0.85),
        ((index / 10) + 0.15).clamp(0.0, 1.0),
        curve: Curves.easeOutCubic,
      ),
    );
    return FadeTransition(
      opacity: progress,
      child: SlideTransition(
        position: Tween<Offset>(begin: const Offset(0, 12), end: Offset.zero).animate(progress),
        child: child,
      ),
    );
  }
}
```

### C) Dynamic insert/remove → `AnimatedList`

For timeline events that stream in (e.g., run activity logs), use `AnimatedList` with `insertDuration`/`removeDuration` and animate each inserted item with `StaggeredTimelineItem`.

---

## 3. Implicit animations vs explicit (AnimationController)

| | Implicit (`Animated*`) | Explicit (`AnimationController`) |
|---|---|---|
| **Best for** | Simple state-driven property tweens | Coordinated, gestural, sequenced, looping |
| **Boilerplate** | Low | High |
| **Rebuild cost** | Rebuilds subtree on every frame | `AnimatedBuilder(child:)` localizes rebuilds |
| **Duration control** | One duration | Independent enter/exit, curves per tween |
| **Reverse** | Automatic when value flips | Manual (`reverse()`, `stop()`) |
| **Examples** | `AnimatedContainer`, `AnimatedSize`, `AnimatedOpacity`, `AnimatedSwitcher`, `AnimatedScale`, `AnimatedRotation`, `AnimatedAlign` | `AnimationController` + `Tween` + `AnimatedBuilder`/`FadeTransition`/`SlideTransition` |

### Implicit example (state toggle)

```dart
AnimatedContainer(
  duration: AppMotion.duration(context, AppMotion.medium),
  curve: AppMotion.easeInOut,
  width: expanded ? 240 : 120,
  padding: EdgeInsets.all(expanded ? 16 : 8),
  decoration: BoxDecoration(
    color: scheme.surfaceContainer,
    borderRadius: BorderRadius.circular(12),
  ),
  child: const Text('Details'),
)
```

### Explicit example (same panel, full control)

```dart
class ExpandPanel extends StatefulWidget {
  const ExpandPanel({super.key, required this.expanded, required this.child});
  final bool expanded;
  final Widget child;

  @override
  State<ExpandPanel> createState() => _ExpandPanelState();
}

class _ExpandPanelState extends State<ExpandPanel> with TickerProviderStateMixin {
  late final AnimationController _controller;
  late final Animation<double> _width;
  late final Animation<double> _pad;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: AppMotion.medium,
    )..addListener(() => setState(() {}));
    _width = Tween<double>(begin: 120, end: 240).animate(
      CurvedAnimation(parent: _controller, curve: AppMotion.easeInOut),
    );
    _pad = Tween<double>(begin: 8, end: 16).animate(
      CurvedAnimation(parent: _controller, curve: AppMotion.easeInOut),
    );
  }

  @override
  void didUpdateWidget(ExpandPanel old) {
    super.didUpdateWidget(old);
    if (widget.expanded != old.expanded) {
      widget.expanded ? _controller.forward() : _controller.reverse();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: _width.value,
      child: Padding(
        padding: EdgeInsets.all(_pad.value),
        child: widget.child,
      ),
    );
  }
}
```

**Rule of thumb for dhira:** use implicit widgets for one-off toggles (composer chips, card hover states — see `motion.dart`). Use explicit controllers for bottom-sheet enter/exit, staggered timeline entrance, drag-driven sheets, and anything that must run forward and backward at different speeds.

---

## 4. Keyboard insets & resize content

### Platform setup

**Android** (`android/app/src/main/AndroidManifest.xml`):

```xml
<activity
    android:name=".MainActivity"
    android:windowSoftInputMode="adjustResize"
    ... >
```

Flutter resizes on iOS by default; ensure the app isn't forcing full-screen mode that fights the keyboard.

### Scaffold

```dart
Scaffold(
  resizeToAvoidBottomInset: true, // default; body shrinks when keyboard opens
  body: ...,
  bottomSheet: Composer(...),
)
```

### Read view insets for custom padding

```dart
class KeyboardPadding extends StatelessWidget {
  final Widget child;
  const KeyboardPadding({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    final inset = MediaQuery.viewInsetsOf(context); // bottom = keyboard height
    return Padding(
      padding: EdgeInsets.only(bottom: inset.bottom),
      child: SafeArea(top: false, bottom: false, child: child),
    );
  }
}
```

Wrap your composer/input area with this so the text field never sits under the keyboard. The existing `Composer` already uses `SafeArea(top: false)`; add the `MediaQuery.viewInsetsOf(context).bottom` padding around it.

### Keep focused field visible in scrollable content

```dart
class FocusScroll extends StatefulWidget {
  final Widget child;
  final FocusNode focusNode;
  final ScrollController scrollController;
  const FocusScroll({
    super.key,
    required this.child,
    required this.focusNode,
    required this.scrollController,
  });

  @override
  State<FocusScroll> createState() => _FocusScrollState();
}

class _FocusScrollState extends State<FocusScroll> {
  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocus);
  }

  void _onFocus() {
    if (!widget.focusNode.hasFocus) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.ensureVisible(
        widget.focusNode.context,
        duration: AppMotion.fast,
        curve: Curves.easeOut,
      );
    });
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocus);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
```

For imperative keyboard show/hide, add the `keyboard_visibility` package (`keyboard_visibility: ^1.0.0`) — avoid reading `window.onKeyboard` (deprecated).

---

## 5. Reduced-motion support

Respect the OS setting (`MediaQuery.maybeOf(context)?.disableAnimations` — iOS "Reduce Motion", Android "Remove animation effects"). Your codebase already does this in `AppMotion.reduce()`.

### Extend `AppMotion`

```dart
// lib/theme/app_motion.dart
abstract final class AppMotion {
  static const Duration fast = Duration(milliseconds: 120);
  static const Duration medium = Duration(milliseconds: 200);
  static const Duration slow = Duration(milliseconds: 300);
  static const Duration sheetEnter = Duration(milliseconds: 400);
  static const Duration sheetExit = Duration(milliseconds: 280);

  static const Curve easeOut = Curves.easeOutCubic;
  static const Curve easeInOut = Curves.easeInOutCubic;
  static const Curve spring = Curves.easeOutBack;

  static bool reduce(BuildContext context) =>
      MediaQuery.maybeOf(context)?.disableAnimations ?? false;

  static Duration duration(BuildContext context, Duration normal) =>
      reduce(context) ? Duration.zero : normal;
}
```

### Apply everywhere

```dart
// gate the whole animation
if (AppMotion.reduce(context)) return child;

// or zero the duration while keeping the widget in the tree (prevents layout jumps)
AnimatedSize(
  duration: AppMotion.duration(context, const Duration(milliseconds: 180)),
  curve: Curves.easeOut,
  child: ...,
);
```

Guidelines:
- Never skip layout-critical geometry changes entirely when reducing motion — zero the duration instead, so the final state still lands correctly.
- Keep haptics and audible feedback when motion is reduced; motion ≠ feedback.
- Add `excludeSemantics: true` / `Semantics(excludeSemantics: true)` to purely decorative animated elements so screen readers aren't confused by intermediate frames.
- Test: iOS Settings → Accessibility → Motion → Reduce Motion; Android Settings → Accessibility → Color and motion → Remove animation effects.

---

## 6. Performance best practices for smooth 60 fps

### What to animate
Animate **composite-only** properties where possible:
- ✅ `opacity`, `transform` (translate/scale/rotate), `clipRect`
- ❌ `width`/`height`/`padding`/`margin`/`borderRadius` — trigger layout every frame

### Localize rebuilds

```dart
// Good: static subtree built once, only render object updates each frame
AnimatedBuilder(
  animation: _controller,
  child: const ExpensiveStatic(), // built once
  builder: (context, child) => FadeTransition(opacity: _fade, child: child),
);

// Bad: entire subtree rebuilds every frame
TweenAnimationBuilder<double>(
  tween: ...,
  builder: (context, value, child) => Opacity(opacity: value, child: ExpensiveStatic()),
)
```

### Widget-level practices
- `const` constructors everywhere possible; `const` animations (`Curves.easeOutCubic` is already const in `AppMotion`).
- `RepaintBoundary` around frequently repainting leaf widgets (e.g., live timeline rows, streaming message content).
- `shouldRebuild` on custom `AnimatedWidget`s to skip frames when values haven't meaningfully changed.
- `TickerMode.enabled = false` for off-screen routes (the Navigator handles this for routes; disable manual tickers in background tabs).
- Use `AnimatedSize` sparingly — it re-lays-out every frame. Avoid inside `ListView.builder` item builders; gate with reduced motion.
- Prefer `Clip.hardEdge` or `Clip.none` over `Clip.antiAlias` on animated containers; anti-alias is expensive on mobile GPUs.
- Avoid `setState` in an `AnimationController.addListener` on heavy ancestors; push the listener down to a leaf `AnimatedWidget`/`ListenableBuilder`.
- Keep UI durations 100–300 ms; sheet enter 400 ms is acceptable because it's a navigation-scale transition. Avoid durations > 500 ms for micro-interactions.

### Profiling
- `flutter run --profile` + performance overlay (`showPerformanceOverlay: true` in `MaterialApp`, or press `P` in profile mode) — watch the UI/GPU thread bars; spikes > 16 ms drop frames.
- `flutter drive` with `flutter_driver` timeline for frame-budget tracing on real devices.
- `DebugPaintSizeEnabled = true` / `debugPrintMarkNeedsLayoutStacks` only while debugging layout thrash.

---

## Recommended additions for dhira (mapped to existing code)

1. **Extend `lib/theme/app_motion.dart`** with `sheetEnter` (400 ms) / `sheetExit` (280 ms) tokens (shown in §5).
2. **Add `lib/widgets/motion_bottom_sheet.dart`** with the `MotionBottomSheet` pattern (§1); replace custom one-off sheets where product timing matters.
3. **Add `lib/widgets/staggered_timeline.dart`** (§2) for run-activity / event timelines; reuse `AppMotion.reduce` gating already present in `run_activity_timeline.dart`.
4. **Keyboard**: wrap `Composer` in `Padding(bottom: MediaQuery.viewInsetsOf(context).bottom)`; ensure AndroidManifest uses `adjustResize`.
5. **Audit** all `AnimatedSize`/`TweenAnimationBuilder` call sites (`composer.dart`, `chat_screen.dart`, `send_stop_button.dart`, `model_thinking_controls.dart`) to route durations through `AppMotion.duration(context, ...)`.
