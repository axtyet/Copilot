import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:fl_clash/common/common.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/icons/icons.dart';
import 'package:prism_ui/prism_ui.dart';

const _viewType = '$packageName/tab_bar';
const double _iconSize = 28;

/// The iPad mini's; the open iPhone Duo's is 669.
const double _minPadSide = 744;

/// The [NavigationDock], or the system's own tab bar in its place when [native].
/// That one stands in [strip] where the system leaves one, else at the foot.
class AppNavigationDock extends StatelessWidget {
  const AppNavigationDock({
    super.key,
    required this.native,
    this.strip = EdgeInsets.zero,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
  });

  final bool native;
  final EdgeInsets strip;
  final List<NavigationDockDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  static final bool isNative =
      system.isIOS && hasGlassBar(Platform.operatingSystemVersion);

  /// An older system's own bar does not fit the app's look, so upstream's stays.
  /// [osVersion] is in the user's language, as `Version 18.6 (Build 22G86)`.
  static bool hasGlassBar(String osVersion) {
    final major = RegExp(r'\d+').stringMatch(osVersion);
    return major == null || int.parse(major) >= 26;
  }

  /// The one side iPhone Duo keeps for the status bar and the tab bar under it.
  /// Other iPhones pad both sides alike in landscape and stand no bar there.
  static EdgeInsets stripOf(BuildContext context, {required bool native}) {
    final padding = MediaQuery.paddingOf(context);
    if (!native || padding.left == padding.right) return EdgeInsets.zero;
    return EdgeInsets.only(left: padding.left, right: padding.right);
  }

  /// Whether the bar holds the navigation in the wide layout too, in place of
  /// the sidebar: on an open iPhone Duo, held either way.
  static bool replacesSidebar(BuildContext context, {required bool native}) {
    if (!native) return false;
    if (stripOf(context, native: native) != EdgeInsets.zero) return true;
    final display = View.of(context).display;
    final isPhone =
        display.size.shortestSide / display.devicePixelRatio < _minPadSide;
    return isPhone && MediaQuery.orientationOf(context) == Orientation.portrait;
  }

  @override
  Widget build(BuildContext context) {
    if (!native) {
      return NavigationDock(
        destinations: destinations,
        selectedIndex: selectedIndex,
        onSelected: onSelected,
      );
    }
    final onLeft = strip.left > strip.right;
    final beside = strip != EdgeInsets.zero;
    return Align(
      alignment: onLeft ? Alignment.bottomLeft : Alignment.bottomRight,
      heightFactor: 1,
      child: SizedBox(
        width: beside ? math.max(strip.left, strip.right) : double.infinity,
        height: beside
            ? MediaQuery.sizeOf(context).height
            : NavigationDock.insetOf(context),
        child: _NativeTabBar(
          onLeft: onLeft,
          destinations: destinations,
          selectedIndex: selectedIndex,
          onSelected: onSelected,
        ),
      ),
    );
  }
}

typedef _IconKey = (Glyph glyph, double fill, double scale, bool mirrored);

/// Kept for the app's life, so a bar that comes back has its icons at once.
final _icons = <_IconKey, Uint8List>{};

Future<void> _renderIcon(_IconKey key) async {
  if (_icons.containsKey(key)) return;
  final (glyph, fill, scale, mirrored) = key;
  final side = _iconSize * scale;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  if (mirrored) {
    canvas
      ..translate(side, 0)
      ..scale(-1, 1);
  }
  GlyphPainter(
    glyph: glyph,
    fill: fill,
    color: const Color(0xFF000000),
  ).paint(canvas, Size.square(side));
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(side.ceil(), side.ceil());
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      _icons[key] = data!.buffer.asUint8List();
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

class _NativeTabBar extends StatefulWidget {
  const _NativeTabBar({
    required this.onLeft,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelected,
  });

  final bool onLeft;
  final List<NavigationDockDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  @override
  State<_NativeTabBar> createState() => _NativeTabBarState();
}

class _NativeTabBarState extends State<_NativeTabBar> {
  MethodChannel? _channel;
  Map<String, Object?>? _sent;
  double _scale = 1;
  bool _rtl = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scale = MediaQuery.devicePixelRatioOf(context);
    _rtl = Directionality.of(context) == TextDirection.rtl;
    _prepare();
  }

  @override
  void didUpdateWidget(covariant _NativeTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _prepare();
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  _IconKey _keyOf(Glyph glyph, double fill) =>
      (glyph, fill, _scale, _rtl && glyph.matchTextDirection);

  void _prepare() {
    final missing = [
      for (final destination in widget.destinations)
        for (final fill in const [0.0, 1.0])
          if (_keyOf(destination.glyph, fill) case final key
              when !_icons.containsKey(key))
            key,
    ];
    if (missing.isEmpty) {
      _push();
      return;
    }
    unawaited(
      Future.wait(missing.map(_renderIcon)).then((_) {
        if (mounted) setState(_push);
      }),
    );
  }

  Map<String, Object?>? _state() {
    final items = <Map<String, Object?>>[];
    for (final destination in widget.destinations) {
      final icon = _icons[_keyOf(destination.glyph, 0)];
      final selectedIcon = _icons[_keyOf(destination.glyph, 1)];
      if (icon == null || selectedIcon == null) return null;
      items.add({
        'title': destination.label,
        'icon': icon,
        'selectedIcon': selectedIcon,
      });
    }
    final colorScheme = context.colorScheme;
    return {
      'items': items,
      'scale': _scale,
      'selected': widget.selectedIndex,
      'tint': colorScheme.primary.toARGB32(),
      'dark': colorScheme.brightness == Brightness.dark,
      'rtl': _rtl,
      'onLeft': widget.onLeft,
    };
  }

  static bool _sameItems(Object? a, Object? b) =>
      a is List<Map<String, Object?>> &&
      b is List<Map<String, Object?>> &&
      a.length == b.length &&
      a.indexed.every((entry) => mapEquals(entry.$2, b[entry.$1]));

  void _push() {
    final channel = _channel;
    final state = _state();
    if (channel == null || state == null) return;
    final sent = _sent;
    _sent = state;
    if (_sameItems(sent?['items'], state['items'])) {
      state['items'] = sent!['items'];
    }
    final changed = {
      for (final MapEntry(:key, :value) in state.entries)
        if (sent?[key] != value) key: value,
    };
    if (changed.isEmpty) return;
    // New items come without a selection.
    unawaited(
      channel.invokeMethod<void>('update', {
        ...changed,
        'scale': _scale,
        'selected': widget.selectedIndex,
      }),
    );
  }

  void _onCreated(int id) {
    _channel = MethodChannel('${_viewType}_$id')
      ..setMethodCallHandler((call) async {
        if (call.method != 'select') throw MissingPluginException();
        widget.onSelected(call.arguments as int);
      });
    _push();
  }

  @override
  Widget build(BuildContext context) {
    final state = _state();
    if (_channel == null && state == null) return const SizedBox.shrink();
    return UiKitView(
      viewType: _viewType,
      creationParams: _sent ??= state,
      creationParamsCodec: const StandardMessageCodec(),
      // The gesture arena would cancel the bar's own recognizers mid-tap.
      gestureBlockingPolicy: UiKitViewGestureBlockingPolicy.doNotBlockGesture,
      onPlatformViewCreated: _onCreated,
    );
  }
}
