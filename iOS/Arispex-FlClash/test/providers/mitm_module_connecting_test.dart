import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/mitm.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';

import '../helpers/app_paths.dart';
import '../helpers/core_mocks.dart';
import '../helpers/module_reads.dart';
import '../helpers/test_database_providers.dart';

void main() {
  test('a module is read once the Core is connected, not before', () async {
    final home = await Directory.systemTemp.createTemp('mitm_connecting');
    addTearDown(() => home.delete(recursive: true));
    await useAppPaths(home);
    final module = MitmModule(
      id: 1,
      name: 'Sample',
      lastUpdateTime: DateTime(2026),
    );
    await File(
      join(await appPath.mitmModulesDirPath, module.fileName),
    ).create(recursive: true);

    final mocks = coreMocks();
    var initialized = false;
    var reads = 0;
    stubModuleReads(mocks.api, (_, _) {
      reads++;
      if (!initialized) {
        throw const CoreMethodException(
          code: 'internal',
          message: 'not initialized',
        );
      }
      return moduleRead();
    });
    final container = ProviderContainer(
      overrides: [
        coreHandlerProvider.overrideWithValue(mocks.controller),
        mitmModulesProvider.overrideWith(() => TestMitmModules([module])),
      ],
    );
    addTearDown(container.dispose);
    final content = mitmModuleContentProvider(module.id);
    final errors = <Object>[];
    container.listen(content, (_, next) {
      if (next.error case final error?) errors.add(error);
    });
    final status = container.read(coreStatusProvider.notifier);

    status.value = CoreStatus.connecting;
    await container.read(mitmModulesProvider.future);
    final waiting = container.read(content.future);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(reads, 0);

    initialized = true;
    status.value = CoreStatus.connected;
    expect(await waiting, isNotNull);
    expect(reads, 1);
    expect(errors, isEmpty);

    status.value = CoreStatus.connecting;
    expect(container.read(content).value, isNotNull);
    status.value = CoreStatus.connected;
    expect(await container.read(content.future), isNotNull);
    expect(reads, 2);
    expect(errors, isEmpty);
  });
}
