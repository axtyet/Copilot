enum VideoContinuationSource {
  part('分 P'),
  queue('视频列表'),
  collection('视频合集'),
  related('相关推荐');

  const VideoContinuationSource(this.label);
  final String label;
}

/// Preferences for natural completion of an ordinary online video only.
final class VideoContinuation {
  const VideoContinuation.defaults()
    : order = VideoContinuationSource.values,
      enabled = const {
        VideoContinuationSource.part,
        VideoContinuationSource.queue,
        VideoContinuationSource.collection,
      },
      allowLeavingQueue = false,
      relatedAtEndOnly = false;

  // Older clients allowed recommendations without enabling normal advances.
  // In that case an unplayed part or collection entry was a stopping point.
  const VideoContinuation.relatedAtEnd()
    : order = VideoContinuationSource.values,
      enabled = const {VideoContinuationSource.related},
      allowLeavingQueue = false,
      relatedAtEndOnly = true;

  VideoContinuation({
    Iterable<VideoContinuationSource> order = VideoContinuationSource.values,
    required Set<VideoContinuationSource> enabled,
    this.allowLeavingQueue = false,
  }) : order = List.unmodifiable({...order, ...VideoContinuationSource.values}),
       enabled = Set.unmodifiable(enabled),
       relatedAtEndOnly = false;

  final List<VideoContinuationSource> order;
  final Set<VideoContinuationSource> enabled;
  final bool allowLeavingQueue;
  final bool relatedAtEndOnly;

  Iterable<VideoContinuationSource> get active => order.where(enabled.contains);

  Iterable<VideoContinuationSource> candidates({required bool inQueue}) =>
      active.where(
        (source) => switch (source) {
          VideoContinuationSource.part => true,
          VideoContinuationSource.queue => inQueue,
          VideoContinuationSource.collection ||
          VideoContinuationSource.related => !inQueue || allowLeavingQueue,
        },
      );

  /// For examples with known availability. Real queues may require paging.
  VideoContinuationSource? preview({
    required bool inQueue,
    required Set<VideoContinuationSource> available,
  }) {
    if (relatedAtEndOnly &&
        (available.contains(VideoContinuationSource.part) ||
            available.contains(VideoContinuationSource.collection))) {
      return null;
    }
    return candidates(inQueue: inQueue).where(available.contains).firstOrNull;
  }

  VideoContinuation copyWith({
    Iterable<VideoContinuationSource>? order,
    Set<VideoContinuationSource>? enabled,
    bool? allowLeavingQueue,
  }) => VideoContinuation(
    order: order ?? this.order,
    enabled: enabled ?? this.enabled,
    allowLeavingQueue: allowLeavingQueue ?? this.allowLeavingQueue,
  );

  VideoContinuation withSource(VideoContinuationSource source, bool value) =>
      copyWith(
        enabled: value ? {...enabled, source} : enabled.difference({source}),
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VideoContinuation &&
          allowLeavingQueue == other.allowLeavingQueue &&
          relatedAtEndOnly == other.relatedAtEndOnly &&
          enabled.length == other.enabled.length &&
          enabled.containsAll(other.enabled) &&
          order.asMap().entries.every((e) => e.value == other.order[e.key]);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(order),
    Object.hashAllUnordered(enabled),
    allowLeavingQueue,
    relatedAtEndOnly,
  );
}
