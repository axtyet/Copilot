import 'package:bilisail/domain/video_continuation.dart';
import 'package:bilisail/shared/ui/video_continuation_setting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../support/material_tooltip_finder.dart';
import '../../support/television_test_host.dart';

void main() {
  Future<void> show(
    WidgetTester tester,
    ValueChanged<VideoContinuation> save, {
    bool tv = false,
    double scale = 1,
  }) async {
    await tester.pumpWidget(
      withTelevisionScope(
        MaterialApp(
          builder: (context, child) => MediaQuery.withClampedTextScaling(
            minScaleFactor: scale,
            maxScaleFactor: scale,
            child: child!,
          ),
          home: Scaffold(
            body: VideoContinuationSetting(
              value: const VideoContinuation.defaults(),
              onChanged: save,
            ),
          ),
        ),
        enabled: tv,
      ),
    );
    await tester.tap(find.text('连续播放顺序'));
    await tester.pumpAndSettle();
  }

  testWidgets('reorder, switches and queue boundary are committed together', (
    tester,
  ) async {
    final changes = <VideoContinuation>[];
    await show(tester, changes.add);
    await tester.tap(findMaterialTooltip('上移视频列表'));
    await tester.pumpAndSettle();
    expect(find.text('列表下一条'), findsNWidgets(2));
    await tester.tap(find.byKey(const ValueKey('continuation-collection')));
    await tester.pumpAndSettle();
    expect(find.text('合集下一条'), findsNothing);
    final allow = find.text('允许跳出播放列表');
    await tester.ensureVisible(allow);
    await tester.pumpAndSettle();
    await tester.tap(allow);
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    final saved = changes.single;
    expect(saved.active, [
      VideoContinuationSource.queue,
      VideoContinuationSource.part,
    ]);
    expect(saved.allowLeavingQueue, isTrue);
    expect(saved.order[2], VideoContinuationSource.collection);
  });

  testWidgets('dragging a source reorders it, cancelling discards edits', (
    tester,
  ) async {
    final changes = <VideoContinuation>[];
    await show(tester, changes.add);
    final first = find.byIcon(Icons.drag_handle).first;
    final third = find.byIcon(Icons.drag_handle).at(2);
    final start = tester.getCenter(first);
    final end = tester.getCenter(third);
    await tester.timedDragFrom(
      start,
      end - start,
      const Duration(milliseconds: 480),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('视频列表')).dy,
      lessThan(tester.getTopLeft(find.text('分 P')).dy),
    );
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
  });

  testWidgets('TV can toggle the first source with the remote', (tester) async {
    final changes = <VideoContinuation>[];
    await show(tester, changes.add, tv: true);
    await pressRemote(tester, LogicalKeyboardKey.select);
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(
      changes.single.enabled,
      isNot(contains(VideoContinuationSource.part)),
    );
  });

  testWidgets(
    'narrow large text scrolls to all choices without clipping actions',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 560);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final changes = <VideoContinuation>[];
      await show(tester, changes.add, scale: 2);
      for (final source in const VideoContinuation.defaults().active) {
        final toggle = find.byKey(ValueKey('continuation-${source.name}'));
        await tester.ensureVisible(toggle);
        await tester.pumpAndSettle();
        await tester.tap(toggle);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(changes.single.enabled, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );
}
