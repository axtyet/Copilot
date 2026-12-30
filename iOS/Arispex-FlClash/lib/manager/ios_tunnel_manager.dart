import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/providers/ios_tunnel.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:prism_ui/banner.dart';

/// The options a running packet tunnel lacks until it starts again.
final _restartTargetProvider = Provider.autoDispose<String?>((ref) {
  final running = ref.watch(iosTunnelRunningOptionsProvider);
  final wanted = ref.watch(iosTunnelOptionsProvider).value;
  return running == null || running == wanted ? null : wanted;
});

/// Whether the running tunnel has scripts, which may post notifications.
final _scriptsRunProvider = Provider.autoDispose<bool>((ref) {
  if (ref.watch(iosTunnelRunningOptionsProvider) == null ||
      !ref.watch(
        patchClashConfigProvider.select((state) => state.mitm.enable),
      )) {
    return false;
  }
  final modules = ref.watch(mitmModulesProvider).value ?? const [];
  return modules.any((module) => module.enabled && module.scripts > 0);
});

/// Offers a restart when a setting the tunnel reads as it starts has changed,
/// as `VpnManager` does on Android.
class IosTunnelManager extends ConsumerStatefulWidget {
  final Widget child;

  const IosTunnelManager({super.key, required this.child});

  @override
  ConsumerState<IosTunnelManager> createState() => _IosTunnelManagerState();
}

class _IosTunnelManagerState extends ConsumerState<IosTunnelManager> {
  late final AppLifecycleListener _lifecycle;
  StreamSubscription<void>? _modes;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onStateChange: _finishEdits);
    _modes = ref.read(iosTunnelProvider)?.modes.listen((_) => _followMode());
    _followMode();
    ref.listenManual(
      patchClashConfigProvider.select((state) => state.mode),
      (_, mode) => unawaited(globalState.safeRun(() => _tellMode(mode))),
    );
    // Read ahead, or its switch would open as off and then turn on.
    ref.read(iosAlwaysOnProvider);
    ref.listenManual(_restartTargetProvider, (previous, next) {
      if (next != null && next != previous) {
        _offerRestart(next);
      }
    });
    ref.listenManual(
      themeSettingProvider.select((state) => state.themeMode.name),
      (_, mode) => unawaited(globalState.safeRun(() => _setStyle(mode))),
      fireImmediately: true,
    );
    ref.listenManual(_scriptsRunProvider, (_, run) {
      if (run) {
        unawaited(globalState.safeRun(_askNotifications));
      }
    }, fireImmediately: true);
  }

  @override
  void dispose() {
    unawaited(_modes?.cancel());
    _lifecycle.dispose();
    super.dispose();
  }

  /// iOS suspends an app soon after it is left, with the timers that hold edits.
  void _finishEdits(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      _flushEdits();
    }
  }

  void _flushEdits() {
    if (debouncer.flushAll()) {
      unawaited(globalState.safeRun(_keepAwake));
    }
  }

  void _followMode() => unawaited(globalState.safeRun(_takeMode));

  Future<void> _takeMode() async {
    final mode = await ref.read(iosTunnelProvider)?.takeMode();
    if (mode == null || !mounted) return;
    ref.read(setupActionProvider.notifier).changeMode(mode);
    // In the background no frame comes to tell those who send and save it.
    ref.read(updateParamsProvider);
    ref.read(configProvider);
    _flushEdits();
  }

  Future<void> _tellMode(Mode mode) async =>
      ref.read(iosTunnelProvider)?.modeChanged(mode);

  Future<void> _keepAwake() async => ref.read(iosTunnelProvider)?.keepAwake();

  void _offerRestart(String target) {
    dialogs.showBanner(
      currentAppLocalizations.vpnConfigChangeDetected,
      level: BannerLevel.warning,
      onTap: () {
        if (!mounted || ref.read(_restartTargetProvider) != target) return;
        unawaited(globalState.safeRun(_restart));
      },
    );
  }

  Future<void> _setStyle(String mode) async =>
      ref.read(iosTunnelProvider)?.setStyle(mode);

  Future<void> _askNotifications() async =>
      ref.read(iosTunnelProvider)?.askNotifications();

  Future<void> _restart() async {
    final action = ref.read(setupActionProvider.notifier);
    if (await action.setRunning(false)) {
      await action.setRunning(true);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
