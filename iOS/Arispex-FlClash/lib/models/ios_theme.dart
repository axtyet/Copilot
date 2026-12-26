import 'package:fl_clash/common/system.dart';
import 'package:fl_clash/enum/enum.dart';

import 'config.dart';

extension IosTheme on ThemeProps {
  /// What the app draws. An older install or a backup may hold what the theme
  /// page does not offer on iOS.
  ThemeProps get drawn => system.isIOS ? asOnIos : this;

  ThemeProps get asOnIos => copyWith(
    filledPrefixIcons: false,
    liquidGlass: LiquidGlassMode.none,
    textScale: const TextScale(),
    fontFamily: null,
  );
}
