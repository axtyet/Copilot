import 'dart:async';
import 'dart:io';

import 'package:fl_clash/core/api/core_api.dart';
import 'package:fl_clash/core/api/dto.dart';
import 'package:fl_clash/core/api/frame_channel.dart';
import 'package:fl_clash/core/desktop/ipc_auth.dart';
import 'package:fl_clash/core/desktop/model.dart';
import 'package:fl_clash/core/ios/backend.dart';
import 'package:fl_clash/core/ios/dial_channel.dart';
import 'package:fl_clash/core/ios/frames.dart';
import 'package:fl_clash/core/ios/tunnel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import '../../helpers/core_mocks.dart';

const _token = '0123456789abcdef0123456789abcdef';

class _AppChannel extends Fake implements SessionFrameChannel {
  final _frames = StreamController<Uint8List>.broadcast();
  bool connected = false;

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  void connect() => connected = true;

  @override
  void disconnect([Object? error]) => connected = false;

  @override
  Future<void> close() => _frames.close();
}

/// A Core that listens, as the tunnel's does.
class _TunnelCore {
  final ServerSocket _server;
  final String path;
  final sessions = <Socket>[];

  _TunnelCore._(this._server, this.path) {
    _server.listen((socket) {
      sessions.add(socket);
      final reader = FrameReader();
      final handshake = IpcHandshake(_token);
      socket.listen((data) {
        for (final frame in reader.add(data)) {
          final reply = handshake.receive(frame);
          if (reply == null) continue;
          socket
            ..add([reply.length, 0, 0, 0])
            ..add(reply);
        }
      }, onError: (Object _) {});
    });
  }

  static Future<_TunnelCore> listen(Directory directory) async {
    final path = '${directory.path}/c.sock';
    return _TunnelCore._(
      await ServerSocket.bind(
        InternetAddress(path, type: InternetAddressType.unix),
        0,
      ),
      path,
    );
  }

