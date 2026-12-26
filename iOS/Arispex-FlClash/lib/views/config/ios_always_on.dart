import 'dart:async';

import 'package:fl_clash/common/ios_localizations.dart';
import 'package:fl_clash/providers/ios_tunnel.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class IosAlwaysOnItem extends ConsumerWidget {
  const IosAlwaysOnItem({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ConfigToggleItem(
      title: (l) => iosAlwaysOn(l).title,
      selector: iosAlwaysOnProvider.select((state) => state.value ?? false),
      onChanged: (ref, value) => unawaited(
        globalState.safeRun(
          () => ref.read(iosAlwaysOnProvider.notifier).set(value),
        ),
      ),
    );
  }
}
