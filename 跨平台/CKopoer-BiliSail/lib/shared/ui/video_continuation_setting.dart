import 'package:material_ui/material_ui.dart';

import '../../core/presentation/television_scope.dart';
import '../../domain/video_continuation.dart';
import 'app_dialog.dart';

String videoContinuationSummary(VideoContinuation value) {
  if (value.relatedAtEndOnly) return '仅在分 P 和合集结束后播放相关推荐';
  if (value.enabled.isEmpty) return '全部关闭，播完停止';
  final order = value.active.map((s) => s.label).join(' → ');
  return value.allowLeavingQueue ? '$order（允许跳出列表）' : order;
}

class VideoContinuationSetting extends StatelessWidget {
  const VideoContinuationSetting({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final VideoContinuation value;
  final ValueChanged<VideoContinuation> onChanged;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: const Text('连续播放顺序'),
    subtitle: Text(videoContinuationSummary(value)),
    trailing: const Icon(Icons.chevron_right),
    onTap: () async {
      final result = await showAppDialog<VideoContinuation>(
        context: context,
        builder: (_) => _OrderDialog(value),
      );
      if (context.mounted && result != null && result != value) {
        onChanged(result);
      }
    },
  );
}

class _OrderDialog extends StatefulWidget {
  const _OrderDialog(this.initial);
  final VideoContinuation initial;

  @override
  State<_OrderDialog> createState() => _OrderDialogState();
}

class _OrderDialogState extends State<_OrderDialog> {
  late VideoContinuation value = widget.initial;

  void _move(int from, int to) {
    if (from == to) return;
    final order = value.order.toList();
    order.insert(to, order.removeAt(from));
    setState(() => value = value.copyWith(order: order));
  }

  Widget _source(BuildContext context, int index) {
    final source = value.order[index];
    final label = source.label;
    final description = switch (source) {
      VideoContinuationSource.part => '同一视频的下一 P',
      VideoContinuationSource.queue => '稍后再看、收藏夹、订阅合集、UP 主投稿等',
      VideoContinuationSource.collection => '当前视频所属合集的下一条',
      VideoContinuationSource.related => '过滤后的首个其他相关视频',
    };
    final enabled = value.enabled.contains(source);
    void toggle(bool next) =>
        setState(() => value = value.withSource(source, next));
    final details = [
      ReorderableDragStartListener(
        index: index,
        child: const Padding(
          padding: EdgeInsets.symmetric(vertical: 12, horizontal: 4),
          child: Icon(Icons.drag_handle),
        ),
      ),
      Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => toggle(!enabled),
          excludeFromSemantics: true,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: Theme.of(context).textTheme.titleSmall),
              Text(description, style: Theme.of(context).textTheme.bodySmall),
            ],
          ),
        ),
      ),
    ];
    final actions = [
      IconButton(
        tooltip: '上移$label',
        onPressed: index == 0 ? null : () => _move(index, index - 1),
        icon: const Icon(Icons.keyboard_arrow_up),
      ),
      IconButton(
        tooltip: '下移$label',
        onPressed: index == value.order.length - 1
            ? null
            : () => _move(index, index + 1),
        icon: const Icon(Icons.keyboard_arrow_down),
      ),
      Semantics(
        label: label,
        child: Switch(
          key: ValueKey('continuation-${source.name}'),
          autofocus: index == 0 && TelevisionScope.active(context),
          value: enabled,
          onChanged: toggle,
        ),
      ),
    ];
    return Padding(
      key: ValueKey(source),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.maxWidth >=
              192 + MediaQuery.textScalerOf(context).scale(92)) {
            return Row(children: [...details, ...actions]);
          }
          return Column(
            children: [
              Row(children: details),
              Row(mainAxisAlignment: MainAxisAlignment.end, children: actions),
            ],
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Dialog(
    insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
    child: SizedBox(
      width: 520,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: ReorderableListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              buildDefaultDragHandles: false,
              header: Padding(
                padding: const EdgeInsets.fromLTRB(6, 18, 6, 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '连续播放顺序',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      value.relatedAtEndOnly
                          ? '当前沿用旧设置，仅在分 P 和合集结束后播放推荐。调整后将按下方顺序连播。'
                          : '仅对普通视频的连续播放生效。按从上到下的顺序，播放第一个已开启且有下一项的来源。',
                    ),
                  ],
                ),
              ),
              itemCount: value.order.length,
              itemBuilder: _source,
              onReorderItem: _move,
              footer: Column(
                children: [
                  const Divider(),
                  SwitchListTile(
                    contentPadding: const EdgeInsets.only(left: 6),
                    title: const Text('允许跳出播放列表'),
                    subtitle: Text(
                      value.allowLeavingQueue
                          ? '按优先级选中合集或推荐时，将离开当前播放列表。'
                          : '从播放列表打开时，只考虑分 P 和列表下一条。',
                    ),
                    value: value.allowLeavingQueue,
                    onChanged: (v) => setState(
                      () => value = value.copyWith(allowLeavingQueue: v),
                    ),
                  ),
                  _Preview(value),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: OverflowBar(
              alignment: MainAxisAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, value),
                  child: const Text('确定'),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

class _Preview extends StatelessWidget {
  const _Preview(this.value);
  final VideoContinuation value;

  String _next({
    required bool part,
    required bool? queue,
    required bool collection,
  }) {
    final next = value.preview(
      inQueue: queue != null,
      available: {
        if (part) VideoContinuationSource.part,
        if (queue == true) VideoContinuationSource.queue,
        if (collection) VideoContinuationSource.collection,
        VideoContinuationSource.related,
      },
    );
    return switch (next) {
      VideoContinuationSource.part => '播放 P2',
      VideoContinuationSource.queue => '列表下一条',
      VideoContinuationSource.collection => '合集下一条',
      VideoContinuationSource.related => '相关推荐',
      null => '停止',
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('下一项预览 · 共 2 P，均有相关推荐', style: theme.textTheme.labelLarge),
          const SizedBox(height: 6),
          DefaultTextStyle(
            style: theme.textTheme.bodySmall ?? const TextStyle(),
            child: Table(
              columnWidths: const {0: FlexColumnWidth(1.6)},
              defaultVerticalAlignment: TableCellVerticalAlignment.middle,
              children: [
                const TableRow(
                  children: [Text('当前视频'), Text('P1 播完'), Text('P2 播完')],
                ),
                for (final (label, queue, collection) in const [
                  ('列表中 · 合集未完', true, true),
                  ('列表末尾 · 合集未完', false, true),
                  ('直接打开 · 合集未完', null, true),
                  ('直接打开 · 无合集', null, false),
                ])
                  TableRow(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Text(label),
                      ),
                      for (final part in [true, false])
                        Text(
                          _next(
                            part: part,
                            queue: queue,
                            collection: collection,
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
