// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../collection_model.dart';
import 'cell_editor.dart';
import 'collection_cell_view.dart';
import 'collection_editor.dart';
import 'collection_scrollbar.dart';
import 'collection_tools.dart';
import 'record_actions.dart';
import 'table_geometry.dart';
import 'table_selection.dart';
import 'taken_press.dart';

/// The key of a table's cells and headings.
const Key recordTableKey = ValueKey('collection-table');

/// What a table asks of its box.
abstract interface class TableActions implements RecordActions {
  void addField();

  /// Shows a record as a form, over the table.
  void openRecord(String record);

  /// Opens the menu of the active field, below [at] (global).
  void fieldMenu(Rect at);

  /// Moves the selected records before the shown one at [place], or to the end.
  void moveRecordsTo(int place);

  /// Why records can't be moved now, or null.
  String? get moveProblem;

  void setWidth(String field, double width);
}

/// The records of a view as rows, and its fields as columns. Only the ones that
/// can be seen are built.
class RecordTable extends StatefulWidget {
  const RecordTable({
    super.key,
    required this.editor,
    required this.actions,
    required this.isEditing,
    required this.isActive,
    required this.isPicture,
    required this.grid,
    required this.cellField,
    required this.highlight,
    required this.canPickPage,
  });

  final CollectionEditor editor;
  final TableActions actions;

  /// Whether the records can be changed here.
  final bool isEditing;

  /// Whether the box is worked in, so the selection shows.
  final bool isActive;

  /// Drawn for an image: without scrollbars.
  final bool isPicture;

  /// The focus of the table, and that of the open cell editor.
  final FocusNode grid;
  final FocusNode cellField;

  /// The place in the list of choices that Enter takes.
  final ValueNotifier<int> highlight;
  final bool canPickPage;

  @override
  State<RecordTable> createState() => RecordTableState();
}

enum _ButtonKind { link, check, record }

/// The link or the checkbox of a cell, or the button that opens a record.
typedef _CellButton = ({_ButtonKind kind, String record, String field});

/// What a built cell was built from.
typedef _BuiltCell = ({
  CollectionRecord record,
  CollectionField field,
  int row,
  bool isActive,
  bool hasOpen,
  bool isEditing,
  Widget widget,
});

class RecordTableState extends State<RecordTable> with SingleTickerProviderStateMixin {
  Offset _scroll = Offset.zero;
  Size _size = Size.zero;
  late TableSizes _sizes;
  late int _reveals = _editor.reveals;
  String? _view;

  late final AnimationController _fling = AnimationController.unbounded(vsync: this)..addListener(_flung);
  Offset _flingFrom = Offset.zero;
  Offset _flingTo = Offset.zero;

  // The visible cells by record and field, kept while nothing in them changes,
  // so scrolling and selecting build only what is new.
  Map<(String, String), _BuiltCell> _cells = {};

  /// How many rows were built, all boxes together, for the tests that count
  /// work.
  @visibleForTesting
  static int rowsBuilt = 0;

  CollectionEditor get _editor => widget.editor;
  TableActions get _actions => widget.actions;

  /// The table as it is laid out now.
  TableWindow get window => _windowAt(_scroll);

  TableWindow _windowAt(Offset scroll) => TableWindow(
    TableGeometry(_editor.fields, resized: _resizing),
    _size,
    _editor.records.length,
    scroll,
    _sizes,
    canAdd: widget.isEditing,
  );

