import 'dart:async';
import 'dart:io';

import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/common/exception.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:flutter/services.dart';
import 'package:native/native.dart' show NetworkState;

typedef TunnelSession = ({
  String path,
  String token,
  String? digest,
  DateTime startedAt,
  String? options,
});

typedef TunnelStatus = ({bool running, String? error});

/// The packet tunnel and the Core inside the app, as `CorePlugin.swift` runs them.
class IosTunnel {
  final MethodChannel _channel;
  final _statuses = StreamController<TunnelStatus>.broadcast();
  final _networks = StreamController<NetworkState>.broadcast();
  final _modes = StreamController<void>.broadcast();

  IosTunnel([this._channel = const MethodChannel('$packageName/ios_core')]) {
    _channel.setMethodCallHandler(_onCall);
  }

  /// Only a tunnel that has settled is reported.
  Stream<TunnelStatus> get statuses => _statuses.stream;

  Stream<NetworkState> get networks => _networks.stream;

  /// A shortcut left a mode for [takeMode].
  Stream<void> get modes => _modes.stream;

  Future<void> _onCall(MethodCall call) async {
    final arguments = call.arguments as Map;
    switch (call.method) {
      case 'status':
        final running = _running(arguments['status'] as String);
        if (running != null) {
          _statuses.add((
            running: running,
            error: arguments['error'] as String?,
          ));
        }
      case 'network':
        _networks.add(
          NetworkState(
            wifi: arguments['wifi'] as bool,
            vpn: arguments['vpn'] as bool,
          ),
        );
      case 'mode':
        _modes.add(null);
      default:
        throw MissingPluginException();
    }
  }

  static bool? _running(String status) => switch (status) {
    'connected' => true,
    'disconnected' => false,
    _ => null,
  };

  Future<T> _call<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod<T>(method, arguments) as T;
    } on PlatformException catch (error) {
      throw MessageException(error.message ?? error.code);
    }
  }

  Future<void> startCore() => _call('startCore');

  Future<void> close() async {
    _channel.setMethodCallHandler(null);
    await _statuses.close();
    await _networks.close();
    await _modes.close();
  }

  Future<List<String>> systemDns() async =>
      (await _call<List<Object?>>('systemDns')).cast<String>();

  Future<void> watch() => _call('watch');

  Future<bool> isRunning() async =>
      _running(await _call<String>('status')) ?? false;

  /// [options] are what `encodeTunnelOptions` gives.
  Future<void> start(String options) => _call('start', options);

  Future<void> stop() => _call('stop');

  /// Whether the system starts a tunnel again that ended by itself.
  Future<bool> alwaysOn() => _call('alwaysOn');

  Future<void> setAlwaysOn(bool value) => _call('setAlwaysOn', value);

  /// Has the pages the system opens over the app follow [mode], a `ThemeMode`'s name.
  Future<void> setStyle(String mode) => _call('setStyle', mode);

  /// The system asks the user once; the tunnel posts what scripts say.
  Future<void> askNotifications() => _call('askNotifications');

  /// Writes the rule data [name], which the app carries compressed, to [path].
  Future<void> unpackData(String name, String path) =>
      _call('unpackData', {'name': name, 'path': path});

  /// Has the system let the app go on for a while once it is left.
  Future<void> keepAwake() => _call('keepAwake');

  /// The mode a shortcut chose since the app last asked.
  Future<Mode?> takeMode() async =>
      Mode.values.asNameMap()[await _call<String?>('takeMode')];

  /// A mode a shortcut left for the next tunnel gives way to [mode].
  Future<void> modeChanged(Mode mode) => _call('modeChanged', mode.name);

  Future<TunnelSession> session() async {
    final reply = await _call<Map<Object?, Object?>>('session');
    final path = reply['path'];
    final token = reply['token'];
    if (path is! String || token is! String) {
      throw const MessageException('the tunnel has no Core session');
    }
    return (
      path: path,
      token: token,
      digest: reply['digest'] as String?,
      startedAt: DateTime.fromMillisecondsSinceEpoch(reply['startedAt'] as int),
      options: reply['options'] as String?,
    );
  }

  /// The memory the system counts against the tunnel's limit.
  Future<int> memory() async =>
      (await _call<Map<Object?, Object?>>('memory'))['footprint'] as int;
}

final iosTunnel = Platform.isIOS ? IosTunnel() : null;
