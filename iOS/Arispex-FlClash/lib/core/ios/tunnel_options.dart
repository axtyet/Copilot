import 'dart:convert';

import 'package:fl_clash/common/cidr.dart';
import 'package:fl_clash/models/clash_config.dart';

const _families = ['0.0.0.0/0', '::/0'];

const _systemRoutes = ['0.0.0.0/8', 'fe80::/10', 'ff00::/8'];

/// The MTU an extension runs well with, in place of upstream's default, which
/// saved settings and other platforms' backups hold when nobody chose one.
int extensionMtu(int mtu) => mtu == defaultTunMtu ? 4064 : mtu;

/// Read by `TunnelOptions` in Shared.swift; ios-fork.md has the reasons.
String encodeTunnelOptions({
  required int mtu,
  required String congestionController,
  required List<String> routeAddress,
}) {
  final included = [
    for (final family in _families)
      if (routeAddress.any((cidr) => cidr.contains(':') == (family == '::/0')))
        family,
  ];
  return jsonEncode({
    'mtu': extensionMtu(mtu),
    'congestionController': congestionController,
    'includedRoutes': included,
    'excludedRoutes': subtractCidrs(included, [
      ...routeAddress,
      ..._systemRoutes,
    ]),
  });
}
