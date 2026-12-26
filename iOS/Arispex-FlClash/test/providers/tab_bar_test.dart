import 'package:fl_clash/common/app_ports.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/views/navigation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/test_profiles.dart';

void main() {
  test('a system tab bar beside a wide page holds the mobile items', () {
    navigationPort = navigation;
    addTearDown(() => navigationPort = null);
    final container = ProviderContainer(
      overrides: [profilesProvider.overrideWith(TestProfiles.new)],
    );
    addTearDown(container.dispose);
    container.read(viewSizeProvider.notifier).value = const Size(951, 669);
    List<PageLabel> labels(List<NavigationItem> items) => [
      for (final item in items) item.label,
    ];
    List<PageLabel> bar() =>
        labels(container.read(currentNavigationItemsStateProvider).value);
    List<PageLabel> tools() =>
        labels(container.read(moreToolsSelectorStateProvider).navigationItems);
    expect(bar(), contains(PageLabel.requests));
    expect(tools(), isNot(contains(PageLabel.requests)));

    container.read(tabBarOnlyProvider.notifier).value = true;

    expect(bar(), isNot(contains(PageLabel.requests)));
    expect(tools(), contains(PageLabel.requests));
    expect(container.read(isMobileViewProvider), isFalse);
  });
}
