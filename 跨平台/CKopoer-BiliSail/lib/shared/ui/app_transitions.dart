import 'dart:math' as math;

import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:material_ui/material_ui.dart';

import '../../core/presentation/motion_preferences.dart';
import '../../core/presentation/television_scope.dart';
import '../../core/presentation/workspace_activity.dart';

/// Controls local UI transitions. Never overrides the system flags used by
/// paging, scrolling, predictive back or the player.
class AppTransitionScope extends InheritedWidget {
  const AppTransitionScope({
    super.key,
    required this.enabled,
    required super.child,
  });

  final bool enabled;

  /// Paint-only feedback on a card should not make every card subscribe to
  /// page activity or to the start and end of a back gesture.
  static bool preferredOf(BuildContext context) =>
      (context
              .dependOnInheritedWidgetOfExactType<AppTransitionScope>()
              ?.enabled ??
          true) &&
      !shouldReduceMotion(context);

  static bool enabledOf(BuildContext context) =>
      preferredOf(context) &&
      !TelevisionScope.active(context) &&
      !BackGestureScope.activeOf(context) &&
      WorkspaceActivity.isActive(context) &&
      TickerMode.valuesOf(context).enabled;

  static Duration durationOf(BuildContext context, [int milliseconds = 120]) =>
      enabledOf(context) ? Duration(milliseconds: milliseconds) : Duration.zero;

  @override
  bool updateShouldNotify(AppTransitionScope oldWidget) =>
      enabled != oldWidget.enabled;
}

enum ContentMotion {
  forward(180, Offset(16, 0)),
  back(150, Offset(-12, 0)),
  replace(140, Offset(0, 4)),
  sidebar(160, Offset(12, 0)),
  heading(140, Offset(0, 4)),
  returning(140, Offset(-8, 0)),
  label(120, Offset.zero);

  const ContentMotion(this.milliseconds, this.offset);
  final int milliseconds;
  final Offset offset;

  bool get fades => this == label || this == heading || this == returning;
}

enum ArrivalPart { header, summary, author }

/// One navigation can populate a toolbar now and a title after data arrives.
/// A later remount (e.g. fullscreen, new episode) must not replay either.
class PageArrival {
  PageArrival(this.motion);

  final ContentMotion motion;
  final _shown = <ArrivalPart>{};
}

class PageArrivalScope extends InheritedWidget {
  const PageArrivalScope({
    super.key,
    required this.arrival,
    required super.child,
  });

  final PageArrival? arrival;

  @override
  bool updateShouldNotify(PageArrivalScope oldWidget) =>
      arrival != oldWidget.arrival;
}

/// Animate the incoming content only. The caller owns the child and its key,
/// so a navigation never keeps an outgoing editor or a second list alive.
class ContentTransition extends StatefulWidget {
  const ContentTransition({
    super.key,
    required this.identity,
    required this.motion,
    required this.child,
    this.animateOnMount = false,
    this.animateChange = true,
  }) : part = null;

  const ContentTransition.arrival({
    super.key,
    required this.child,
    this.part = ArrivalPart.summary,
  }) : identity = null,
       motion = ContentMotion.heading,
       animateChange = false,
       animateOnMount = false;

  final Object? identity;
  final ContentMotion motion;
  final Widget child;
  final bool animateOnMount;
  final bool animateChange;
  final ArrivalPart? part;

  @override
  State<ContentTransition> createState() => _ContentTransitionState();
}