  /// How many whole rows can be seen.
  int get pageRows => math.max(1, window.cells.height ~/ _sizes.row);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final metrics = NotedMetrics.of(context), scaler = MediaQuery.textScalerOf(context);
    final target = metrics.touch ? metrics.touchTarget : 0.0;
    final recordButton = widget.isPicture ? 0.0 : math.max(collectionOpenWidth, target);
    _sizes = (
      row: math.max(math.max(28, target), scaler.scale(18) + 10).ceilToDouble(),
      heading: math.max(3, '${_editor.data.records.length}'.length) * scaler.scale(8) + 16 + recordButton,
      recordButton: recordButton,
      button: math.max(24, target),
    );
  }

  @override
  void didUpdateWidget(RecordTable oldWidget) {
    super.didUpdateWidget(oldWidget);
    didChangeDependencies();
  }

  @override
  void dispose() {
    _fling.dispose();
    super.dispose();
  }

  // Scrolling -----------------------------------------------------------------------

  bool _canScroll(Offset delta) {
    final now = window.scroll;
    return _windowAt(now + delta).scroll != now;
  }

  void _scrollBy(Offset delta) {
    final now = window.scroll, next = _windowAt(now + delta).scroll;
    if (next != now) setState(() => _scroll = next);
  }

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || HardwareKeyboard.instance.isControlPressed) return;
    var delta = event.scrollDelta;
    if (HardwareKeyboard.instance.isShiftPressed && delta.dx == 0) delta = Offset(delta.dy, 0);
    // At the end of the table the wheel is the canvas's, as in a flow box.
    if (!_canScroll(delta)) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) => _scrollBy(delta));
  }

  void _onPanZoomStart(PointerPanZoomStartEvent event) {
    if (_canScroll(const Offset(1, 1)) || _canScroll(const Offset(-1, -1))) TrackpadClaims.claim(event.pointer);
  }

  void _onPanZoomUpdate(PointerPanZoomUpdateEvent event) {
    if (TrackpadClaims.isClaimed(event.pointer)) _scrollBy(-event.localPanDelta);
  }

  void _flingBy(Offset speed) {
    final distance = speed.distance;
    if (distance < kMinFlingVelocity) return;
    _flingFrom = window.scroll;
    _flingTo = -speed / distance;
    _fling.animateWith(FrictionSimulation(0.135, 0, distance));
  }

  void _flung() {
    final before = window.scroll, next = _windowAt(_flingFrom + _flingTo * _fling.value).scroll;
    if (next == before) {
      if (_fling.value > 1) _fling.stop();
      return;
    }
    setState(() => _scroll = next);
  }

  // Pointer --------------------------------------------------------------------------

  // What the pressed mouse button drags.
  TableHit? _press;
  _CellButton? _pressButton;
  int? _pressPointer;
  Offset _pressAt = Offset.zero;
  bool _hasMoved = false;
  (String, double)? _resizing;
  double _resizeFrom = 0;

  // The place between rows that the dragged records go to.
  int? _drop;
  final Set<int> _fingers = {};
  Offset _handleGrip = Offset.zero;
  bool _touched = false;

  // A heading was tapped, so its column shows the handle of its width.
  bool _byHeading = false;
  (Duration, Offset)? _lastPress;
  final ValueNotifier<MouseCursor> _cursor = ValueNotifier(SystemMouseCursors.basic);

  bool get _modified {
    final keys = HardwareKeyboard.instance;
    return keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed;
  }

  // The active cell, when it shows the button that opens it.
  (int, int)? get _openCell {
    final record = _editor.activeRecord, field = _editor.activeField, s = _editor.selection;
    if (!widget.isActive || !s.isOne || record == null || field == null) return null;
    return _actions.canOpenLink(record, field.id) ? (s.row, s.column) : null;
  }

  // What a click or tap on [at] does besides selecting. It keeps the ids:
  // selecting can move the records.
  _CellButton? _buttonAt(TableHit hit, Offset at) {
    if (hit case RowHeadingHit(:final row, isOpen: true)) {
      return (kind: _ButtonKind.record, record: _editor.records[row], field: '');
    }
    if (hit is! CellHit) return null;
    final record = _editor.records[hit.row], field = _editor.fields[hit.column].$1;
    if (hit.isOpen || (!widget.isEditing && _actions.canOpenLink(record, field.id))) {
      return (kind: _ButtonKind.link, record: record, field: field.id);
    }
    return widget.isEditing && _isOnCheck(hit, at)
        ? (kind: _ButtonKind.check, record: record, field: field.id)
        : null;
  }

  void _runButton(_CellButton button) => switch (button.kind) {
    _ButtonKind.link => _actions.openLink(button.record, button.field),
    _ButtonKind.check => _actions.toggle(button.record, button.field),
    _ButtonKind.record => _actions.openRecord(button.record),
  };

  TableHit _hit(Offset at, {bool borders = true}) => window.hit(at, borders: borders, open: _openCell);

  // Whether [at] is on the box of the checkbox at [hit].
  bool _isOnCheck(CellHit hit, Offset at) =>
      _editor.fields[hit.column].$1.type == CollectionFieldType.checkbox &&
      at.dx <
          window.x(hit.column) + math.max(collectionCellPadding + 22, widget.isEditing && _touched ? _sizes.button : 0);

  void _onHover(PointerHoverEvent event) {
    final at = event.localPosition, hit = _hit(at);
    if (!widget.isEditing) {
      _cursor.value = _buttonAt(hit, at) == null ? SystemMouseCursors.basic : SystemMouseCursors.click;
      return;
    }
    _cursor.value = switch (hit) {
      ColumnBorderHit() => SystemMouseCursors.resizeColumn,
      RowHeadingHit(isOpen: false) => _actions.moveProblem == null ? SystemMouseCursors.grab : SystemMouseCursors.basic,
      RowHeadingHit() || CellHit(isOpen: true) || AddRecordHit() || AddFieldHit() || ColumnHeadingHit() => SystemMouseCursors.click,
      CellHit() => SystemMouseCursors.cell,
      _ => SystemMouseCursors.basic,
    };
  }

  void _onDown(PointerDownEvent event) {
    _fling.stop();
    if (event.kind != PointerDeviceKind.mouse) {
      _fingers.add(event.pointer);
      return;
    }
    final at = event.localPosition, hit = _hit(at);
    if (!widget.isEditing) {
      if (event.buttons == kPrimaryButton && !_modified) _pressed(event, hit);
      return;
    }
    _touched = false;
    if (event.buttons == kSecondaryMouseButton) {
      // The context menu acts on what is under the pointer.
      if (!_isInSelection(hit) && !_selectHit(hit)) return takePress(event);
      if (_editor.draft == null) widget.grid.requestFocus();
      return;
    }
    if (event.buttons != kPrimaryButton || _modified) return;
    final last = _lastPress;
    _lastPress = (event.timeStamp, event.position);
    if (last != null &&
        hit is CellHit &&
        !hit.isOpen &&
        _editor.fields[hit.column].$1.type != CollectionFieldType.checkbox &&
        event.timeStamp - last.$1 < kDoubleTapTimeout &&
        // Well under a row, so two quick clicks on neighbours are two clicks.
        (event.position - last.$2).distance < 6) {
      _lastPress = null;
      if (_editor.draft == null && _editor.selection == TableSelection(hit.row, hit.column)) _actions.edit();
      return;
    }
    if (!_editor.commitDraft()) return;
    _pressed(event, hit);
    widget.grid.requestFocus();
    if (hit is ColumnBorderHit) {
      _resizeFrom = at.dx - window.geometry.widthOf(hit.column);
    } else if (HardwareKeyboard.instance.isShiftPressed) {
      _extendTo(hit);
    } else if (hit is! RowHeadingHit || hit.isOpen || !_isInSelection(hit)) {
      _selectHit(hit);
    }
  }

  void _pressed(PointerDownEvent event, TableHit hit) {
    _press = hit;
    _pressButton = _buttonAt(hit, event.localPosition);
    _pressPointer = event.pointer;
    _pressAt = event.localPosition;
    _hasMoved = false;
  }

  int get _lastColumn => math.max(0, _editor.fields.length - 1);
  int get _lastRow => math.max(0, _editor.records.length - 1);

  bool _isInSelection(TableHit hit) {
    final s = _editor.selection;
    return switch (hit) {
      CellHit(:final row, :final column) => s.contains(row, column),
      RowHeadingHit(:final row) => s.left == 0 && s.right == _lastColumn && s.contains(row, 0),
      ColumnHeadingHit(:final column) ||
      ColumnBorderHit(:final column) => s.top == 0 && s.bottom == _lastRow && s.contains(0, column),
      _ => false,
    };
  }

  // False when [hit] isn't selected, because of what the draft came to.
  bool _selectHit(TableHit hit) {
    _byHeading = hit is ColumnHeadingHit;
    return switch (hit) {
      CellHit(:final row, :final column) => _editor.select(TableSelection(row, column)),
      // The field stays, to come back to.
      RowHeadingHit(:final row, isOpen: true) => _editor.select(TableSelection(row, _editor.selection.column)),
      RowHeadingHit(:final row) => _editor.select(TableSelection.range(row, 0, row, _lastColumn), show: false),
      ColumnHeadingHit(:final column) ||
      ColumnBorderHit(:final column) => _editor.select(TableSelection.range(0, column, _lastRow, column), show: false),
      CornerHit() => _editor.select(TableSelection.range(0, 0, _lastRow, _lastColumn), show: false),
      _ => _editor.commitDraft(),
    };
  }

  void _extendTo(TableHit hit) {
    final s = _editor.selection;
    switch (hit) {
      case CellHit(:final row, :final column):
        _editor.select(s.to(row, column));
      case RowHeadingHit(:final row):
        _editor.select(TableSelection.range(s.row, 0, row, _lastColumn), show: false);
      case ColumnHeadingHit(:final column):
        _editor.select(TableSelection.range(0, s.column, _lastRow, column), show: false);
      default:
        break;
    }
  }

  void _onMove(PointerMoveEvent event) {
    if (event.pointer != _pressPointer) return;
    final at = event.localPosition;
    if (!_hasMoved && (at - _pressAt).distance < 4) return;
    _hasMoved = true;
    if (!widget.isEditing) return;
    switch (_press!) {
      case ColumnBorderHit(:final column):
        _resizeTo(column, at.dx - _resizeFrom);
      case CellHit(isOpen: false):
        if (window.dragged(at) case (final row, final column)) {
          final s = _editor.selection;
          if (row != s.toRow || column != s.toColumn) _editor.select(s.to(row, column));
        }
      case ColumnHeadingHit():
        if (window.dragged(at) case (_, final column)) _extendTo(ColumnHeadingHit(column));
      case RowHeadingHit():
        if (HardwareKeyboard.instance.isShiftPressed) return;
        if (_actions.moveProblem case final problem?) {
          if (_editor.notice?.text != problem) _editor.say(problem);
          return;
        }
        final area = window.cells;
        if (at.dy > area.bottom) _scrollBy(Offset(0, _sizes.row));
        if (at.dy < area.top) _scrollBy(Offset(0, -_sizes.row));
        setState(() => _drop = window.dropAt(at.dy.clamp(area.top, area.bottom)));
      default:
        break;
    }
  }

  void _resizeTo(int column, double width) => setState(
    () => _resizing = (
      _editor.fields[column].$1.id,
      width.clamp(minCollectionColumnWidth, maxCollectionColumnWidth).roundToDouble(),
    ),
  );

  void _endResize({required bool write}) {
    final resized = _resizing;
    if (resized == null) return;
    setState(() => _resizing = null);
    if (write) _actions.setWidth(resized.$1, resized.$2);
  }

  void _onUp(PointerEvent event) {
    _fingers.remove(event.pointer);
    if (event.pointer != _pressPointer) return;
    final press = _press!, button = _pressButton, drop = _drop, isUp = event is PointerUpEvent;
    _press = null;
    _pressButton = null;
    _pressPointer = null;
    _endResize(write: isUp);
    if (drop != null) {
      setState(() => _drop = null);
      if (isUp) _actions.moveRecordsTo(drop);
      return;
    }
    if (!isUp || _hasMoved) return;
    if (button != null) {
      _runButton(button);
    } else if (press is RowHeadingHit) {
      if (widget.isEditing && !HardwareKeyboard.instance.isShiftPressed) _selectHit(press);
    } else if (widget.isEditing) {
      _tapped(press);
    }
  }

  // The buttons of the table itself.
  void _tapped(TableHit hit) {
    switch (hit) {
      case AddRecordHit():
        _actions.addRecord();
      case AddFieldHit():
        _actions.addField();
      case ColumnHeadingHit(:final column, isMenu: true):
        _showMenu(column);
      default:
        break;
    }
  }

  void _showMenu(int column) {
    if (!_editor.select(TableSelection.range(0, column, _lastRow, column), show: false)) return;
    final box = context.findRenderObject()! as RenderBox, w = window;
    final at = Rect.fromLTWH(w.x(column), 0, w.geometry.widthOf(column), _sizes.row);
    _actions.fieldMenu(Rect.fromPoints(box.localToGlobal(at.topLeft), box.localToGlobal(at.bottomRight)));
  }

  void _onTap(TapUpDetails details) {
    final at = details.localPosition, hit = _hit(at, borders: false);
    if (!widget.isEditing) {
      if (_buttonAt(hit, at) case final button?) _runButton(button);
      return;
    }
    _touched = true;
    final button = _buttonAt(hit, at);
    if (hit is CellHit && _isActiveCell(hit)) {
      if (_editor.draft == null) button == null ? _actions.edit() : _runButton(button);
      return;
    }
    if (!_selectHit(hit)) return;
    widget.grid.requestFocus();
    button == null ? _tapped(hit) : _runButton(button);
    setState(() {});
  }

  bool _isActiveCell(CellHit hit) =>
      widget.isActive && _editor.selection == TableSelection(hit.row, hit.column);

  // A screen reader's tap: it selects, and on the active cell it edits, as a
  // finger does.
  void _activate(String record, String field) {
    final hit = CellHit(_editor.rowOf(record), _editor.columnOf(field));
    if (!_isActiveCell(hit)) {
      if (_selectHit(hit)) widget.grid.requestFocus();
    } else if (_editor.draft == null) {
      _actions.edit();
    }
  }

  // Build ----------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      // The scrollbars are beside the cells; a picture has none.
      final bars = widget.isPicture ? 0.0 : collectionScrollbarSize;
      _size = Size(math.max(0, box.maxWidth - bars), math.max(0, box.maxHeight - bars));
      final view = _editor.view?.id;
      if (view != _view) {
        _view = view;
        _scroll = _editor.scrolls[view] ?? Offset.zero;
        _reveals = _editor.reveals - 1;
      }
      if (_reveals != _editor.reveals) {
        _reveals = _editor.reveals;
        final s = _editor.selection;
        _scroll = window.showing(s.toRow, s.toColumn);
      }
      final w = window;
      _scroll = w.scroll;
      if (view != null) _editor.scrolls[view] = _scroll;
      return _table(context, w, box.biggest);
    },
  );

  Widget _table(BuildContext context, TableWindow w, Size box) {
    final scheme = Theme.of(context).colorScheme;
    final showSelection = widget.isEditing && widget.isActive;
    final cells = w.cells;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerSignal: _onSignal,
      onPointerPanZoomStart: _onPanZoomStart,
      onPointerPanZoomUpdate: _onPanZoomUpdate,
      child: ClipRect(
        child: Stack(
          children: [
            Positioned(
              left: 0,
              top: 0,
              width: w.size.width,
              height: w.size.height,
              child: Listener(
                onPointerDown: _onDown,
                onPointerMove: _onMove,
                onPointerUp: _onUp,
                onPointerCancel: _onUp,
                onPointerHover: _onHover,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  excludeFromSemantics: true,
                  supportedDevices: const {
                    PointerDeviceKind.touch,
                    PointerDeviceKind.stylus,
                    PointerDeviceKind.invertedStylus,
                    PointerDeviceKind.unknown,
                  },
                  onTapUp: _onTap,
                  onPanUpdate: (details) {
                    if (_fingers.length < 2) _scrollBy(-details.delta);
                  },
                  onPanEnd: (details) => _flingBy(details.velocity.pixelsPerSecond),
                  child: ValueListenableBuilder(
                    valueListenable: _cursor,
                    builder: (context, cursor, child) =>
                        MouseRegion(cursor: cursor, child: child),
                    child: RepaintBoundary(child: _grid(context, w, showSelection)),
                  ),
                ),
              ),
            ),
            if (_drop case final drop?)
              Positioned(
                left: 0,
                top: w.y(drop) - 1.5,
                width: w.size.width,
                height: 3,
                child: IgnorePointer(
                  child: ColoredBox(key: const ValueKey('collection-drop'), color: scheme.primary),
                ),
              ),
            if (_touched && showSelection && _editor.draft == null) ..._handles(context, w),
            if (_editor.draft != null) _draftEditor(context, w, box),
            if (!widget.isPicture) ...[
              CollectionScrollbar(
                axis: Axis.vertical,
                track: Rect.fromLTRB(w.size.width, _sizes.row, box.width, w.size.height),
                view: cells.height,
                extent: w.extent.height,
                offset: w.scroll.dy,
                onScroll: (delta) => _scrollBy(Offset(0, delta)),
              ),
              CollectionScrollbar(
                axis: Axis.horizontal,
                track: Rect.fromLTRB(_sizes.heading, w.size.height, w.size.width, box.height),
                view: cells.width,
                extent: w.extent.width,
                offset: w.scroll.dx,
                onScroll: (delta) => _scrollBy(Offset(delta, 0)),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _grid(BuildContext context, TableWindow w, bool showSelection) {
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    final cells = w.cells, line = BorderSide(color: scheme.outlineVariant);
    final s = _editor.selection;
    final hasCells = _editor.records.isNotEmpty && _editor.fields.isNotEmpty;
    // [area] in the table, with children placed in the table's own coordinates.
    Widget region(Rect area, List<Widget> children, {Color? color}) => Positioned.fromRect(
      rect: area,
      child: ColoredBox(
        color: color ?? Colors.transparent,
        child: ClipRect(child: Stack(children: children)),
      ),
    );
    // The cells are two regions side by side: the pinned column, and the ones
    // that scroll.
    final edge = cells.left + w.pinned;
    final shownCells = _visibleCells(w, edge, showSelection);
    Widget cellRegion(Rect area, {required bool isPinned}) {
      final origin = area.topLeft;
      // The selection is drawn in each region it covers, and named in the one
      // it starts in.
      final isSelected = showSelection && hasCells && (isPinned ? w.isPinned(s.left) : !w.isPinned(s.right));
      return region(area, [
        ...isPinned ? shownCells.pinned : shownCells.scrolled,
        if (widget.isEditing && isPinned == (w.pinned > 0)) _addRecord(context, w, origin),
        if (!isPinned && _editor.records.isEmpty && _editor.data.records.isNotEmpty)
          Positioned(
            left: 0,
            right: 0,
            top: widget.isEditing ? w.sizes.row : 0,
            child: IgnorePointer(
              child: Padding(
                padding: EdgeInsets.all(NotedMetrics.of(context).space3),
                child: Text('No records match.', style: type.small.copyWith(color: scheme.onSurfaceVariant)),
              ),
            ),
          ),
        if (isSelected)
          Positioned.fromRect(
            rect: w.rectOf(s.top, s.left, s.bottom, s.right).shift(-origin),
            child: IgnorePointer(
              child: DecoratedBox(
                key: isPinned == w.isPinned(s.left) ? const ValueKey('collection-selection') : null,
                decoration: BoxDecoration(
                  color: s.isOne ? null : scheme.primary.withValues(alpha: 0.1),
                  border: Border.all(color: scheme.primary, width: 2),
                ),
              ),
            ),
          ),
      ]);
    }

    Widget headingRegion(Rect area, {required bool isPinned}) => region(area, color: scheme.surfaceContainerLow, [
      for (final column in w.shownColumns)
        if (w.isPinned(column) == isPinned)
          Positioned(
            key: ValueKey('collection-heading-${_editor.fields[column].$1.id}'),
            left: w.x(column) - area.left,
            top: 0,
            width: w.geometry.widthOf(column),
            height: _sizes.row,
            child: _heading(w, column, showSelection),
          ),
      if (!isPinned && widget.isEditing)
        Positioned(
          left: w.x(w.geometry.columns) - area.left,
          top: 0,
          width: _sizes.button,
          height: _sizes.row,
          child: Tooltip(
            message: 'Add field',
            triggerMode: TooltipTriggerMode.manual,
            child: Semantics(
              button: true,
              label: 'Add field',
              onTap: _actions.addField,
              child: Icon(
                Icons.add_rounded,
                key: const ValueKey('collection-add-field'),
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
    ]);
    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Table ${_editor.view?.name ?? ''}',
      child: Stack(
        key: recordTableKey,
        children: [
          if (w.pinned > 0) cellRegion(Rect.fromLTRB(cells.left, cells.top, edge, cells.bottom), isPinned: true),
          cellRegion(Rect.fromLTRB(edge, cells.top, cells.right, cells.bottom), isPinned: false),
          if (w.pinned > 0) headingRegion(Rect.fromLTRB(cells.left, 0, edge, _sizes.row), isPinned: true),
          headingRegion(Rect.fromLTRB(edge, 0, cells.right, _sizes.row), isPinned: false),
          region(Rect.fromLTRB(0, cells.top, cells.left, cells.bottom), color: scheme.surfaceContainerLow, [
            for (var row = w.firstRow; row <= w.lastRow; row++)
              Positioned(
                left: 0,
                top: w.y(row) - cells.top,
                width: _sizes.heading,
                height: _sizes.row,
                child: _rowHeading(context, row, showSelection),
              ),
          ]),
          Positioned(
            left: 0,
            top: 0,
            width: cells.left,
            height: cells.top,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                border: Border(right: line, bottom: line),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _heading(TableWindow w, int column, bool showSelection) {
    final field = _editor.fields[column].$1, s = _editor.selection;
    return CollectionHeadingView(
      field: field,
      isSelected: showSelection && column >= s.left && column <= s.right,
      sort: _editor.view!.sort.where((sort) => sort.field == field.id).firstOrNull,
      menuWidth: w.hasMenu(column) ? _sizes.button : 0,
      hasIcon: w.geometry.widthOf(column) >= 2 * _sizes.button + 48,
      onSelect: widget.isEditing
          ? () {
              widget.grid.requestFocus();
              _selectHit(ColumnHeadingHit(column));
            }
          : null,
      onMenu: () => _showMenu(column),
    );
  }

  Widget _rowHeading(BuildContext context, int row, bool showSelection) {
    rowsBuilt++;
    final scheme = Theme.of(context).colorScheme;
    final s = _editor.selection, line = BorderSide(color: scheme.outlineVariant);
    final isSelected = showSelection && row >= s.top && row <= s.bottom;
    final heading = Semantics(
      container: true,
      selected: isSelected,
      label: 'Record ${row + 1}',
      onTap: widget.isEditing
          ? () {
              widget.grid.requestFocus();
              _selectHit(RowHeadingHit(row));
            }
          : null,
      excludeSemantics: true,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(right: _sizes.recordButton == 0 ? line : BorderSide.none, bottom: line),
        ),
        child: Center(
          child: Text(
            '${row + 1}',
            maxLines: 1,
            style: NotedTypography.of(context).small.copyWith(
              color: isSelected ? scheme.primary : scheme.onSurfaceVariant,
              fontWeight: isSelected ? FontWeight.w600 : null,
            ),
          ),
        ),
      ),
    );
    final problem = widget.isEditing ? _actions.moveProblem : null;
    final number = problem == null
        ? heading
        : Tooltip(message: problem, triggerMode: TooltipTriggerMode.manual, child: heading);
    if (_sizes.recordButton == 0) return number;
    final id = _editor.records[row];
    return Row(
      children: [
        Expanded(child: number),
        Tooltip(
          message: CollectionTool.openRecord.tooltip,
          triggerMode: TooltipTriggerMode.manual,
          excludeFromSemantics: true,
          child: Semantics(
            container: true,
            button: true,
            label: 'Open record ${row + 1}',
            onTap: () => _actions.openRecord(id),
            child: Container(
              key: ValueKey('collection-open-$id'),
              width: _sizes.recordButton,
              height: _sizes.row,
              decoration: BoxDecoration(border: Border(right: line, bottom: line)),
              child: Icon(Icons.open_in_full_rounded, size: 12, color: scheme.onSurfaceVariant),
            ),
          ),
        ),
      ],
    );
  }

  // The cells that show, each placed in its region: the pinned column's, and the
  // scrolled ones', which starts at [edge].
  ({List<Widget> pinned, List<Widget> scrolled}) _visibleCells(TableWindow w, double edge, bool showSelection) {
    final data = _editor.data, s = _editor.selection, open = _openCell;
    final now = <(String, String), _BuiltCell>{};
    final pinned = <Widget>[], scrolled = <Widget>[];
    for (var row = w.firstRow; row <= w.lastRow; row++) {
      final id = _editor.records[row], record = data.record(id)!;
      for (final column in w.shownColumns) {
        final field = _editor.fields[column].$1, key = (id, field.id);
        final isActive = showSelection && row == s.row && column == s.column;
        final hasOpen = open == (row, column);
        var cell = _cells[key];
        if (cell == null ||
            !identical(cell.record, record) ||
            !identical(cell.field, field) ||
            cell.row != row ||
            cell.isActive != isActive ||
            cell.hasOpen != hasOpen ||
            cell.isEditing != widget.isEditing) {
          cell = (
            record: record,
            field: field,
            row: row,
            isActive: isActive,
            hasOpen: hasOpen,
            isEditing: widget.isEditing,
            widget: CollectionCellView(
              field: field,
              record: record,
              row: row,
              isActive: isActive,
              hasOpen: hasOpen,
              onTap: widget.isEditing
                  ? () => _activate(id, field.id)
                  : _actions.canOpenLink(id, field.id)
                  ? () => _actions.openLink(id, field.id)
                  : null,
              tapHint: !widget.isEditing
                  ? 'open'
                  : isActive
                  ? 'edit'
                  : 'select',
            ),
          );
        }
        now[key] = cell;
        (w.isPinned(column) ? pinned : scrolled).add(
          Positioned.fromRect(
            key: ValueKey('collection-cell-$id-${field.id}'),
            rect: w.cellRect(row, column).shift(Offset(w.isPinned(column) ? -w.sizes.heading : -edge, -w.sizes.row)),
            child: cell.widget,
          ),
        );
      }
    }
    _cells = now;
    return (pinned: pinned, scrolled: scrolled);
  }

  Widget _addRecord(BuildContext context, TableWindow w, Offset origin) {
    final scheme = Theme.of(context).colorScheme;
    return Positioned(
      // Under the pinned column when there is one.
      left: w.sizes.heading - origin.dx,
      width: w.pinned > 0 ? w.pinned : w.cells.width,
      top: w.y(w.rows) - origin.dy,
      height: _sizes.row,
      child: Semantics(
        container: true,
        button: true,
        label: 'Add record',
        onTap: _actions.addRecord,
        excludeSemantics: true,
        child: Row(
          key: const ValueKey('collection-add-record'),
          children: [
            const SizedBox(width: collectionCellPadding),
            Icon(Icons.add_rounded, size: 16, color: scheme.onSurfaceVariant),
            SizedBox(width: NotedMetrics.of(context).space1),
            Flexible(
              child: Text(
                'Add record',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: NotedTypography.of(context).small.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // The open cell editor, over its cell, or at the bottom of the table when the
  // cell is gone.
  Widget _draftEditor(BuildContext context, TableWindow w, Size box) {
    final scheme = Theme.of(context).colorScheme;
    final draft = _editor.draft!;
    final row = _editor.rowOf(draft.record), column = _editor.columnOf(draft.field);
    final field = _editor.draftField!, choices = field.type?.hasChoices ?? false;
    final long = field.type == CollectionFieldType.longText;
    final Rect cell;
    if (row < 0 || column < 0) {
      cell = Rect.fromLTWH(0, math.max(0, w.size.height - _sizes.row), w.size.width, _sizes.row);
    } else if (w.shows(row, column)) {
      cell = w.cellRect(row, column);
    } else {
      // It stays in the tree, out of sight, so it keeps the keyboard.
      cell = Rect.fromLTWH(-4000, 0, 200, _sizes.row);
    }
    final hasPick =
        field.type == CollectionFieldType.date || (field.type == CollectionFieldType.page && widget.canPickPage);
    final least = choices || long
        ? 260.0
        : hasPick
        ? 120 + _sizes.button
        : 0.0;
    final isHere = cell.left > -4000;
    final width = math.min(math.max(cell.width, least), isHere ? w.size.width : 260.0);
    final left = isHere ? math.max(0.0, math.min(cell.left, w.size.width - width)) : cell.left;
    final room = isHere ? w.size.width - left : width;
    final below = box.height - cell.bottom, above = cell.top;
    final isUp = choices ? below < 4 * _sizes.row && above > below : long && above > below + cell.height;
    final input = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: cell.height,
        maxHeight: math.max(
          cell.height,
          choices ? 3 * _sizes.row : (isUp ? cell.bottom : box.height - math.max(0, cell.top)),
        ),
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        widthFactor: 1,
        heightFactor: 1,
        child: CollectionValueEditor(
          field: field,
          text: _editor.text,
          focus: widget.cellField,
          readOnly: !widget.isEditing,
          onDone: _actions.draftDone,
          onPickDate: _actions.pickDate,
          onPickPage: widget.canPickPage ? _actions.pickPage : null,
        ),
      ),
    );
    Widget content = input;
    if (choices) {
      final list = ConstrainedBox(
        constraints: BoxConstraints(maxHeight: math.max(_sizes.row, math.min(240, (isUp ? above : below) - 4))),
        child: ChoiceList(
          field: field,
          text: _editor.text,
          highlight: widget.highlight,
          chosen: _editor.draftChoices,
          onPick: _actions.pickChoice,
          onCreate: _actions.createChoice,
        ),
      );
      final line = Divider(height: 1, thickness: 1, color: scheme.outlineVariant);
      content = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: isUp ? [list, line, input] : [input, line, list],
      );
    }
    return Positioned(
      // The number of handles before it changes, and the field must keep its text
      // and caret.
      key: const ValueKey('collection-cell-editor-place'),
      left: left,
      top: isUp ? null : cell.top,
      bottom: isUp ? box.height - cell.bottom : null,
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: width, maxWidth: choices || long ? width : math.max(width, room)),
        child: _maybeIntrinsic(
          isFixed: choices || long,
          child: Material(
            color: scheme.surface,
            shape: RoundedRectangleBorder(side: BorderSide(color: scheme.primary, width: 2)),
            child: content,
          ),
        ),
      ),
    );
  }

  // A text's editor grows with the text; the others have their width.
  static Widget _maybeIntrinsic({required bool isFixed, required Widget child}) =>
      isFixed ? child : IntrinsicWidth(child: child);

  // The handles that extend a selection on touch, at two of its corners, and the
  // one that sets the width of the active column.
  List<Widget> _handles(BuildContext context, TableWindow w) {
    final s = _editor.selection;
    if (_editor.fields.isEmpty) return const [];
    final reach = NotedMetrics.of(context).touchTarget;
    final scheme = Theme.of(context).colorScheme;
    RenderBox table() => context.findRenderObject()! as RenderBox;
    Widget dot(
      Offset at,
      Key key,
      GestureDragStartCallback onStart,
      GestureDragUpdateCallback onUpdate, [
      GestureDragEndCallback? onEnd,
    ]) => Positioned(
      left: at.dx - reach / 2,
      top: at.dy - reach / 2,
      width: reach,
      height: reach,
      child: GestureDetector(
        key: key,
        // It covers cells, and a tap is theirs; a drag is the handle's, which
        // is asked first.
        behavior: HitTestBehavior.translucent,
        excludeFromSemantics: true,
        dragStartBehavior: DragStartBehavior.down,
        onPanStart: onStart,
        onPanUpdate: onUpdate,
        onPanEnd: onEnd,
        child: IgnorePointer(
          child: Center(
            child: Container(
              width: 12,
              height: 12,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: scheme.primary,
                border: Border.all(color: scheme.surface, width: 2),
              ),
            ),
          ),
        ),
      ),
    );
    Widget corner(Key key, int row, int column, Offset at, TableSelection from) => dot(
      at,
      key,
      (details) {
        // The finger moves the cell's middle, wherever it took the handle.
        _handleGrip = window.cellRect(row, column).center - table().globalToLocal(details.globalPosition);
        _editor.select(from.to(row, column), show: false);
      },
      (details) {
        final to = window.dragged(table().globalToLocal(details.globalPosition) + _handleGrip);
        if (to case (final row, final column)) _editor.select(_editor.selection.to(row, column));
      },
    );
    final isColumn = s.left == s.right && s.top == 0 && s.bottom == _lastRow;
    if (_byHeading && isColumn && w.showsColumn(s.left)) {
      final column = s.left;
      return [
        dot(
          Offset(w.x(column) + w.geometry.widthOf(column), _sizes.row),
          const ValueKey('collection-width-handle'),
          (details) => _resizeFrom = table().globalToLocal(details.globalPosition).dx - window.geometry.widthOf(column),
          (details) => _resizeTo(column, table().globalToLocal(details.globalPosition).dx - _resizeFrom),
          (_) => _endResize(write: true),
        ),
      ];
    }
    if (_editor.records.isEmpty) return const [];
    final rect = w.rectOf(s.top, s.left, s.bottom, s.right);
    return [
      if (w.shows(s.top, s.left))
        corner(
          const ValueKey('collection-handle-start'),
          s.top,
          s.left,
          rect.topLeft,
          TableSelection(s.bottom, s.right),
        ),
      if (w.shows(s.bottom, s.right))
        corner(
          const ValueKey('collection-handle-end'),
          s.bottom,
          s.right,
          rect.bottomRight,
          TableSelection(s.top, s.left),
        ),
    ];
  }
}
