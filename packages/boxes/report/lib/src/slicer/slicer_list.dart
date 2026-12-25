// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

/// A value of a Slicer's list.
typedef SlicerRow = ({Object? value, String label, bool isPicked, bool isMissing});

/// The height of a row of the list: 44 px on touch, and room for large text.
double slicerRowHeight(BuildContext context) {
  final metrics = NotedMetrics.of(context);
  final body = NotedTypography.of(context).body;
  final text = MediaQuery.textScalerOf(context).scale(body.fontSize!) * (body.height ?? 1.4);
  return math.max(metrics.touch ? metrics.touchTarget : metrics.row, (text + metrics.space2).ceilToDouble());
}

/// The values of a field with their checkboxes, as a sliver that builds what is
/// seen. The list is one stop of the Tab key: arrows, Home and End move in it,
/// Space toggles.
class SlicerList extends StatefulWidget {
  const SlicerList({
    super.key,
    required this.rows,
    required this.focusNode,
    required this.scroll,
    required this.enabled,
    required this.onToggle,
  });

  final List<SlicerRow> rows;
  final FocusNode focusNode;

  /// The view the list scrolls in.
  final ScrollController scroll;

  /// Whether a value can be picked.
  final bool enabled;
  final void Function(SlicerRow row) onToggle;

  @override
  State<SlicerList> createState() => _SlicerListState();
}

class _SlicerListState extends State<SlicerList> {
  int _cursor = 0;
  RenderSliver? _sliver;

  int get _at => _cursor.clamp(0, math.max(0, widget.rows.length - 1));

  void _move(int to) {
    if (widget.rows.isEmpty) return;
    setState(() => _cursor = to.clamp(0, widget.rows.length - 1));
    _reveal();
  }

  // Scrolls so that the row of the cursor is seen.
  void _reveal() {
    final sliver = _sliver, scroll = widget.scroll;
    if (sliver == null || !sliver.attached || !scroll.hasClients) return;
    final height = slicerRowHeight(context), mark = _markHeight(context);
    double extent(SlicerRow row) => height + (row.isMissing ? mark : 0);
    final top = widget.rows.take(_cursor).fold(sliver.constraints.precedingScrollExtent, (at, row) => at + extent(row));
    final position = scroll.position;
    final bottom = top + extent(widget.rows[_cursor]);
    final to = position.pixels.clamp(math.min(top, bottom - position.viewportDimension), top).toDouble();
    if (to != position.pixels) scroll.jumpTo(to.clamp(0, position.maxScrollExtent).toDouble());
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _move(_at + 1);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _move(_at - 1);
    } else if (key == LogicalKeyboardKey.home) {
      _move(0);
    } else if (key == LogicalKeyboardKey.end) {
      _move(widget.rows.length - 1);
    } else if (key == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent && widget.enabled && widget.rows.isNotEmpty) widget.onToggle(widget.rows[_at]);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final height = slicerRowHeight(context);
    return Focus(
      focusNode: widget.focusNode,
      onKeyEvent: _onKey,
      onFocusChange: (_) => setState(() {}),
      // A sliver can't hold a semantics node of its own.
      includeSemantics: false,
      child: SliverVariedExtentList.builder(
        itemExtentBuilder: (index, _) =>
            index < widget.rows.length ? height + (widget.rows[index].isMissing ? _markHeight(context) : 0) : null,
        itemCount: widget.rows.length,
        itemBuilder: (context, index) {
          _sliver = context.findAncestorRenderObjectOfType<RenderSliver>();
          return _row(context, index);
        },
      ),
    );
  }

  // What the line under a value that isn't in the data adds to its row.
  static double _markHeight(BuildContext context) {
    final small = NotedTypography.of(context).small;
    return (MediaQuery.textScalerOf(context).scale(small.fontSize!) * (small.height ?? 1.4)).ceilToDouble();
  }

  Widget _row(BuildContext context, int index) {
    final row = widget.rows[index];
    final metrics = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final colors = NotedColors.of(context);
    final type = NotedTypography.of(context);
    final isCursor = widget.focusNode.hasFocus && index == _at;
    final text = widget.enabled ? scheme.onSurface : scheme.onSurfaceVariant;
    void toggle() {
      widget.focusNode.requestFocus();
      setState(() => _cursor = index);
      if (widget.enabled) widget.onToggle(row);
    }

    return Semantics(
      container: true,
      checked: row.isPicked,
      enabled: widget.enabled,
      focusable: true,
      focused: isCursor,
      label: row.isMissing ? '${row.label}, not in the data' : row.label,
      onTap: widget.enabled ? toggle : null,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: toggle,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: isCursor ? colors.surfaceHover : null,
            borderRadius: metrics.borderMd,
            border: Border.all(color: isCursor ? scheme.primary : Colors.transparent),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: metrics.space1),
            child: Row(
              children: [
                Icon(
                  row.isPicked ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                  size: metrics.icon,
                  color: !widget.enabled
                      ? colors.textDisabled
                      : row.isPicked
                      ? scheme.primary
                      : scheme.onSurfaceVariant,
                ),
                SizedBox(width: metrics.space2),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        row.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.body.copyWith(color: text),
                      ),
                      // Under the value, so that neither cuts the other short.
                      if (row.isMissing)
                        Text(
                          'not in the data',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type.small.copyWith(color: scheme.onSurfaceVariant),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
