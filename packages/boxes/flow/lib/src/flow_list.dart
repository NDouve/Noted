// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_core/noted_core.dart';

import 'timeline_layout.dart';
import 'timeline_painter.dart';
import 'tracker_chips.dart';
import 'tracker_support.dart' show flowChipsOf;

/// The columns of the list beside the timeline.
enum FlowColumn {
  title('Title', 144),
  status('Status', 84),
  owner('Owner', 60),
  start('Start', 44),
  end('End', 44),
  progress('%', 24);

  const FlowColumn(this.heading, this.width);

  final String heading;
  final double width;

  /// The item field the column edits; null for status (a menu).
  String? get field => switch (this) {
    FlowColumn.title => 'title',
    FlowColumn.status => null,
    FlowColumn.owner => 'owner',
    FlowColumn.start => 'start',
    FlowColumn.end => 'end',
    FlowColumn.progress => 'progress',
  };
}

const List<String> _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// A stored date in short form ("1 Dec"), or the stored text when it isn't
/// a date.
String flowShortDate(String? stored) {
  if (stored == null) return '';
  final d = parseFlowDate(stored);
  if (d == null) return stored;
  final t = flowDateOf(d);
  return '${t.day} ${_months[t.month - 1]}';
}

/// The text a cell shows.
String flowCellText(FlowData data, FlowItem item, FlowColumn c) => switch (c) {
  FlowColumn.title => item.title,
  FlowColumn.status => data.statusesById[item.status]?.label ?? item.status ?? data.statusOf(item)?.label ?? '',
  FlowColumn.owner => item.owner ?? '',
  FlowColumn.start => flowShortDate(item.start),
  FlowColumn.end => flowShortDate(item.end),
  FlowColumn.progress => item.progress == null ? '' : '${item.progress}',
};

/// The text a cell's editor starts with: the stored value.
String flowCellEditText(FlowItem item, FlowColumn c) => switch (c) {
  FlowColumn.title => item.title,
  FlowColumn.status => '',
  FlowColumn.owner => item.owner ?? '',
  FlowColumn.start => item.start ?? '',
  FlowColumn.end => item.end ?? '',
  FlowColumn.progress => item.progress == null ? '' : '${item.progress}',
};

/// The key of the list's cell editor (the one text field it opens).
const ValueKey<String> flowCellEditorKey = ValueKey('flow-cell-editor');

/// The cell with keyboard focus or being edited.
@immutable
final class FlowCell {
  const FlowCell(this.itemId, this.column);

  final String itemId;
  final FlowColumn column;

  @override
  bool operator ==(Object other) => other is FlowCell && other.itemId == itemId && other.column == column;

  @override
  int get hashCode => Object.hash(itemId, column);
}

/// The list column: one row per lane heading and item of [layout], only the
/// visible ones built. It takes no input of its own when [editable] is
/// false.
class FlowList extends StatelessWidget {
  const FlowList({
    super.key,
    required this.data,
    required this.layout,
    required this.palette,
    required this.scrollY,
    required this.height,
    required this.selected,
    required this.matches,
    required this.editable,
    this.focus,
    this.editing,
    this.editor,
    this.editorFocus,
    this.onTapCell,
    this.onEditCell,
    this.onStatusTap,
    this.onEditDone,
    this.onEditBlur,
    this.onAddRow,
  });

  final FlowData data;
  final TimelineLayout layout;
  final FlowPalette palette;
  final double scrollY;

  /// The height of the rows' area (below the headings).
  final double height;
  final Set<String> selected;
  final Set<String> matches;
  final bool editable;
  final FlowCell? focus;
  final FlowCell? editing;
  final TextEditingController? editor;

  /// The open editor's focus node: the view focuses it, since the list itself
  /// has the focus when an editor opens (`autofocus` doesn't take it then).
  final FocusNode? editorFocus;

  /// A cell was tapped; [toggle] when Ctrl or Cmd was held.
  final void Function(FlowCell cell, {required bool toggle})? onTapCell;
  final void Function(FlowCell cell)? onEditCell;
  final void Function(String itemId, Offset global)? onStatusTap;

  /// The editor closed: [commit] false for Escape; [move] 1 or -1 for Tab and
  /// Shift+Tab, 0 for Enter.
  final void Function({required bool commit, required int move})? onEditDone;

  /// The editor of this cell lost focus without a tap or key: the draft is
  /// saved.
  final void Function(FlowCell cell)? onEditBlur;

  /// The touch "+" row at the end.
  final VoidCallback? onAddRow;

  static double get width => FlowColumn.values.fold(0.0, (w, c) => w + c.width);

