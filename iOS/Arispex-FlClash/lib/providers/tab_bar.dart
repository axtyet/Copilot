import 'package:fl_clash/common/common.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'generated/tab_bar.g.dart';

/// Whether the system's tab bar holds the navigation in the wide layout too: it
/// then replaces the sidebar and keeps the mobile destinations.
@Riverpod(keepAlive: true)
class TabBarOnly extends _$TabBarOnly with AutoDisposeNotifierMixin {
  @override
  bool build() {
    return false;
  }
}
