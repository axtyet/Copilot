import 'dart:async';

import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:flutter/services.dart';

/// What the iOS fork asks of `ForkPlugin.swift`.
class IosFork {
  final MethodChannel _channel;
  final _modes = StreamController<void>.broadcast();

  static const channel = MethodChannel('$packageName/fork');

  IosFork([this._channel = channel]) {
    _channel.setMethodCallHandler((call) async => _modes.add(null));
  }

  void dispose() {
    _channel.setMethodCallHandler(null);
    unawaited(_modes.close());
  }

  /// A shortcut left a mode for [takeMode].
  Stream<void> get modes => _modes.stream;

  Future<Mode?> takeMode() async {
    final name = await _channel.invokeMethod<String>('takeMode');
    return Mode.values.asNameMap()[name];
  }

  /// A mode chosen here outdates one a shortcut left for the tunnel.
  Future<void> modeChanged(Mode mode) =>
      _channel.invokeMethod<void>('modeChanged', mode.name);

  /// Whether a version before on-demand rules kept the VPN on, told once.
  Future<bool> takeAlwaysOn() async =>
      await _channel.invokeMethod<bool>('takeAlwaysOn') ?? false;

  Future<void> setStyle(String mode) =>
      _channel.invokeMethod<void>('setStyle', mode);

  Future<void> askNotifications() =>
      _channel.invokeMethod<void>('askNotifications');
}
