import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/core.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../helpers/core_mocks.dart';

class _MockIosCore extends Mock implements IosCore {}

class _Setup extends SetupAction {
  Future<int?> restored({required bool autoRun}) => restoreService(autoRun);
}

void main() {
  _Setup setupOn(CoreController core) {
    final container = ProviderContainer(
      overrides: [
        coreHandlerProvider.overrideWithValue(core),
        setupActionProvider.overrideWith(_Setup.new),
      ],
    );
    addTearDown(container.dispose);
    return container.read(setupActionProvider.notifier) as _Setup;
  }

  test('iOS keeps a run in progress and ignores auto run', () async {
    final ios = _MockIosCore();
    final setup = setupOn(CoreController.scoped(ios));

    when(ios.runningSince).thenAnswer((_) async => null);
    expect(await setup.restored(autoRun: true), isNull);

    final start = DateTime.fromMillisecondsSinceEpoch(1000);
    when(ios.runningSince).thenAnswer((_) async => start);
    expect(await setup.restored(autoRun: false), 1000);
  });

  test('elsewhere auto run asks for a run', () async {
    final setup = setupOn(coreMocks().controller);

    expect(await setup.restored(autoRun: true), 0);
    expect(await setup.restored(autoRun: false), isNull);
  });
}