class _ContentTransitionState extends State<ContentTransition>
    with SingleTickerProviderStateMixin {
  late final _progress = AnimationController(vsync: this, value: 1);
  bool _enabled = false;
  Size? _size;
  PageArrival? _arrival;

  void _play(ContentMotion motion) {
    _progress
      ..duration = Duration(milliseconds: motion.milliseconds)
      ..forward(from: 0);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _enabled = AppTransitionScope.enabledOf(context);
    final size = MediaQuery.sizeOf(context);
    final first = _size == null;
    final resized = !first && size != _size;
    if ((!_enabled || resized) && !_progress.isCompleted) {
      _progress.value = 1;
    }
    _size = size;
    if (widget.part case final part?) {
      final arrival = context
          .dependOnInheritedWidgetOfExactType<PageArrivalScope>()
          ?.arrival;
      if (_arrival == arrival) return;
      _arrival = arrival;
      if (arrival != null &&
          TickerMode.valuesOf(context).enabled &&
          WorkspaceActivity.isActive(context) &&
          arrival._shown.add(part) &&
          _enabled &&
          !resized) {
        _play(arrival.motion);
      } else if (!_progress.isCompleted) {
        _progress.value = 1;
      }
    } else if (first && _enabled && widget.animateOnMount) {
      _play(widget.motion);
    }
  }

  @override
  void didUpdateWidget(ContentTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.identity == widget.identity || !_enabled) return;
    if (!widget.animateChange) {
      _progress.value = 1;
      return;
    }
    _play(widget.motion);
  }

  @override
  Widget build(BuildContext context) {
    final motion = _arrival?.motion ?? widget.motion;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final origin = motion.offset.scale(rtl ? -1 : 1, 1);
    return ClipRect(
      child: AnimatedBuilder(
        animation: _progress,
        child: widget.child,
        builder: (context, child) {
          final remaining = 1 - Curves.easeOutCubic.transform(_progress.value);
          // Long lists stay opaque. Only fade a small heading.
          return Transform.translate(
            offset: origin * remaining,
            child: motion.fades
                ? Opacity(opacity: 1 - .65 * remaining, child: child)
                : child,
          );
        },
      ),
    );
  }

  @override
  void dispose() {
    _progress.dispose();
    super.dispose();
  }
}

/// Use the final icon immediately for accessibility and hit testing. The
/// compensating half turn keeps a reversal continuous even at mid-rotation.
class DisclosureIcon extends StatelessWidget {
  const DisclosureIcon({
    super.key,
    required this.expanded,
    this.collapsedIcon = Icons.expand_more,
    this.expandedIcon = Icons.expand_less,
    this.size,
  });

  final bool expanded;
  final IconData collapsedIcon, expandedIcon;
  final double? size;

  @override
  Widget build(BuildContext context) {
    final duration = AppTransitionScope.durationOf(context, 160);
    final target = expanded ? 1.0 : 0.0;
    final icon = Icon(expanded ? expandedIcon : collapsedIcon, size: size);
    if (duration == Duration.zero) return icon;
    return TweenAnimationBuilder<double>(
      duration: duration,
      tween: Tween(end: target),
      curve: Curves.easeInOutCubic,
      builder: (_, value, child) =>
          Transform.rotate(angle: (value - target) * math.pi, child: child),
      child: icon,
    );
  }
}

/// Restore the local reading anchor before a tall block shrinks. Never scroll
/// every ancestor (in particular, a nested player's outer scroll position).
void keepDisclosureVisible(BuildContext context) {
  if (!AppTransitionScope.enabledOf(context)) return;
  final position = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
  final box = context.findRenderObject();
  if (position == null || box is! RenderBox || !box.hasSize) return;
  position.ensureVisible(
    box,
    alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart,
  );
}

/// Only tween a user-requested change in line limits. Keep the normal text
/// layout for long bodies, passive reflow and offstage measurement.
class DisclosureText extends StatefulWidget {
  const DisclosureText({
    super.key,
    required this.enabled,
    required this.expanded,
    required this.length,
    required this.child,
    this.collapsed,
    this.onSettled,
  });

  final bool enabled, expanded;
  final int length;
  final Widget child;

  /// When the collapsed paragraph has already been measured, reveal the full
  /// text inside a changing clip and apply the ellipsis only at rest.
  final ({double height, Widget child})? collapsed;
  final VoidCallback? onSettled;

  @override
  State<DisclosureText> createState() => _DisclosureTextState();
}

class _DisclosureTextState extends State<DisclosureText> {
  bool _changed = false;
  bool _animating = false;

  @override
  void didUpdateWidget(DisclosureText oldWidget) {
    super.didUpdateWidget(oldWidget);
    _changed = widget.expanded != oldWidget.expanded;
    if (_changed && widget.collapsed != null) _animating = true;
  }

  void _settled() {
    if (!_animating) return;
    _animating = false;
    widget.onSettled?.call();
  }

