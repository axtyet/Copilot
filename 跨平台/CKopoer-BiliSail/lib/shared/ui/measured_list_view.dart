import 'package:flutter/rendering.dart' show SliverLayoutDimensions;
import 'package:material_ui/material_ui.dart';

import '../../core/presentation/television_scope.dart';
import 'widget_measurement.dart';

/// Row geometry for a single list that may temporarily leave the tree.
/// The owner clears it when the data scope or system fonts change offstage.
class MeasuredRowHeights {
  final _values = <Object, double>{};
  Object? _layout;

  void clear() => _values.clear();
}

/// Keeps scrollbar geometry independent of the currently visible row heights.
/// Only numeric extents survive measurement; interactive rows remain lazy.
class MeasuredListView extends StatefulWidget {
  const MeasuredListView({
    super.key,
    this.heights,
    required ScrollController this.controller,
    required Key this.storageKey,
    required this.padding,
    required this.identities,
    required this.itemBuilder,
    required this.layoutBuilder,
    required this.findChildIndexCallback,
  });

  /// The same measured geometry inside an existing, decorated viewport.
  const MeasuredListView.sliver({
    super.key,
    required this.identities,
    required this.itemBuilder,
    required this.layoutBuilder,
  }) : heights = null,
       controller = null,
       storageKey = null,
       padding = EdgeInsets.zero,
       findChildIndexCallback = null;

  final MeasuredRowHeights? heights;
  final ScrollController? controller;
  final Key? storageKey;
  final EdgeInsets padding;
  // An identity must change whenever its row's natural height can change.
  final List<Object> identities;
  final IndexedWidgetBuilder itemBuilder, layoutBuilder;
  final ChildIndexGetter? findChildIndexCallback;

  @override
  State<MeasuredListView> createState() => _MeasuredListViewState();
}

class _MeasuredListViewState extends State<MeasuredListView> {
  late final _localHeights = MeasuredRowHeights();
  MeasuredRowHeights get _heights => widget.heights ?? _localHeights;
  Object? _textLayout;
  Widget? _list;

  @override
  void initState() {
    super.initState();
    PaintingBinding.instance.systemFonts.addListener(_invalidateLayout);
  }

  void _invalidateLayout() => setState(() {
    _heights.clear();
    _list = null;
  });

  @override
  void didUpdateWidget(MeasuredListView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _list = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final defaults = DefaultTextStyle.of(context);
    _textLayout = (
      Theme.of(context),
      TelevisionScope.active(context),
      MediaQuery.textScalerOf(context),
      MediaQuery.boldTextOf(context),
      Directionality.of(context),
      Localizations.localeOf(context),
      defaults.style,
      defaults.textAlign,
      defaults.softWrap,
      defaults.overflow,
      defaults.maxLines,
      defaults.textWidthBasis,
      defaults.textHeightBehavior,
    );
  }

  @override
  Widget build(BuildContext context) => widget.controller == null
      ? SliverLayoutBuilder(
          builder: (context, constraints) =>
              _buildList(context, constraints.crossAxisExtent),
        )
      : LayoutBuilder(
          builder: (context, constraints) => _buildList(
            context,
            constraints.maxWidth - widget.padding.horizontal,
          ),
        );

  Widget _buildList(BuildContext context, double width) {
    final layout = (width, _textLayout);
    if (_heights._layout != layout) {
      _heights._layout = layout;
      _heights.clear();
      _list = null;
    }
    // Composer/keyboard height changes must not replace an otherwise
    // unchanged list or remeasure its loaded comments.
    final cached = _list;
    if (cached != null) return cached;
    final identities = widget.identities.toSet();
    final heights = _heights._values;
    heights.removeWhere((identity, _) => !identities.contains(identity));
    WidgetMeasurement? measurement;
    final extents = <double>[];
    try {
      for (final (index, identity) in widget.identities.indexed) {
        extents.add(
          heights.putIfAbsent(identity, () {
            measurement ??= WidgetMeasurement(context, width);
            return measurement!.height(widget.layoutBuilder(context, index));
          }),
        );
      }
    } finally {
      measurement?.dispose();
    }
    final delegate = _MeasuredDelegate(
      widget.itemBuilder,
      childCount: extents.length,
      findChildIndexCallback: widget.findChildIndexCallback,
      extent: extents.fold(0, (sum, height) => sum + height),
    );
    double itemExtent(int index, SliverLayoutDimensions _) => extents[index];
    return _list = widget.controller == null
        ? SliverVariedExtentList(
            delegate: delegate,
            itemExtentBuilder: itemExtent,
          )
        : ListView.custom(
            key: widget.storageKey,
            controller: widget.controller,
            padding: widget.padding,
            itemExtentBuilder: itemExtent,
            childrenDelegate: delegate,
          );
  }

  @override
  void dispose() {
    PaintingBinding.instance.systemFonts.removeListener(_invalidateLayout);
    super.dispose();
  }
}

class _MeasuredDelegate extends SliverChildBuilderDelegate {
  _MeasuredDelegate(
    super.builder, {
    required super.childCount,
    required super.findChildIndexCallback,
    required this.extent,
  });

  final double extent;

  // A varied-extent sliver also defaults to a visible-row average unless its
  // delegate supplies the measured total.
  @override
  double estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) => extent;
}
