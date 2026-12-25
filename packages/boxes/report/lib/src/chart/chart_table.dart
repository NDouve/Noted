// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' show SemanticsRole;

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ViewportOffset;
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart' show BoxScrollScope, NotedTypography;

import '../data/chart_query.dart';
import '../data/data_field.dart';
import '../data/query.dart' show DateBucket;
import '../data/query_result.dart';
import '../data/report_limits.dart';
import '../model/shown_value.dart' show groupTitle, noValueText;
import 'chart_card.dart';
import 'chart_data.dart';
import 'chart_format.dart';
import 'chart_labels.dart';
import 'chart_look.dart';
import 'chart_plot.dart' show CutLine;

/// A column; [isGroup] when it names the groups, and [isYears] when its numbers
/// are years.
typedef TableColumnData = ({
  String title,
  DataField? field,
  String? unit,
  DateBucket? bucket,
  bool isNumber,
  bool isYears,
  bool isGroup,
});

/// The columns and rows of a table, as text when they are asked for.
final class ChartTableData {
  factory ChartTableData(
    ChartQuery query,
    QueryResult result, {
    ChartWords words = const ChartWords(),
    ReportLimits limits = const ReportLimits(),
  }) {
    final isGrouped = query.columns.isEmpty;
    TableColumnData column(String? id, [DateBucket? bucket]) {
      final field = ChartData.fieldOf(query, id);
      return (
        title: withUnitTitle(groupTitle(field?.name ?? '', bucket), field?.unit),
        field: field,
        unit: field?.unit,
        bucket: bucket,
        isNumber: field?.type.isNumeric ?? false,
        isYears: result.isYears(id),
        isGroup: isGrouped,
      );
    }

    final columns = isGrouped
        ? [
            if (query.dimension != null) column(query.dimension, query.bucket),
            if (query.series != null) column(query.series),
            for (final measure in query.measures)
              () {
                final field = ChartData.fieldOf(query, measure.field), unit = words.unitOf(measure, field);
                return (
                  title: withUnitTitle(words.nameOf(measure, field), unit),
                  field: measure.aggregation.needsNumbers ? field : null,
                  unit: unit,
                  bucket: null,
                  isNumber: true,
                  isYears: result.isYears(measure.field, measure.aggregation),
                  isGroup: false,
                );
              }(),
          ]
        : [for (final id in query.columns) column(id)];
    // Rows that aren't groups are all there: only the ones in view cost
    // something.
    final count = isGrouped ? math.min(result.rows.length, limits.drawnGroups) : result.rows.length;
    return ChartTableData._(words, columns, result.rows, count);
  }

  ChartTableData._(this.words, this.columns, this._rows, this.rowCount);

  final ChartWords words;
  final List<TableColumnData> columns;
  final List<List<Object?>> _rows;

  /// The rows that are drawn, and all there are.
  final int rowCount;
  int get total => _rows.length;

  Object? valueAt(int row, int column) => _rows[row][column];

  /// The text of a cell. A missing value has a dash, unless it is that of a group.
  String textAt(int row, int column) {
    final value = _rows[row][column];
    if (value == null && !columns[column].isGroup) return noValueText;
    return value == '' ? '' : _textOf(value, columns[column]);
  }

  String _textOf(Object? value, TableColumnData column) => column.isGroup || value == ''
      ? words.groupOf(value, column.bucket)
      : words.textOf(value, column.field, isYear: column.isYears);

  /// What assistive technology and the details say of a cell.
  String spokenAt(int row, int column) {
    final value = _rows[row][column];
    if (value == null) return columns[column].isGroup ? textAt(row, column) : noValue;
    final text = columns[column].isNumber
        ? withUnit(textAt(row, column), columns[column].unit)
        : _textOf(value, columns[column]);
    return shortened(text);
  }

  String get summary =>
      'Table, ${groupDigits('$total')} ${total == 1 ? 'row' : 'rows'}, '
      '${columns.length} ${columns.length == 1 ? 'column' : 'columns'}.';

  static String withUnitTitle(String name, String? unit) => unit == null || unit.isEmpty ? name : '$name ($unit)';
}

typedef _Cell = ({int row, int column});

/// The rows of a table under a header that stays. It scrolls both ways, and
/// builds the cells that show.
class ChartTable extends StatefulWidget {
  const ChartTable(this.data, {super.key, this.offscreen = false});

  final ChartTableData data;
  final bool offscreen;

  /// How many cells were built, in all tables together, for the tests that
  /// count.
  static int builtCells = 0;

  @override
  State<ChartTable> createState() => ChartTableState();
}