  @override
  void dispose() {
    _settled();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final collapsed = widget.collapsed;
    if (!widget.enabled ||
        widget.length > 512 ||
        !AppTransitionScope.enabledOf(context)) {
      _animating = false;
      return !widget.expanded && collapsed != null
          ? collapsed.child
          : widget.child;
    }
    if (collapsed != null) {
      return TweenAnimationBuilder<double>(
        duration: Duration(milliseconds: widget.expanded ? 180 : 160),
        curve: Curves.easeInOutCubic,
        tween: Tween(end: widget.expanded ? 1 : 0),
        onEnd: _settled,
        builder: (_, progress, _) {
          if (progress == 0 && !widget.expanded) return collapsed.child;
          return ClipRect(
            child: _DisclosureHeight(
              collapsed: collapsed.height,
              progress: progress,
              child: widget.child,
            ),
          );
        },
      );
    }
    return AnimatedSize(
      alignment: AlignmentDirectional.topStart,
      duration: _changed ? const Duration(milliseconds: 180) : Duration.zero,
      reverseDuration: _changed
          ? const Duration(milliseconds: 160)
          : Duration.zero,
      curve: Curves.easeInOutCubic,
      child: widget.child,
    );
  }
}

class _DisclosureHeight extends SingleChildRenderObjectWidget {
  const _DisclosureHeight({
    required this.collapsed,
    required this.progress,
    required super.child,
  });

  final double collapsed, progress;

  @override
  _RenderDisclosureHeight createRenderObject(BuildContext context) =>
      _RenderDisclosureHeight(collapsed, progress);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderDisclosureHeight renderObject,
  ) {
    renderObject
      ..collapsed = collapsed
      ..progress = progress
      ..markNeedsLayout();
  }
}

class _RenderDisclosureHeight extends RenderProxyBox {
  _RenderDisclosureHeight(this.collapsed, this.progress);

  double collapsed, progress;

  // Use the real paragraph's height, including inline widgets. Its layout
  // constraints stay constant while just the visible area changes.
  Size _visible(Size full, BoxConstraints bounds) => bounds.constrain(
    Size(full.width, collapsed + (full.height - collapsed) * progress),
  );

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _visible(super.computeDryLayout(constraints), constraints);

  @override
  void performLayout() {
    super.performLayout();
    size = _visible(size, constraints);
  }
}

/// Reversible visibility with a single child, released when fully closed.
/// A closing child immediately loses focus, input and page-local commands.
class AppReveal extends StatefulWidget {
  const AppReveal({
    super.key,
    required this.child,
    this.builder = _expand,
    this.duration = const Duration(milliseconds: 180),
    this.reverseDuration = const Duration(milliseconds: 160),
  });

  final Widget? child;
  final Widget Function(Animation<double> progress, Widget child) builder;
  final Duration duration, reverseDuration;

  static Widget _expand(Animation<double> progress, Widget child) =>
      SizeTransition(
        sizeFactor: progress,
        alignment: Alignment.topCenter,
        child: child,
      );

  @override
  State<AppReveal> createState() => _AppRevealState();
}

class _AppRevealState extends State<AppReveal>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    value: widget.child == null ? 0 : 1,
  )..addStatusListener(_settled);
  late final _progress = _controller.drive(
    CurveTween(curve: Curves.easeOutCubic),
  );
  Widget? _leaving;
  bool _enabled = false;
  Size? _size;

  void _settled(AnimationStatus status) {
    if (status == AnimationStatus.dismissed && _leaving != null) {
      setState(() => _leaving = null);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _enabled = AppTransitionScope.enabledOf(context);
    final size = MediaQuery.sizeOf(context);
    if ((!_enabled || _size != size) && _controller.isAnimating) {
      _leaving = null;
      _controller.value = widget.child == null ? 0 : 1;
    }
    _size = size;
  }

  @override
  void didUpdateWidget(AppReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    final visible = widget.child != null;
    if (visible == (oldWidget.child != null)) return;
    _leaving = null;
    if (!_enabled) {
      _controller.value = visible ? 1 : 0;
      return;
    }
    _controller
      ..duration = widget.duration
      ..reverseDuration = widget.reverseDuration;
    if (visible) {
      _controller.forward();
    } else if (!_controller.isDismissed) {
      _leaving = oldWidget.child;
      _controller.reverse();
    }
  }

  @override
  Widget build(BuildContext context) {
    final child = widget.child ?? _leaving;
    if (child == null) return const SizedBox.shrink();
    final closing = widget.child == null;
    final active = !closing && WorkspaceActivity.isActive(context);
    return widget.builder(
      _progress,
      AbsorbPointer(
        absorbing: closing,
        child: ExcludeSemantics(
          excluding: closing,
          child: ExcludeFocus(
            excluding: closing,
            child: WorkspaceActivity(
              active: active,
              previewing:
                  !closing && !active && WorkspaceActivity.isVisible(context),
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}
