import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/ios/tunnel.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/manager/ios_tunnel_manager.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/providers/ios_tunnel.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/banner.dart';
import 'package:prism_ui/theme_data.dart' show ThemeMode;

import '../helpers/test_app.dart';

class _RecordingSetupAction extends SetupAction {
  final runs = <bool>[];

  @override
  Future<bool> setRunning(bool running, {bool initialize = false}) async {
    runs.add(running);
    return true;
  }
}

void main() {
  const channel = MethodChannel('test/ios_core');
  late List<String> asked;
  late List<Object?> styles;
  late String? wish;
  late List<Object?> changed;
  late MitmModule module;
  late ProviderContainer container;
  late _RecordingSetupAction action;
  late String? running;
  late String wanted;

  setUp(() {
    running = null;
    wanted = 'a';
    action = _RecordingSetupAction();
    asked = [];
    styles = [];
    wish = null;
    changed = [];
    module = MitmModule(id: 1, name: 'm', lastUpdateTime: DateTime(2026));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'alwaysOn') return true;
          if (call.method == 'setStyle') {
            styles.add(call.arguments);
            return null;
          }
          if (call.method == 'modeChanged') {
            changed.add(call.arguments);
            return null;
          }
          if (call.method == 'takeMode') {
            final taken = wish;
            wish = null;
            return taken;
          }
          asked.add(call.method);
          return null;
        });
    container = ProviderContainer(
      overrides: [
        setupActionProvider.overrideWith(() => action),
        iosTunnelRunningOptionsProvider.overrideWith((_) => running),
        iosTunnelOptionsProvider.overrideWith((_) async => wanted),
        iosTunnelProvider.overrideWithValue(IosTunnel(channel)),
        mitmModulesProvider.overrideWithBuild((_, _) => Stream.value([module])),
      ],
    );
    globalState.container = container;
  });

  tearDown(() => container.dispose());

  Future<void> pumpManager(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: HostApp(
          navigatorKey: globalState.navigatorKey,
          builder: (_, child) => BannerHost(
            stacked: false,
            topInset: 0,
            child: IosTunnelManager(child: child!),
          ),
          home: const SizedBox(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> showTip(WidgetTester tester) async {
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  Finder tip() => find.text(currentAppLocalizations.vpnConfigChangeDetected);

  testWidgets('always on is known before its page opens', (tester) async {
    await pumpManager(tester);
    expect(container.read(iosAlwaysOnProvider).value, isTrue);
  });

  testWidgets('leaving the app applies the edits that wait', (tester) async {
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    await pumpManager(tester);
    debouncer.flushAll();
    asked.clear();
    var applied = 0;
    debouncer.call(
      FunctionTag.applyProfile,
      () => applied++,
      duration: const Duration(seconds: 2),
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(applied, 1);
    expect(asked, ['keepAwake']);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(const Duration(seconds: 3));
    expect(applied, 1);
    expect(asked, ['keepAwake']);
  });

  group('a mode a shortcut chose', () {
    Mode mode() => container.read(patchClashConfigProvider).mode;

    setUp(() => container.listen(patchClashConfigProvider, (_, _) {}));

    testWidgets('while the app was closed counts as it opens', (tester) async {
      var saved = 0;
      container.listen(patchClashConfigProvider, (_, _) {
        debouncer.call(FunctionTag.savePreferences, () => saved++);
      });
      wish = 'direct';
      await pumpManager(tester);
      expect(mode(), Mode.direct);
      expect(wish, isNull);
      expect(saved, 1);
    });

    testWidgets('gives way to one picked in the app', (tester) async {
      await pumpManager(tester);
      container
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith(mode: Mode.global));
      await tester.pumpAndSettle();
      expect(changed, ['global']);
    });

    testWidgets('reaches the Core at once while the app is not in front', (
      tester,
    ) async {
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      await pumpManager(tester);
      final sent = <Mode>[];
      container.listen(updateParamsProvider, (_, _) {
        debouncer.call(FunctionTag.updateConfig, () => sent.add(mode()));
      });
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      debouncer.flushAll();
      asked.clear();

      wish = 'global';
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(const MethodCall('mode', {})),
        (_) {},
      );
      await tester.idle();
      expect(mode(), Mode.global);
      expect(sent, [Mode.global]);
      expect(asked, ['keepAwake']);
    });
  });

  testWidgets('the system pages take the theme mode', (tester) async {
    await pumpManager(tester);
    container
        .read(themeSettingProvider.notifier)
        .update((state) => state.copyWith(themeMode: ThemeMode.dark));
    await tester.pumpAndSettle();
    expect(styles, ['system', 'dark']);
  });

  testWidgets('a changed option offers a restart that runs once', (
    tester,
  ) async {
    await pumpManager(tester);
    wanted = 'b';
    container.invalidate(iosTunnelOptionsProvider);
    await tester.pumpAndSettle();
    expect(tip(), findsNothing);

    running = 'b';
    container.invalidate(iosTunnelRunningOptionsProvider);
    await tester.pumpAndSettle();
    expect(tip(), findsNothing);

    wanted = 'c';
    container.invalidate(iosTunnelOptionsProvider);
    await showTip(tester);
    expect(tip(), findsOneWidget);

    await tester.tap(tip());
    await tester.pumpAndSettle();
    expect(action.runs, [false, true]);
  });

  testWidgets('an option put back leaves the tip nothing to do', (
    tester,
  ) async {
    running = 'a';
    container.invalidate(iosTunnelRunningOptionsProvider);
    await pumpManager(tester);
    wanted = 'b';
    container.invalidate(iosTunnelOptionsProvider);
    await showTip(tester);
    expect(tip(), findsOneWidget);

    wanted = 'a';
    container.invalidate(iosTunnelOptionsProvider);
    await tester.pump();
    await tester.pump();
    await tester.tap(tip());
    await tester.pumpAndSettle();
    expect(action.runs, isEmpty);
  });

  group('the notification permission is asked for', () {
    void turnOnMitm() {
      container.listen(patchClashConfigProvider, (_, _) {});
      container
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith.mitm(enable: true));
    }

    Future<void> startTunnel(WidgetTester tester) async {
      running = 'a';
      container.invalidate(iosTunnelRunningOptionsProvider);
      await showTip(tester);
    }

    testWidgets('once a tunnel with scripts runs', (tester) async {
      module = module.copyWith(scripts: 1);
      turnOnMitm();
      await pumpManager(tester);
      expect(asked, isEmpty);

      await startTunnel(tester);
      expect(asked, ['askNotifications']);
    });

    testWidgets('not for a module without scripts', (tester) async {
      turnOnMitm();
      await pumpManager(tester);
      await startTunnel(tester);
      expect(asked, isEmpty);
    });

    testWidgets('not while MITM is off', (tester) async {
      module = module.copyWith(scripts: 1);
      await pumpManager(tester);
      await startTunnel(tester);
      expect(asked, isEmpty);
    });
  });
}
