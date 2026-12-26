import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/host_scaffold.dart';
import '../helpers/test_app.dart';

const _codec = StandardMethodCodec();
const _pageSize = Size(400, 800);

class _SystemBar {
  _SystemBar(this.tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform_views, (
      call,
    ) async {
      if (call.method != 'create') return null;
      final arguments = call.arguments as Map<Object?, Object?>;
      final params = arguments['params']! as Uint8List;
      created =
          const StandardMessageCodec().decodeMessage(
                ByteData.sublistView(params),
              )!
              as Map<Object?, Object?>;
      channel = MethodChannel('${arguments['viewType']}_${arguments['id']}');
      messenger.setMockMethodCallHandler(channel, (call) async {
        updates.add(call.arguments as Map<Object?, Object?>);
        return null;
      });
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.platform_views, null);
      messenger.setMockMethodCallHandler(channel, null);
    });
  }

  final WidgetTester tester;
  late Map<Object?, Object?> created;
  late MethodChannel channel;
  final updates = <Map<Object?, Object?>>[];

  List<Object?> get titles => _titlesOf(created);

  Future<void> tap(int index) =>
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        _codec.encodeMethodCall(MethodCall('select', index)),
        (_) {},
      );
}

List<Object?> _titlesOf(Map<Object?, Object?> state) => [
  for (final item in state['items']! as List<Object?>)
    (item! as Map<Object?, Object?>)['title'],
];

Future<void> _pump(
  WidgetTester tester, {
  bool native = true,
  EdgeInsets strip = EdgeInsets.zero,
  List<String> labels = const ['Home', 'Tools'],
  int selected = 0,
  ValueChanged<int>? onSelected,
}) async {
  tester.view.physicalSize = _pageSize;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    TestApp(
      child: HostScaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: AppNavigationDock(
            native: native,
            strip: strip,
            destinations: [
              for (final label in labels)
                NavigationDockDestination(glyph: AppGlyphs.tools, label: label),
            ],
            selectedIndex: selected,
            onSelected: onSelected ?? (_) {},
          ),
        ),
      ),
    ),
  );
  // Encoding the icons leaves the test's fake clock.
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 200)),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('off iOS the app draws its own dock', (tester) async {
    await _pump(tester, native: false);

    expect(find.byType(NavigationDock), findsOneWidget);
    expect(find.byType(UiKitView), findsNothing);
  });

  testWidgets('the system bar gets the destinations and reports taps', (
    tester,
  ) async {
    final bar = _SystemBar(tester);
    final taps = <int>[];
    await _pump(tester, selected: 1, onSelected: taps.add);

    expect(bar.titles, ['Home', 'Tools']);
    expect(bar.created['selected'], 1);
    final item = (bar.created['items']! as List<Object?>).first;
    expect((item! as Map<Object?, Object?>)['icon'], isA<Uint8List>());

    await bar.tap(0);
    expect(taps, [0]);
  });

  testWidgets('only a change is sent to the bar', (tester) async {
    final bar = _SystemBar(tester);
    await _pump(tester);
    await _pump(tester);
    expect(bar.updates, isEmpty);

    await _pump(tester, selected: 1);
    expect(bar.updates.single['selected'], 1);
    expect(bar.updates.single, isNot(contains('items')));

    await _pump(tester, labels: ['Home', 'Logs', 'Tools'], selected: 2);
    expect(_titlesOf(bar.updates.last), ['Home', 'Logs', 'Tools']);
    expect(bar.updates.last['selected'], 2);
  });

  testWidgets('the bar stands at the foot, or in the strip left beside', (
    tester,
  ) async {
    _SystemBar(tester);
    await _pump(tester);
    final foot = tester.getRect(find.byType(UiKitView));
    expect((foot.left, foot.right, foot.bottom), (0, 400, 800));
    expect(foot.height, lessThan(200));

    await _pump(tester, strip: const EdgeInsets.only(right: 84));
    expect(
      tester.getRect(find.byType(UiKitView)),
      const Rect.fromLTRB(316, 0, 400, 800),
    );

    await _pump(tester, strip: const EdgeInsets.only(left: 84));
    expect(
      tester.getRect(find.byType(UiKitView)),
      const Rect.fromLTRB(0, 0, 84, 800),
    );
  });

  test('the system bar has glass from iOS 26 on', () {
    const glass = AppNavigationDock.hasGlassBar;
    expect(glass('Version 16.0 (Build 20A360)'), isFalse);
    expect(glass('版本18.6（版号22G86）'), isFalse);
    expect(glass('Version 26.0 (Build 23A341)'), isTrue);
    expect(glass('版本27.2（版号24B8117）'), isTrue);
  });

  testWidgets('only a side the system pads alone is a strip', (tester) async {
    Future<EdgeInsets> stripOf(EdgeInsets padding, {bool native = true}) async {
      late EdgeInsets strip;
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(padding: padding),
          child: Builder(
            builder: (context) {
              strip = AppNavigationDock.stripOf(context, native: native);
              return const SizedBox();
            },
          ),
        ),
      );
      return strip;
    }

    const duo = EdgeInsets.only(right: 84, bottom: 34);
    expect(await stripOf(duo), const EdgeInsets.only(right: 84));
    expect(await stripOf(duo, native: false), EdgeInsets.zero);
    const landscape = EdgeInsets.symmetric(horizontal: 59);
    expect(await stripOf(landscape), EdgeInsets.zero);
  });

  testWidgets('the bar replaces the sidebar on an open iPhone Duo only', (
    tester,
  ) async {
    Future<bool> replaces(
      Size size, {
      EdgeInsets padding = EdgeInsets.zero,
      bool native = true,
    }) async {
      tester.view.devicePixelRatio = 1;
      tester.view.display.devicePixelRatio = 1;
      tester.view.display.size = size;
      addTearDown(tester.view.reset);
      addTearDown(tester.view.display.reset);
      late bool replaces;
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(size: size, padding: padding),
          child: Builder(
            builder: (context) {
              replaces = AppNavigationDock.replacesSidebar(
                context,
                native: native,
              );
              return const SizedBox();
            },
          ),
        ),
      );
      return replaces;
    }

    const duoAcross = Size(951, 669);
    const strip = EdgeInsets.only(right: 84);
    expect(await replaces(duoAcross, padding: strip), isTrue);
    expect(await replaces(duoAcross.flipped), isTrue);
    expect(await replaces(duoAcross.flipped, native: false), isFalse);

    const landscape = EdgeInsets.symmetric(horizontal: 59);
    expect(await replaces(const Size(852, 393), padding: landscape), isFalse);
    expect(await replaces(const Size(744, 1133)), isFalse);
  });
}
