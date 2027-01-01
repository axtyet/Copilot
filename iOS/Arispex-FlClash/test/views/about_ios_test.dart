import 'package:fl_clash/common/app_localizations.dart';
import 'package:fl_clash/common/system.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/about.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../helpers/test_app.dart';

void main() {
  setUpAll(() {
    globalState.packageInfo = PackageInfo(
      appName: 'SwiftFlClash',
      packageName: 'test',
      version: '1.2.3',
      buildNumber: '1',
    );
  });

  Future<void> pumpAbout(WidgetTester tester, {required bool isIOS}) async {
    tester.view.physicalSize = const Size(1400, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          hostFeaturesProvider.overrideWithValue(
            HostFeature.of(isIOS ? HostKind.tunnelExtension : HostKind.desktop),
          ),
        ],
        child: TestApp(child: AboutView(isIOS: isIOS)),
      ),
    );
    await tester.pump();
  }

  testWidgets('on iOS the page is the fork and offers no update', (
    tester,
  ) async {
    await pumpAbout(tester, isIOS: true);

    expect(find.text('SwiftFlClash'), findsOneWidget);
    expect(find.byType(SvgPicture), findsOneWidget);
    expect(find.text('github.com/Arispex/FlClash'), findsOneWidget);
    expect(find.text('github.com/concord-net/FlClash'), findsOneWidget);
    expect(find.text('t.me/SwiftFlClashCommunity'), findsOneWidget);
    expect(find.text('t.me/FlClash'), findsNothing);
    expect(find.text(currentAppLocalizations.checkUpdate), findsNothing);
    expect(find.text(currentAppLocalizations.autoCheckUpdate), findsNothing);
    expect(find.text(currentAppLocalizations.updateChannel), findsNothing);
    expect(find.text(currentAppLocalizations.otherContributors), findsNothing);
  });

  testWidgets('elsewhere the page stays upstream and offers updates', (
    tester,
  ) async {
    await pumpAbout(tester, isIOS: false);

    expect(find.text('FlClash'), findsOneWidget);
    expect(find.byType(SvgPicture), findsNothing);
    expect(find.text('github.com/Arispex/FlClash'), findsNothing);
    expect(find.text('t.me/FlClash'), findsOneWidget);
    expect(find.text(currentAppLocalizations.checkUpdate), findsOneWidget);
    expect(find.text(currentAppLocalizations.autoCheckUpdate), findsOneWidget);
    expect(
      find.text(currentAppLocalizations.otherContributors),
      findsOneWidget,
    );
  });
}
