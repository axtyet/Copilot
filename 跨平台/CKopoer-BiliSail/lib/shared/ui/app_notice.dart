import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'app_transitions.dart';

typedef AppNoticeAction = ({String label, VoidCallback onPressed});

/// Shows one transient notice above the app's routes.
void showAppNotice(
  BuildContext context,
  String message, {
  AppNoticeAction? action,
}) {
  final host = context.findAncestorStateOfType<_AppNoticeHostState>();
  if (host == null) {
    throw FlutterError('showAppNotice requires an AppNoticeHost ancestor.');
  }
  host.show(message, action);
}

/// Install through MaterialApp.builder so dialogs and fullscreen share a host.
class AppNoticeHost extends StatefulWidget {
  const AppNoticeHost({super.key, required this.child});

  final Widget child;

  static Widget builder(BuildContext context, Widget? child) =>
      AppNoticeHost(child: child ?? const SizedBox.shrink());

  @override
  State<AppNoticeHost> createState() => _AppNoticeHostState();
}

class _AppNoticeHostState extends State<AppNoticeHost>
    with SingleTickerProviderStateMixin {
  static const _exitDuration = Duration(milliseconds: 90);
  late final _progress = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 120),
    reverseDuration: _exitDuration,
  );
  late final _opacity = _progress.drive(CurveTween(curve: Curves.easeOutCubic));
  Timer? _dismissTimer, _fadeTimer;
  ({String message, AppNoticeAction? action})? _notice;
  bool _animate = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _animate = AppTransitionScope.enabledOf(context);
    if (!_animate && _notice != null) {
      _fadeTimer?.cancel();
      _progress.value = 1;
    }
  }

  void show(String message, AppNoticeAction? action) {
    _dismissTimer?.cancel();
    _fadeTimer?.cancel();
    final lifetime = action == null
        ? const Duration(milliseconds: 1500)
        : const Duration(seconds: 4);
    if (_animate) {
      _progress.forward(from: _notice == null ? 0 : _progress.value);
      // Fade within the existing lifetime. The timer still owns expiry.
      _fadeTimer = Timer(lifetime - _exitDuration, _progress.reverse);
    } else {
      _progress.value = 1;
    }
    setState(() => _notice = (message: message, action: action));
    _dismissTimer = Timer(lifetime, _dismiss);
  }

  void _dismiss() {
    _dismissTimer?.cancel();
    _fadeTimer?.cancel();
    _progress.stop();
    setState(() => _notice = null);
  }

  @override
  void dispose() {
    _dismissTimer?.cancel();
    _fadeTimer?.cancel();
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final notice = _notice;
    final theme = Theme.of(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        if (notice != null)
          Positioned.fill(
            child: IgnorePointer(
              ignoring: notice.action == null,
              child: Padding(
                padding: EdgeInsets.only(
                  bottom: MediaQuery.viewInsetsOf(context).bottom,
                ),
                child: SafeArea(
                  minimum: const EdgeInsets.all(16),
                  child: Align(
                    alignment: const Alignment(0, .35),
                    child: _transition(
                      Material(
                        color: theme.colorScheme.inverseSurface.withValues(
                          alpha: .95,
                        ),
                        elevation: 4,
                        shadowColor: Colors.black26,
                        borderRadius: BorderRadius.circular(8),
                        child: Container(
                          constraints: const BoxConstraints(maxWidth: 320),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 10,
                          ),
                          child: _content(theme, notice.message, notice.action),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _transition(Widget child) => Semantics(
    liveRegion: true,
    child: FadeTransition(
      opacity: _opacity,
      alwaysIncludeSemantics: true,
      child: AnimatedBuilder(
        animation: _opacity,
        builder: (context, child) => Transform.translate(
          offset: Offset(0, 4 * (1 - _opacity.value)),
          child: child,
        ),
        child: child,
      ),
    ),
  );

  Widget _content(ThemeData theme, String message, AppNoticeAction? action) {
    final text = Text(
      message,
      textAlign: TextAlign.center,
      style: theme.textTheme.bodyMedium?.copyWith(
        color: theme.colorScheme.onInverseSurface,
        fontSize: 13,
        height: 1.4,
      ),
    );
    if (action == null) return text;
    return Wrap(
      alignment: WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      children: [
        text,
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: theme.colorScheme.inversePrimary,
          ),
          onPressed: () {
            if (_notice?.action != action) return;
            _dismiss();
            action.onPressed();
          },
          child: Text(action.label),
        ),
      ],
    );
  }
}