  Future<void> close() async {
    for (final session in sessions) {
      session.destroy();
    }
    await _server.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test/ios_core');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory directory;
  late _TunnelCore tunnelCore;
  late _AppChannel app;
  late IosFrameChannel frames;
  late IosCore core;
  late MockCoreApi api;
  late List<String> calls;
  late bool running;
  Object? options;
  PlatformException? startError;

  setUpAll(() {
    registerFallbackValue(const FallbackProfile(''));
    registerFallbackValue(const CoreOptionsArg(testUrl: ''));
    registerFallbackValue(
      const HostSettings(
        externalController: '',
        secret: '',
        externalControllerCors: ControllerCorsArg(
          allowOrigins: [],
          allowPrivateNetwork: false,
        ),
        hostCredential: '',
      ),
    );
  });

  Future<void> report(String status, [String? error]) =>
      messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(
          MethodCall('status', {'status': status, 'error': error}),
        ),
        (_) {},
      );

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('ios');
    tunnelCore = await _TunnelCore.listen(directory);
    calls = [];
    running = false;
    options = null;
    startError = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'status':
          return running ? 'connected' : 'disconnected';
        case 'start':
          if (startError case final error?) throw error;
          options = call.arguments;
          running = true;
        case 'stop':
          running = false;
        case 'systemDns':
          return ['192.0.2.1:53'];
        case 'session':
          return {
            'path': tunnelCore.path,
            'token': _token,
            'digest': 'abc',
            'startedAt': 1000,
            'options': options,
          };
        case 'memory':
          return {'footprint': 4096, 'peak': 8192};
      }
      return null;
    });
    api = MockCoreApi();
    when(() => api.init(home: any(named: 'home'))).thenAnswer((
      invocation,
    ) async {
      calls.add('init ${invocation.namedArguments[#home]}');
    });
    when(
      () => api.updateNetwork(dnsServers: any(named: 'dnsServers')),
    ).thenAnswer((_) async {});
    when(
      () => api.applyConfig(
        profile: any(named: 'profile'),
        selection: any(named: 'selection'),
        options: any(named: 'options'),
        host: any(named: 'host'),
        tailscaleInbound: any(named: 'tailscaleInbound'),
      ),
    ).thenAnswer((_) async {
      calls.add('idle on tunnel: ${frames.onTunnel}');
      return const ConfigApplyResult();
    });
    app = _AppChannel();
    frames = IosFrameChannel(app);
    core = IosCore.scoped(
      tunnel: IosTunnel(channel),
      frames: frames,
      api: api,
      homePath: () async => '/home',
    );
  });

  tearDown(() async {
    await core.close();
    await tunnelCore.close();
    messenger.setMockMethodCallHandler(channel, null);
    await directory.delete(recursive: true);
  });

  test('starts on the Core in the app and gives it the resolvers', () async {
    final result = await core.start();

    expect(result.outcome, CoreLifecycleOutcome.applied);
    expect(app.connected, isTrue);
    expect(frames.onTunnel, isFalse);
    verify(() => api.updateNetwork(dnsServers: ['192.0.2.1:53'])).called(1);
    expect(await core.runningSince(), isNull);
  });

  test('starts on a tunnel that already runs', () async {
    running = true;
    await core.start();

    expect(frames.onTunnel, isTrue);
    expect(calls, isNot(contains('startCore')));
    expect(
      await core.runningSince(),
      DateTime.fromMillisecondsSinceEpoch(1000),
    );
    expect(await core.startTunnel('{}'), isNull);
  });

  test(
    'moves to the tunnel once the app Core idles outside its home',
    () async {
      await core.start();
      final first = frames.generation;
      calls.clear();

      final move = await core.startTunnel('{}');

      expect(move, (digest: 'abc', sameCore: false));
      expect(calls, [
        'start',
        'session',
        'init /home/idle',
        'idle on tunnel: false',
      ]);
      expect(frames.onTunnel, isTrue);
      expect(frames.generation, isNot(first));
      expect(app.connected, isFalse);
    },
  );

  test('moves back to the home as the tunnel stops', () async {
    await core.start();
    await core.startTunnel('{}');
    calls.clear();

    expect(await core.stopTunnel(), (digest: null, sameCore: false));

    expect(calls, containsAllInOrder(['stop', 'startCore', 'init /home']));
    expect(app.connected, isTrue);
    expect(await core.stopTunnel(), isNull);
  });

  test('knows the options and the memory of the tunnel it is on', () async {
    await core.start();
    expect(core.tunnelOptions.value, isNull);
    expect(await core.tunnelMemory(), isNull);

    await core.startTunnel('{"mtu":1400}');
    expect(core.tunnelOptions.value, '{"mtu":1400}');
    expect(await core.tunnelMemory(), 4096);

    await core.stopTunnel();
    expect(core.tunnelOptions.value, isNull);
    expect(await core.tunnelMemory(), isNull);
  });

  test('a refused start leaves the app Core and gives its reason', () async {
    await core.start();
    startError = PlatformException(
      code: 'ios_core',
      message: 'permission denied',
    );

    await expectLater(
      core.startTunnel('{}'),
      throwsA(
        isA<Exception>().having((e) => '$e', 'text', 'permission denied'),
      ),
    );
    expect(app.connected, isTrue);
    expect(frames.onTunnel, isFalse);
  });

  test('reports a start and a stop the app did not ask for', () async {
    await core.start();
    final started = core.changes.first;

    running = true;
    await report('connected');
    expect(await started, isA<TunnelStarted>());

    await core.startTunnel('{}');
    final stopped = core.changes.first;
    running = false;
    await report('disconnected', 'jetsam');
    expect((await stopped as TunnelStopped).error, 'jetsam');
  });

  test('leaves a tunnel that ended by itself to the system', () async {
    await core.start();
    await core.startTunnel('{}');
    final changes = <TunnelChange>[];
    core.changes.listen(changes.add);
    running = false;
    // iOS tells every loaded manager, so one end arrives several times.
    await report('disconnected');
    await report('disconnected');
    await pumpEventQueue();
    expect(changes, [isA<TunnelStopped>()]);
    calls.clear();

    running = true;
    final started = core.changes.first;
    await core.stopTunnel();

    expect(calls, isNot(contains('stop')));
    expect(await started, isA<TunnelStarted>());
    await core.startTunnel('{}');
    await core.stopTunnel();
    expect(calls, contains('stop'));
  });

  test('says nothing of the start and the stop it made', () async {
    await core.start();
    final changes = <TunnelChange>[];
    core.changes.listen(changes.add);

    await core.startTunnel('{}');
    await report('connected');
    await core.stopTunnel();
    await report('disconnected');
    await core.restart();

    expect(changes, isEmpty);
  });

  test('joins the same Core again when iOS ends the socket', () async {
    await core.start();
    await core.startTunnel('{}');
    final first = frames.generation;
    final change = core.changes.first;

    tunnelCore.sessions.last.destroy();

    expect((await change as TunnelRejoined).move, (
      digest: 'abc',
      sameCore: true,
    ));
    expect(frames.onTunnel, isTrue);
    expect(frames.generation, isNot(first));
  });
}
