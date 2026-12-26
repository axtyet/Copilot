import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/api/channels/ffi_channel.dart';
import 'package:fl_clash/core/api/core_api.dart';
import 'package:fl_clash/core/api/core_client.dart';
import 'package:fl_clash/core/api/rpc_core_api.dart';
import 'package:fl_clash/core/backend.dart';
import 'package:fl_clash/core/desktop/model.dart';
import 'package:fl_clash/core/error_message.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart';

import 'dial_channel.dart';
import 'frames.dart';
import 'tunnel.dart';

const _endingTunnel = Duration(seconds: 1);

/// The app went on with another session. [digest] names the profile a tunnel
/// replayed as it started; [sameCore] is a session with the Core it had.
typedef CoreMove = ({String? digest, bool sameCore});

/// What happened to the tunnel without the app asking.
sealed class TunnelChange {
  const TunnelChange();
}

final class TunnelStarted extends TunnelChange {
  const TunnelStarted();
}

final class TunnelStopped extends TunnelChange {
  final String? error;

  const TunnelStopped(this.error);
}

final class TunnelRejoined extends TunnelChange {
  final CoreMove move;

  const TunnelRejoined(this.move);
}

/// The Core inside the app serves the UI while the VPN is off, and the packet
/// tunnel's while it is on.
class IosCore extends CoreBackend {
  static IosCore? _instance;

  final IosTunnel _tunnel;
  final IosFrameChannel _frames;
  final Future<DialedCore> Function(String path, String token) _dial;
  final Future<String> Function() _homePath;

  @override
  final CoreApi api;

  final _crashes = StreamController<String>.broadcast();
  final _changes = StreamController<TunnelChange>.broadcast();
  final _subscriptions = <StreamSubscription<Object?>>[];
  final _tunnelOptions = ValueNotifier<String?>(null);
  Future<CoreLifecycleResult>? _closing;
  Future<void> _last = Future.value();
  bool _idled = false;
  bool _ended = false;
  String? _token;
  int _revision = 0;

  factory IosCore() => _instance ??= IosCore._create();

  factory IosCore._create() {
    final frames = IosFrameChannel(
      FfiFrameChannel(library: NativeConcordLibrary.linked),
    );
    return IosCore.scoped(
      tunnel: iosTunnel!,
      frames: frames,
      api: RpcCoreApi(CoreClient(frames)),
    );
  }

  IosCore.scoped({
    required IosTunnel tunnel,
    required IosFrameChannel frames,
    required this.api,
    Future<DialedCore> Function(String path, String token)? dial,
    Future<String> Function()? homePath,
  }) : _tunnel = tunnel,
       _frames = frames,
       _dial = dial ?? DialedCore.connect,
       _homePath = homePath ?? (() => appPath.homeDirPath) {
    _subscriptions.addAll([
      _tunnel.statuses.listen(_onStatus),
      _tunnel.networks.listen((_) => _run(_pushDns)),
      _frames.lost.listen(_onLost),
    ]);
  }

  @override
  Stream<String> get crashes => _crashes.stream;

  Stream<TunnelChange> get changes => _changes.stream;

  /// What the tunnel the app is on started with.
  ValueListenable<String?> get tunnelOptions => _tunnelOptions;

  /// Null while the Core runs in the app.
  Future<int?> tunnelMemory() async =>
      _frames.onTunnel ? _tunnel.memory() : null;

  @override
  int get lifecycleRevision => _revision;

