import 'dart:ui' show FlutterView;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../platform/window_size_policy.dart';

class MobilePlaybackStatusBar extends StatefulWidget {
  const MobilePlaybackStatusBar({
    super.key,
    required this.enabled,
    required this.builder,
    this.fullScreenVideo = false,
    this.visibleStatusBarPixels,
    this.androidMultiWindow = false,
    this.compactDisplayOnly = true,
  });

  final bool enabled;
  final WidgetBuilder builder;
  final bool fullScreenVideo;
  final double? visibleStatusBarPixels;
  final bool androidMultiWindow;
  final bool compactDisplayOnly;

  @override
  State<MobilePlaybackStatusBar> createState() =>
      _MobilePlaybackStatusBarState();
}

class _MobilePlaybackStatusBarState extends State<MobilePlaybackStatusBar>
    with WidgetsBindingObserver {
  FlutterView? _view;
  bool _compactDisplay = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final view = _view = View.of(context);
    _compactDisplay = WindowSizePolicy.compactDisplay(
      WindowSizePolicy.displaySize(view),
    );
  }

  @override
  void didChangeMetrics() {
    final view = _view;
    if (view == null) return;
    final compact = WindowSizePolicy.compactDisplay(
      WindowSizePolicy.displaySize(view),
    );
    // Folding can change only the display while a split window stays the same
    // size, in which case MediaQuery alone does not rebuild this widget.
    if (compact != _compactDisplay) setState(() => _compactDisplay = compact);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final platform = theme.platform;
    var top = MediaQuery.paddingOf(context).top;
    Widget child = widget.builder(context);
    final usePlaybackStyle =
        widget.enabled && (!widget.compactDisplayOnly || _compactDisplay);
    if (!WindowSizePolicy.isMobile(platform)) return child;
    // The listening and error headers use SafeArea, while the video toolbar
    // reads padding directly. Give all of them the same inset without moving
    // the picture or replacing the subtree when the bar disappears.
    final pixels = widget.visibleStatusBarPixels;
    if (platform == TargetPlatform.iOS && pixels != null) {
      final media = MediaQuery.of(context);
      final height = pixels / media.devicePixelRatio;
      var adjusted = media;
      if (height > top) {
        top = height;
        adjusted = media.copyWith(
          padding: media.padding.copyWith(top: top),
          viewPadding: media.viewPadding.top < top
              ? media.viewPadding.copyWith(top: top)
              : media.viewPadding,
        );
      }
      child = MediaQuery(data: adjusted, child: child);
    }
    // A floating Android window can retain a caption inset even in immersive
    // mode. Keep the style and control insets without covering the picture.
    final edgeToEdgeVideo =
        widget.fullScreenVideo &&
        switch (platform) {
          TargetPlatform.android => widget.androidMultiWindow,
          TargetPlatform.iOS =>
            MediaQuery.orientationOf(context) == Orientation.landscape,
          _ => false,
        };
    final paintBackground = usePlaybackStyle && !edgeToEdgeVideo;
    // iOS keeps the last style when the top sample has no annotation.
    // Fullscreen video also has a dark backdrop on an iPad. Keep the
    // tablet's normal themed status area for browsing and inline playback.
    final lightIcons =
        usePlaybackStyle ||
        (platform == TargetPlatform.iOS &&
            widget.enabled &&
            widget.fullScreenVideo);
    final style = lightIcons
        ? const SystemUiOverlayStyle(
            statusBarColor: Colors.transparent,
            statusBarIconBrightness: Brightness.light,
            statusBarBrightness: Brightness.dark,
            systemStatusBarContrastEnforced: false,
          )
        : SystemUiOverlayStyle(statusBarBrightness: theme.brightness);
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        if (usePlaybackStyle || platform == TargetPlatform.iOS)
          Positioned(
            left: 0,
            right: 0,
            top: 0,
            // Hidden bars report zero padding. Keep the style at the top sample
            // point so showing them during rotation cannot restore dark icons.
            height: top > 0 ? top : 1,
            child: IgnorePointer(
              child: AnnotatedRegion<SystemUiOverlayStyle>(
                value: style,
                child: paintBackground
                    ? const ColoredBox(color: Colors.black)
                    : const SizedBox.expand(),
              ),
            ),
          ),
      ],
    );
  }
}
