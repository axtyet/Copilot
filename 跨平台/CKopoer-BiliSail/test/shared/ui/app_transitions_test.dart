import 'package:bilisail/core/presentation/history_back_region.dart';
import 'package:bilisail/core/presentation/television_focus_outline.dart';
import 'package:bilisail/core/presentation/workspace_activity.dart';
import 'package:bilisail/shared/ui/app_transitions.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/input_test_app.dart';

void main() {
  testWidgets(
    'TV focus moves immediately and rapid presses cancel the decorative tint',
    (tester) async {
      final first = FocusNode(), second = FocusNode();
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      Future<void> show(bool animate) => tester.pumpWidget(
        _frame(
          TelevisionFocusOutline(
            enabled: true,
            animate: animate,
            child: Row(
              children: [
                Focus(
                  focusNode: first,
                  child: const SizedBox.square(dimension: 60),
                ),
                Focus(
                  focusNode: second,
                  child: const SizedBox.square(dimension: 60),
                ),
              ],
            ),
          ),
        ),
      );
      await show(true);
      first.requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(first.hasPrimaryFocus, isTrue);
      expect(tester.hasRunningAnimations, isTrue);
      second.requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(second.hasPrimaryFocus, isTrue);
      expect(tester.hasRunningAnimations, isFalse);
      await tester.pump(const Duration(milliseconds: 200));
      first.requestFocus();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      expect(tester.hasRunningAnimations, isTrue);
      await show(false);
      expect(first.hasPrimaryFocus, isTrue);
      expect(tester.hasRunningAnimations, isFalse);
    },
  );

  testWidgets(
    'deferred headings animate only once per navigation, never during measurement',
    (tester) async {
      final arrival = PageArrival(ContentMotion.heading);
      final title = find.text('video title');
      Future<void> show(
        PageArrival? event, {
        bool hidden = false,
        bool available = true,
        String? stop,
      }) => tester.pumpWidget(
        _frame(
          PageArrivalScope(
            arrival: event,
            child: TickerMode(
              enabled: !hidden,
              child: available
                  ? const ContentTransition.arrival(child: Text('video title'))
                  : const SizedBox(),
            ),
          ),
          stop: stop,
        ),
      );
      await show(null);
      expect(tester.getTopLeft(title), Offset.zero);
      await show(arrival, available: false);
      await show(arrival, hidden: true);
      expect(tester.getTopLeft(title), Offset.zero);
      await show(arrival, available: false);
      await show(arrival);
      expect(tester.getTopLeft(title).dy, 4);
      await tester.pump(const Duration(milliseconds: 60));
      expect(tester.getTopLeft(title).dy, inExclusiveRange(0, 4));
      await show(arrival, available: false);
      await show(arrival);
      expect(tester.getTopLeft(title), Offset.zero);
      await show(PageArrival(ContentMotion.returning));
      expect(tester.getTopLeft(title).dx, -8);
      await show(PageArrival(ContentMotion.heading), stop: 'off');
      expect(tester.getTopLeft(title), Offset.zero);
      expect(tester.hasRunningAnimations, isFalse);
    },
  );

  testWidgets('disclosure rotation reverses in place and snaps when disabled', (
    tester,
  ) async {
    Future<void> show(bool expanded, {String? stop}) => tester.pumpWidget(
      _frame(DisclosureIcon(expanded: expanded), stop: stop),
    );
    await show(false);
    await show(true);
    await tester.pump(const Duration(milliseconds: 65));
    final turn = tester
        .widget<Transform>(find.byType(Transform))
        .transform
        .entry(0, 0);
    expect(turn.abs(), lessThan(1));
    await show(false);
    expect(
      tester.widget<Transform>(find.byType(Transform)).transform.entry(0, 0),
      closeTo(-turn, .001),
    );
    await show(true, stop: 'off');
    expect(find.byIcon(Icons.expand_less), findsOneWidget);
    expect(find.byType(Transform), findsNothing);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets(
    'only a new identity moves, without rebuilding the body each tick',
    (tester) async {
      var builds = 0;
      final body = Builder(
        builder: (_) {
          builds++;
          return const SizedBox.expand(key: ValueKey('body'));
        },
      );
      Future<void> show(int id) => tester.pumpWidget(
        _frame(
          ContentTransition(
            identity: id,
            motion: ContentMotion.forward,
            child: body,
          ),
        ),
      );
      final target = find.byKey(const ValueKey('body'));
      double x() => tester.getTopLeft(target).dx;
      await show(1);
      expect(x(), 0);
      await show(2);
      expect(x(), 16);
      await tester.pump(const Duration(milliseconds: 60));
      final middle = x();
      expect(middle, inExclusiveRange(0, 16));
      await show(2);
      expect(x(), middle);
      await tester.pumpAndSettle();
      expect(x(), 0);
      expect(builds, 1);
    },
  );

  for (final reason in ['off', 'reduce', 'disable', 'hidden', 'resize']) {
    testWidgets(
      '$reason stops active transitions and releases closing content',
      (tester) async {
        Future<void> show(int id, {bool stop = false}) => tester.pumpWidget(
          _frame(
            Column(
              children: [
                ContentTransition(
                  identity: id,
                  motion: ContentMotion.forward,
                  child: Text('item $id'),
                ),
                AppReveal(child: id == 1 ? const Text('panel') : null),
              ],
            ),
            stop: stop ? reason : null,
          ),
        );
        await show(1);
        await show(2);
        await tester.pump(const Duration(milliseconds: 40));
        expect(find.text('item 1'), findsNothing);
        expect(find.text('panel'), findsOneWidget);
        expect(tester.getCenter(find.text('item 2')).dx, greaterThan(400));
        await show(2, stop: true);
        expect(find.text('panel'), findsNothing);
        expect(tester.getCenter(find.text('item 2')).dx, 400);
        expect(tester.hasRunningAnimations, isFalse);
        if (reason != 'resize') {
          await show(3, stop: true);
          expect(tester.getCenter(find.text('item 3')).dx, 400);
          expect(tester.hasRunningAnimations, isFalse);
        }
      },
    );
  }

  testWidgets(
    'reversing a reveal keeps one child and blocks taps during exit',
    (tester) async {
      var taps = 0;
      final button = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => taps++,
        child: const SizedBox.square(dimension: 100),
      );
      Future<void> show(bool visible) => tester.pumpWidget(
        _frame(
          Stack(
            children: [
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => taps++,
                child: const SizedBox.expand(),
              ),
              AppReveal(child: visible ? button : null),
            ],
          ),
        ),
      );
      double height() => tester.getSize(find.byType(AppReveal)).height;
      await show(false);
      await show(true);
      await tester.pump(const Duration(milliseconds: 60));
      final opening = height();
      final element = tester.element(find.byWidget(button));
      final tap =
          tester.getRect(find.byWidget(button)).topCenter + const Offset(0, 5);
      await show(false);
      expect(height(), opening);
      expect(WorkspaceActivity.isActive(element), isFalse);
      await tester.tapAt(tap);
      expect(taps, 0);
      await tester.pump(const Duration(milliseconds: 20));
      final closing = height();
      expect(closing, inExclusiveRange(0, opening));
      await show(true);
      expect(height(), closing);
      await tester.pumpAndSettle();
      expect(height(), 100);
      expect(tester.element(find.byWidget(button)), same(element));
      await tester.tapAt(tap);
      expect(taps, 1);
      await show(false);
      await tester.pumpAndSettle();
      expect(find.byWidget(button), findsNothing);
    },
  );

  testWidgets('an iOS local back gesture does not start a second animation', (
    tester,
  ) async {
    final detail = ValueNotifier(true);
    addTearDown(detail.dispose);
    await tester.pumpWidget(
      InputTestApp(
        theme: ThemeData(platform: TargetPlatform.iOS),
        home: HistoryBackRegion(
          enabled: true,
          identity: 'thread',
          onBack: () => detail.value = false,
          child: ValueListenableBuilder(
            valueListenable: detail,
            builder: (_, value, _) => ContentTransition(
              identity: value,
              motion: ContentMotion.back,
              child: Text(value ? 'detail' : 'list'),
            ),
          ),
        ),
      ),
    );
    final swipe = await tester.startGesture(const Offset(5, 200));
    await swipe.moveBy(const Offset(400, 0));
    await tester.pump();
    expect(tester.getTopLeft(find.text('detail')).dx, greaterThan(0));
    await swipe.up();
    await tester.pump();
    expect(tester.getTopLeft(find.text('list')).dx, 0);
  });
}

Widget _frame(Widget child, {String? stop}) => MediaQuery(
  data: MediaQueryData(
    size: Size(stop == 'resize' ? 810 : 800, 600),
    disableAnimations: stop == 'disable',
    reduceMotion: stop == 'reduce',
  ),
  child: Directionality(
    textDirection: TextDirection.ltr,
    child: WorkspaceActivity(
      active: stop != 'hidden',
      child: AppTransitionScope(enabled: stop != 'off', child: child),
    ),
  ),
);
