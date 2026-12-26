// GENERATED CODE - DO NOT MODIFY BY HAND

part of '../tab_bar.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// Whether the system's tab bar holds the navigation in the wide layout too: it
/// then replaces the sidebar and keeps the mobile destinations.

@ProviderFor(TabBarOnly)
final tabBarOnlyProvider = TabBarOnlyProvider._();

/// Whether the system's tab bar holds the navigation in the wide layout too: it
/// then replaces the sidebar and keeps the mobile destinations.
final class TabBarOnlyProvider extends $NotifierProvider<TabBarOnly, bool> {
  /// Whether the system's tab bar holds the navigation in the wide layout too: it
  /// then replaces the sidebar and keeps the mobile destinations.
  TabBarOnlyProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'tabBarOnlyProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$tabBarOnlyHash();

  @$internal
  @override
  TabBarOnly create() => TabBarOnly();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(bool value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<bool>(value),
    );
  }
}

String _$tabBarOnlyHash() => r'bf054eb7937fa77f1fe99e1099e94a2c3b58021f';

/// Whether the system's tab bar holds the navigation in the wide layout too: it
/// then replaces the sidebar and keeps the mobile destinations.

abstract class _$TabBarOnly extends $Notifier<bool> {
  bool build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<bool, bool>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<bool, bool>,
              bool,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
