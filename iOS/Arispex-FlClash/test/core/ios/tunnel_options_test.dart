import 'dart:convert';

import 'package:fl_clash/common/cidr.dart';
import 'package:fl_clash/common/recipe.dart';
import 'package:fl_clash/core/ios/tunnel_options.dart';
import 'package:fl_clash/models/clash_config.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _encoded(List<String> routeAddress, {int mtu = 1400}) =>
    jsonDecode(
          encodeTunnelOptions(
            mtu: mtu,
            congestionController: 'bbr',
            routeAddress: routeAddress,
          ),
        )
        as Map<String, dynamic>;

void main() {
  test('an MTU nobody set becomes the one an extension runs well with', () {
    expect(_encoded(const [], mtu: defaultTunMtu)['mtu'], 4064);
    expect(_encoded(const [], mtu: 1280)['mtu'], 1280);
    expect(_encoded(const [], mtu: 65535)['mtu'], 65535);
    expect(_encoded(const [])['congestionController'], 'bbr');
  });

  test('everything routed leaves nothing out', () {
    final options = _encoded(const ['0.0.0.0/0', '::/0']);
    expect(options['includedRoutes'], ['0.0.0.0/0', '::/0']);
    expect(options['excludedRoutes'], isEmpty);
  });

  test('bypassed private routes are left out, the public ones are not', () {
    final options = _encoded(
      subtractCidrs(const [], privateRouteAddress, wholeWhenEmpty: true),
    );
    expect(options['includedRoutes'], ['0.0.0.0/0', '::/0']);
    expect(
      options['excludedRoutes'],
      containsAll(['10.0.0.0/8', '172.16.0.0/12', '192.168.0.0/16']),
    );
    expect(options['excludedRoutes'], contains('fc00::/7'));
    for (final kept in [
      '0.0.0.0/8',
      'fe80::/10',
      'ff00::/8',
      '198.18.0.0/15',
    ]) {
      expect(options['excludedRoutes'], isNot(contains(kept)));
    }
  });

  test('chosen routes leave out the rest of their family alone', () {
    final options = _encoded(const ['128.0.0.0/1']);
    expect(options['includedRoutes'], ['0.0.0.0/0']);
    expect(
      subtractCidrs(
        const ['1.0.0.0/8', '200.0.0.0/8'],
        [...(options['excludedRoutes'] as List).cast<String>()],
      ),
      ['200.0.0.0/8'],
    );
  });

  test('no route at all takes nothing', () {
    final options = _encoded(const []);
    expect(options['includedRoutes'], isEmpty);
    expect(options['excludedRoutes'], isEmpty);
  });

  test('iOS opens no port only a redirect could reach', () {
    expect(transparentPortsOf('ios'), (redir: false, tproxy: false));
  });

  test('iOS probes no idle connection', () {
    Object? disabled(String os) => recipePatchOf(
      PatchInputs(
        patchConfig: const PatchClashConfig(),
        appendSystemDns: false,
        os: os,
        defaultUA: 'FlClash-Test',
      ),
    ).singleWhere((entry) => entry.path.join() == 'disable-keep-alive').value;

    expect(disabled('ios'), isTrue);
    expect(disabled('macos'), isFalse);
  });
}
