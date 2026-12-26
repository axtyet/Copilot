import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../domain/app_failure.dart';
import '../../../domain/video.dart';
import '../../../domain/video_continuation.dart';
import '../domain/video_playback_sequence.dart';
import '../domain/video_queue_order.dart';
import '../domain/watch_later_queue.dart';
import 'playback_queue_controller.dart';
import 'video_extras_controller.dart';

typedef ContinuousVideoTarget = ({VideoSequenceTarget target, bool leaveQueue});

/// Local playback and casting resolve the same ordered sources. Only read a
/// page or wait for recommendations when that source actually wins priority.
Future<ContinuousVideoTarget?> nextContinuousVideo(
  WidgetRef ref,
  VideoDetail video,
  String cid, {
  required VideoContinuation preferences,
  required bool Function() isCurrent,
  WatchLaterQueue? Function()? readQueue,
  VideoQueueSequence queueSequence = VideoQueueSequence.sequential,
  VideoCollection? collection,
  bool reverseCollection = false,
  void Function()? onPaging,
}) async {
  final id = video.summary.id;
  final index = video.parts.indexWhere((part) => part.cid == cid);
  if (index < 0 || video.isInteractive || !isCurrent()) return null;
  final inQueue = readQueue != null;
  VideoSequenceTarget? collectionTarget() => adjacentCollectionVideo(
    video,
    1,
    collection: collection,
    reverseCollection: reverseCollection,
  );
  if (preferences.relatedAtEndOnly &&
      (inQueue ||
          index + 1 < video.parts.length ||
          collectionTarget() != null)) {
    return null;
  }
  for (final source in preferences.candidates(inQueue: inQueue)) {
    switch (source) {
      case VideoContinuationSource.part:
        if (index + 1 < video.parts.length) {
          return (
            target: (id: id, cid: video.parts[index + 1].cid),
            leaveQueue: false,
          );
        }
      case VideoContinuationSource.queue:
        if (readQueue == null) continue;
        var queue = readQueue();
        if (queue == null) return null;
        var next = queueSequence.adjacent(queue, id, 1);
        final direction = queueSequence.pageDirection;
        if (next == null &&
            queue.isPaged &&
            (queue.hasPageInDirection(direction) ||
                (queue.indexOf(id) < 0 && queue.pageOf(id) != null))) {
          onPaging?.call();
          final provider = playbackQueueProvider(queue.id);
          await ref
              .read(provider.notifier)
              .prepareAdjacent(id, 1, sequence: queueSequence);
          if (!isCurrent()) return null;
          final message = ref.read(provider).messageFor(direction);
          if (message != null) {
            throw AppFailure(AppFailureKind.playback, message);
          }
          queue = readQueue();
          if (queue == null) return null;
          next = queueSequence.adjacent(queue, id, 1);
          // A bounded page read may not have reached the real end yet.
          if (next == null && queue.hasPageInDirection(direction)) return null;
        }
        if (next != null) {
          return (target: (id: next.video.id, cid: null), leaveQueue: false);
        }
      case VideoContinuationSource.collection:
        final target = collectionTarget();
        if (target != null) return (target: target, leaveQueue: inQueue);
      case VideoContinuationSource.related:
        final provider = filteredRelatedVideosProvider(id);
        final subscription = ref.listenManual(provider, (_, _) {});
        try {
          final items = await ref
              .read(provider.future)
              .timeout(
                const Duration(seconds: 25),
                onTimeout: () => throw const AppFailure(
                  AppFailureKind.timeout,
                  '相关视频加载超时，已停止连续播放',
                ),
              );
          if (!isCurrent()) return null;
          final next = items.where((item) => item.id != id).firstOrNull;
          if (next != null) {
            return (target: (id: next.id, cid: null), leaveQueue: inQueue);
          }
        } finally {
          subscription.close();
        }
    }
  }
  return null;
}
