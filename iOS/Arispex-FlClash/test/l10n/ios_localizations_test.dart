import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/ios_localizations.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:flutter_test/flutter_test.dart';

/// Names the app in text iOS never shows, or names FlClash on another device.
const _keptKeys = {
  'cliPackaged',
  'coreBlockedByPolicyTip',
  'coreBlockedBySmartAppControlTip',
  'helperCorruptTip',
  'hostStopped',
  'mcpKeepsOn',
  'mcpNote',
  'mitmInstallSystemCaTip',
  'mitmOldSystemCertificateLeftTip',
  'mitmRemoveSystemCertificateTip',
  'portableCopying',
  'portableInUse',
  'portableNotCopied',
  'portableNotWritable',
  'portableTunUnavailable',
  'sendFromPhonePageTitle',
  'shareQrcodeTip',
  'systemProxyOffDesc',
  'systemProxyOnDesc',
  'tunHelperMissingDesc',
  'tunOffDesc',
  'tunOnDesc',
  'updateInstallPermissionDesc',
  'updateRestartTip',
};

final _renamed = <String, String Function(AppLocalizations)>{
  'captureTurnOnTip': (l) => l.captureTurnOnTip,
  'disclaimerDesc': (l) => l.disclaimerDesc,
  'initFailedTip': (l) => l.initFailedTip,
  'mcpNoteTunnel': (l) => l.mcpNoteTunnel,
  'mitmClientSourceRisk': (l) => l.mitmClientSourceRisk('192.0.2.1'),
  'mitmDecryptHostTip': (l) => l.mitmDecryptHostTip('example.com'),
  'mitmEnableTip': (l) => l.mitmEnableTip,
  'mitmNoCertificateTip': (l) => l.mitmNoCertificateTip,
  'mitmSkipAppOnly': (l) => l.mitmSkipAppOnly,
  'mitmSkipDeviceRule': (l) => l.mitmSkipDeviceRule,
  'mitmSkipManagedCa': (l) => l.mitmSkipManagedCa,
  'mitmSkipReflect': (l) => l.mitmSkipReflect,
  'settingsNotCleared': (l) => l.settingsNotCleared('no'),
  'tailnetStartHint': (l) => l.tailnetStartHint,
  'tailnetSuspendedDesc': (l) => l.tailnetSuspendedDesc,
};

void main() {
  test(
    'every text that names FlClash is renamed on iOS or kept on purpose',
    () {
      final named = <String>{
        for (final locale in AppLocalizations.supportedLocales)
          for (final MapEntry(:key, :value)
              in (jsonDecode(
                        File(
                          'arb/intl_${locale.languageCode}.arb',
                        ).readAsStringSync(),
                      )
                      as Map<String, dynamic>)
                  .entries)
            if (value is String && value.contains('FlClash')) key,
      };
      expect(named, {..._renamed.keys, ..._keptKeys});
    },
  );

  test('the system offers and asks in every language the app has', () {
    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    final declared = RegExp(
      r'<key>CFBundleLocalizations</key>\s*<array>(.*?)</array>',
      dotAll: true,
    ).firstMatch(plist);
    final languages = [
      for (final match in RegExp(
        '<string>(.*?)</string>',
      ).allMatches(declared!.group(1)!))
        match.group(1)!,
    ];

    expect(
      [for (final language in languages) language.split('-').first],
      [
        for (final locale in AppLocalizations.supportedLocales)
          locale.languageCode,
      ],
    );

    final catalog = jsonDecode(
      File('ios/Fork/InfoPlist.xcstrings').readAsStringSync(),
    );
    final asked = {
      for (final MapEntry(:key, :value) in (catalog['strings'] as Map).entries)
        key: (value['localizations'] as Map).keys.toSet(),
    };
    expect(asked, {
      for (final match in RegExp(
        '<key>(NS.*?UsageDescription)</key>',
      ).allMatches(plist))
        match.group(1): languages.toSet(),
    });

    for (final path in const [
      'ios/Fork/Localizable.xcstrings',
      'ios/Fork/VPNSwitch.xcstrings',
    ]) {
      final strings = jsonDecode(File(path).readAsStringSync())['strings'];
      for (final MapEntry(:key, :value) in (strings as Map).entries) {
        expect(
          (value['localizations'] as Map).keys.toSet(),
          languages.toSet(),
          reason: '$path: $key',
        );
      }
    }

    Set<String> phrases(String language) => {
      for (final match
          in RegExp('^"(.*?)" = ".+";\$', multiLine: true).allMatches(
            File(
              'ios/Fork/$language.lproj/AppShortcuts.strings',
            ).readAsStringSync(),
          ))
        match.group(1)!,
    };
    expect(phrases('en'), isNotEmpty);
    for (final language in languages) {
      expect(phrases(language), phrases('en'), reason: language);
    }
  });

  for (final locale in AppLocalizations.supportedLocales) {
    test('$locale names the app SwiftFlClash on iOS only', () {
      final upstream = localizationsOf(locale, isIOS: false);
      final ios = localizationsOf(locale, isIOS: true);

      expect(ios.localeName, upstream.localeName);
      expect(ios.settings, upstream.settings);
      expect(ios.shareQrcodeTip, upstream.shareQrcodeTip);
      expect(upstream.writeToSystemDesc, contains('Android'));
      expect(ios.writeToSystemDesc, contains('iOS'));
      expect(ios.writeToSystemDesc, isNot(contains('Android')));
      for (final MapEntry(:key, value: text) in _renamed.entries) {
        expect(text(upstream), isNot(contains('SwiftFlClash')), reason: key);
        expect(
          text(ios),
          text(upstream).replaceAll('FlClash', 'SwiftFlClash'),
          reason: key,
        );
      }
    });
  }
}
