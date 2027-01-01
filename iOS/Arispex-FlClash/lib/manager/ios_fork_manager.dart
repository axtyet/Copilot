import 'dart:async';

import 'package:fl_clash/common/ios_fork.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether the running tunnel has scripts, which may post notifications.
final _scriptsRunProvider = Provider.autoDispose<bool>((ref) {
  if (!ref.watch(tunnelUpProvider.select((up) => up != null)) ||
      !ref.watch(
        patchClashConfigProvider.select((state) => state.mitm.enable),
      )) {
    return false;
  }
  final modules = ref.watch(mitmModulesProvider).value ?? const [];
  return modules.any((module) => module.enabled && module.scripts > 0);
});

/// Joins what the iOS fork adds natively to the app's state.
class IosForkManager extends ConsumerStatefulWidget {
  final MethodChannel channel;
  final Widget child;

  const IosForkManager({
    super.key,
    this.channel = IosFork.channel,
    required this.child,
  });

  @override
  ConsumerState<IosForkManager> createState() => _IosForkManagerState();
}

class _IosForkManagerState extends ConsumerState<IosForkManager> {
  late final _fork = IosFork(widget.channel);

  @override
  void initState() {
    super.initState();
    _fork.modes.listen((_) => _run(_takeMode));
    ref.listenManual(
      patchClashConfigProvider.select((state) => state.mode),
      (_, mode) => _run(() => _fork.modeChanged(mode)),
    );
    ref.listenManual(
      themeSettingProvider.select((state) => state.themeMode.name),
      (_, mode) => _run(() => _fork.setStyle(mode)),
      fireImmediately: true,
    );
    ref.listenManual(_scriptsRunProvider, (_, run) {
      if (run) {
        _run(_fork.askNotifications);
      }
    }, fireImmediately: true);
    // Either changes settings, which a build must not.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _run(_takeMode);
      _run(_takeAlwaysOn);
    });
  }

  @override
  void dispose() {
    _fork.dispose();
    super.dispose();
  }

  void _run(Future<void> Function() work) {
    if (mounted) {
      unawaited(globalState.safeRun(work));
    }
  }

  Future<void> _takeMode() async {
    final mode = await _fork.takeMode();
    if (mode != null && mounted) {
      ref.read(commonActionProvider.notifier).changeMode(mode);
    }
  }

  Future<void> _takeAlwaysOn() async {
    if (await _fork.takeAlwaysOn() && mounted) {
      ref
          .read(onDemandSettingProvider.notifier)
          .update((state) => state.copyWith(enable: true));
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
