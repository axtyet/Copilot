import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/core/desktop/ipc_auth.dart';
import 'package:fl_clash/core/ios/dial_channel.dart';
import 'package:flutter_test/flutter_test.dart';

const _token = '0123456789abcdef0123456789abcdef';

Uint8List _framed(List<int> body) => Uint8List.fromList([
  ...(ByteData(
    4,
  )..setUint32(0, body.length, Endian.little)).buffer.asUint8List(),
  ...body,
]);

void main() {
  test('frames split anywhere come out whole and in order', () {
    final bytes = [
      ..._framed([1, 2, 3]),
      ..._framed([]),
      ..._framed([4]),
    ];
    for (var cut = 0; cut <= bytes.length; cut++) {
      final reader = FrameReader();
      final frames = [
        ...reader.add(Uint8List.fromList(bytes.sublist(0, cut))),
        ...reader.add(Uint8List.fromList(bytes.sublist(cut))),
      ];
      expect(frames, [
        [1, 2, 3],
        <int>[],
        [4],
      ], reason: 'cut at $cut');
    }
  });

  test('both sides of the handshake accept each other', () {
    final core = IpcHandshake(_token);
    final app = IpcDialHandshake(_token);

    expect(core.receive(app.answer(core.receive(app.nonce)!)), isNull);
    expect(core.isComplete, isTrue);
  });

  test('a listener with another token gets no proof', () {
    final core = IpcHandshake('f' * 32);
    final app = IpcDialHandshake(_token);

    final reply = core.receive(app.nonce)!;
    expect(() => app.answer(reply), throwsA(isA<IpcAuthException>()));
  });

  group('over a Unix socket', () {
    late Directory directory;
    late ServerSocket server;
    late String path;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('dial');
      path = '${directory.path}/c.sock';
      server = await ServerSocket.bind(
        InternetAddress(path, type: InternetAddressType.unix),
        0,
      );
    });

    tearDown(() async {
      await server.close();
      await directory.delete(recursive: true);
    });

    Future<Socket> serve(String token) {
      final served = Completer<Socket>();
      server.listen((socket) {
        final reader = FrameReader();
        final handshake = IpcHandshake(token);
        socket.listen((data) {
          for (final frame in reader.add(data)) {
            if (handshake.isComplete) {
              socket.add(_framed(frame.reversed.toList()));
              continue;
            }
            final reply = handshake.receive(frame);
            if (reply != null) socket.add(_framed(reply));
            if (handshake.isComplete) served.complete(socket);
          }
        }, onError: (Object _) {});
      });
      return served.future;
    }

    test('carries frames both ways and reports the end', () async {
      final served = serve(_token);
      final core = await DialedCore.connect(path, _token);
      final frames = StreamIterator(core.frames);

      core.send([1, 2, 3]);
      expect(await frames.moveNext(), isTrue);
      expect(frames.current, [3, 2, 1]);

      (await served).destroy();
      await core.closed;
      expect(await frames.moveNext(), isFalse);
    });

    test('refuses a listener that does not hold the token', () async {
      unawaited(serve('f' * 32));
      await expectLater(
        DialedCore.connect(path, _token),
        throwsA(isA<IpcAuthException>()),
      );
    });
  }, skip: Platform.isWindows);
}
