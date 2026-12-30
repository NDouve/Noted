// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show BoxRecord, Bounds, RawJson, newId;

import '../../sheet_model.dart';
import 'live_record.dart';
import 'sheet_calculator.dart';
import 'sheet_clipboard.dart';
import 'sheet_geometry.dart';
import 'sheet_module.dart';
import 'sheet_painter.dart';
import 'sheet_scrollbar.dart';
import 'sheet_selection.dart';
import 'sheet_tabs.dart';
import 'sheet_tools.dart';

/// The height of the formula bar.
const double sheetFormulaBarHeight = 28;

/// The key of the grid.
const Key sheetGridKey = ValueKey('sheet-grid');

/// The key of the field over the cell that is typed in.
const Key sheetCellEditorKey = ValueKey('sheet-cell-editor');

/// The key of the formula bar's field.
const Key sheetFormulaFieldKey = ValueKey('sheet-formula-field');

/// The key of the strip for limits and refusals.
const Key sheetNoticeKey = ValueKey('sheet-notice');

/// A write that stopped because the page has other data now.
const String sheetChangedNotice = 'The sheet changed. Try again.';

/// Over the engine's work limit.
const String sheetOverLimitNotice = "Too many calculations. Formulas aren't shown.";

const String _blockedNotice = "This sheet can't be changed now.";

/// The rows and columns there are past the used ones.
const int _moreRows = 50;
const int _moreColumns = 5;

/// A Sheet box: its editor, or its view when it isn't [editable].
class SheetBoxView extends StatefulWidget {
  const SheetBoxView({super.key, required this.module, required this.box, required this.editable});

  final SheetModule module;
  final BoxContext<SheetData> box;
  final bool editable;

  @override
  State<SheetBoxView> createState() => SheetBoxViewState();
}

class SheetBoxViewState extends State<SheetBoxView> with SingleTickerProviderStateMixin implements SheetToolTarget {
  late SheetData _data = widget.box.data;
  late final LiveRecord _live = LiveRecord(widget.module.codec);
  CanvasController? _canvas;
  SheetCalculator? _calculator;

  // The sheet that shows, and where each sheet was left.
  late int _sheet;
  late String _sheetId;
  final Map<String, (SheetSelection, Offset)> _left = {};
  SheetSelection _selection = const SheetSelection(0, 0);
  Offset _scroll = Offset.zero;

  final CellTexts _texts = CellTexts();
  SheetGeometry? _geometry;
  Size _size = Size.zero;

  final FocusNode _root = FocusNode(debugLabel: 'Sheet', canRequestFocus: false, skipTraversal: true);
  final FocusNode _grid = FocusNode(debugLabel: 'Sheet grid');
  final FocusNode _cellField = FocusNode(debugLabel: 'Sheet cell');
  final FocusNode _barField = FocusNode(debugLabel: 'Sheet formula');

  // The text of the active cell, or the draft over it: the cell's field and the
  // formula bar show the same one.
  final TextEditingController _text = TextEditingController();
  SheetDraft? _draft;

  // The draft was begun by typing, so an arrow writes it and moves on.
  bool _typing = false;
  bool _inBar = false;

  bool _active = false;
  bool _barShown = false;
  bool _writing = false;
  String? _notice;
  String? _focusView;

  // The grid took the focus when Focus view began, so it gives it back.
  bool _tookFocus = false;

  // The id of the sheet whose name is being changed, the name its field opened
  // with, and the text typed for it.
  String? _renaming;
  String _nameWas = '';
  final TextEditingController _name = TextEditingController();
  // Whether the name's field is about to get the keyboard, so the grid's keys
  // are its; and which rename waits.
  bool _nameComing = false;
  int _renames = 0;
  // The tap region of the grid, shared with the name's field.
  final Object _nameRegion = Object();

  late final AnimationController _fling = AnimationController.unbounded(vsync: this)..addListener(_flung);
  Offset _flingFrom = Offset.zero;
  Offset _flingTo = Offset.zero;

  // Offscreen: the results of the cells the picture shows.
  CalculationResult? _window;
  Size? _windowSize;

  /// The data shown, for tests.
  @visibleForTesting
  SheetData get data => _data;
  @visibleForTesting
  SheetSelection get selection => _selection;
  @visibleForTesting
  Offset get scroll => _scroll;
  @visibleForTesting
  int get sheet => _sheet;
  @visibleForTesting
  SheetDraft? get draft => _draft;
  @visibleForTesting
  SheetCalculator? get calculator => _calculator;
  @visibleForTesting
  CellTexts get texts => _texts;
  @visibleForTesting
  String? get notice => _notice;

  /// The grid as it was last laid out.
  GridWindow get window => _windowOf(_size);

  String get _id => widget.box.boxId;
  Worksheet get _shownSheet => _data.sheets[_sheet];
  bool get _canEdit => widget.editable && _canvas != null && !_canvas!.readOnly;
  ShownValues get _shown => ShownValues(_data, widget.box.offscreen ? _window : _calculator?.results);

  // Life -------------------------------------------------------------------

