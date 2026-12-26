import 'dart:convert';

import 'package:bilisail/core/storage/app_database.dart';
import 'package:bilisail/features/settings/application/settings_controller.dart';
import 'package:bilisail/features/settings/data/sqlite_settings_repository.dart';
import 'package:bilisail/features/settings/domain/app_settings.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'video continuation defaults, legacy boundaries and explicit edits',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repository = SqliteSettingsRepository(db);
      final defaults = (await repository.load()).videoContinuation;
      expect(defaults, const VideoContinuation.defaults());
      expect(defaults.active, [
        VideoContinuationSource.part,
        VideoContinuationSource.queue,
        VideoContinuationSource.collection,
      ]);
      expect(defaults.allowLeavingQueue, isFalse);
      for (final legacy in [true, false]) {
        await db.writeSetting(
          'preferences.v1',
          jsonEncode({
            'schemaVersion': 91,
            'playbackMode': 'continuous',
            'continuousPlayback': !legacy,
            'continuousRelatedPlayback': true,
          }),
        );
        final settings = await repository.load();
        expect(settings.videoContinuation.relatedAtEndOnly, legacy);
        expect(
          settings.videoContinuation.active,
          legacy
              ? [VideoContinuationSource.related]
              : VideoContinuationSource.values,
        );
        await repository.save(settings.copyWith(autoPlay: false));
        final reloaded = await repository.load();
        expect(reloaded.videoContinuation, settings.videoContinuation);
        expect(
          reloaded
              .copyWith(playbackMode: PlaybackMode.continuous)
              .videoContinuation
              .active,
          VideoContinuationSource.values,
        );
      }
    },
  );

  test(
    'order survives disabled entries, all off, mode changes and reset',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repository = SqliteSettingsRepository(db);
      final container = ProviderContainer(
        overrides: [settingsRepositoryProvider.overrideWithValue(repository)],
      );
      addTearDown(container.dispose);
      await container.read(settingsControllerProvider.future);
      final controller = container.read(settingsControllerProvider.notifier);
      final order = VideoContinuationSource.values.reversed.toList();
      final preferences = VideoContinuation(
        order: order,
        enabled: {VideoContinuationSource.queue},
        allowLeavingQueue: true,
      );
      await controller.setVideoContinuation(preferences);
      expect((await repository.load()).playbackMode, PlaybackMode.pause);
      await controller.setPlaybackMode(PlaybackMode.continuous);
      expect((await repository.load()).videoContinuation, preferences);
      await controller.setVideoContinuation(
        preferences.withSource(VideoContinuationSource.queue, false),
      );
      await controller.setPlaybackMode(PlaybackMode.listLoop);
      await controller.setPlaybackMode(PlaybackMode.continuous);
      final allOff = (await repository.load()).videoContinuation;
      expect(allOff.order, order);
      expect(allOff.enabled, isEmpty);
      expect(allOff.allowLeavingQueue, isTrue);
      expect(
        allOff.withSource(VideoContinuationSource.queue, true),
        preferences,
      );
      await controller.resetToDefaults();
      expect(
        (await repository.load()).videoContinuation,
        const VideoContinuation.defaults(),
      );
    },
  );

  test('invalid continuation fields are repaired independently', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repository = SqliteSettingsRepository(db);
    await db.writeSetting(
      'preferences.v1',
      jsonEncode({
        'playbackMode': 'continuous',
        'continuousPlayback': true,
        'videoContinuation': {
          'order': ['queue', 'invalid', 'queue', 7],
          'enabled': ['part', 'unknown', 'queue'],
          'allowLeavingQueue': 'true',
        },
      }),
    );
    final value = (await repository.load()).videoContinuation;
    expect(value.order, [
      VideoContinuationSource.queue,
      VideoContinuationSource.part,
      VideoContinuationSource.collection,
      VideoContinuationSource.related,
    ]);
    expect(value.active, [
      VideoContinuationSource.queue,
      VideoContinuationSource.part,
    ]);
    expect(value.allowLeavingQueue, isFalse);
    for (final enabled in [
      null,
      true,
      ['unknown'],
      0,
    ]) {
      await db.writeSetting(
        'preferences.v1',
        jsonEncode({
          'videoContinuation': {'enabled': enabled, 'order': false},
        }),
      );
      expect(
        (await repository.load()).videoContinuation,
        const VideoContinuation.defaults(),
      );
    }
  });

  test(
    'an explicitly disabled legacy switch differs from a missing field',
    () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repository = SqliteSettingsRepository(db);
      for (final disabled in [true, false]) {
        await db.writeSetting(
          'preferences.v1',
          jsonEncode({
            'schemaVersion': 91,
            'playbackMode': 'continuous',
            if (disabled) 'continuousPlayback': false,
            'continuousRelatedPlayback': false,
          }),
        );
        final loaded = await repository.load();
        expect(loaded.videoContinuation.enabled.isEmpty, disabled);
        await repository.save(loaded);
        expect(
          (await repository.load()).videoContinuation,
          loaded.videoContinuation,
        );
      }
    },
  );

  test('mode defaults, copying and legacy construction are consistent', () {
    expect(AppSettings().playbackMode, PlaybackMode.pause);
    expect(const AppSettings.defaults().playbackMode, PlaybackMode.pause);
    expect(
      AppSettings(continuousPlayback: true).playbackMode,
      PlaybackMode.continuous,
    );
    expect(
      AppSettings(continuousRelatedPlayback: true).playbackMode,
      PlaybackMode.continuous,
    );
    for (final mode in PlaybackMode.values) {
      final settings = AppSettings(playbackMode: mode)
          .copyWith(theme: AppThemePreference.dark)
          .normalized();
      expect(settings.playbackMode, mode);
      expect(settings.continuousPlayback, mode == PlaybackMode.continuous);
      expect(
        const AppSettings.defaults().copyWith(playbackMode: mode).playbackMode,
        mode,
      );
    }
  });

  test(
    'legacy switches migrate independently and explicit modes take priority',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final repository = SqliteSettingsRepository(database);
      for (final continuous in [false, true]) {
        for (final related in [false, true]) {
          await database.writeSetting(
            'preferences.v1',
            jsonEncode({
              'schemaVersion': 38,
              'continuousPlayback': continuous,
              'continuousRelatedPlayback': related,
              'autoPlay': false,
            }),
          );
          final migrated = await repository.load();
          expect(
            migrated.playbackMode,
            continuous || related
                ? PlaybackMode.continuous
                : PlaybackMode.pause,
          );
          expect(migrated.continuousPlayback, continuous);
          expect(migrated.continuousRelatedPlayback, related);
          expect(migrated.autoPlay, isFalse);
          await repository.save(migrated);
          expect((await repository.load()).playbackMode, migrated.playbackMode);
        }
      }
      for (final value in [null, 'unknown', 4, true, [], 'pause', 'listLoop']) {
        await database.writeSetting(
          'preferences.v1',
          jsonEncode({
            'playbackMode': value,
            'continuousPlayback': true,
            'continuousRelatedPlayback': true,
          }),
        );
        expect(
          (await repository.load()).playbackMode,
          value == 'listLoop' ? PlaybackMode.listLoop : PlaybackMode.pause,
        );
      }
    },
  );

  test(
    'every mode persists and reset restores pause without a table migration',
    () async {
      final database = AppDatabase(NativeDatabase.memory());
      addTearDown(database.close);
      final repository = SqliteSettingsRepository(database);
      final container = ProviderContainer(
        overrides: [settingsRepositoryProvider.overrideWithValue(repository)],
      );
      addTearDown(container.dispose);
      await container.read(settingsControllerProvider.future);
      for (final mode in PlaybackMode.values) {
        await container
            .read(settingsControllerProvider.notifier)
            .setPlaybackMode(mode);
        expect((await repository.load()).playbackMode, mode);
        container.invalidate(settingsControllerProvider);
        expect(
          (await container.read(settingsControllerProvider.future))
              .playbackMode,
          mode,
        );
      }
      await container
          .read(settingsControllerProvider.notifier)
          .resetToDefaults();
      expect((await repository.load()).playbackMode, PlaybackMode.pause);
      expect(database.schemaVersion, 4);
    },
  );
}