class ChartTableState extends State<ChartTable> {
  final ScrollController _across = ScrollController(), _down = ScrollController();
  final FocusNode _focus = FocusNode(debugLabel: 'Table');
  final ChartLabels _labels = ChartLabels();

  /// The cell that was picked, and the one under the pointer.
  _Cell? _picked;
  _Cell? _hovered;

  /// The one of them that has a card, because its text is cut off.
  final ValueNotifier<_Cell?> _shown = ValueNotifier(null);

  List<double> _widths = const [];
  (ChartTableData, ChartLook)? _measured;
  _TableFrame? _frame;

  static const double _padding = 10;

  @visibleForTesting
  ({int row, int column})? get picked => _picked;

  @override
  void initState() {
    super.initState();
    _across.addListener(_scrolled);
    _down.addListener(_scrolled);
  }

  @override
  void didUpdateWidget(ChartTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.data, widget.data)) return;
    _picked = _hovered = null;
    _shown.value = null;
  }

  @override
  void dispose() {
    _across.dispose();
    _down.dispose();
    _focus.dispose();
    _labels.dispose();
    _shown.dispose();
    super.dispose();
  }

  TextStyle _styleOf(ChartLook look, TextStyle numeric, {required bool isHeader}) =>
      isHeader ? look.small.copyWith(fontWeight: FontWeight.w600) : numeric.copyWith(color: look.text);

  /// The width each column would like, from its header and a few of its rows.
  void _measure(ChartLook look, TextStyle numeric) {
    final data = widget.data;
    if (_measured case (final before, final beforeLook) when identical(before, data) && beforeLook == look) return;
    _measured = (data, look);
    _labels.begin();
    final body = _styleOf(look, numeric, isHeader: false), header = _styleOf(look, numeric, isHeader: true);
    final every = math.max(1, data.rowCount ~/ 100);
    _widths = [
      for (var column = 0; column < data.columns.length; column++)
        () {
          var longest = '';
          for (var row = 0; row < data.rowCount; row += every) {
            final text = data.textAt(row, column);
            if (text.length > longest.length) longest = text;
          }
          // Only the text of a column that can show is laid out; the others are
          // guessed at.
          double widthOf(String text, TextStyle style) => column < 24
              ? _labels.of(prefixOf(text, 60), look, style: style).width
              : math.min(text.length, 60) * 7.5 * look.scale;
          final widest = math.max(widthOf(longest, body), widthOf(data.columns[column].title, header));
          return (widest + 2 * _padding + 2).ceilToDouble().clamp(48.0 * look.scale, 260.0 * look.scale);
        }(),
    ];
    _labels.end();
  }

  void _show() => _shown.value = [_hovered, _picked].nonNulls.where(_isCut).firstOrNull;

  /// The cells move away from under their card.
  void _scrolled() => _hovered = _shown.value = null;

  /// Whether the text of [cell] is wider than its column. A number is made to
  /// fit.
  bool _isCut(_Cell cell) {
    final frame = _frame, data = widget.data;
    if (frame == null || data.columns[cell.column].isNumber) return false;
    final painter = TextPainter(
      text: TextSpan(text: prefixOf(shortened(data.textAt(cell.row, cell.column)), 400), style: frame.body),
      textDirection: TextDirection.ltr,
      textScaler: frame.look.scaler,
      maxLines: 1,
    )..layout();
    final isCut = painter.width > frame.widths[cell.column] - 2 * _padding;
    painter.dispose();
    return isCut;
  }

  ChartDetails _detailsOf(_Cell cell) => ChartDetails(widget.data.columns[cell.column].title, [
    (name: '', value: widget.data.spokenAt(cell.row, cell.column)),
  ]);

  void _pick(_Cell cell) {
    final frame = _frame!;
    void reveal(ScrollController controller, double start, double end) {
      if (!controller.hasClients) return;
      final position = controller.position, length = position.viewportDimension;
      final to = start < position.pixels || end - start > length
          ? start
          : (end > position.pixels + length ? end - length : position.pixels);
      if (to != position.pixels) controller.jumpTo(to.clamp(position.minScrollExtent, position.maxScrollExtent));
    }

    final left = frame.leftOf(cell.column);
    reveal(_across, left, left + frame.widths[cell.column]);
    reveal(_down, cell.row * frame.rowHeight, (cell.row + 1) * frame.rowHeight);
    setState(() {
      _picked = cell;
      _hovered = null;
    });
    _show();
  }

  void _drop() {
    if (_picked == null && _hovered == null) return;
    setState(() => _picked = _hovered = null);
    _show();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final at = _picked, keys = HardwareKeyboard.instance, isFar = keys.isControlPressed || keys.isMetaPressed;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (at == null) return KeyEventResult.ignored;
      _drop();
      return KeyEventResult.handled;
    }
    if (keys.isAltPressed || keys.isShiftPressed) return KeyEventResult.ignored;
    final rows = widget.data.rowCount, columns = widget.data.columns.length;
    final page = math.max(1, (_frame?.rows ?? 2) - 1);
    final (int, int)? by = switch (event.logicalKey) {
      LogicalKeyboardKey.home => (isFar ? -rows : 0, -columns),
      LogicalKeyboardKey.end => (isFar ? rows : 0, columns),
      _ when isFar => null,
      LogicalKeyboardKey.arrowLeft => (0, -1),
      LogicalKeyboardKey.arrowRight => (0, 1),
      LogicalKeyboardKey.arrowUp => (-1, 0),
      LogicalKeyboardKey.arrowDown => (1, 0),
      LogicalKeyboardKey.pageUp => (-page, 0),
      LogicalKeyboardKey.pageDown => (page, 0),
      _ => null,
    };
    if (by == null || rows == 0 || columns == 0 || _frame == null) return KeyEventResult.ignored;
    _pick(
      at == null && event.logicalKey != LogicalKeyboardKey.end
          ? (row: 0, column: 0)
          : (
              row: ((at?.row ?? 0) + by.$1).clamp(0, rows - 1),
              column: ((at?.column ?? 0) + by.$2).clamp(0, columns - 1),
            ),
    );
    return KeyEventResult.handled;
  }

  /// The cell at [at] in the body, below the header.
  _Cell? _cellAt(Offset at) {
    final frame = _frame;
    if (frame == null || at.dy < frame.headerHeight) return null;
    final row = (at.dy - frame.headerHeight + (_down.hasClients ? _down.offset : 0)) ~/ frame.rowHeight;
    var x = at.dx + (_across.hasClients ? _across.offset : 0);
    for (final (column, width) in frame.widths.indexed) {
      if (x < width) return row < widget.data.rowCount ? (row: row, column: column) : null;
      x -= width;
    }
    return null;
  }

  Rect _rectOf(_Cell cell) {
    final frame = _frame!;
    return Rect.fromLTWH(
      frame.leftOf(cell.column) - (_across.hasClients ? _across.offset : 0),
      frame.headerHeight + cell.row * frame.rowHeight - (_down.hasClients ? _down.offset : 0),
      frame.widths[cell.column],
      frame.rowHeight,
    );
  }

  @override
  Widget build(BuildContext context) {
    final look = ChartLook.of(context), numeric = NotedTypography.of(context).numeric;
    final data = widget.data;
    _measure(look, numeric);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: LayoutBuilder(
        builder: (context, constraints) {
          if (constraints.biggest.isEmpty) return const SizedBox();
          final rowHeight = (18 * look.scaler.scale(13) / 13 + 10).ceilToDouble();
          final headerHeight = look.line + 12;
          var size = constraints.biggest;
          var rows = data.rowCount, columns = data.columns.length;
          if (widget.offscreen) {
            // A picture can't be scrolled: it has whole rows and columns only.
            var left = size.width;
            columns = _widths.takeWhile((width) => (left -= width) >= -0.5).length;
            columns = math.max(1, columns);
            int fitting(double height) =>
                ((height - headerHeight) / rowHeight + 0.01).floor().clamp(rows == 0 ? 0 : 1, rows);
            final isAll = fitting(size.height) == data.total && columns == data.columns.length;
            rows = fitting(isAll ? size.height : size.height - CutLine.heightOf(look));
          }
          final cut = [
            ?ReportLimits.cutLine(rows, data.total),
            if (ReportLimits.cutLine(columns, data.columns.length) case final line?)
              '${line.substring(0, line.length - 1)} columns.',
          ].join(' ');
          if (cut.isNotEmpty) size = Size(size.width, math.max(0, size.height - CutLine.heightOf(look)));

          final wanted = _widths.take(columns).fold(0.0, (sum, width) => sum + width);
          // What is left over is shared out; one column of a picture may have to
          // be narrower than it would like.
          final grow = wanted <= size.width || (widget.offscreen && columns == 1) ? size.width / wanted : 1.0;
          final frame = _frame = _TableFrame(
            data: data,
            look: look,
            header: _styleOf(look, numeric, isHeader: true),
            body: _styleOf(look, numeric, isHeader: false),
            widths: [for (final width in _widths.take(columns)) width * grow],
            rowHeight: rowHeight,
            headerHeight: headerHeight,
            rowCount: rows,
            size: size,
          );
          final table = SizedBox.fromSize(size: size, child: widget.offscreen ? _still(frame) : _live(frame));
          // One shape with and without the line, so that the table keeps its
          // place in the tree.
          return ClipRect(
            child: OverflowBox(
              alignment: Alignment.topLeft,
              maxHeight: math.max(constraints.maxHeight, CutLine.heightOf(look)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [table, if (cut.isNotEmpty) CutLine(cut)],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _still(_TableFrame frame) => Semantics(
    container: true,
    explicitChildNodes: true,
    role: SemanticsRole.table,
    label: frame.data.summary,
    child: _TableWindow(frame: frame, across: ViewportOffset.zero(), down: ViewportOffset.zero()),
  );

  Widget _live(_TableFrame frame) {
    final body = Scrollable(
      controller: _across,
      axisDirection: AxisDirection.right,
      excludeFromSemantics: true,
      dragStartBehavior: DragStartBehavior.down,
      viewportBuilder: (context, across) => Scrollable(
        controller: _down,
        excludeFromSemantics: true,
        dragStartBehavior: DragStartBehavior.down,
        viewportBuilder: (context, down) => ListenableBuilder(
          listenable: Listenable.merge([across, down]),
          // The rows have to be the children of the table itself, so it takes
          // the scrolling of assistive technology too.
          builder: (context, child) => Semantics(
            container: true,
            explicitChildNodes: true,
            role: SemanticsRole.table,
            label: frame.data.summary,
            focusable: true,
            focused: _focus.hasFocus,
            onFocus: _focus.requestFocus,
            onScrollUp: _scroll(_down, 1, frame.scrollsDown),
            onScrollDown: _scroll(_down, -1, frame.scrollsDown),
            onScrollLeft: _scroll(_across, 1, frame.scrollsAcross),
            onScrollRight: _scroll(_across, -1, frame.scrollsAcross),
            child: child,
          ),
          child: _TableWindow(frame: frame, across: across, down: down, picked: _picked),
        ),
      ),
    );
    return ChartCardHost<_Cell>(
      shown: _shown,
      details: _detailsOf,
      anchor: _rectOf,
      child: Focus(
        focusNode: _focus,
        includeSemantics: false,
        onKeyEvent: _key,
        onFocusChange: (hasFocus) => hasFocus ? setState(() {}) : _drop(),
        child: TapRegion(
          onTapOutside: (_) => _drop(),
          child: MouseRegion(
            onHover: (event) {
              final cell = _cellAt(event.localPosition);
              if (cell == _hovered) return;
              _hovered = cell;
              _show();
            },
            onExit: (_) {
              _hovered = null;
              _show();
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTapUp: (details) {
                _focus.requestFocus();
                final cell = _cellAt(details.localPosition);
                cell == null ? _drop() : _pick(cell);
              },
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  border: _focus.hasFocus ? Border.all(color: frame.look.accent, width: 2) : null,
                  borderRadius: BorderRadius.circular(4),
                ),
                child: BoxScrollScope(
                  child: Builder(
                    builder: (context) => ScrollConfiguration(
                      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false, overscroll: false),
                      child: Scrollbar(
                        controller: _down,
                        notificationPredicate: (notification) => notification.depth == 1,
                        child: Scrollbar(controller: _across, child: body),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Scrolls most of a page [forward] or back, or null where there is no more
  /// of the [length] it scrolls. That is known before the first layout.
  VoidCallback? _scroll(ScrollController controller, int forward, double length) {
    final at = controller.hasClients ? controller.offset : 0.0;
    if (forward > 0 ? at >= length : at <= 0) return null;
    return () {
      final position = controller.position;
      final to = position.pixels + forward * position.viewportDimension * 0.8;
      controller.jumpTo(to.clamp(position.minScrollExtent, position.maxScrollExtent));
    };
  }
}

/// A table in one size.
final class _TableFrame {
  const _TableFrame({
    required this.data,
    required this.look,
    required this.header,
    required this.body,
    required this.widths,
    required this.rowHeight,
    required this.headerHeight,
    required this.rowCount,
    required this.size,
  });

  final ChartTableData data;
  final ChartLook look;
  final TextStyle header;
  final TextStyle body;
  final List<double> widths;
  final double rowHeight;
  final double headerHeight;
  final int rowCount;
  final Size size;

  double get width => leftOf(widths.length);
  double get bodyHeight => math.max(0, size.height - headerHeight);

  double get scrollsDown => math.max(0, rowCount * rowHeight - bodyHeight);
  double get scrollsAcross => math.max(0, width - size.width);

  /// The whole rows that show.
  int get rows => bodyHeight ~/ rowHeight;

  double leftOf(int column) => widths.take(column).fold(0, (sum, width) => sum + width);
}

/// The cells between two scroll offsets, and the header over them.
class _TableWindow extends StatefulWidget {
  const _TableWindow({required this.frame, required this.across, required this.down, this.picked});

  final _TableFrame frame;
  final ViewportOffset across;
  final ViewportOffset down;
  final _Cell? picked;

  @override
  State<_TableWindow> createState() => _TableWindowState();
}

class _TableWindowState extends State<_TableWindow> {
  late Listenable _offsets = Listenable.merge([widget.across, widget.down]);

  @override
  void initState() {
    super.initState();
    _offsets.addListener(_moved);
  }

  @override
  void didUpdateWidget(_TableWindow oldWidget) {
    super.didUpdateWidget(oldWidget);
    _offsets.removeListener(_moved);
    _offsets = Listenable.merge([widget.across, widget.down])..addListener(_moved);
  }

  @override
  void dispose() {
    _offsets.removeListener(_moved);
    super.dispose();
  }

  void _moved() => setState(() {});

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final frame = widget.frame, size = constraints.biggest;
      _fit(widget.across, size.width, frame.width);
      _fit(widget.down, frame.bodyHeight, frame.rowCount * frame.rowHeight);
      final x = widget.across.pixels, y = widget.down.pixels;
      final first = math.max(0, (y / frame.rowHeight).floor());
      final last = math.min(frame.rowCount - 1, ((y + frame.bodyHeight) / frame.rowHeight).ceil() - 1);
      final columns = <(int, double)>[];
      var left = -x;
      for (final (column, width) in frame.widths.indexed) {
        if (left + width > 0 && left < size.width) columns.add((column, left));
        left += width;
      }
      return ClipRect(
        child: Stack(
          children: [
            Positioned.fill(
              top: math.min(frame.headerHeight, size.height),
              child: ClipRect(
                child: Stack(
                  children: [
                    for (var row = first; row <= last; row++)
                      Positioned(
                        key: ValueKey(row),
                        left: 0,
                        right: 0,
                        top: row * frame.rowHeight - y,
                        height: frame.rowHeight,
                        child: _row(row, columns),
                      ),
                  ],
                ),
              ),
            ),
            Positioned(left: 0, right: 0, top: 0, height: frame.headerHeight, child: _row(-1, columns)),
          ],
        ),
      );
    },
  );

  static void _fit(ViewportOffset offset, double room, double length) {
    do {
      offset.applyViewportDimension(room);
    } while (!offset.applyContentDimensions(0, math.max(0, length - room)));
  }

  /// The header is row -1.
  Widget _row(int row, List<(int, double)> columns) {
    final frame = widget.frame, look = frame.look;
    return Semantics(
      container: true,
      explicitChildNodes: true,
      role: SemanticsRole.row,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: row < 0 ? look.surface : null,
          border: Border(bottom: BorderSide(color: row < 0 ? look.muted : look.grid)),
        ),
        child: Stack(
          children: [
            for (final (column, left) in columns)
              Positioned(
                key: ValueKey(column),
                left: left,
                width: frame.widths[column],
                top: 0,
                bottom: 0,
                child: _cell(row, column),
              ),
          ],
        ),
      ),
    );
  }

  Widget _cell(int row, int column) {
    ChartTable.builtCells++;
    final frame = widget.frame, data = frame.data, isHeader = row < 0;
    final isNumber = data.columns[column].isNumber, isPicked = widget.picked == (row: row, column: column);
    final title = data.columns[column].title;
    final text = shortened(isHeader ? title : data.textAt(row, column));
    final isMissing = !isHeader && data.valueAt(row, column) == null;
    Widget words = Text(
      text,
      style: isHeader ? frame.header : (isMissing ? frame.body.copyWith(color: frame.look.muted) : frame.body),
      textDirection: directionOf(text),
      textAlign: isNumber ? TextAlign.right : TextAlign.left,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
    );
    // Digits that are cut off would make another number.
    if (isNumber && !isHeader) {
      words = FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight, child: words);
    }
    return Semantics(
      container: true,
      role: isHeader ? SemanticsRole.columnHeader : SemanticsRole.cell,
      label: isHeader ? shortened(title) : data.spokenAt(row, column),
      selected: isPicked ? true : null,
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(border: isPicked ? Border.all(color: frame.look.accent, width: 2) : null),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: ChartTableState._padding),
          child: Align(alignment: isNumber ? Alignment.centerRight : Alignment.centerLeft, child: words),
        ),
      ),
    );
  }
}
