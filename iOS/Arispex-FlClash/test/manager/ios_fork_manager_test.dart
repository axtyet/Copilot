import 'package:fl_clash/core/tunnel/host.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/manager/ios_fork_manager.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/database.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:prism_ui/theme_data.dart' show ThemeMode;

final _up = TunnelConnected(
  (address: '', token: '', epoch: 1),
  startedAt: DateTime(2026),
  networkRevision: '',
);

void main() {
  const channel = MethodChannel('test/ios_fork');
  late List<(String, Object?)> asked;
  late String? wish;
  late bool wasAlwaysOn;
  late MitmModule module;
  late ProviderContainer container;

  Iterable<Object?> toldOf(String method) => [
    for (final (name, argument) in asked)
      if (name == method) argument,
  ];

  setUp(() {
    asked = [];
    wish = null;
    wasAlwaysOn = false;
    module = MitmModule(id: 1, name: 'm', lastUpdateTime: DateTime(2026));
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          asked.add((call.method, call.arguments));
          switch (call.method) {
            case 'takeMode':
              final taken = wish;
              wish = null;
              return taken;
            case 'takeAlwaysOn':
              final taken = wasAlwaysOn;
              wasAlwaysOn = false;
              return taken;
          }
          return null;
        });
    container = ProviderContainer(
      overrides: [
        mitmModulesProvider.overrideWithBuild((_, _) => Stream.value([module])),
      ],
    );
    globalState.container = container;
    container.listen(patchClashConfigProvider, (_, _) {});
    container.listen(onDemandSettingProvider, (_, _) {});
  });

  tearDown(() => container.dispose());

  Mode mode() => container.read(patchClashConfigProvider).mode;

  Future<void> pumpManager(WidgetTester tester) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const IosForkManager(channel: channel, child: SizedBox()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a mode a shortcut chose while the app was closed counts', (
    tester,
  ) async {
    wish = 'direct';
    await pumpManager(tester);
    expect(mode(), Mode.direct);
  });

  testWidgets('a mode a shortcut chooses while the app runs counts', (
    tester,
  ) async {
    await pumpManager(tester);
    wish = 'global';
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('mode')),
      (_) {},
    );
    await tester.pumpAndSettle();
    expect(mode(), Mode.global);
  });

  testWidgets('a mode picked in the app outdates the one of a shortcut', (
    tester,
  ) async {
    await pumpManager(tester);
    container
        .read(patchClashConfigProvider.notifier)
        .update((state) => state.copyWith(mode: Mode.global));
    await tester.pumpAndSettle();
    expect(toldOf('modeChanged'), ['global']);
  });

  testWidgets('always on of an earlier version becomes on demand', (
    tester,
  ) async {
    expect(container.read(onDemandSettingProvider).enable, isFalse);
    wasAlwaysOn = true;
    await pumpManager(tester);
    expect(container.read(onDemandSettingProvider).enable, isTrue);
  });

  testWidgets('the system pages take the theme mode', (tester) async {
    await pumpManager(tester);
    container
        .read(themeSettingProvider.notifier)
        .update((state) => state.copyWith(themeMode: ThemeMode.dark));
    await tester.pumpAndSettle();
    expect(toldOf('setStyle'), ['system', 'dark']);
  });

  group('the notification permission is asked for', () {
    Future<void> start(WidgetTester tester, {required bool mitm}) async {
      container
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith.mitm(enable: mitm));
      await pumpManager(tester);
      expect(toldOf('askNotifications'), isEmpty);
      container.read(tunnelUpProvider.notifier).value = _up;
      await tester.pumpAndSettle();
    }

    testWidgets('once a tunnel with scripts runs', (tester) async {
      module = module.copyWith(scripts: 1);
      await start(tester, mitm: true);
      expect(toldOf('askNotifications'), hasLength(1));
    });

    testWidgets('not for a module without scripts', (tester) async {
      await start(tester, mitm: true);
      expect(toldOf('askNotifications'), isEmpty);
    });

    testWidgets('not while MITM is off', (tester) async {
      module = module.copyWith(scripts: 1);
      await start(tester, mitm: false);
      expect(toldOf('askNotifications'), isEmpty);
    });
  });
}
