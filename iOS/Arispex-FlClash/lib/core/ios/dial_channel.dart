import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/core/desktop/ipc_auth.dart';

const _headerLength = 4;
const _handshakeTimeout = Duration(seconds: 10);

/// Splits a byte stream into the little-endian length-prefixed frames of
/// `concord_ipc`.
final class FrameReader {
  Uint8List _held = Uint8List(0);

  List<Uint8List> add(Uint8List data) {
    final bytes = _held.isEmpty
        ? data
        : (BytesBuilder(copy: false)
                ..add(_held)
                ..add(data))
              .takeBytes();
    final view = ByteData.sublistView(bytes);
    final frames = <Uint8List>[];
    var offset = 0;
    while (bytes.length - offset >= _headerLength) {
      final end =
          offset + _headerLength + view.getUint32(offset, Endian.little);
      if (end > bytes.length) {
        break;
      }
      frames.add(bytes.sublist(offset + _headerLength, end));
      offset = end;
    }
    _held = bytes.sublist(offset);
    return frames;
  }
}

/// An authenticated connection to a Core that listens on a Unix socket.
final class DialedCore {
  final Socket _socket;
  final _frames = StreamController<Uint8List>();
  final _closed = Completer<Object?>();

  DialedCore._(this._socket);

  Stream<Uint8List> get frames => _frames.stream;

  /// Completes with the error that ended the connection, if one did.
  Future<Object?> get closed => _closed.future;

  static Future<DialedCore> connect(String path, String token) async {
    final socket = await Socket.connect(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
      timeout: _handshakeTimeout,
    );
    final core = DialedCore._(socket);
    try {
      await core._authenticate(IpcDialHandshake(token));
    } catch (_) {
      socket.destroy();
      rethrow;
    }
    return core;
  }

  Future<void> _authenticate(IpcDialHandshake handshake) {
    final reader = FrameReader();
    final proven = Completer<void>();
    void end([Object? error]) {
      if (!proven.isCompleted) {
        proven.completeError(
          error ?? const IpcAuthException('the peer left the handshake'),
        );
      }
      if (!_closed.isCompleted) {
        _closed.complete(error);
        unawaited(_frames.close());
      }
    }

    _socket.listen(
      (data) {
        for (final frame in reader.add(data)) {
          if (proven.isCompleted) {
            _frames.add(frame);
            continue;
          }
          try {
            send(handshake.answer(frame));
            proven.complete();
          } catch (error) {
            end(error);
            _socket.destroy();
            return;
          }
        }
      },
      onError: end,
      onDone: end,
    );
    unawaited(_socket.done.then<void>((_) {}, onError: end));
    send(handshake.nonce);
    return proven.future.timeout(_handshakeTimeout);
  }

  void send(List<int> frame) {
    final header = ByteData(_headerLength)
      ..setUint32(0, frame.length, Endian.little);
    _socket
      ..add(header.buffer.asUint8List())
      ..add(frame);
  }

  void close() => _socket.destroy();
}