  @override
  Widget build(BuildContext context) {
    final text = TextStyle(fontSize: 12, color: palette.text);
    final muted = TextStyle(fontSize: 11, color: palette.mutedText);
    final rows = layout.rows;
    final first = (scrollY / flowRowHeight).floor().clamp(0, rows.length);
    final last = ((scrollY + height) / flowRowHeight).ceil().clamp(0, rows.length);
    final children = <Widget>[
      for (var i = first; i < last; i++)
        Positioned(
          left: 0,
          right: 0,
          top: flowAxisHeight + rows[i].top - scrollY,
          height: flowRowHeight,
          child: _row(context, rows[i], text, muted),
        ),
      if (editable && onAddRow != null && layout.contentHeight + flowRowHeight > scrollY && layout.contentHeight < scrollY + height)
        Positioned(
          left: 0,
          right: 0,
          top: flowAxisHeight + layout.contentHeight - scrollY,
          height: flowRowHeight,
          child: GestureDetector(
            key: const ValueKey('flow-add-row'),
            behavior: HitTestBehavior.opaque,
            onTap: onAddRow,
            child: Padding(
              padding: const EdgeInsets.only(left: 8),
              child: Align(alignment: Alignment.centerLeft, child: Text('+ Add item', style: muted)),
            ),
          ),
        ),
      // The headings on top.
      Positioned(
        left: 0,
        right: 0,
        top: 0,
        height: flowAxisHeight,
        child: ColoredBox(
          color: palette.axis,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            physics: const NeverScrollableScrollPhysics(),
            child: Row(
              children: [
                for (final c in FlowColumn.values)
                  SizedBox(
                    width: c.width,
                    child: Padding(
                      padding: const EdgeInsets.only(left: 6),
                      child: Text(c.heading, style: muted, overflow: TextOverflow.ellipsis),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ];
    return ClipRect(
      child: ColoredBox(color: palette.background, child: Stack(children: children)),
    );
  }

  Widget _row(BuildContext context, TimelineRow row, TextStyle text, TextStyle muted) {
    final item = row.item;
    if (item == null) {
      return ColoredBox(
        color: palette.lane,
        child: Padding(
          padding: const EdgeInsets.only(left: 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(row.lane?.name ?? 'No lane', style: text.copyWith(fontWeight: FontWeight.w600)),
          ),
        ),
      );
    }
    final lit = selected.contains(item.id);
    return Container(
      key: ValueKey('flow-row-${item.id}'),
      decoration: BoxDecoration(
        color: lit ? palette.accent.withValues(alpha: 0.12) : null,
        border: Border(bottom: BorderSide(color: palette.grid.withValues(alpha: 0.4))),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        physics: const NeverScrollableScrollPhysics(),
        child: Row(
          children: [for (final c in FlowColumn.values) _cell(context, row, item, c, text, muted)],
        ),
      ),
    );
  }

  Widget _cell(BuildContext context, TimelineRow row, FlowItem item, FlowColumn c, TextStyle text, TextStyle muted) {
    final cell = FlowCell(item.id, c);
    final focused = focus == cell;
    Widget content;
    if (editing == cell && editor != null) {
      content = Focus(
        onFocusChange: (has) {
          if (!has) onEditBlur?.call(cell);
        },
        onKeyEvent: (node, e) {
          if (e is! KeyDownEvent) return KeyEventResult.ignored;
          if (e.logicalKey == LogicalKeyboardKey.tab) {
            onEditDone?.call(commit: true, move: HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
            return KeyEventResult.handled;
          }
          if (e.logicalKey == LogicalKeyboardKey.escape) {
            onEditDone?.call(commit: false, move: 0);
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        // A child's title keeps its indent while it is edited.
        child: Padding(
          padding: EdgeInsets.only(left: c == FlowColumn.title ? row.depth * 12.0 : 0),
          child: TextField(
            key: flowCellEditorKey,
            controller: editor,
            focusNode: editorFocus,
            autofocus: true,
            style: text,
            decoration: const InputDecoration(isDense: true, border: InputBorder.none, contentPadding: EdgeInsets.symmetric(vertical: 6)),
            onSubmitted: (_) => onEditDone?.call(commit: true, move: 0),
            onTapOutside: (_) => onEditDone?.call(commit: true, move: 0),
          ),
        ),
      );
    } else if (c == FlowColumn.status) {
      final status = data.statusOf(item);
      content = GestureDetector(
        key: ValueKey('flow-status-${item.id}'),
        behavior: HitTestBehavior.opaque,
        onTapUp: onStatusTap == null ? null : (d) => onStatusTap!(item.id, d.globalPosition),
        child: Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(color: palette.statusColor(data, status), shape: BoxShape.circle),
            ),
            const SizedBox(width: 4),
            Expanded(child: Text(flowCellText(data, item, c), style: muted, overflow: TextOverflow.ellipsis)),
          ],
        ),
      );
    } else {
      final value = flowCellText(data, item, c);
      final title = c == FlowColumn.title;
      content = LayoutBuilder(
        builder: (context, box) => Row(
        children: [
          if (title) SizedBox(width: row.depth * 12.0),
          if (title && row.loop) Text('↻ Loop ', style: muted.copyWith(color: palette.warning)),
          Expanded(
            flex: 3,
            child: Text(
              value,
              style: title ? text.copyWith(fontWeight: matches.contains(item.id) ? FontWeight.w600 : null) : muted,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (title && flowChipsOf(data, item).isNotEmpty)
            Flexible(
              flex: 2,
              // Never smaller than their own size: when the column is too narrow
              // the Priority is shown alone, then none (the tooltip and the item
              // editor still tell).
              child: Align(
                alignment: Alignment.centerRight,
                widthFactor: 1,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: flowChipWidgets(data, item, palette, room: (box.maxWidth - row.depth * 12.0) * 2 / 5 / MediaQuery.textScalerOf(context).scale(1)),
                ),
              ),
            ),
        ],
        ),
      );
    }
    return SizedBox(
      key: ValueKey('flow-cell-${item.id}-${c.name}'),
      width: c.width,
      height: flowRowHeight,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTapCell == null
            ? null
            : () {
                final k = HardwareKeyboard.instance;
                onTapCell!(cell, toggle: k.isControlPressed || k.isMetaPressed);
              },
        onDoubleTap: onEditCell == null ? null : () => onEditCell!(cell),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          alignment: Alignment.centerLeft,
          decoration: focused ? BoxDecoration(border: Border.all(color: palette.accent)) : null,
          child: content,
        ),
      ),
    );
  }
}
