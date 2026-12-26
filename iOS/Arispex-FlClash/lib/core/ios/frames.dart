import 'dart:async';
import 'dart:typed_data';

import 'package:fl_clash/core/api/errors.dart';
import 'package:fl_clash/core/api/frame_channel.dart';

import 'dial_channel.dart';

sealed class _Link {
  final int generation;

  const _Link(this.generation);

  void send(List<int> frame);

  void close();
}

final class _AppLink extends _Link {
  final SessionFrameChannel channel;
  final StreamSubscription<Uint8List> frames;

  const _AppLink(super.generation, this.channel, this.frames);

  @override
  void send(List<int> frame) => channel.send(frame);

  @override
  void close() {
    unawaited(frames.cancel());
    channel.disconnect();
  }
}

final class _TunnelLink extends _Link {
  final DialedCore core;

  const _TunnelLink(super.generation, this.core);

  @override
  void send(List<int> frame) => core.send(frame);

  @override
  void close() => core.close();
}

/// One channel over whichever Core the app talks to: the one inside the app,
/// or the packet tunnel's. A frame reaches only the Core it was meant for.
final class IosFrameChannel implements TargetedFrameChannel {
  final SessionFrameChannel _app;
  final _frames = StreamController<Uint8List>.broadcast();
  final _events = StreamController<ChannelEvent>.broadcast();
  final _lost = StreamController<Object?>.broadcast();
  _Link? _link;
  int _generation = 0;

  IosFrameChannel(this._app);

  bool get onTunnel => _link is _TunnelLink;

  /// A tunnel connection that ended without [disconnect].
  Stream<Object?> get lost => _lost.stream;

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  Stream<ChannelEvent> get events => _events.stream;

  @override
  int? get generation => _link?.generation;

  void connectApp() {
    disconnect();
    final generation = ++_generation;
    final frames = _app.frames.listen(_frames.add);
    try {
      _app.connect();
    } catch (_) {
      unawaited(frames.cancel());
      rethrow;
    }
    _join(_AppLink(generation, _app, frames));
  }

  void connectTunnel(DialedCore core) {
    disconnect();
    final link = _TunnelLink(++_generation, core);
    core.frames.listen((frame) {
      if (identical(_link, link)) {
        _frames.add(frame);
      }
    });
    _join(link);
    unawaited(
      core.closed.then((error) {
        if (identical(_link, link)) {
          disconnect(error);
          _lost.add(error);
        }
      }),
    );
  }

  void _join(_Link link) {
    _link = link;
    _events.add(ChannelConnected(link.generation));
  }

  void disconnect([Object? error]) {
    final link = _link;
    if (link == null) {
      return;
    }
    _link = null;
    link.close();
    _events.add(ChannelDisconnected(link.generation, error: error));
  }

  @override
  Future<int> waitUntilConnected(Duration timeout) {
    final live = generation;
    if (live != null) {
      return Future.value(live);
    }
    return events
        .firstWhere((event) => event is ChannelConnected)
        .then((event) => (event as ChannelConnected).generation)
        .timeout(timeout);
  }

  @override
  void send(List<int> frame) {
    final link = _link;
    if (link == null) {
      throw const CoreMethodException(
        code: 'transport_disconnected',
        message: 'Core transport disconnected',
      );
    }
    link.send(frame);
  }

  @override
  bool sendTo(List<int> frame, int generation) {
    if (_link?.generation != generation) {
      return false;
    }
    send(frame);
    return true;
  }

  @override
  Future<void> close() async {
    disconnect();
    await _app.close();
    await _frames.close();
    await _events.close();
    await _lost.close();
  }
}
