import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/l10n/l10n_en.dart';
import 'package:fl_clash/l10n/l10n_es.dart';
import 'package:fl_clash/l10n/l10n_fr.dart';
import 'package:fl_clash/l10n/l10n_ja.dart';
import 'package:fl_clash/l10n/l10n_ko.dart';
import 'package:fl_clash/l10n/l10n_ru.dart';
import 'package:fl_clash/l10n/l10n_zh.dart';
import 'package:flutter/widgets.dart';

const _upstreamName = 'FlClash';
const _iosName = 'SwiftFlClash';

/// The localizations of [locale], under the app's own name on iOS. The ARB
/// files stay upstream's, so a merge does not conflict in every language.
AppLocalizations localizationsOf(Locale locale, {required bool isIOS}) {
  final localizations = lookupAppLocalizations(locale);
  if (!isIOS) return localizations;
  return switch (localizations) {
    AppLocalizationsEn() => _IosEn(),
    AppLocalizationsEs() => _IosEs(),
    AppLocalizationsFr() => _IosFr(),
    AppLocalizationsJa() => _IosJa(),
    AppLocalizationsKo() => _IosKo(),
    AppLocalizationsRu() => _IosRu(),
    AppLocalizationsZh() => _IosZh(),
    _ => localizations,
  };
}

mixin _IosName on AppLocalizations {
  String _named(String text) => text.replaceAll(_upstreamName, _iosName);

  @override
  String get captureTurnOnTip => _named(super.captureTurnOnTip);

  @override
  String get disclaimerDesc => _named(super.disclaimerDesc);

  @override
  String get initFailedTip => _named(super.initFailedTip);

  @override
  String get mcpNoteTunnel => _named(super.mcpNoteTunnel);

  @override
  String get mitmEnableTip => _named(super.mitmEnableTip);

  @override
  String get mitmNoCertificateTip => _named(super.mitmNoCertificateTip);

  @override
  String get mitmSkipAppOnly => _named(super.mitmSkipAppOnly);

  @override
  String get mitmSkipDeviceRule => _named(super.mitmSkipDeviceRule);

  @override
  String get mitmSkipManagedCa => _named(super.mitmSkipManagedCa);

  @override
  String get mitmSkipReflect => _named(super.mitmSkipReflect);

  @override
  String settingsNotCleared(Object error) =>
      _named(super.settingsNotCleared(error));

  @override
  String get tailnetStartHint => _named(super.tailnetStartHint);

  @override
  String get tailnetSuspendedDesc => _named(super.tailnetSuspendedDesc);

  @override
  String get writeToSystemDesc =>
      super.writeToSystemDesc.replaceAll('Android', 'iOS');

  @override
  String mitmClientSourceRisk(Object addresses) =>
      _named(super.mitmClientSourceRisk(addresses));

  @override
  String mitmDecryptHostTip(Object host) =>
      _named(super.mitmDecryptHostTip(host));
}

class _IosEn = AppLocalizationsEn with _IosName;

class _IosEs = AppLocalizationsEs with _IosName;

class _IosFr = AppLocalizationsFr with _IosName;

class _IosJa = AppLocalizationsJa with _IosName;

class _IosKo = AppLocalizationsKo with _IosName;

class _IosRu = AppLocalizationsRu with _IosName;

class _IosZh = AppLocalizationsZh with _IosName;