  /// Runs one transition at a time, each from the state the last one left.
  Future<T> _run<T>(Future<T> Function() step) {
    final result = _last.then((_) => step());
    _last = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  Future<CoreLifecycleResult> _transition(Future<bool> Function() step) {
    if (_closing != null) {
      return Future.error(StateError('Core lifecycle is closed'));
    }
    final revision = ++_revision;
    return _run(
      () async => CoreLifecycleResult(
        revision: revision,
        outcome: await step()
            ? CoreLifecycleOutcome.applied
            : CoreLifecycleOutcome.coalesced,
      ),
    );
  }

  @override
  Future<CoreLifecycleResult> start() => _transition(() async {
    if (_frames.generation != null) {
      return false;
    }
    await _tunnel.watch();
    await _join();
    return true;
  });

  @override
  Future<CoreLifecycleResult> restart() => _transition(() async {
    _frames.disconnect();
    await _join();
    return true;
  });

  Future<void> _join() async {
    if (await _tunnel.isRunning()) {
      await _joinTunnel();
    } else {
      await _joinApp();
    }
  }

  /// When the running tunnel started, null while the app has none.
  Future<DateTime?> runningSince() async =>
      _frames.onTunnel ? (await _tunnel.session()).startedAt : null;

  /// Null when the app already talks to the tunnel's Core.
  Future<CoreMove?> startTunnel(String options) => _run(() async {
    if (_frames.onTunnel) {
      return null;
    }
    await _tunnel.start(options);
    try {
      return await _joinTunnel();
    } catch (_) {
      await _tunnel.stop();
      rethrow;
    }
  });

  Future<CoreMove?> stopTunnel() => _run(() async {
    final wasOnTunnel = _frames.onTunnel;
    final ended = _ended;
    _ended = false;
    if (wasOnTunnel) {
      _frames.disconnect();
    }
    try {
      // A stop is the user's, and would keep the system from starting it again.
      if (!ended) await _tunnel.stop();
    } catch (_) {
      if (wasOnTunnel) {
        await _joinTunnel();
      }
      rethrow;
    }
    if (_frames.generation != null) {
      return null;
    }
    await _joinApp();
    if (ended && await _tunnel.isRunning()) {
      _changes.add(const TunnelStarted());
    }
    return (digest: null, sameCore: false);
  });

  Future<CoreMove> _joinTunnel() async {
    final session = await _tunnel.session();
    final core = await _dial(session.path, session.token);
    if (_frames.generation != null) {
      await _idleApp();
    }
    _frames.connectTunnel(core);
    _tunnelOptions.value = session.options;
    final sameCore = session.token == _token;
    _token = session.token;
    _ended = false;
    return (digest: session.digest, sameCore: sameCore);
  }

  /// Moved to a home of its own first, so the empty profile is not what the
  /// tunnel replays next.
  Future<void> _idleApp() async {
    try {
      _idled = true;
      await api.init(home: join(await _homePath(), 'idle'));
      await api.applyConfig(
        profile: const FallbackProfile('the tunnel runs the profile'),
        selection: const {},
        options: const CoreOptionsArg(testUrl: ''),
        host: const HostSettings(
          externalController: '',
          secret: '',
          externalControllerCors: ControllerCorsArg(
            allowOrigins: [],
            allowPrivateNetwork: false,
          ),
          hostCredential: '',
        ),
        tailscaleInbound: const {},
      );
    } catch (error) {
      commonPrint.log(
        'The Core in the app keeps its profile: ${compactError(error)}',
        logLevel: LogLevel.warning,
      );
    }
  }

  Future<void> _joinApp() async {
    await _tunnel.startCore();
    _frames.connectApp();
    _tunnelOptions.value = null;
    _token = null;
    if (_idled) {
      await api.init(home: await _homePath());
      _idled = false;
    }
    await _pushDns();
  }

  /// The Core cannot read the resolvers on iOS. The tunnel reads its own.
  Future<void> _pushDns() async {
    if (_frames.generation == null || _frames.onTunnel) {
      return;
    }
    try {
      await api.updateNetwork(dnsServers: await _tunnel.systemDns());
    } catch (error) {
      commonPrint.log(
        'The Core in the app has no resolvers: ${compactError(error)}',
        logLevel: LogLevel.warning,
      );
    }
  }

  void _onStatus(TunnelStatus status) {
    unawaited(
      _run(() async {
        if (_closing != null || await _tunnel.isRunning() != status.running) {
          return;
        }
        if (status.running && !_frames.onTunnel) {
          _changes.add(const TunnelStarted());
        } else if (!status.running &&
            !_ended &&
            (_frames.onTunnel || _frames.generation == null)) {
          _ended = true;
          _changes.add(TunnelStopped(status.error));
        }
      }),
    );
  }

  /// iOS may end the socket of a suspended app while the tunnel goes on.
  void _onLost(Object? cause) {
    unawaited(
      _run(() async {
        if (_closing != null ||
            _frames.generation != null ||
            !await _tunnel.isRunning()) {
          return;
        }
        try {
          _changes.add(TunnelRejoined(await _joinTunnel()));
        } catch (error) {
          // A tunnel that is ending says so a moment after its socket closes.
          await Future<void>.delayed(_endingTunnel);
          if (!await _tunnel.isRunning()) {
            return;
          }
          commonPrint.log(
            'Core session lost: ${compactError(cause ?? error)}',
            logLevel: LogLevel.warning,
          );
          _crashes.add(coreSessionLostMessage(error, currentAppLocalizations));
        }
      }),
    );
  }

  @override
  Future<CoreLifecycleResult> close() => _closing ??= _close(++_revision);

  Future<CoreLifecycleResult> _close(int revision) async {
    await _last;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    await _frames.close();
    await _tunnel.close();
    await _crashes.close();
    await _changes.close();
    _tunnelOptions.dispose();
    return CoreLifecycleResult(
      revision: revision,
      outcome: CoreLifecycleOutcome.applied,
    );
  }
}

IosCore? get iosBackend => system.isIOS ? IosCore() : null;