  @override
  void initState() {
    super.initState();
    _sheet = widget.module.shownSheet(_data, _id);
    _sheetId = _shownSheet.id;
    if (!widget.box.offscreen) {
      widget.module.opened(_id, this, () => (_data, _sheetId));
      _calculator = SheetCalculator(clock: widget.module.clock, onChanged: _calculated)..load(_data);
    }
    _syncText();
    _barField.addListener(_barFocused);
    if (widget.editable && widget.box.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _grid.requestFocus();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final canvas = context.findAncestorStateOfType<PageCanvasState>()?.controller;
    if (identical(canvas, _canvas)) return;
    _leaveCanvas();
    _canvas = canvas;
    _live.own = switch (canvas?.page.node(_id)) {
      BoxRecord(:final data) => data,
      _ => null,
    };
    canvas?.addListener(_canvasChanged);
    canvas?.editorFocusHeld.addListener(_focusHeld);
    _focusView = canvas?.focusViewId;
    _afterFrame(_syncActive);
  }

  void _leaveCanvas() {
    _canvas?.removeListener(_canvasChanged);
    _canvas?.editorFocusHeld.removeListener(_focusHeld);
    _canvas?.removeEditorCommit(_hostCommit);
    _canvas?.removeEditorCommit(_hostName);
  }

  @override
  void didUpdateWidget(SheetBoxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.module, widget.module)) {
      oldWidget.module.active.leave(this);
      oldWidget.module.closed(oldWidget.box.boxId, this);
      if (!widget.box.offscreen) widget.module.opened(_id, this, () => (_data, _sheetId));
    }
    if (oldWidget.editable != widget.editable) _afterFrame(_syncActive);
    if (identical(widget.box.data, _data)) return;
    final raw = switch (_canvas?.page.node(_id)) {
      BoxRecord(:final data) => data,
      _ => null,
    };
    // The box host reads the box again after each write here.
    if (raw != null && identical(raw, _live.own)) return;
    _live.own = raw;
    if (widget.box.data != _data) _load(widget.box.data);
  }

  @override
  void dispose() {
    final draft = _draft, renaming = _renaming, canvas = _canvas;
    if (canvas != null && (draft != null || renaming != null)) {
      // Taken away with a draft or a name open: it is written once the frame is
      // over.
      final text = _text.text, name = _name.text, was = _nameWas, data = _data, id = _id;
      final old = draft != null ? draft.startText : was;
      final typed = draft != null ? text : name;
      SchedulerBinding.instance.addPostFrameCallback(
        (_) => _writeLeft(
          canvas,
          id,
          data,
          (commands) => draft != null
              ? draft.commitDraft(commands, text, forced: true)
              : _renameIn(commands, renaming!, was, name),
          typed: typed == old ? '' : typed,
        ),
      );
    }
    _leaveCanvas();
    widget.module.closed(_id, this);
    final active = widget.module.active;
    SchedulerBinding.instance.addPostFrameCallback((_) => active.leave(this));
    _calculator?.dispose();
    _fling.dispose();
    _texts.dispose();
    _text.dispose();
    _name.dispose();
    _cellField.dispose();
    _barField.dispose();
    _grid.dispose();
    _root.dispose();
    super.dispose();
  }

  void _writeLeft(
    CanvasController canvas,
    String id,
    SheetData data,
    SheetOutcome Function(SheetCommands commands) change, {
    required String typed,
  }) {
    final now = switch (_live.check(canvas, id, data)) {
      LiveState.blocked => null,
      LiveState.changed => _live.outside!,
      LiveState.same => data,
    };
    if (now == null) {
      if (typed.isNotEmpty) _keepBeside(canvas, id, typed);
      return;
    }
    if (change(SheetCommands(now)) case SheetChanged(:final data, :final undo)) {
      canvas.editBox(id, data, undo: undo);
    }
  }

  // Sync brought a box this version can't read, or not write, over the one with
  // the open text: that box stays as it is, and the text goes to a new one below
  // it.
  void _keepBeside(CanvasController canvas, String id, String typed) {
    final codec = widget.module.codec, box = canvas.page.node(id);
    if (box is! BoxRecord || box.isSealed || box.typeId != codec.typeId) return;
    if (!canvas.modules.codecs.isEnabled(codec.typeId)) return;
    final place = Bounds(box.bounds.x, box.bounds.bottom + 16, newSheetBoxSize.width, newSheetBoxSize.height);
    final data = SheetDraft.recovered(codec.create(), typed);
    canvas.insertBox(
      BoxRecord.create(
        id: newId(),
        typeId: codec.typeId,
        dataVersion: codec.dataVersion,
        bounds: place,
        data: RawJson.encode(codec.encode(data)),
        snapshotText: codec.snapshotText(data),
        rev: newId(),
        device: canvas.deviceName,
      ),
    );
  }

  void _afterFrame(VoidCallback run) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) run();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  // setState, or after the frame while one is being built.
  void _update([VoidCallback? change]) {
    change?.call();
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      _afterFrame(() => setState(() {}));
    } else {
      setState(() {});
    }
  }

  // Active -----------------------------------------------------------------

  void _canvasChanged() {
    if (_canvas?.focusViewId != _focusView || (_active && !_root.hasFocus)) _afterFrame(_syncActive);
  }

  void _focusHeld() {
    if (!mounted || (_canvas?.editorFocusHeld.value ?? false)) return;
    if (!_root.hasFocus) _blurred();
  }

  void _focusChanged(bool focused) {
    if (focused) {
      _syncActive();
    } else {
      _blurred();
    }
  }

  // The user went to another app: the focus comes back with them.
  bool get _appAway => switch (WidgetsBinding.instance.lifecycleState) {
    null || AppLifecycleState.resumed => false,
    _ => true,
  };

  // The box lost the keyboard. A draft is written now: the host takes an empty
  // box away as soon as it hears of it.
  void _blurred() {
    final canvas = _canvas;
    if (canvas == null || canvas.editorFocusHeld.value || _appAway) return;
    _commitDraft();
    _endRename();
    _afterFrame(_syncActive);
  }

  void _syncActive() {
    final canvas = _canvas;
    final shown = canvas?.focusViewId;
    if (shown != _focusView) {
      final before = _focusView;
      _focusView = shown;
      _focusViewChanged(entered: shown == _id, left: before == _id);
    }
    final active =
        widget.editable &&
        canvas != null &&
        (_root.hasFocus || canvas.focusViewId == _id || (_active && canvas.editorFocusHeld.value));
    if (active == _active) return;
    _active = active;
    if (active) {
      widget.module.active.enter(this);
      widget.module.showsSheet(_id, _sheetId);
    } else {
      widget.module.active.leave(this);
    }
    _syncBar();
    _update();
  }

  // A text field has the keyboard. One that Focus view hides (the page title)
  // can't keep it.
  static bool get _fieldHasFocus {
    final focus = FocusManager.instance.primaryFocus, at = focus?.context;
    return focus != null &&
        focus.canRequestFocus &&
        (at?.widget is EditableText || at?.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  // Focus view gives the grid the keyboard, unless something in the box (an open
  // cell editor) or a text field beside it has it, and the canvas gets it back
  // after.
  void _focusViewChanged({required bool entered, required bool left}) {
    if (entered && _canEdit && !_root.hasFocus && !_fieldHasFocus) {
      _tookFocus = true;
      _grid.requestFocus();
    } else if (left && _tookFocus) {
      _tookFocus = false;
      // The host takes an empty box away when it loses the focus, so that one
      // keeps it.
      if (_grid.hasPrimaryFocus && !widget.module.codec.isEmpty(_data)) {
        context.findAncestorStateOfType<PageCanvasState>()?.focusCanvas();
      }
    }
  }

  // The bar moves the grid, so it waits for the pointer to go up.
  void _syncBar() {
    if (_press == null) _barShown = _active;
  }

  // Data -------------------------------------------------------------------

  void _calculated() => _update(() => widget.module.active.changed(this));

  // Shows [data], which was changed elsewhere. A draft stays open, and the
  // selection stays on its cell.
  void _load(SheetData data) {
    _data = data;
    _resizing = null;
    _afterData();
    if (_draft?.locate(data) case final at? when at.sheet == _sheet) _selection = SheetSelection(at.row, at.column);
  }

  void _afterData() {
    final at = _data.indexOf(_sheetId), was = _sheet;
    if (at < 0) {
      _left.remove(_sheetId);
      _sheet = math.min(_sheet, _data.sheets.length - 1);
      _sheetId = _shownSheet.id;
      final (selection, scroll) = _left[_sheetId] ?? (const SheetSelection(0, 0), Offset.zero);
      _selection = selection;
      _scroll = scroll;
    } else {
      _sheet = at;
    }
    // The commands and an export go by the module's record. One that was never
    // picked has none there until its place changes.
    if (at != was) widget.module.showsSheet(_id, _sheetId);
    if (_renaming != null && _data.indexOf(_renaming!) < 0) _endName();
    _calculator?.load(_data);
    _windowSize = null;
    _syncText();
    _afterFrame(() => widget.module.active.changed(this));
  }

  // The bar shows the active cell's own text, unless a draft is open.
  void _syncText() {
    if (_draft != null) return;
    final text = editTextOf(_shownSheet.cellAt(_selection.row, _selection.column));
    if (_text.text != text) _text.text = text;
  }

  /// Runs [change] on the page's data and writes what comes of it. When the
  /// page has other data than the grid, that is shown first, and only a change
  /// to [oneCell] or to a sheet's name goes on. Null when nothing could be
  /// written.
  SheetOutcome? _write(SheetOutcome Function(SheetCommands commands) change, {bool oneCell = false}) {
    final canvas = _canvas;
    if (canvas == null || _writing) return null;
    _writing = true;
    try {
      switch (_live.check(canvas, _id, _data)) {
        case LiveState.blocked:
          _notice = _blockedNotice;
          return null;
        case LiveState.changed:
          _load(_live.outside!);
          if (!oneCell) {
            _notice = sheetChangedNotice;
            return null;
          }
        case LiveState.same:
          break;
      }
      final outcome = change(SheetCommands(_data));
      switch (outcome) {
        case SheetRefused(:final message):
          _notice = message;
        case SheetUnchanged():
          _notice = null;
        case SheetChanged(:final data, :final undo):
          final record = canvas.editBox(_id, data, undo: undo);
          if (record == null) {
            _notice = _blockedNotice;
            return null;
          }
          _live.own = record.data;
          widget.module.clip = widget.module.clip?.after(_data, data, undo);
          _data = data;
          _notice = null;
          if (mounted) _afterData();
      }
      return outcome;
    } finally {
      _writing = false;
      _update();
    }
  }

  // Selection and sheets -----------------------------------------------------

  void _select(SheetSelection selection, {bool show = true}) {
    if (!_commitDraft()) return;
    _endRename();
    if (selection != _selection) {
      _selection = selection;
      _syncText();
      widget.module.active.changed(this);
      if (SemanticsBinding.instance.semanticsEnabled && MediaQuery.supportsAnnounceOf(context)) {
        SemanticsService.sendAnnouncement(
          View.of(context),
          '${cellLabel(_shown, _sheet, selection.row, selection.column)}, selected',
          TextDirection.ltr,
        );
      }
    }
    if (show) {
      _showCell(selection.wholeRows ? null : selection.toColumn, selection.wholeColumns ? null : selection.toRow);
    }
    _update();
  }

  // Scrolls as little as shows the column and the row; a null one stays.
  void _showCell(int? column, int? row) {
    if (_size.isEmpty) return;
    final w = _windowOf(_size), cells = w.cells;
    var Offset(:dx, :dy) = _scroll;
    if (column != null) {
      final left = w.geometry.left(column), width = w.geometry.width(column);
      dx = math.min(left, math.max(dx, left + width - cells.width));
    }
    if (row != null && row >= w.geometry.frozen) {
      final top = (row - w.geometry.frozen) * sheetRowHeight;
      dy = math.min(top, math.max(dy, top + sheetRowHeight - cells.height));
    }
    _scroll = _clamped(Offset(dx, dy));
  }

  void _showSheet(int sheet) {
    if (!_commitDraft()) return;
    // An export takes the sheet picked last, also when it shows already.
    if (sheet == _sheet) widget.module.showsSheet(_id, _sheetId);
    if (sheet == _sheet || sheet < 0 || sheet >= _data.sheets.length) return;
    _endRename();
    _left[_sheetId] = (_selection, _scroll);
    _sheet = sheet;
    _sheetId = _shownSheet.id;
    final (selection, scroll) = _left[_sheetId] ?? (const SheetSelection(0, 0), Offset.zero);
    _selection = selection;
    _scroll = scroll;
    widget.module.showsSheet(_id, _sheetId);
    _syncText();
    widget.module.active.changed(this);
    _update();
  }

  void _rename(int sheet) {
    if (!_canEdit) return;
    _endRename();
    _showSheet(sheet);
    if (_draft != null) return;
    final name = _nameWas = _shownSheet.name;
    _name.value = TextEditingValue(
      text: name,
      selection: TextSelection(baseOffset: 0, extentOffset: name.length),
    );
    _update(() => _renaming = _sheetId);
    _canvas!.addEditorCommit(_hostName, boxId: _id);
    _nameComing = true;
    _awaitName(++_renames, 4);
  }

  // A field that hasn't got the keyboard after [frames] isn't going to.
  void _awaitName(int rename, int frames) => _afterFrame(() {
    if (rename != _renames || !_nameComing) return;
    frames > 1 ? _awaitName(rename, frames - 1) : _endRename();
  });

  // As leaving the name's field does.
  void _endRename() {
    if (_renaming != null) _renamed(write: true);
  }

  // The typed name ends: it is written, or left with Escape.
  void _renamed({required bool write}) {
    final id = _renaming;
    // A field that goes away with its box says so while the tree is locked.
    if (!mounted || id == null) return;
    _endName();
    final name = _name.text;
    if (write) _write((commands) => _renameIn(commands, id, _nameWas, name), oneCell: true);
    _update();
    if (_root.hasFocus) _grid.requestFocus();
  }

  // Nothing when the sheet is gone or has the name, or when the field still has
  // the one it opened with: sync may have renamed the sheet since.
  static SheetOutcome _renameIn(SheetCommands commands, String id, String was, String name) {
    if (name == was) return const SheetUnchanged();
    final sheet = commands.data.indexOf(id);
    return sheet < 0 ? const SheetUnchanged() : commands.renameSheet(sheet, name);
  }

  void _hostName() => _renamed(write: true);

  void _endName() {
    _renaming = null;
    _nameComing = false;
    _canvas?.removeEditorCommit(_hostName);
  }

  // Draft --------------------------------------------------------------------

  void _beginDraft({String? text, bool bar = false}) {
    if (!_canEdit) return;
    _endRename();
    if (_draft == null) {
      _typing = text != null;
      _draft = SheetDraft.begin(
        _data,
        CellAddress(_sheet, _selection.row, _selection.column),
        typedOver: _typing,
      );
      _selection = SheetSelection(_selection.row, _selection.column);
      if (!bar) {
        final all = text ?? _draft!.startText;
        _text.value = TextEditingValue(
          text: all,
          selection: TextSelection.collapsed(offset: all.length),
        );
        _showCell(_selection.column, _selection.row);
      }
      _notice = null;
      _canvas!.addEditorCommit(_hostCommit, boxId: _id);
      widget.module.active.changed(this);
    }
    _inBar = bar;
    _update();
    if (!bar) _cellField.requestFocus();
  }

  // The bar has the keyboard, by a tap or without one: a screen reader and the
  // focus order don't tap.
  void _barFocused() {
    if (_barField.hasFocus && !_inBar) _beginDraft(bar: true);
  }

  // The host wrote the draft and the bar kept the keyboard: what is typed on is
  // a draft again.
  void _barChanged() {
    if (_draft == null) _beginDraft(bar: true);
  }

  void _dropDraft() {
    if (_draft == null) return;
    _endDraft();
    _grid.requestFocus();
    _update();
  }

  void _endDraft() {
    _draft = null;
    _typing = false;
    _inBar = false;
    _canvas?.removeEditorCommit(_hostCommit);
    _syncText();
    widget.module.active.changed(this);
  }

  // The host asks for it before a page switch, an exit or a delete: a text is
  // kept over a cap then.
  void _hostCommit() => _commitDraft(forced: true);

  // Writes the draft. False when it stays open, because it was refused.
  bool _commitDraft({bool forced = false}) {
    final draft = _draft;
    if (draft == null) return true;
    if (_writing) return false;
    final text = _text.text;
    final outcome = _write((commands) => draft.commitDraft(commands, text, forced: forced), oneCell: true);
    if (outcome == null || outcome is SheetRefused) return false;
    _endDraft();
    if (outcome case SheetChanged(at: final at?) when mounted && at.sheet != _sheet && !forced) {
      // Its own cell was gone, so the text went to another sheet.
      _showSheet(at.sheet);
      _selection = SheetSelection(at.row, at.column);
      _syncText();
    }
    return true;
  }

  // Commits, and goes on from the cell the draft was in.
  void _commitAndMove(int rows, int columns) {
    final shown = _sheet;
    if (!_commitDraft()) return;
    _grid.requestFocus();
    if (_sheet == shown) _move(rows, columns);
  }

  // Keys -----------------------------------------------------------------------

  void _move(int rows, int columns) => _select(
    SheetSelection(
      (_selection.row + rows).clamp(0, maxRows - 1),
      (_selection.column + columns).clamp(0, maxColumns - 1),
    ),
  );

  void _go(int row, int column, {required bool extend}) {
    final r = row.clamp(0, maxRows - 1), c = column.clamp(0, maxColumns - 1);
    _select(extend ? _selection.to(r, c) : SheetSelection(r, c));
  }

  static bool get _mac => defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !widget.editable) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    final command = _mac ? keys.isMetaPressed : keys.isControlPressed;
    if (_cellField.hasPrimaryFocus || _barField.hasPrimaryFocus) return _draftKey(event, keys);
    if (!_grid.hasPrimaryFocus) return KeyEventResult.ignored;
    if (_nameComing) return _nameKey(event, keys);
    // The cell's field has the keyboard only some time after its draft opens.
    if (_draft != null && !_inBar) return _earlyKey(event, keys);
    if (_gridKey(event.logicalKey, keys.isShiftPressed, command)) return KeyEventResult.handled;
    final typed = _characterOf(event, keys);
    if (typed == null || !_canEdit) return KeyEventResult.ignored;
    _beginDraft(text: typed);
    return KeyEventResult.handled;
  }

  // The character [event] types, if it types one.
  static String? _characterOf(KeyEvent event, HardwareKeyboard keys) {
    final typed = event.character;
    // AltGr is Ctrl and Alt on Windows.
    final plain = keys.isControlPressed == keys.isAltPressed || (_mac && !keys.isControlPressed);
    if (typed == null || typed.isEmpty || !plain || keys.isMetaPressed || typed.codeUnitAt(0) < 32 || typed == '\x7f') {
      return null;
    }
    return typed;
  }

  // A key for the draft that the grid still gets: it does what it does in the
  // cell's field.
  KeyEventResult _earlyKey(KeyEvent event, HardwareKeyboard keys) {
    if (_draftKey(event, keys) == KeyEventResult.handled) return KeyEventResult.handled;
    return _editEarly(_text, event, keys);
  }

  // The same for a sheet's name, whose field gets the keyboard as late. Tab
  // leaves that field, which writes the name.
  KeyEventResult _nameKey(KeyEvent event, HardwareKeyboard keys) {
    final key = event.logicalKey;
    // Enter and the arrows are the input method's while it composes.
    if (_name.value.composing.isValid) return KeyEventResult.ignored;
    if (key == LogicalKeyboardKey.escape) {
      _renamed(write: false);
    } else if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.tab) {
      _renamed(write: true);
    } else {
      return _editEarly(_name, event, keys);
    }
    return KeyEventResult.handled;
  }

  // Does in [field] what [event] would do there.
  KeyEventResult _editEarly(TextEditingController field, KeyEvent event, HardwareKeyboard keys) {
    final value = field.value, selection = value.selection, text = value.text;
    final at = selection.extentOffset, shift = keys.isShiftPressed;
    final command = _mac ? keys.isMetaPressed : keys.isControlPressed;
    void replace(int start, int end, String by) => field.value = TextEditingValue(
      text: text.replaceRange(start, end, by),
      selection: TextSelection.collapsed(offset: start + by.length),
    );
    void moveTo(int to) =>
        field.selection = TextSelection(baseOffset: shift ? selection.baseOffset : to, extentOffset: to);
    int before() => at == 0 ? 0 : at - text.substring(0, at).characters.last.length;
    int after() => at == text.length ? at : at + text.substring(at).characters.first.length;
    if (_characterOf(event, keys) case final typed?) {
      replace(selection.start, selection.end, typed);
      return KeyEventResult.handled;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.backspace:
        replace(selection.isCollapsed ? before() : selection.start, selection.end, '');
      case LogicalKeyboardKey.delete:
        replace(selection.start, selection.isCollapsed ? after() : selection.end, '');
      case LogicalKeyboardKey.arrowLeft:
        moveTo(shift || selection.isCollapsed ? before() : selection.start);
      case LogicalKeyboardKey.arrowRight:
        moveTo(shift || selection.isCollapsed ? after() : selection.end);
      case LogicalKeyboardKey.arrowUp:
        moveTo(0);
      case LogicalKeyboardKey.arrowDown:
        moveTo(text.length);
      case LogicalKeyboardKey.home:
        moveTo(at == 0 ? 0 : text.lastIndexOf('\n', at - 1) + 1);
      case LogicalKeyboardKey.end:
        final end = text.indexOf('\n', at);
        moveTo(end < 0 ? text.length : end);
      case LogicalKeyboardKey.keyA when command:
        field.selection = TextSelection(baseOffset: 0, extentOffset: text.length);
      // Not for the cells or the page while a cell or a name is typed in.
      case LogicalKeyboardKey.keyC ||
              LogicalKeyboardKey.keyX ||
              LogicalKeyboardKey.keyV ||
              LogicalKeyboardKey.keyZ ||
              LogicalKeyboardKey.keyY
          when command:
      case LogicalKeyboardKey.pageUp || LogicalKeyboardKey.pageDown:
        break;
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  KeyEventResult _draftKey(KeyEvent event, HardwareKeyboard keys) {
    // Enter and the arrows are the input method's while it composes.
    if (_text.value.composing.isValid) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final shift = keys.isShiftPressed;
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      if (keys.isAltPressed) {
        final value = _text.value,
            at = value.selection.isValid ? value.selection : TextSelection.collapsed(offset: value.text.length);
        _text.value = TextEditingValue(
          text: value.text.replaceRange(at.start, at.end, '\n'),
          selection: TextSelection.collapsed(offset: at.start + 1),
        );
        _barChanged();
      } else {
        _commitAndMove(shift ? -1 : 1, 0);
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.tab) {
      _commitAndMove(0, shift ? -1 : 1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      _dropDraft();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.f2) {
      _typing = false;
      return KeyEventResult.handled;
    }
    if (_typing && !shift && !keys.isControlPressed && !keys.isMetaPressed && !keys.isAltPressed) {
      if (_arrows[key] case (final rows, final columns)) {
        _commitAndMove(rows, columns);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  static final Map<LogicalKeyboardKey, (int, int)> _arrows = {
    LogicalKeyboardKey.arrowUp: (-1, 0),
    LogicalKeyboardKey.arrowDown: (1, 0),
    LogicalKeyboardKey.arrowLeft: (0, -1),
    LogicalKeyboardKey.arrowRight: (0, 1),
  };

  // A key of the grid itself; the formatting keys are the commands' own.
  bool _gridKey(LogicalKeyboardKey key, bool shift, bool command) {
    final s = _selection, sheet = _shownSheet;
    // Where an extended selection goes on from.
    final row = shift ? s.toRow : s.row, column = shift ? s.toColumn : s.column;
    if (_arrows[key] case (final rows, final columns)) {
      if (!command) {
        _go(row + rows, column + columns, extend: shift);
      } else if (rows != 0) {
        final to = dataEdge(row, rows, sheet.usedRows, (at) => sheet.cellAt(at, column)?.isFilled ?? false);
        _go(to, column, extend: shift);
      } else {
        final to = dataEdge(column, columns, sheet.usedColumns, (at) => sheet.cellAt(row, at)?.isFilled ?? false);
        _go(row, to, extend: shift);
      }
      return true;
    }
    final page = math.max(1, window.cells.height ~/ sheetRowHeight);
    switch (key) {
      case LogicalKeyboardKey.home:
        _go(command ? 0 : row, 0, extend: shift);
      case LogicalKeyboardKey.end:
        if (command) {
          _go(math.max(0, sheet.usedRows - 1), math.max(0, sheet.usedColumns - 1), extend: shift);
        } else {
          final cells = sheet.rowAt(row);
          _go(row, cells == null ? 0 : cells.columnAt(cells.length - 1), extend: shift);
        }
      case LogicalKeyboardKey.pageUp:
        command ? _showSheet(_sheet - 1) : _go(row - page, column, extend: shift);
      case LogicalKeyboardKey.pageDown:
        command ? _showSheet(_sheet + 1) : _go(row + page, column, extend: shift);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when !command:
        _move(shift ? -1 : 1, 0);
      case LogicalKeyboardKey.tab when !command:
        _move(0, shift ? -1 : 1);
      case LogicalKeyboardKey.f2:
        _beginDraft();
      case LogicalKeyboardKey.delete || LogicalKeyboardKey.backspace when !command:
        _write((commands) => commands.clear(s.range(_sheet)));
      case LogicalKeyboardKey.keyA when command && !shift:
        _select(SheetSelection.all, show: false);
      case LogicalKeyboardKey.keyC when command && !shift:
        run(SheetTool.copyCells);
      case LogicalKeyboardKey.keyX when command && !shift:
        run(SheetTool.cut);
      case LogicalKeyboardKey.keyV when command && !shift:
        run(SheetTool.paste);
      // The canvas leaves these to the box that has the keyboard.
      case LogicalKeyboardKey.keyZ when command:
        shift ? _canvas?.redo() : _canvas?.undo();
      case LogicalKeyboardKey.keyY when command && !shift:
        _canvas?.redo();
      default:
        return false;
    }
    return true;
  }

  // Tools ----------------------------------------------------------------------

  @override
  CanvasController? get canvas => _canvas;

  SheetStyle? get _style => _shownSheet.cellAt(_selection.row, _selection.column)?.style;

  // The selected cells as far as the sheet has any, for what reads them all.
  CellRange get _usedRange {
    final s = _selection, sheet = _shownSheet;
    return CellRange(
      _sheet,
      s.wholeColumns && sheet.header ? 1 : s.top,
      s.left,
      s.wholeColumns ? math.max(s.top, sheet.usedRows - 1) : s.bottom,
      s.wholeRows ? math.max(s.left, sheet.usedColumns - 1) : s.right,
    );
  }

  CellRange? get _sortRange {
    if (_selection.isOne) return SheetCommands(_data).sortRange(_sheet);
    final range = _usedRange;
    return range.top < range.bottom ? range : null;
  }

  // The selection to fill; one row or column takes the one before it.
  CellRange? _fillRange({required bool down}) {
    final r = _usedRange;
    if (down) {
      if (r.bottom > r.top) return r;
      return r.top == 0 ? null : CellRange(_sheet, r.top - 1, r.left, r.bottom, r.right);
    }
    if (r.right > r.left) return r;
    return r.left == 0 ? null : CellRange(_sheet, r.top, r.left - 1, r.bottom, r.right);
  }

  // The active cell's format with [by] more decimals.
  SheetNumberFormat? _decimals(int by) =>
      withMoreDecimals(_style?.format, by, () => _shown.textAt(_sheet, _selection.row, _selection.column));

  @override
  bool canRun(SheetTool tool) {
    if (!_active || !_canEdit) return false;
    final s = _selection;
    return switch (tool) {
      // While a text is typed the clipboard is its field's.
      SheetTool.cut || SheetTool.copyCells || SheetTool.paste => _draft == null,
      SheetTool.moreDecimals => _decimals(1) != null,
      SheetTool.fewerDecimals => _decimals(-1) != null,
      SheetTool.insertRows || SheetTool.deleteRows => !s.wholeColumns,
      SheetTool.insertColumns || SheetTool.deleteColumns => !s.wholeRows,
      SheetTool.fillDown => _fillRange(down: true) != null,
      SheetTool.fillRight => _fillRange(down: false) != null,
      SheetTool.sortAscending || SheetTool.sortDescending => _sortRange != null,
      SheetTool.moveSheetLeft => _sheet > 0,
      SheetTool.moveSheetRight => _sheet < _data.sheets.length - 1,
      SheetTool.deleteSheet => _data.sheets.length > 1,
      _ => true,
    };
  }

  @override
  bool isOn(SheetTool tool) {
    final style = _style;
    return switch (tool) {
      SheetTool.bold => style?.bold ?? false,
      SheetTool.alignLeft => style?.alignment == SheetAlignment.left,
      SheetTool.alignCenter => style?.alignment == SheetAlignment.center,
      SheetTool.alignRight => style?.alignment == SheetAlignment.right,
      SheetTool.headerRow => _shownSheet.header,
      SheetTool.formatGeneral => style?.format == null,
      _ when tool.format != null =>
        style?.format?.kind == tool.format!.kind &&
            (tool.format!.currency == null || style?.format?.currency == tool.format!.currency),
      _ => false,
    };
  }

  @override
  void run(SheetTool tool) {
    if (!canRun(tool)) return;
    final shown = _sheetId;
    // A draft whose cell was gone is shown on another sheet, which the command
    // isn't for.
    if (!_commitDraft() || _sheetId != shown) return;
    final on = isOn(tool), sheet = _sheet;
    final range = _selection.range(sheet);
    void set(SheetOutcome Function(SheetCommands commands) change) => _write(change);
    void align(SheetAlignment to) => set((commands) => commands.setAlignment(range, on ? null : to));
    switch (tool) {
      case SheetTool.cut:
        _inTurn(_cut);
      case SheetTool.copyCells:
        _inTurn(_copy);
      case SheetTool.paste:
        _inTurn(_paste);
      case SheetTool.bold:
        set((commands) => commands.setBold(range, bold: !on));
      case SheetTool.alignLeft:
        align(SheetAlignment.left);
      case SheetTool.alignCenter:
        align(SheetAlignment.center);
      case SheetTool.alignRight:
        align(SheetAlignment.right);
      case SheetTool.formatGeneral ||
          SheetTool.formatNumber ||
          SheetTool.formatPercent ||
          SheetTool.formatDollar ||
          SheetTool.formatEuro ||
          SheetTool.formatPound ||
          SheetTool.formatYen ||
          SheetTool.formatDate ||
          SheetTool.formatDatetime:
        set((commands) => commands.setFormat(range, tool.format));
      case SheetTool.moreDecimals:
        final format = _decimals(1);
        set((commands) => commands.setFormat(range, format));
      case SheetTool.fewerDecimals:
        final format = _decimals(-1);
        set((commands) => commands.setFormat(range, format));
      case SheetTool.headerRow:
        set((commands) => commands.setHeader(sheet, header: !on));
      case SheetTool.insertRows:
        set((commands) => commands.insertRows(sheet, range.top, range.rows));
      case SheetTool.insertColumns:
        set((commands) => commands.insertColumns(sheet, range.left, range.columns));
      case SheetTool.deleteRows:
        set((commands) => commands.deleteRows(sheet, range.top, range.rows));
      case SheetTool.deleteColumns:
        set((commands) => commands.deleteColumns(sheet, range.left, range.columns));
      case SheetTool.fillDown:
        final fill = _fillRange(down: true)!;
        set((commands) => commands.fillDown(fill));
      case SheetTool.fillRight:
        final fill = _fillRange(down: false)!;
        set((commands) => commands.fillRight(fill));
      case SheetTool.sortAscending || SheetTool.sortDescending:
        final sorted = _sortRange!, column = _selection.column;
        set((commands) => commands.sort(sorted, column, _shown, descending: tool == SheetTool.sortDescending));
      case SheetTool.addSheet:
        final outcome = _write((commands) => commands.addSheet(at: sheet + 1));
        if (outcome case SheetChanged(at: final at?)) _showSheet(at.sheet);
      case SheetTool.renameSheet:
        _rename(sheet);
      case SheetTool.moveSheetLeft:
        set((commands) => commands.moveSheet(sheet, sheet - 1));
      case SheetTool.moveSheetRight:
        set((commands) => commands.moveSheet(sheet, sheet + 1));
      case SheetTool.deleteSheet:
        set((commands) => commands.deleteSheet(sheet));
      case SheetTool.recalculate:
        _calculator?.load(_data, all: true);
        _update();
        widget.module.active.changed(this);
    }
  }

  void _inTurn(Future<void> Function(ClipboardTurn turn) step) {
    final module = widget.module, isCut = module.clip?.movesIn(_data) ?? false;
    unawaited(module.turns.add(_id, _shownSheet, _selection, isCut: isCut, step: step));
  }

  // [_write] for a clipboard operation.
  SheetOutcome? _writeInTurn(SheetOutcome Function(SheetCommands commands) change, {bool endsCut = false}) {
    final was = _data, outcome = _write(change);
    if (outcome is SheetChanged) widget.module.turns.wrote(_id, was, outcome.data, endsCut: endsCut);
    return outcome;
  }

  // Null when nothing was copied. The clipboard comes first: it can fail.
  Future<SheetClip?> _copy(ClipboardTurn turn, {bool isCut = false}) async {
    final sheet = mounted ? _unchanged(turn) : null, module = widget.module;
    if (sheet == null) return module.turns.lost();
    final range = turn.selection.range(sheet), hasResults = _calculator?.results != null;
    void refused(String why) => _update(() => _notice = why);
    final clip = await copyToClipboard(_shown, range, hasResults: hasResults, isCut: isCut, onRefused: refused);
    if (clip == null) return null;
    module.turns.took(_id, isCut: isCut);
    return module.clip = clip;
  }

  // Clears the cells once the clipboard has them, if their sheet is still what
  // was copied. Else they are only copied.
  Future<void> _cut(ClipboardTurn turn) async {
    final clip = await _copy(turn, isCut: true);
    if (clip == null || !mounted || !_canEdit) return;
    final sheet = _unchanged(turn);
    if (sheet == null) return;
    final outcome = _writeInTurn((commands) => commands.clear(turn.selection.range(sheet)));
    if (outcome is SheetChanged) widget.module.clip = clip.cutFrom(outcome.data);
    if (outcome is SheetUnchanged) widget.module.turns.took(_id, isCut: false); // Blank cells are only copied.
  }

  // Where the sheet of [turn] is, if nothing else changed it since the key
  // press and no draft is open. Else null, and the notice says so.
  int? _unchanged(ClipboardTurn turn) {
    final sheet = _draft == null ? turn.placeIn(_data) : null;
    if (sheet == null) _update(() => _notice = sheetChangedNotice);
    return sheet;
  }

  // Writes only on the sheet as it was when the paste was asked for.
  Future<void> _paste(ClipboardTurn turn) async {
    if (!mounted) return;
    final text = await textOnClipboard();
    if (!mounted || !_canEdit || text.isEmpty) return;
    final sheet = _unchanged(turn);
    if (sheet == null) return;
    final at = CellAddress(sheet, turn.selection.top, turn.selection.left), clip = widget.module.clip;
    final isClip = clip != null && clip.matches(text);
    if (!turn.mayPaste(isClip ? clip : null, _data)) return _update(() => _notice = sheetChangedNotice);
    _writeInTurn((commands) => isClip ? commands.pasteClip(clip, at) : commands.pasteText(text, at), endsCut: isClip);
    // The cells are moved now, so another paste copies them, until undo takes
    // this one back.
    if (isClip) widget.module.clip = clip;
  }

  // Scrolling -------------------------------------------------------------------

  GridWindow _windowOf(Size size) {
    var geometry = _geometry;
    if (geometry == null || !identical(geometry.sheet, _shownSheet) || geometry.resized != _resizing) {
      geometry = _geometry = SheetGeometry(_shownSheet, resized: _resizing);
    }
    final sheet = geometry.sheet, s = _selection;
    final fitting = geometry.frozen + (size.height / sheetRowHeight).ceil();
    final rows = math.min(
      maxRows,
      math.max(math.max(sheet.usedRows + _moreRows, fitting), s.wholeColumns ? 0 : math.max(s.row, s.toRow) + 2),
    );
    final columns = math.min(
      maxColumns,
      math.max(
        math.max(sheet.usedColumns + _moreColumns, geometry.columnAt(size.width) + 1),
        s.wholeRows ? 0 : math.max(s.column, s.toColumn) + 2,
      ),
    );
    final view = GridWindow.viewportOf(geometry, size, rows);
    return GridWindow(
      geometry,
      size,
      rows,
      columns,
      Offset(
        _scroll.dx.clamp(0, math.max(0, geometry.left(columns) - view.width)),
        _scroll.dy.clamp(0, math.max(0, (rows - geometry.frozen) * sheetRowHeight - view.height)),
      ),
    );
  }

  Offset _clamped(Offset scroll) {
    _scroll = scroll;
    return _windowOf(_size).scroll;
  }

  bool _canScroll(Offset delta) {
    final now = window.scroll, clamped = _clamped(now + delta);
    _scroll = now;
    return clamped != now;
  }

  void _scrollBy(Offset delta) {
    final now = window.scroll, next = _clamped(now + delta);
    if (next != now) setState(() {});
  }

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || HardwareKeyboard.instance.isControlPressed) return;
    var delta = event.scrollDelta;
    if (HardwareKeyboard.instance.isShiftPressed && delta.dx == 0) delta = Offset(delta.dy, 0);
    // At the end of the sheet the wheel is the canvas's, as in a flow box.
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
    final before = window.scroll, next = _clamped(_flingFrom + _flingTo * _fling.value);
    if (next == before) {
      if (_fling.value > 1) _fling.stop();
      return;
    }
    setState(() {});
  }

  // Pointer -----------------------------------------------------------------------

  // What the pressed mouse button drags.
  GridHit? _press;
  int? _pressPointer;
  (int, double)? _resizing;
  double _resizeFrom = 0;
  final Set<int> _fingers = {};
  Offset _handleGrip = Offset.zero;
  bool _touched = false;
  (Duration, Offset)? _lastPress;

  bool get _modified {
    final keys = HardwareKeyboard.instance;
    return keys.isControlPressed || keys.isMetaPressed || keys.isAltPressed;
  }

  void _onDown(PointerDownEvent event) {
    _fling.stop();
    _endRename();
    if (event.kind != PointerDeviceKind.mouse) {
      _fingers.add(event.pointer);
      return;
    }
    if (!widget.editable || _canvas == null) return;
    _touched = false;
    final w = window, hit = w.hit(event.localPosition);
    if (event.buttons == kSecondaryMouseButton) {
      // The context menu acts on the cell under the pointer.
      final inside = switch (hit) {
        CellHit(:final row, :final column) => _selection.contains(row, column),
        RowHeadingHit(:final row) => _selection.wholeRows && _selection.contains(row, 0),
        ColumnHeadingHit(:final column) ||
        ColumnBorderHit(:final column) => _selection.wholeColumns && _selection.contains(0, column),
        CornerHit() => false,
      };
      if (!inside) _selectHit(hit is ColumnBorderHit ? ColumnHeadingHit(hit.column) : hit);
      if (_draft == null) _grid.requestFocus();
      return;
    }
    if (event.buttons != kPrimaryButton || _modified) return;
    final last = _lastPress;
    _lastPress = (event.timeStamp, event.position);
    if (last != null &&
        hit is! ColumnBorderHit &&
        event.timeStamp - last.$1 < kDoubleTapTimeout &&
        // Well under a row, so two quick clicks on neighbours are two clicks.
        (event.position - last.$2).distance < 6) {
      _lastPress = null;
      // The bar may have come between the two clicks and moved the cells, so
      // the cell of the first click is meant.
      if (hit is CellHit && _draft == null) _beginDraft();
      return;
    }
    if (_draft != null && !_commitDraft()) return;
    _press = hit;
    _pressPointer = event.pointer;
    _grid.requestFocus();
    if (hit is ColumnBorderHit) {
      _resizeFrom = event.localPosition.dx - w.geometry.width(hit.column);
      return;
    }
    if (HardwareKeyboard.instance.isShiftPressed) {
      _extendTo(hit);
    } else {
      _selectHit(hit);
    }
  }

  void _selectHit(GridHit hit) {
    switch (hit) {
      case CellHit(:final row, :final column):
        _select(SheetSelection(row, column));
      case RowHeadingHit(:final row):
        _select(SheetSelection.rows(row, row), show: false);
      case ColumnHeadingHit(:final column):
        _select(SheetSelection.columns(column, column), show: false);
      case CornerHit():
        _select(SheetSelection.all, show: false);
      case ColumnBorderHit():
        break;
    }
  }

  void _extendTo(GridHit hit) {
    switch (hit) {
      case CellHit(:final row, :final column):
        _select(_selection.to(row, column));
      case RowHeadingHit(:final row):
        _select(SheetSelection.rows(_selection.row, row));
      case ColumnHeadingHit(:final column):
        _select(SheetSelection.columns(_selection.column, column));
      case ColumnBorderHit() || CornerHit():
        break;
    }
  }

  void _onMove(PointerMoveEvent event) {
    if (event.pointer != _pressPointer) return;
    final w = window, at = event.localPosition;
    switch (_press!) {
      case ColumnBorderHit(:final column):
        setState(() => _resizing = (column, math.max(minSheetColumnWidth, (at.dx - _resizeFrom).roundToDouble())));
      case CellHit():
        final (row, column) = _dragged(w, at);
        if (row != _selection.toRow || column != _selection.toColumn) _select(_selection.to(row, column));
      case RowHeadingHit():
        _select(SheetSelection.rows(_selection.row, _dragged(w, at).$1));
      case ColumnHeadingHit():
        _select(SheetSelection.columns(_selection.column, _dragged(w, at).$2));
      case CornerHit():
        break;
    }
  }

  // The cell at [point] for a drag, which goes on one cell past an edge it is
  // over.
  (int, int) _dragged(GridWindow w, Offset point) {
    final cells = w.cells;
    var row = w.rowAt(point.dy.clamp(sheetRowHeight, math.max(sheetRowHeight, w.size.height - 1)));
    final inside = Offset(point.dx.clamp(cells.left, math.max(cells.left, cells.right - 1)), 0);
    var column = (w.hit(inside, borders: false) as ColumnHeadingHit).column;
    if (point.dy > cells.bottom) row = math.min(maxRows - 1, row + 1);
    if (point.dy < cells.top && w.scroll.dy > 0) row = math.max(0, w.firstRow - 1);
    if (point.dx > cells.right) column = math.min(maxColumns - 1, column + 1);
    if (point.dx < cells.left) column = math.max(0, w.firstColumn - 1);
    return (row, column);
  }

  void _onUp(PointerEvent event) {
    _fingers.remove(event.pointer);
    if (event.pointer != _pressPointer) return;
    final resized = _resizing;
    _press = null;
    _pressPointer = null;
    _resizing = null;
    if (resized != null && event is PointerUpEvent) {
      final (column, width) = resized;
      _write((commands) => commands.setWidths(_sheet, {column: width}));
    }
    _syncBar();
    _update();
  }

  void _onTap(TapUpDetails details) {
    if (!widget.editable || _canvas == null) return;
    _touched = true;
    final hit = window.hit(details.localPosition, borders: false);
    if (hit is CellHit && _active && _selection == SheetSelection(hit.row, hit.column)) {
      if (_draft == null) _beginDraft();
      return;
    }
    if (_draft != null && !_commitDraft()) return;
    _grid.requestFocus();
    _selectHit(hit);
  }

  // Build -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final sheets = _data.sheets;
    final notice = _notice ?? ((_calculator?.overLimit ?? false) ? sheetOverLimitNotice : null);
    final editing = widget.editable && _canvas != null;
    final working = editing && _barShown;
    return Focus(
      focusNode: _root,
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: _focusChanged,
      onKeyEvent: _onKey,
      child: ColoredBox(
        color: scheme.surface,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (working) _formulaBar(context),
            Expanded(
              child: Focus(
                focusNode: _grid,
                canRequestFocus: editing,
                child: TapRegion(
                  groupId: _nameRegion,
                  child: LayoutBuilder(builder: (context, box) => _gridOf(context, box.biggest, editing)),
                ),
              ),
            ),
            if (notice != null) _strip(context, notice),
            if (sheets.length > 1 || working)
              SheetTabs(
                sheets: sheets,
                shown: _sheet,
                onShow: (sheet) {
                  if (editing && !_root.hasFocus) _grid.requestFocus();
                  _showSheet(sheet);
                },
                renaming: _renaming,
                name: _name,
                nameRegion: _nameRegion,
                onRename: working ? _rename : null,
                onRenamed: working ? _renamed : null,
                onNameFocused: () => _nameComing = false,
                onMove: working ? (sheet, to) => _write((commands) => commands.moveSheet(sheet, to)) : null,
                onAdd: working ? () => run(SheetTool.addSheet) : null,
              ),
          ],
        ),
      ),
    );
  }

  Widget _formulaBar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    final metrics = NotedMetrics.of(context);
    final gone = _draft != null && _draft!.locate(_data) == null;
    return Container(
      height: sheetFormulaBarHeight,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
      ),
      child: Row(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 56, maxWidth: 170),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: metrics.space2),
              child: Text(
                gone ? 'Goes to "$recoveredSheetName"' : '${columnLetters(_selection.column)}${_selection.row + 1}',
                key: const ValueKey('sheet-cell-name'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: type.small.copyWith(color: gone ? scheme.error : scheme.onSurfaceVariant),
              ),
            ),
          ),
          VerticalDivider(width: 1, color: scheme.outlineVariant),
          Expanded(
            child: _field(
              context,
              key: sheetFormulaFieldKey,
              focus: _barField,
              expands: true,
              label: 'Formula bar',
              onTap: () => _beginDraft(bar: true),
              onChanged: (_) => _barChanged(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _field(
    BuildContext context, {
    required Key key,
    required FocusNode focus,
    required bool expands,
    required String label,
    VoidCallback? onTap,
    ValueChanged<String>? onChanged,
  }) {
    final style = GridLook.of(context);
    return Semantics(
      label: label,
      child: TextField(
        key: key,
        controller: _text,
        focusNode: focus,
        readOnly: !_canEdit,
        style: style.text,
        // Several lines, so a line break in the cell stays; Enter ends the
        // draft all the same.
        maxLines: null,
        expands: expands,
        textAlignVertical: TextAlignVertical.center,
        keyboardType: TextInputType.text,
        textInputAction: TextInputAction.done,
        // A cell's text is taken as it is typed.
        autocorrect: false,
        enableSuggestions: false,
        smartDashesType: SmartDashesType.disabled,
        smartQuotesType: SmartQuotesType.disabled,
        decoration: const InputDecoration(
          isCollapsed: true,
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: EdgeInsets.symmetric(horizontal: sheetCellPadding, vertical: 3),
        ),
        onTap: onTap,
        onChanged: onChanged,
        onTapOutside: (_) {},
        onEditingComplete: () => _commitAndMove(1, 0),
      ),
    );
  }

  Widget _strip(BuildContext context, String notice) {
    final scheme = Theme.of(context).colorScheme;
    final metrics = NotedMetrics.of(context);
    return Semantics(
      liveRegion: true,
      child: Container(
        key: sheetNoticeKey,
        padding: EdgeInsets.symmetric(horizontal: metrics.space2, vertical: metrics.space1),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          border: Border(top: BorderSide(color: scheme.outlineVariant)),
        ),
        child: Text(notice, style: NotedTypography.of(context).small.copyWith(color: scheme.error)),
      ),
    );
  }

  Widget _gridOf(BuildContext context, Size box, bool editing) {
    // The scrollbars are beside the cells; a picture has none.
    final bars = widget.box.offscreen ? 0.0 : sheetScrollbarSize;
    final size = _size = Size(math.max(0, box.width - bars), math.max(0, box.height - bars));
    if (widget.box.offscreen && _windowSize != size) {
      _windowSize = size;
      _window = evaluateWindow(_data, windowFormulas(_data, _sheet, size), clock: widget.module.clock);
    }
    final w = _windowOf(size);
    final cells = w.cells;
    final showSelection = editing && _active;
    final draftAt = _draft?.locate(_data);
    final grid = RepaintBoundary(
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        label: 'Sheet ${_shownSheet.name}',
        child: CustomPaint(
          key: sheetGridKey,
          size: size,
          painter: SheetGridPainter(
            window: w,
            shown: _shown,
            sheet: _sheet,
            look: GridLook.of(context),
            texts: _texts,
            selection: showSelection ? _selection : null,
            onSelect: editing
                ? (row, column) {
                    _grid.requestFocus();
                    _select(SheetSelection(row, column));
                  }
                : null,
          ),
        ),
      ),
    );
    final scrollWidth = w.geometry.left(w.columns), scrollHeight = (w.rows - w.geometry.frozen) * sheetRowHeight;
    // The wheel scrolls over the scrollbars too.
    final stack = ClipRect(
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 0,
            width: size.width,
            height: size.height,
            child: Listener(
              onPointerDown: _onDown,
              onPointerMove: _onMove,
              onPointerUp: _onUp,
              onPointerCancel: _onUp,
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
                child: MouseRegion(
                  cursor: SystemMouseCursors.cell,
                  child: ExcludeSemantics(excluding: false, child: grid),
                ),
              ),
            ),
          ),
          // Under the handles and the cell editor, which may reach over them.
          if (bars > 0) ..._besideBars(context, w, box),
          if (_touched && showSelection && _draft == null) ..._handles(context, w),
          if (_draft != null && !_inBar) _cellEditor(context, w, draftAt),
          if (bars > 0) ...[
            SheetScrollbar(
              axis: Axis.vertical,
              track: Rect.fromLTRB(size.width, w.pinned, box.width, size.height),
              view: cells.height,
              extent: scrollHeight,
              offset: w.scroll.dy,
              onScroll: (delta) => _scrollBy(Offset(0, delta)),
            ),
            SheetScrollbar(
              axis: Axis.horizontal,
              track: Rect.fromLTRB(w.heading, size.height, size.width, box.height),
              view: cells.width,
              extent: scrollWidth,
              offset: w.scroll.dx,
              onScroll: (delta) => _scrollBy(Offset(delta, 0)),
            ),
          ],
        ],
      ),
    );
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerSignal: _onSignal,
      onPointerPanZoomStart: _onPanZoomStart,
      onPointerPanZoomUpdate: _onPanZoomUpdate,
      child: stack,
    );
  }

  // The headings and the header row go on to the edges of [box], past the ends
  // of the scrollbars.
  List<Widget> _besideBars(BuildContext context, GridWindow w, Size box) {
    final look = GridLook.of(context), line = BorderSide(color: look.line);
    Widget band(Rect rect, Color color, Border border) => Positioned.fromRect(
      rect: rect,
      child: IgnorePointer(
        child: DecoratedBox(
          decoration: BoxDecoration(color: color, border: border),
        ),
      ),
    );
    final right = w.size.width, bottom = w.size.height;
    return [
      band(Rect.fromLTRB(right, 0, box.width, sheetRowHeight), look.band, Border(bottom: line)),
      if (w.geometry.frozen > 0)
        band(Rect.fromLTRB(right, sheetRowHeight, box.width, w.pinned), look.header, Border(bottom: line)),
      band(Rect.fromLTRB(0, bottom, w.heading, box.height), look.band, Border(right: line)),
    ];
  }

  Widget _cellEditor(BuildContext context, GridWindow w, CellAddress? at) {
    final scheme = Theme.of(context).colorScheme;
    // A draft whose cell is gone or scrolled away stays in the tree, out of
    // sight, so it keeps the keyboard; the formula bar shows its text.
    final here = at != null && at.sheet == _sheet && w.shows(at.row, at.column);
    final cell = here ? w.rectOf(at.row, at.column, at.row, at.column) : const Rect.fromLTWH(-2000, 0, 100, 24);
    final room = here ? math.max(cell.width, w.size.width - cell.left) : cell.width;
    return Positioned(
      // The number of bands before it changes with the header row, and the field
      // must keep its text and caret.
      key: const ValueKey('sheet-cell-editor-place'),
      left: cell.left,
      top: cell.top,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minWidth: cell.width,
          maxWidth: room,
          minHeight: cell.height,
          maxHeight: math.max(cell.height, w.size.height - math.max(0, cell.top)),
        ),
        child: IntrinsicWidth(
          child: DecoratedBox(
            decoration: BoxDecoration(color: scheme.surface),
            position: DecorationPosition.background,
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(border: Border.all(color: scheme.primary, width: 2)),
              child: _field(context, key: sheetCellEditorKey, focus: _cellField, expands: false, label: 'Cell'),
            ),
          ),
        ),
      ),
    );
  }

  // The handles that extend a selection on touch, at two of its corners.
  List<Widget> _handles(BuildContext context, GridWindow w) {
    final s = _selection;
    if (s.wholeRows || s.wholeColumns) return const [];
    final reach = NotedMetrics.of(context).touchTarget;
    final scheme = Theme.of(context).colorScheme;
    Widget handle(Key key, int row, int column, Offset corner, SheetSelection from) => Positioned(
      left: corner.dx - reach / 2,
      top: corner.dy - reach / 2,
      width: reach,
      height: reach,
      child: GestureDetector(
        key: key,
        // It covers cells, and a tap is theirs; a drag is the handle's, which is
        // asked first.
        behavior: HitTestBehavior.translucent,
        dragStartBehavior: DragStartBehavior.down,
        onPanStart: (details) {
          // The finger moves the cell's middle, wherever it took the handle.
          final box = context.findRenderObject()! as RenderBox;
          _handleGrip =
              window.rectOf(row, column, row, column).center - box.globalToLocal(details.globalPosition);
          _select(from.to(row, column), show: false);
        },
        onPanUpdate: (details) {
          final box = context.findRenderObject()! as RenderBox;
          final (toRow, toColumn) = _dragged(window, box.globalToLocal(details.globalPosition) + _handleGrip);
          _select(_selection.to(toRow, toColumn));
        },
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
    final rect = w.rectOf(s.top, s.left, s.bottom, s.right);
    return [
      if (w.shows(s.top, s.left))
        handle(const ValueKey('sheet-handle-start'), s.top, s.left, rect.topLeft, SheetSelection(s.bottom, s.right)),
      if (w.shows(s.bottom, s.right))
        handle(const ValueKey('sheet-handle-end'), s.bottom, s.right, rect.bottomRight, SheetSelection(s.top, s.left)),
    ];
  }
}
