import 'package:fl_clash/core/ios/tunnel.dart';
import 'package:fl_clash/providers/ios_tunnel.dart';
import 'package:fl_clash/views/config/ios_always_on.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

void main() {
  const channel = MethodChannel('test/ios_core');
  late List<Object?> saved;
  PlatformException? refusal;

  Future<ProviderContainer> pumpItem(WidgetTester tester) async {
    saved = [];
    refusal = null;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'alwaysOn') return false;
      if (refusal case final error?) throw error;
      saved.add(call.arguments);
      return null;
    });
    final container = ProviderContainer(
      overrides: [iosTunnelProvider.overrideWithValue(IosTunnel(channel))],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(child: IosAlwaysOnItem()),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  testWidgets('a tap saves the switch', (tester) async {
    final container = await pumpItem(tester);
    expect(container.read(iosAlwaysOnProvider).value, isFalse);

    await tester.tap(find.byType(IosAlwaysOnItem));
    await tester.pumpAndSettle();

    expect(saved, [true]);
    expect(container.read(iosAlwaysOnProvider).value, isTrue);
  });

  testWidgets('a switch the system refuses stays as it was', (tester) async {
    final container = await pumpItem(tester);
    refusal = PlatformException(code: 'ios_core', message: 'permission denied');

    await tester.tap(find.byType(IosAlwaysOnItem));
    await tester.pump(const Duration(seconds: 10));

    expect(container.read(iosAlwaysOnProvider).value, isFalse);
  });
}
