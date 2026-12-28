// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/editor_helpers.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart'
    show BoxRecord, RawJson, flowCsvUnguard, formatFlowDate, flowDayOf, notedPageLink;

import '../../collection_model.dart';
import 'cell_editor.dart';
import 'collection_cell_view.dart';
import 'collection_dialogs.dart';
import 'collection_editor.dart';
import 'collection_header.dart';
import 'collection_module.dart';
import 'collection_tools.dart';
import 'field_dialogs.dart';
import 'record_cards.dart';
import 'record_form.dart';
import 'record_table.dart';
import 'starting_points.dart';
import 'table_selection.dart';
import 'view_dialogs.dart';

/// The key of the strip for limits, refusals and what a paste kept.
const Key collectionNoticeKey = ValueKey('collection-notice');

/// Why records don't move in a sorted view.
const String sortedMoveNotice = "Records can't be moved while the view is sorted.";

/// What was shown and selected when a menu was opened, by ids: the active
/// [field], and the [fields] and [records] of the selected cells.
typedef _Target = ({String? view, String? field, List<String> fields, List<String> records});

/// A Collection box: its editor, or its view when it isn't [editable].
class CollectionBoxView extends StatefulWidget {
  const CollectionBoxView({super.key, required this.module, required this.box, required this.editable});

  final CollectionModule module;
  final BoxContext<CollectionData> box;
  final bool editable;

  @override
  State<CollectionBoxView> createState() => CollectionBoxViewState();
}

class CollectionBoxViewState extends State<CollectionBoxView>
    implements CollectionToolTarget, TableActions, FormActions, CardActions {
  late final CollectionEditor _editor = CollectionEditor(
    module: widget.module,
    boxId: widget.box.boxId,
    data: widget.box.data,
  );
  PageCanvasState? _host;
  CanvasController? _canvas;
  ScaffoldMessengerState? _messenger;

  // What the canvas's context menu was last opened on.
  _Target? _contextTarget;

  final FocusNode _root = FocusNode(debugLabel: 'Collection', canRequestFocus: false, skipTraversal: true);
  final FocusNode _grid = FocusNode(debugLabel: 'Collection records');
  final FocusNode _cellField = FocusNode(debugLabel: 'Collection cell');
  final GlobalKey<RecordTableState> _table = GlobalKey();
  final GlobalKey<RecordCardsState> _cards = GlobalKey();
  final GlobalKey<CollectionHeaderState> _headerKey = GlobalKey();
  final ValueNotifier<int> _highlight = ValueNotifier(-1);

  bool _active = false;
  String? _focusView;

  // The records took the focus when Focus view began, so they give it back.
  bool _tookFocus = false;
  CollectionDraft? _shownDraft;
  TableSelection? _said;

  /// The box as it is shown, for tests.
  @visibleForTesting
  CollectionEditor get editor => _editor;
  @visibleForTesting
  RecordTableState get table => _table.currentState!;
  @visibleForTesting
  RecordCardsState get cards => _cards.currentState!;

  String get _id => widget.box.boxId;
  bool get _canEdit => widget.editable && _canvas != null && !_canvas!.readOnly;

  // Life ---------------------------------------------------------------------------

  @override
  void initState() {
    super.initState();
    _editor.addListener(_edited);
    _editor.text.addListener(_typed);
    _cellField.addListener(_cellFieldChanged);
    if (widget.editable && widget.box.autofocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _grid.requestFocus();
      });
    }
  }

  RawJson? get _raw => switch (_canvas?.page.node(_id)) {
    BoxRecord(:final data) => data,
    _ => null,
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.maybeOf(context);
    final host = context.findAncestorStateOfType<PageCanvasState>(), canvas = host?.controller;
    if (identical(canvas, _canvas) && identical(host, _host)) return;
    _leaveCanvas();
    _host = host?..contextMenuOpen.addListener(_contextMenuChanged);
    _canvas = _editor.canvas = canvas;
    _editor.knows(_raw);
    canvas?.addListener(_canvasChanged);
    canvas?.editorFocusHeld.addListener(_focusHeld);
    _focusView = canvas?.focusViewId;
    _afterFrame(_syncActive);
  }

  void _leaveCanvas() {
    _canvas?.removeListener(_canvasChanged);
    _canvas?.editorFocusHeld.removeListener(_focusHeld);
    _host?.contextMenuOpen.removeListener(_contextMenuChanged);
  }

  void _contextMenuChanged() {
    if (_host!.contextMenuOpen.value) _contextTarget = _target;
  }

  @override
  void didUpdateWidget(CollectionBoxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.module, widget.module)) oldWidget.module.active.leave(this);
    if (oldWidget.editable != widget.editable) _afterFrame(_syncActive);
    if (identical(widget.box.data, _editor.data)) return;
    final raw = _raw;
    // The box host reads the box again after each write here.
    if (_editor.isOwn(raw)) return;
    _editor.knows(raw);
    if (widget.box.data != _editor.data) _editor.load(widget.box.data);
  }

  @override
  void dispose() {
    _editor
      ..removeListener(_edited)
      ..leave(_messenger);
    _leaveCanvas();
    final active = widget.module.active;
    SchedulerBinding.instance.addPostFrameCallback((_) => active.leave(this));
    _editor.dispose();
    _highlight.dispose();
    _cellField.dispose();
    _grid.dispose();
    _root.dispose();
    super.dispose();
  }

  void _afterFrame(VoidCallback run) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) run();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  // The editor's data, selection or draft changed.
  void _edited() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      _afterFrame(_edited);
      return;
    }
    final draft = _editor.draft;
    if (!identical(draft, _shownDraft)) {
      _shownDraft = draft;
      if (draft != null) {
        _typed();
      } else if (_cellField.hasFocus) {
        // Its field goes; the records have the keyboard, whatever ended it.
        _grid.requestFocus();
      }
    }
    setState(() {});
    widget.module.active.changed(this);
    _sayCell();
  }

  void _sayCell() {
    final selection = _editor.selection;
    if (!_active || selection == _said) return;
    _said = selection;
    if (!SemanticsBinding.instance.semanticsEnabled || !MediaQuery.supportsAnnounceOf(context)) return;
    final label = switch ((_editor.activeField, _editor.activeCell)) {
      (final field?, final cell?) => '${field.heading}, record ${selection.row + 1}, ${valueLabel(field, cell)}',
      _ when _editor.isCards && _editor.activeRecord != null && _editor.fields.isNotEmpty => cardLabel(
        _editor,
        selection.row,
      ),
      _ => null,
    };
    if (label != null) {
      SemanticsService.sendAnnouncement(View.of(context), '$label, selected', TextDirection.ltr);
    }
  }

  // Active -------------------------------------------------------------------------

  void _canvasChanged() {
    if (_canvas?.focusViewId != _focusView || (_active && !_root.hasFocus)) _afterFrame(_syncActive);
  }

  void _focusHeld() {
    if (!mounted || (_canvas?.editorFocusHeld.value ?? false)) return;
    if (!_root.hasFocus) _blurred();
  }

  void _focusChanged(bool focused) => focused ? _syncActive() : _blurred();

  // The user went to another app: the focus comes back with them.
  bool get _appAway => switch (WidgetsBinding.instance.lifecycleState) {
    null || AppLifecycleState.resumed => false,
    _ => true,
  };

  // The box lost the keyboard, so a draft is written.
  void _blurred() {
    final canvas = _canvas;
    if (canvas == null || canvas.editorFocusHeld.value || _appAway) return;
    _editor.commitDraft();
    _afterFrame(_syncActive);
  }

  // Something else in the box has the keyboard now, such as the search.
  void _cellFieldChanged() {
    if (!_cellField.hasFocus && _root.hasFocus) _blurred();
  }

  void _syncActive() {
    final canvas = _canvas, shown = canvas?.focusViewId;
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
    setState(() => _active = active);
    if (active) {
      widget.module.active.enter(this);
      if (_editor.view case final view?) widget.module.showsView(_id, view.id);
    } else {
      widget.module.active.leave(this);
    }
  }

  // A text field has the keyboard. One that Focus view hides (the page title)
  // can't keep it.
  static bool get _fieldHasFocus {
    final focus = FocusManager.instance.primaryFocus, at = focus?.context;
    return focus != null &&
        focus.canRequestFocus &&
        (at?.widget is EditableText || at?.findAncestorWidgetOfExactType<EditableText>() != null);
  }

  // Focus view gives the records the keyboard, unless something in the box (an
  // open cell editor) or a text field beside it has it, and the canvas gets it
  // back after.
  void _focusViewChanged({required bool entered, required bool left}) {
    if (entered && _canEdit && !_root.hasFocus && !_fieldHasFocus) {
      _tookFocus = true;
      _grid.requestFocus();
    } else if (left && _tookFocus) {
      _tookFocus = false;
      // The host takes an empty box away when it loses the focus, so that one
      // keeps it.
      if (_grid.hasPrimaryFocus && !widget.module.codec.isEmpty(_editor.data)) {
        context.findAncestorStateOfType<PageCanvasState>()?.focusCanvas();
      }
    }
  }

  // Shows a dialog or a menu. The box stays active meanwhile, and has the
  // keyboard again after.
  Future<T?> _ask<T>(Future<T?> Function(BuildContext context) open) async {
    final canvas = _canvas;
    canvas?.editorFocusHold.hold();
    try {
      return await open(context);
    } finally {
      if (mounted) (_editor.draft == null ? _grid : _cellField).requestFocus();
      SchedulerBinding.instance
        ..addPostFrameCallback((_) => canvas?.editorFocusHold.release())
        ..scheduleFrame();
    }
  }

  // Draft --------------------------------------------------------------------------

  // The first choice that fits the typed text is the one Enter takes.
  void _typed() {
    final draft = _editor.draft;
    final field = draft == null ? null : _editor.data.field(draft.field);
    if (field == null || !(field.type?.hasChoices ?? false)) return;
    final typed = _editor.text.text, options = ChoiceOptions(field, typed);
    final named = field.choiceNamed(typed);
    _highlight.value = typed.trim().isEmpty || options.length == 0
        ? -1
        : named == null
        ? 0
        : options.choices.indexWhere((choice) => choice.id == named.id);
  }

  void _beginDraft({String? typed}) {
    if (_canEdit && _editor.beginDraft(typed: typed)) _cellField.requestFocus();
  }

  bool get _canPickPage => widget.module.pickPage != null && notedLinkHost != null;

  @override
  void edit() {
    // A card is edited in its record's form.
    if (_editor.isCards) return run(CollectionTool.openRecord);
    final record = _editor.activeRecord, field = _editor.activeField, cell = _editor.activeCell;
    if (record == null || field == null || cell == null) return;
    switch (field.type) {
      case CollectionFieldType.checkbox when cell is BlankCell || cell is CheckboxCell:
        toggle(record, field.id);
      case CollectionFieldType.page when _canPickPage && cell is! KeptCell:
        _beginDraft();
        pickPage();
      default:
        _beginDraft();
    }
  }

  @override
  void toggle(String record, String field) {
    final at = _editor.data.record(record), of = _editor.data.field(field);
    if (!_canEdit || at == null || of?.type != CollectionFieldType.checkbox) return;
    final cell = cellOf(of!, at);
    // A text that doesn't fit isn't thrown away by a click.
    if (cell is KeptCell || cell is UnreadableCell) {
      if (_editor.activeRecord == record && _editor.activeField?.id == field) _beginDraft();
      return;
    }
    final isOn = cell is CheckboxCell && cell.isOn, shown = CollectionDraft.begin(_editor.data, record, field);
    if (shown == null) return;
    _editor.write(
      // Another device may have written there since.
      (commands) => shown.isInPlace(commands.data)
          ? commands.setCell(record, field, CheckboxCell(!isOn))
          : CollectionRefused(CollectionRefusalReason.gone, widget.module.limits),
      oneCell: true,
    );
  }

  // Writes the draft, and goes on from its cell.
  void _commitAndMove(int rows, int columns) {
    final s = _editor.selection;
    if (!_editor.select(_placeAt(s.row + rows, s.column + columns))) return;
    _grid.requestFocus();
  }

  @override
  void draftDone() => _goOn(1, isTab: false);

  // Enter, or Tab: the draft is written, and the next cell is active; in a form
  // that is the next field for both.
  void _goOn(int step, {required bool isTab}) {
    final (rows, columns) = isTab || _editor.isForm ? (0, step) : (step, 0);
    _isChoosing ? _takeHighlighted(rows, columns, isTab: isTab) : _commitAndMove(rows, columns);
  }

  bool get _isChoosing {
    final draft = _editor.draft;
    return draft != null && (_editor.data.field(draft.field)?.type?.hasChoices ?? false);
  }

  // Enter or Tab in a list of choices: takes the one that is highlighted.
  void _takeHighlighted(int rows, int columns, {required bool isTab}) {
    final draft = _editor.draft!, field = _editor.data.field(draft.field)!;
    final options = ChoiceOptions(field, _editor.text.text), at = _highlight.value;
    if (at < 0 || at >= options.length) return _commitAndMove(rows, columns);
    final isMore = field.type == CollectionFieldType.choices && !isTab;
    final done = at < options.choices.length ? _pick(options.choices[at], isAdding: true) : _create();
    if (!done) return;
    if (isMore) return _again(draft);
    if (_editor.activeRecord == draft.record) _commitAndMove(rows, columns);
    _grid.requestFocus();
  }

  // Several choices stay open for the next one.
  void _again(CollectionDraft draft) {
    if (_editor.activeRecord == draft.record && _editor.activeField?.id == draft.field) {
      _beginDraft();
    } else {
      _grid.requestFocus();
    }
  }

  bool _create() => _editor.commitDraft(makeChoices: true);

  // Takes [choice] for the draft's cell. One of several goes when it is there,
  // unless it [isAdding].
  bool _pick(CollectionChoice choice, {bool isAdding = false}) {
    final draft = _editor.draft!, data = _editor.data;
    final field = data.field(draft.field), record = data.record(draft.record);
    if (field == null || field.type == CollectionFieldType.choice || record == null) {
      return _editor.commitPicked(ChoicesCell.single(choice), choice.name);
    }
    final now = switch (cellOf(field, record)) {
      ChoicesCell(:final choices) => choices,
      _ => const <CollectionChoice>[],
    };
    final has = now.any((each) => each.id == choice.id);
    return _editor.commitPicked(
      ChoicesCell([...now.where((each) => each.id != choice.id), if (!has || isAdding) choice]),
      has && !isAdding ? '' : choice.name,
    );
  }

  @override
  void pickChoice(CollectionChoice choice) {
    final draft = _editor.draft;
    if (draft == null) return;
    final isMore = _editor.data.field(draft.field)?.type == CollectionFieldType.choices;
    if (_pick(choice)) isMore ? _again(draft) : _grid.requestFocus();
  }

  @override
  void createChoice() {
    final draft = _editor.draft;
    if (draft == null) return;
    final isMore = _editor.data.field(draft.field)?.type == CollectionFieldType.choices;
    if (_create()) isMore ? _again(draft) : _grid.requestFocus();
  }

  @override
  void pickDate() => unawaited(_pickDate());

  Future<void> _pickDate() async {
    final draft = _editor.draft;
    if (draft == null) return;
    final first = DateTime(1900), last = DateTime(2200, 12, 31);
    final typed = readDate(_editor.text.text);
    final today = DateUtils.dateOnly(widget.module.clock());
    var start = (typed == null ? null : DateTime.tryParse(typed)) ?? today;
    if (start.isBefore(first) || start.isAfter(last)) start = today;
    final date = await _ask(
      (context) => showDatePicker(context: context, initialDate: start, firstDate: first, lastDate: last),
    );
    // The host may have written the draft while the calendar was open.
    if (date == null || !mounted || !identical(_editor.draft, draft)) return;
    _editor.text.text = formatFlowDate(flowDayOf(date));
    if (_editor.commitDraft()) _grid.requestFocus();
  }

  @override
  void pickPage() => unawaited(_pickPage());

  Future<void> _pickPage() async {
    final draft = _editor.draft, pick = widget.module.pickPage, host = notedLinkHost;
    if (draft == null || pick == null || host == null) return;
    final page = await _ask((context) => pick(context, host));
    if (!mounted || !identical(_editor.draft, draft)) return;
    if (page != null) {
      if (_editor.commitPicked(PageCell(page.id, page.title), notedPageLink(page.id))) _grid.requestFocus();
    } else if (_editor.text.text == draft.startText) {
      _editor.dropDraft();
      _grid.requestFocus();
    }
  }

  // Keys ---------------------------------------------------------------------------

  TableSelection _placeAt(int row, int column) => TableSelection(
    row.clamp(0, math.max(0, _editor.records.length - 1)),
    column.clamp(0, math.max(0, _editor.fields.length - 1)),
  );

  void _go(int row, int column, {required bool extend}) {
    final to = _placeAt(row, column);
    _editor.select(extend ? _editor.selection.to(to.row, to.column) : to);
  }

  static final Map<LogicalKeyboardKey, (int, int)> _arrows = {
    LogicalKeyboardKey.arrowUp: (-1, 0),
    LogicalKeyboardKey.arrowDown: (1, 0),
    LogicalKeyboardKey.arrowLeft: (0, -1),
    LogicalKeyboardKey.arrowRight: (0, 1),
  };

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !widget.editable) return KeyEventResult.ignored;
    final keys = HardwareKeyboard.instance;
    if (_cellField.hasPrimaryFocus) return _draftKey(event, keys);
    // A new box's starting points are ordinary buttons.
    if (!_grid.hasPrimaryFocus || _editor.view == null) return KeyEventResult.ignored;
    // The search and a cell's field have the keyboard only some time after they
    // are asked for.
    if (_headerKey.currentState case final header? when header.isOpening) return header.earlyKey(event, keys);
    if (_editor.draft != null) return _earlyKey(event, keys);
    final command = isApple ?keys.isMetaPressed : keys.isControlPressed;
    final isDone = _editor.isForm
        ? _formKey(event.logicalKey, keys, command)
        : _editor.isCards
        ? _cardKey(event.logicalKey, keys, command)
        : _gridKey(event.logicalKey, keys, command);
    if (isDone || _anyKey(event.logicalKey, keys, command)) return KeyEventResult.handled;
    final typed = characterOf(event, keys);
    if (typed == null || !_canEdit) return KeyEventResult.ignored;
    if (_editor.isCards) {
      if (typed == ' ') edit();
      return KeyEventResult.handled;
    }
    final type = _editor.activeField?.type;
    if (typed == ' ' && type == CollectionFieldType.checkbox) {
      edit();
    } else if (_editor.isForm && type == CollectionFieldType.longText) {
      // All of it shows there, so typing goes on from its end.
      _beginDraft(typed: '${_editor.activeCell?.plainText ?? ''}$typed');
    } else {
      _beginDraft(typed: typed);
    }
    return KeyEventResult.handled;
  }

  // A key for the draft that the records still get: it does what it does in the
  // cell's field.
  KeyEventResult _earlyKey(KeyEvent event, HardwareKeyboard keys) {
    if (_draftKey(event, keys) == KeyEventResult.handled) return KeyEventResult.handled;
    return editEarly(_editor.text, event, keys) ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  KeyEventResult _draftKey(KeyEvent event, HardwareKeyboard keys) {
    final text = _editor.text;
    // Enter and the arrows are the input method's while it composes.
    if (text.value.composing.isValid) return KeyEventResult.ignored;
    final key = event.logicalKey, shift = keys.isShiftPressed;
    final isPlain = !shift && !keys.isControlPressed && !keys.isMetaPressed && !keys.isAltPressed;
    final isMultiline = _editor.isForm && _editor.draftField?.type == CollectionFieldType.longText;
    switch (key) {
      // Open record's; it writes the draft first.
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter
          when !_editor.isForm && (isApple ?keys.isMetaPressed : keys.isControlPressed):
        run(CollectionTool.openRecord);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter
          when keys.isAltPressed || (isMultiline && isPlain):
        final value = text.value;
        final at = value.selection.isValid ? value.selection : TextSelection.collapsed(offset: value.text.length);
        text.value = TextEditingValue(
          text: value.text.replaceRange(at.start, at.end, '\n'),
          selection: TextSelection.collapsed(offset: at.start + 1),
        );
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        _goOn(shift ? -1 : 1, isTab: false);
      case LogicalKeyboardKey.tab:
        _goOn(shift ? -1 : 1, isTab: true);
      case LogicalKeyboardKey.escape:
        _editor.dropDraft();
        _grid.requestFocus();
      case LogicalKeyboardKey.f2:
        _editor.isTyping = false;
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowDown when isPlain && _isChoosing:
        final field = _editor.data.field(_editor.draft!.field)!;
        final last = ChoiceOptions(field, text.text).length - 1;
        _highlight.value = (_highlight.value + (key == LogicalKeyboardKey.arrowDown ? 1 : -1)).clamp(
          math.min(0, last),
          math.max(-1, last),
        );
      case _ when _editor.isTyping && isPlain && _arrows.containsKey(key):
        final (rows, columns) = _arrows[key]!;
        _commitAndMove(rows, columns);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // A key of a form's fields.
  bool _formKey(LogicalKeyboardKey key, HardwareKeyboard keys, bool command) {
    final shift = keys.isShiftPressed, s = _editor.selection;
    if (keys.isAltPressed) return false;
    switch (key) {
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowDown:
        _go(s.row, s.column + (key == LogicalKeyboardKey.arrowUp ? -1 : 1), extend: false);
      case LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowRight:
        // Not the canvas's, which would move the box.
        break;
      case LogicalKeyboardKey.tab when !command:
        _go(s.row, s.column + (shift ? -1 : 1), extend: false);
      case LogicalKeyboardKey.home:
        _go(command ? 0 : s.row, 0, extend: false);
      case LogicalKeyboardKey.end:
        _go(command ? _editor.records.length : s.row, _editor.fields.length, extend: false);
      case LogicalKeyboardKey.pageUp when !command:
        goToRecord(-1);
      case LogicalKeyboardKey.pageDown when !command:
        goToRecord(1);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when !command:
        edit();
      case LogicalKeyboardKey.escape when _editor.isRecordOpen:
        _editor.closeRecord();
      default:
        return false;
    }
    return true;
  }

  // A key of a view's cards.
  bool _cardKey(LogicalKeyboardKey key, HardwareKeyboard keys, bool command) {
    final row = _editor.selection.row, cards = _cards.currentState;
    if (keys.isAltPressed) return false;
    void beside(int lines) => _go(cards?.geometry.beside(row, lines) ?? row, 0, extend: false);
    switch (key) {
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowDown:
        beside(key == LogicalKeyboardKey.arrowUp ? -1 : 1);
      case LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.arrowRight:
        _go(row + (key == LogicalKeyboardKey.arrowLeft ? -1 : 1), 0, extend: false);
      case LogicalKeyboardKey.home:
        _go(0, 0, extend: false);
      case LogicalKeyboardKey.end:
        _go(_editor.records.length, 0, extend: false);
      case LogicalKeyboardKey.pageUp || LogicalKeyboardKey.pageDown when !command:
        beside((key == LogicalKeyboardKey.pageUp ? -1 : 1) * (cards?.pageLines ?? 1));
      case LogicalKeyboardKey.tab when !command:
        _go(row + (keys.isShiftPressed ? -1 : 1), 0, extend: false);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when !command:
        run(CollectionTool.openRecord);
      case LogicalKeyboardKey.delete when !command:
        run(CollectionTool.deleteRecords);
      case LogicalKeyboardKey.backspace when !command:
        // Too near to typing to delete a record.
        break;
      case LogicalKeyboardKey.keyA when command:
        // Not the canvas's, which would select the boxes.
        break;
      default:
        return false;
    }
    return true;
  }

  // A key of a table's cells.
  bool _gridKey(LogicalKeyboardKey key, HardwareKeyboard keys, bool command) {
    final shift = keys.isShiftPressed, s = _editor.selection;
    final records = _editor.records, fields = _editor.fields;
    // Where an extended selection goes on from.
    final row = shift ? s.toRow : s.row, column = shift ? s.toColumn : s.column;
    if (_arrows[key] case (final rows, final columns) when !keys.isAltPressed) {
      if (!command) {
        _go(row + rows, column + columns, extend: shift);
      } else {
        bool isFilled(int row, int column) =>
            cellOf(fields[column].$1, _editor.data.record(records[row])!) is! BlankCell;
        if (records.isEmpty || fields.isEmpty) return true;
        rows != 0
            ? _go(dataEdge(row, rows, records.length, (at) => isFilled(at, column)), column, extend: shift)
            : _go(row, dataEdge(column, columns, fields.length, (at) => isFilled(row, at)), extend: shift);
      }
      return true;
    }
    final page = _table.currentState?.pageRows ?? 1;
    switch (key) {
      case LogicalKeyboardKey.home:
        _go(command ? 0 : row, 0, extend: shift);
      case LogicalKeyboardKey.end:
        _go(command ? records.length : row, fields.length, extend: shift);
      case LogicalKeyboardKey.pageUp when !command:
        _go(row - page, column, extend: shift);
      case LogicalKeyboardKey.pageDown when !command:
        _go(row + page, column, extend: shift);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter when !command:
        _go(s.row + (shift ? -1 : 1), s.column, extend: false);
      case LogicalKeyboardKey.tab when !command:
        _go(s.row, s.column + (shift ? -1 : 1), extend: false);
      case LogicalKeyboardKey.keyA when command && !shift:
        _editor.select(
          TableSelection.range(0, 0, math.max(0, records.length - 1), math.max(0, fields.length - 1)),
          show: false,
        );
      default:
        return false;
    }
    return true;
  }

  // A key that every kind of view has.
  bool _anyKey(LogicalKeyboardKey key, HardwareKeyboard keys, bool command) {
    final shift = keys.isShiftPressed;
    switch (key) {
      case LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowDown when keys.isAltPressed && !shift && !command:
        final tool = key == LogicalKeyboardKey.arrowUp ? CollectionTool.moveRecordUp : CollectionTool.moveRecordDown;
        if (reasonAgainst(tool) case final problem?) _editor.say(problem);
        run(tool);
      case LogicalKeyboardKey.pageUp when command:
        _showViewBeside(-1);
      case LogicalKeyboardKey.pageDown when command:
        _showViewBeside(1);
      case LogicalKeyboardKey.f2:
        edit();
      case LogicalKeyboardKey.delete || LogicalKeyboardKey.backspace when !command:
        run(CollectionTool.clearCells);
      case LogicalKeyboardKey.keyC when command && !shift:
        run(CollectionTool.copyCells);
      case LogicalKeyboardKey.keyX when command && !shift:
        run(CollectionTool.cut);
      case LogicalKeyboardKey.keyV when command && !shift:
        run(CollectionTool.paste);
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

  void _showViewBeside(int step) {
    final views = _editor.data.shownViews;
    final at = views.indexWhere((view) => view.id == _editor.view?.id) + step;
    if (at >= 0 && at < views.length) _editor.showView(views[at].id);
  }

  // Tools --------------------------------------------------------------------------

  @override
  CanvasController? get canvas => _canvas;

  int get _viewAt => _editor.data.shownViews.indexWhere((view) => view.id == _editor.view?.id);

  @override
  bool canOpenLink(String record, String field) {
    final of = _editor.data.field(field), at = _editor.data.record(record);
    if (at == null || (of?.type != CollectionFieldType.page && of?.type != CollectionFieldType.url)) return false;
    return switch (cellOf(of!, at)) {
      PageCell() => notedLinkHost != null,
      TextCell(:final text) => widget.module.openAddress != null && webAddress(text) != null,
      _ => false,
    };
  }

  @override
  String? get moveProblem => _editor.isSorted ? sortedMoveNotice : null;

  @override
  String? reasonAgainst(CollectionTool tool) => switch (tool) {
    CollectionTool.moveRecordUp || CollectionTool.moveRecordDown => moveProblem,
    CollectionTool.group when _editor.view?.kind != CollectionViewKind.cards => 'Only a view of cards has groups.',
    CollectionTool.cut || CollectionTool.paste || CollectionTool.clearCells when _editor.isCards =>
      'A card has no cells. Open its record.',
    _ => null,
  };

  @override
  bool canRun(CollectionTool tool) {
    if (!_active || !_canEdit || _editor.view == null) return false;
    final s = _editor.selection, records = _editor.records, fields = _editor.fields;
    final field = _editor.activeField;
    final hasCells = records.isNotEmpty && field != null;
    return switch (tool) {
      // While a text is typed the clipboard is its field's.
      CollectionTool.copyCells when _editor.isCards => records.isNotEmpty,
      CollectionTool.cut || CollectionTool.copyCells => _editor.draft == null && hasCells,
      CollectionTool.paste => _editor.draft == null && field != null && (records.isNotEmpty || !_editor.isForm),
      CollectionTool.clearCells => _editor.draft == null && hasCells,
      CollectionTool.duplicateRecords || CollectionTool.deleteRecords => records.isNotEmpty,
      CollectionTool.moveRecordUp => _editor.draft == null &&
          !_editor.isSorted &&
          records.isNotEmpty &&
          s.top > 0 &&
          // Past its group a card wouldn't move.
          _editor.isOneGroup(s.top - 1, s.top),
      CollectionTool.moveRecordDown =>
        _editor.draft == null &&
            !_editor.isSorted &&
            s.bottom < records.length - 1 &&
            _editor.isOneGroup(s.bottom, s.bottom + 1),
      CollectionTool.openRecord => !_editor.isForm && records.isNotEmpty && fields.isNotEmpty,
      CollectionTool.renameField || CollectionTool.fieldSettings => field != null,
      CollectionTool.deleteField => field != null && _editor.data.fields.length > 1,
      CollectionTool.moveFieldLeft => field != null && s.column > 0,
      CollectionTool.moveFieldRight => field != null && s.column < fields.length - 1,
      CollectionTool.hideField => field != null && fields.length > 1,
      CollectionTool.sortAscending || CollectionTool.sortDescending => field?.type != null,
      CollectionTool.clearSort => _editor.view!.sort.isNotEmpty,
      CollectionTool.openLink => hasCells && canOpenLink(_editor.activeRecord!, field.id),
      CollectionTool.moveViewLeft => _viewAt > 0,
      CollectionTool.moveViewRight => _viewAt < _editor.data.shownViews.length - 1,
      CollectionTool.deleteView => _editor.data.shownViews.length > 1,
      CollectionTool.group => _editor.view!.kind == CollectionViewKind.cards,
      CollectionTool.addRecord ||
      CollectionTool.addField ||
      CollectionTool.search ||
      CollectionTool.filter ||
      CollectionTool.sort ||
      CollectionTool.fields ||
      CollectionTool.addView ||
      CollectionTool.addCardsView ||
      CollectionTool.addFormView ||
      CollectionTool.renameView => true,
    };
  }

  // How many rules, sorted fields, fields that group or hidden fields the shown
  // view has.
  int _countOf(CollectionTool tool) => switch (tool) {
    CollectionTool.filter => _editor.view?.filter?.rules.length ?? 0,
    CollectionTool.sort => _editor.view?.sort.length ?? 0,
    CollectionTool.group => _editor.groups == null ? 0 : 1,
    CollectionTool.fields => _editor.hiddenFields.length,
    _ => 0,
  };

  @override
  bool isOn(CollectionTool tool) {
    final field = _editor.activeField?.id;
    final sort = _editor.view?.sort.where((sort) => sort.field == field).firstOrNull;
    return switch (tool) {
      CollectionTool.sortAscending => sort != null && !sort.descending,
      CollectionTool.sortDescending => sort != null && sort.descending,
      CollectionTool.filter ||
      CollectionTool.sort ||
      CollectionTool.group ||
      CollectionTool.fields => _countOf(tool) > 0,
      _ => false,
    };
  }

  _Target get _target => (
    view: _editor.view?.id,
    field: _editor.activeField?.id,
    fields: _editor.isCards ? const [] : _editor.selectedFields,
    records: _editor.selectedRecords,
  );

  // Why [tool] can't act on [target] any more, or null. One that is there but
  // isn't what is shown or selected now, such as a field another device hid,
  // isn't acted on either.
  String? _problemWith(_Target target, CollectionTool tool) {
    final data = _editor.data, now = _target;
    final (ofView, ofField, ofRecords, ofCells) = switch (tool) {
      CollectionTool.filter ||
      CollectionTool.sort ||
      CollectionTool.group ||
      CollectionTool.fields ||
      CollectionTool.clearSort ||
      CollectionTool.renameView ||
      CollectionTool.moveViewLeft ||
      CollectionTool.moveViewRight ||
      CollectionTool.deleteView => (true, false, false, false),
      CollectionTool.hideField ||
      CollectionTool.moveFieldLeft ||
      CollectionTool.moveFieldRight ||
      CollectionTool.sortAscending ||
      CollectionTool.sortDescending => (true, true, false, false),
      CollectionTool.renameField || CollectionTool.deleteField || CollectionTool.fieldSettings => (
        false,
        true,
        false,
        false,
      ),
      CollectionTool.moveRecordUp || CollectionTool.moveRecordDown => (true, false, true, false),
      CollectionTool.duplicateRecords ||
      CollectionTool.deleteRecords ||
      CollectionTool.openRecord => (false, false, true, false),
      CollectionTool.openLink => (false, true, true, false),
      CollectionTool.cut ||
      CollectionTool.copyCells ||
      CollectionTool.paste ||
      CollectionTool.clearCells => (false, false, true, true),
      // These act on the whole box.
      CollectionTool.addRecord ||
      CollectionTool.addField ||
      CollectionTool.search ||
      CollectionTool.addView ||
      CollectionTool.addCardsView ||
      CollectionTool.addFormView => (false, false, false, false),
    };
    if (ofView && target.view != null && data.view(target.view!) == null) return collectionViewGoneNotice;
    if ([if (ofField) ?target.field, if (ofCells) ...target.fields].any((id) => data.field(id) == null)) {
      return collectionFieldGoneNotice;
    }
    if (ofRecords && target.records.any((id) => data.record(id) == null)) {
      return target.records.length == 1 ? collectionRecordGoneNotice : collectionSomeRecordGoneNotice;
    }
    final isSame =
        (!ofView || target.view == now.view) &&
        (!ofField || target.field == now.field) &&
        (!ofCells || listEquals(target.fields, now.fields)) &&
        (!ofRecords || listEquals(target.records, now.records));
    return isSame ? null : collectionRefusalMessage(CollectionRefusalReason.gone, widget.module.limits);
  }

  // Whether [tool] can act on [target]; says why not.
  bool _isThere(_Target target, CollectionTool tool) {
    final problem = _problemWith(target, tool);
    if (problem != null) _editor.say(problem);
    return problem == null;
  }

  @override
  void run(CollectionTool tool) => _run(tool, _host?.invocation == null ? null : _contextTarget);

  // [target] is what [tool] was offered for, when that was before now.
  void _run(CollectionTool tool, [_Target? target]) {
    if (target != null && !_isThere(target, tool)) return;
    // It was meant for what was active before the draft was written.
    if (!canRun(tool) || !_editor.commitDraft()) return;
    // The write of the draft may have changed what there is.
    if (!canRun(tool) || (target != null && !_isThere(target, tool))) return;
    final view = _editor.view!.id, field = _editor.activeField, s = _editor.selection;
    final records = _editor.selectedRecords;
    // A card is copied with all the fields its view shows.
    final fields = _editor.isCards ? [for (final (field, _) in _editor.fields) field.id] : _editor.selectedFields;
    void write(CollectionOutcome Function(CollectionCommands commands) change, {bool isNewOrder = false}) =>
        _editor.write(change, isNewOrder: isNewOrder);
    switch (tool) {
      case CollectionTool.cut:
        unawaited(_cut(records, fields));
      case CollectionTool.copyCells:
        unawaited(_copy(copyValues(_editor.data, records, fields)));
      case CollectionTool.paste:
        unawaited(_editor.isForm ? _pasteInField() : _paste());
      case CollectionTool.clearCells:
        write((commands) => commands.clear(records, fields));
      case CollectionTool.addRecord:
        _editor.addRecord();
      case CollectionTool.duplicateRecords:
        final outcome = _editor.write((commands) => commands.duplicateRecords(records.toSet()));
        if (outcome is CollectionChanged) _selectRecords(outcome.records);
      case CollectionTool.deleteRecords:
        write((commands) => commands.deleteRecords(records.toSet()));
        _editor.select(TableSelection(_editor.selection.row, _editor.selection.column));
      case CollectionTool.moveRecordUp:
        moveRecordsTo(s.top - 1);
      case CollectionTool.moveRecordDown:
        moveRecordsTo(s.bottom + 2);
      case CollectionTool.addField:
        unawaited(_addField());
      case CollectionTool.renameField:
        unawaited(_renameField(field!));
      case CollectionTool.deleteField:
        unawaited(_deleteField(field!));
      case CollectionTool.moveFieldLeft:
        final before = _editor.fields[s.column - 1].$1.id;
        write((commands) => commands.moveFieldInView(view, field!.id, before: before));
        _editor.reveal();
      case CollectionTool.moveFieldRight:
        final after = _editor.fields[s.column + 1].$1.id;
        write((commands) => commands.moveFieldInView(view, field!.id, after: after));
        _editor.reveal();
      case CollectionTool.hideField:
        write((commands) => commands.setHidden(view, field!.id, hidden: true));
      case CollectionTool.sortAscending || CollectionTool.sortDescending:
        final sort = CollectionSort(field!.id, descending: tool == CollectionTool.sortDescending);
        write((commands) => commands.setSort(view, [sort]), isNewOrder: true);
        _editor.reveal();
      case CollectionTool.clearSort:
        write((commands) => commands.setSort(view, const []), isNewOrder: true);
        _editor.reveal();
      case CollectionTool.openLink:
        openLink(_editor.activeRecord!, field!.id);
      case CollectionTool.openRecord:
        _editor.openRecord();
      case CollectionTool.fieldSettings:
        unawaited(_ask((context) => showFieldSettings(context, _editor, field!.id)));
      case CollectionTool.search:
        _headerKey.currentState?.openSearch();
      case CollectionTool.filter:
        unawaited(_ask((context) => showFilterDialog(context, _editor, view)));
      case CollectionTool.sort:
        unawaited(_ask((context) => showSortDialog(context, _editor, view)));
      case CollectionTool.group:
        unawaited(_ask((context) => showGroupDialog(context, _editor, view)));
      case CollectionTool.fields:
        unawaited(_ask((context) => showFieldsDialog(context, _editor, view)));
      case CollectionTool.addView || CollectionTool.addCardsView || CollectionTool.addFormView:
        final kind = _viewKinds[tool]!;
        final name = freeName(kind.label, [for (final view in _editor.data.shownViews) view.name]);
        final outcome = _editor.write((commands) => commands.addView(name, kind, after: view));
        if (outcome case CollectionChanged(item: final id?)) _editor.showView(id);
      case CollectionTool.renameView:
        unawaited(_renameView(view));
      case CollectionTool.moveViewLeft:
        write((commands) => commands.moveView(view, before: commands.data.shownViews[_viewAt - 1].id));
      case CollectionTool.moveViewRight:
        write((commands) => commands.moveView(view, after: commands.data.shownViews[_viewAt + 1].id));
      case CollectionTool.deleteView:
        write((commands) => commands.deleteView(view));
    }
  }

  void _selectRecords(List<String> ids, {int left = 0, int? right}) {
    final top = _editor.rowOf(ids.first), bottom = _editor.rowOf(ids.last);
    final to = right ?? math.max(0, _editor.fields.length - 1);
    if (top < 0) return;
    // Sorted, they may not be together.
    _editor.select(
      bottom - top == ids.length - 1 ? TableSelection.range(top, left, bottom, to) : TableSelection(top, left),
    );
  }

  // Whether the clipboard has [text] now.
  Future<bool> _copy(String text) async {
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on Exception {
      if (mounted) _editor.say('The clipboard didn\'t take the text. Try again.');
      return false;
    }
    return true;
  }

  // Clears the cells once the clipboard has them, if they are still what was
  // copied. Else they are only copied.
  Future<void> _cut(List<String> records, List<String> fields) async {
    final copied = copyValues(_editor.data, records, fields);
    if (!await _copy(copied) || !mounted || !_canEdit) return;
    if (_editor.draft != null || copyValues(_editor.data, records, fields) != copied) {
      return _editor.say('The collection changed. Try again.');
    }
    _editor.write((commands) => commands.cut(records, fields));
  }

  // A copied text that no box holds is refused before it is parsed.
  bool _isTooLong(String text) {
    final limits = widget.module.limits;
    if (text.length <= limits.encodedBytes) return false;
    if (mounted) _editor.say(collectionRefusalMessage(CollectionRefusalReason.tooLarge, limits));
    return true;
  }

  Future<void> _paste() async {
    final s = _editor.selection, view = _editor.view!.id;
    final record = s.top < _editor.records.length ? _editor.records[s.top] : null;
    final field = _editor.fields[s.left].$1.id;
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text == null || text.isEmpty || _isTooLong(text)) return;
    if (text.contains('noted:')) await _editor.loadTitles();
    if (!mounted || !_canEdit || _editor.draft != null || _editor.view?.id != view) return;
    final rows = parseTabbedText(text);
    // The rows and fields as they are when it is written.
    (List<String>, List<String>)? at() {
      final row = record == null ? 0 : _editor.rowOf(record), column = _editor.columnOf(field);
      if (row < 0 || column < 0) return null;
      final shown = _editor.records;
      return (
        shown.sublist(math.min(row, shown.length), math.min(row + rows.length, shown.length)),
        [for (final (each, _) in _editor.fields.skip(column)) each.id],
      );
    }

    var target = at();
    if (target == null) return;
    final extra = CollectionCommands.extraColumns(rows, target.$2);
    PasteColumns? more;
    if (extra > 0) {
      more = await _ask((context) => askExtraColumns(context, extra));
      if (more == null || !mounted || !_canEdit || _editor.draft != null || _editor.view?.id != view) return;
      target = at();
      if (target == null) {
        return _editor.say(collectionRefusalMessage(CollectionRefusalReason.gone, widget.module.limits));
      }
    }
    final (records, fields) = target;
    final outcome = _editor.write((commands) => commands.paste(rows, records: records, fields: fields, more: more));
    if (outcome case CollectionChanged(records: final ids) when ids.isNotEmpty) {
      final left = _editor.columnOf(field);
      final width = rows.fold(1, (most, row) => math.max(most, row.length));
      _selectRecords(ids, left: left, right: math.min(left + width, _editor.fields.length) - 1);
    }
  }

  // A form shows one record, so the copied text goes into an editor there, to be
  // seen before it is written, and never over records that don't show.
  Future<void> _pasteInField() async {
    final record = _editor.activeRecord, field = _editor.activeField?.id;
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
    if (text == null || text.isEmpty || !mounted || !_canEdit || _isTooLong(text)) return;
    if (_editor.draft != null || _editor.activeRecord != record || _editor.activeField?.id != field) return;
    final rows = parseTabbedText(text);
    _beginDraft(
      typed: rows.length == 1 && rows.single.length == 1
          ? flowCsvUnguard(rows.single.single)
          : text.replaceFirst(RegExp(r'\r?\n$'), ''),
    );
  }

  @override
  void openRecord(String record) {
    final row = _editor.rowOf(record);
    if (row < 0) return;
    if (_editor.activeRecord != record && !_editor.select(TableSelection(row, _editor.selection.column))) return;
    if (widget.editable) _grid.requestFocus();
    _editor.openRecord();
  }

  @override
  void closeRecord() {
    if (widget.editable) _grid.requestFocus();
    _editor.closeRecord();
  }

  @override
  void goToRecord(int step) {
    final s = _editor.selection;
    _editor.select(_placeAt(s.row + step, s.column));
  }

  @override
  void deleteRecord() => _runHere(CollectionTool.deleteRecords);

  @override
  void clearFilter() {
    if (!_editor.commitDraft()) return;
    final view = _editor.view?.id;
    if (view != null) _editor.write((commands) => commands.setFilter(view, null), isNewOrder: true);
    _grid.requestFocus();
  }

  @override
  void clearSearch() => _editor.setSearch('');

  @override
  void addRecord() => _runHere(CollectionTool.addRecord);

  @override
  void addField() => _runHere(CollectionTool.addField);

  // Runs [tool] from a button in the box, which may not be worked in yet.
  void _runHere(CollectionTool tool) {
    if (_active) return run(tool);
    final target = _target;
    _grid.requestFocus();
    _afterFrame(() {
      _syncActive();
      _run(tool, target);
    });
  }

  static String? _problemOf(CollectionOutcome outcome) => outcome is CollectionRefused ? outcome.message : null;

  // Writes [name], typed in a dialog that has closed. When the box went meanwhile, or
  // refuses it now, a notice has it.
  CollectionOutcome? _writeName(String name, CollectionOutcome Function(CollectionCommands commands) change) {
    if (!mounted) {
      offerCollectionName(_messenger, name, collectionLeftNotice);
      return null;
    }
    final outcome = _editor.write(change);
    if (outcome == null || outcome is CollectionRefused) {
      offerCollectionName(_messenger, name, _editor.notice?.text ?? collectionBlockedNotice);
    }
    return outcome;
  }

  Future<void> _addField() async {
    final view = _editor.view!.id;
    final answer = await _ask(
      (context) => askNewField(
        context,
        problem: (name, type, unit) => _problemOf(_editor.commands.addField(name, type, unit: unit)),
      ),
    );
    if (answer == null) return;
    final (name, type, unit) = answer;
    final outcome = _writeName(name, (commands) => commands.addField(name, type, unit: unit, inView: view));
    if (outcome case CollectionChanged(item: final id?)) {
      final column = _editor.columnOf(id);
      if (column >= 0) _editor.select(TableSelection(_editor.selection.row, column));
    }
  }

  Future<void> _renameField(CollectionField field) async {
    final name = await _ask(
      (context) => askCollectionName(
        context,
        title: 'Rename field',
        action: 'Rename',
        name: field.name,
        problem: (name) => _problemOf(_editor.commands.renameField(field.id, name)),
      ),
    );
    if (name != null) _writeName(name, (commands) => commands.renameField(field.id, name));
  }

  Future<void> _deleteField(CollectionField field) async {
    final values = _editor.commands.valueCount(field.id);
    if (values > 0 && !(await _ask((context) => confirmDeleteField(context, field, values)) ?? false)) return;
    if (mounted) _editor.write((commands) => commands.deleteField(field.id));
  }

  Future<void> _renameView(String id) async {
    final view = _editor.data.view(id);
    if (view == null) return;
    final name = await _ask(
      (context) => askCollectionName(
        context,
        title: 'Rename view',
        action: 'Rename',
        name: view.name,
        problem: (name) => _problemOf(_editor.commands.renameView(id, name)),
      ),
    );
    if (name != null) _writeName(name, (commands) => commands.renameView(id, name));
  }

  void _moveView(String id, String to) {
    if (!_editor.commitDraft()) return;
    final views = _editor.data.shownViews;
    final from = views.indexWhere((view) => view.id == id), place = views.indexWhere((view) => view.id == to);
    _editor.write((commands) => from < place ? commands.moveView(id, after: to) : commands.moveView(id, before: to));
  }

  @override
  void moveRecordsTo(int place) {
    final s = _editor.selection, shown = _editor.records;
    if (_editor.isSorted || shown.isEmpty || (place >= s.top && place <= s.bottom + 1)) return;
    final ids = _editor.selectedRecords.toSet();
    _editor.write(
      (commands) => place < s.top
          ? commands.moveRecords(ids, before: shown[place])
          : commands.moveRecords(ids, after: shown[math.min(place, shown.length) - 1]),
    );
    _editor.reveal();
  }

  @override
  void setWidth(String field, double width) {
    final view = _editor.view?.id;
    if (view != null) _editor.write((commands) => commands.setWidth(view, field, width));
  }

  @override
  void openLink(String record, String field) {
    if (!canOpenLink(record, field)) return;
    final cell = cellOf(_editor.data.field(field)!, _editor.data.record(record)!);
    unawaited(
      cell is PageCell
          ? openNotedLink(cell.plainText, messenger: _messenger)
          // Only an http or https address comes out of it.
          : widget.module.openAddress!('${webAddress(cell.text)}'),
    );
  }

  Future<void> _menu(Rect at, List<PopupMenuEntry<String>> Function() items, void Function(String id) chosen) async {
    final overlay = Overlay.of(context, rootOverlay: true).context.findRenderObject()! as RenderBox;
    final from = overlay.globalToLocal(at.bottomLeft), to = overlay.globalToLocal(at.bottomRight);
    final id = await _ask(
      (context) => showMenu<String>(
        context: context,
        useRootNavigator: true,
        position: RelativeRect.fromLTRB(from.dx, from.dy, overlay.size.width - to.dx, 0),
        items: items(),
      ),
    );
    if (id != null && mounted) chosen(id);
  }

  PopupMenuEntry<String> _item(
    CollectionTool tool, {
    String? label,
    bool isDestructive = false,
    bool hasIcon = false,
  }) => NotedMenuItem(
    key: ValueKey('menu-${tool.id}'),
    value: tool.name,
    label: label ?? tool.label,
    icon: tool.checks && !hasIcon ? null : tool.icon,
    leading: tool.checks && !hasIcon ? MenuCheckMark(checked: isOn(tool)) : null,
    destructive: isDestructive,
    enabled: canRun(tool),
  );

  static const String _show = 'show ';

  @override
  void fieldMenu(Rect at) {
    final target = _target;
    // The box may not be worked in yet.
    _grid.requestFocus();
    _afterFrame(() {
      _syncActive();
      unawaited(
        _menu(
          at,
          () => [
            _item(CollectionTool.sortAscending),
            _item(CollectionTool.sortDescending),
            _item(CollectionTool.clearSort),
            const NotedMenuDivider(),
            _item(CollectionTool.renameField),
            _item(CollectionTool.fieldSettings),
            _item(CollectionTool.moveFieldLeft),
            _item(CollectionTool.moveFieldRight),
            _item(CollectionTool.hideField),
            _item(CollectionTool.addField),
            for (final field in _editor.hiddenFields)
              NotedMenuItem(value: '$_show${field.id}', label: 'Show "${field.name}"', icon: Icons.visibility_outlined),
            const NotedMenuDivider(),
            _item(CollectionTool.deleteField, isDestructive: true),
          ],
          (id) => id.startsWith(_show)
              ? _showField(target.view!, id.substring(_show.length))
              : _run(CollectionTool.values.byName(id), target),
        ),
      );
    });
  }

  void _showField(String view, String field) {
    if (_editor.data.view(view) == null) return _editor.say(collectionViewGoneNotice);
    if (_editor.data.field(field) == null) return _editor.say(collectionFieldGoneNotice);
    _editor.write((commands) => commands.setHidden(view, field, hidden: false));
  }

  void _showView(String view) =>
      _editor.data.view(view) == null ? _editor.say(collectionViewGoneNotice) : _editor.showView(view);

  void _headerMenu(Rect at, List<PopupMenuEntry<String>> Function() items) {
    if (!_editor.commitDraft()) return;
    final target = _target;
    _grid.requestFocus();
    _afterFrame(() {
      _syncActive();
      unawaited(
        _menu(
          at,
          items,
          (id) {
            if (id == _field) {
              // What its menu has is for this field too.
              if (_isThere(target, CollectionTool.fieldSettings)) fieldMenu(at);
            } else if (id.startsWith(_show)) {
              _showView(id.substring(_show.length));
            } else {
              _run(CollectionTool.values.byName(id), target);
            }
          },
        ),
      );
    });
  }

  static const String _field = 'field';

  // The active field's menu, for the keyboard, which can't open it at its heading.
  List<PopupMenuEntry<String>> get _fieldItem => [
    if (_editor.activeField case final field?)
      NotedMenuItem(
        key: const ValueKey('menu-collection-field'),
        value: _field,
        label: 'Field "${field.name}"…',
        icon: Icons.view_column_outlined,
      ),
  ];

  static const Map<CollectionTool, CollectionViewKind> _viewKinds = {
    CollectionTool.addView: CollectionViewKind.table,
    CollectionTool.addCardsView: CollectionViewKind.cards,
    CollectionTool.addFormView: CollectionViewKind.form,
  };

  // The kinds of a new view.
  List<PopupMenuEntry<String>> _newViews({required bool isAlone}) => [
    for (final MapEntry(key: tool, value: kind) in _viewKinds.entries)
      _item(tool, label: isAlone ? kind.label : null),
  ];

  List<PopupMenuEntry<String>> get _viewItems => [
    _item(CollectionTool.renameView),
    _item(CollectionTool.moveViewLeft),
    _item(CollectionTool.moveViewRight),
    // Cards have no headings whose menu has it.
    if (_editor.isCards) _item(CollectionTool.clearSort),
    const NotedMenuDivider(),
    _item(CollectionTool.deleteView, isDestructive: true),
  ];

  void _addViewMenu(Rect at) => _headerMenu(at, () => _newViews(isAlone: true));

  void _viewMenu(Rect at) => _headerMenu(
    at,
    () => [
      ..._viewItems,
      if (_editor.activeField != null) ...[const NotedMenuDivider(), ..._fieldItem],
    ],
  );

  // The header's buttons of the shown view.
  List<CollectionTool> get _viewTools => [
    CollectionTool.filter,
    CollectionTool.sort,
    if (_editor.view?.kind == CollectionViewKind.cards) CollectionTool.group,
    CollectionTool.fields,
  ];

  // Everything of a narrow header, the views, and the menu of the active field.
  void _moreMenu(Rect at) => _headerMenu(
    at,
    () => [
      _item(CollectionTool.search),
      for (final tool in _viewTools)
        _item(tool, label: _countOf(tool) == 0 ? null : '${tool.label}: ${_stateOf(tool)}', hasIcon: true),
      const NotedMenuDivider(),
      for (final view in _editor.data.shownViews)
        NotedMenuItem(
          key: ValueKey('menu-collection-view-${view.id}'),
          value: '$_show${view.id}',
          label: view.name,
          leading: MenuCheckMark(checked: view.id == _editor.view?.id),
        ),
      const NotedMenuDivider(),
      ..._fieldItem,
      _item(CollectionTool.addField),
      const NotedMenuDivider(),
      ..._newViews(isAlone: false),
      ..._viewItems,
    ],
  );

  // Start --------------------------------------------------------------------------

  /// The ways to begin a new box, in their order.
  List<StartingPoint> get _startingPoints => [
    for (final start in CollectionStart.values)
      (
        id: start.name,
        name: start.label,
        about: start.about,
        icon: switch (start) {
          CollectionStart.empty => Icons.table_rows_outlined,
          CollectionStart.inventory => Icons.inventory_2_outlined,
          CollectionStart.equipment => Icons.verified_outlined,
          CollectionStart.maintenance => Icons.build_outlined,
          CollectionStart.contacts => Icons.contacts_outlined,
        },
        onStart: () => _start(start.make()),
      ),
    (
      id: 'paste',
      name: 'Paste rows',
      about: 'The first copied row has the names',
      icon: Icons.content_paste_rounded,
      onStart: () => unawaited(_startFromClipboard()),
    ),
  ];

  bool _start(CollectionData content) {
    final outcome = _editor.write((commands) => commands.start(content));
    _grid.requestFocus();
    return outcome is CollectionChanged;
  }

  Future<void> _startFromClipboard() async {
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (!mounted || !_canEdit || _isTooLong(text)) return;
    const nothing = 'Copy rows first, from a spreadsheet or a table.';
    if (text.trim().isEmpty) return _editor.say(nothing);
    final builder = CollectionBuilder(limits: widget.module.limits, clock: widget.module.clock);
    parseTabbedText(text).every(builder.addRow);
    switch (builder.finish()) {
      case CollectionBuilt(:final data) when data.fields.isEmpty:
        _editor.say(nothing);
      case CollectionBuilt(:final data, :final notes):
        if (_start(data) && notes.isNotEmpty) _editor.say(notes.join(' '), isProblem: false, isOfWrite: true);
      case CollectionBuildRefused(:final message):
        _editor.say('The copied text $message${message.endsWith('.') ? '' : '.'}');
    }
  }

  // Build --------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final view = _editor.view, isEditing = widget.editable && _canvas != null;
    return Focus(
      focusNode: _root,
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: _focusChanged,
      onKeyEvent: _onKey,
      child: Material(
        color: Theme.of(context).colorScheme.surface,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (view != null) _header(view, isEditing),
            Expanded(
              child: Focus(
                focusNode: _grid,
                canRequestFocus: isEditing,
                child: view == null ? _new(isEditing) : _bodyOf(view, isEditing),
              ),
            ),
            if (_notice case (:final text, :final isProblem)) _strip(context, text, isProblem: isProblem),
          ],
        ),
      ),
    );
  }

  CollectionNotice? get _notice {
    final draft = _editor.draft;
    if (_editor.notice == null && draft != null && !draft.isInPlace(_editor.data)) {
      return (text: 'This value was changed or deleted. Your text will go to a new record.', isProblem: false);
    }
    return _editor.notice;
  }

  Widget _header(CollectionView view, bool isEditing) {
    final isWorking = isEditing && _active;
    return CollectionHeader(
      key: _headerKey,
      views: _editor.data.shownViews,
      shown: view.id,
      count: _editor.records.length,
      total: _editor.data.records.length,
      search: _editor.search,
      onShow: (id) {
        if (isEditing && !_root.hasFocus) _grid.requestFocus();
        _editor.showView(id);
      },
      onSearch: widget.box.offscreen ? null : _editor.setSearch,
      onSearchLeft: isEditing
          ? () {
              // The record that is selected now is the one to come back to.
              _editor.select(_editor.selection);
              _grid.requestFocus();
            }
          : null,
      onAdd: isWorking ? _addViewMenu : null,
      onRename: isWorking
          ? (id) {
              if (_editor.showView(id)) run(CollectionTool.renameView);
            }
          : null,
      onMove: isWorking ? _moveView : null,
      onMenu: isWorking ? _viewMenu : null,
      onMore: isEditing ? _moreMenu : null,
      actions: [
        if (isEditing)
          for (final tool in _viewTools)
            (
              id: tool.name,
              label: tool.label,
              icon: tool.icon,
              count: _countOf(tool),
              hasCount: tool != CollectionTool.group,
              state: _stateOf(tool),
              onTap: () => _runHere(tool),
            ),
      ],
    );
  }

  String _stateOf(CollectionTool tool) {
    final count = _countOf(tool);
    return switch (tool) {
      CollectionTool.filter => count == 1 ? '1 rule' : '$count rules',
      CollectionTool.sort => count == 1 ? '1 field' : '$count fields',
      CollectionTool.group => 'by ${_editor.data.field(_editor.view?.group ?? '')?.name ?? ''}',
      _ => '$count hidden',
    };
  }

  Widget _new(bool isEditing) => isEditing
      ? StartingPoints(points: _startingPoints)
      : Center(
          child: Text(
            'Empty collection',
            style: NotedTypography.of(context).small.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
          ),
        );

  // The records as the view shows them, or the one that is open.
  Widget _bodyOf(CollectionView view, bool isEditing) => _editor.fields.isEmpty
      ? _allHidden(isEditing)
      : _editor.isForm
      ? RecordForm(
          editor: _editor,
          actions: this,
          isEditing: isEditing,
          isActive: _active,
          isPicture: widget.box.offscreen,
          grid: _grid,
          cellField: _cellField,
          highlight: _highlight,
          canPickPage: _canPickPage,
        )
      : _editor.isCards
      ? RecordCards(key: _cards, editor: _editor, actions: this, isEditing: isEditing, isActive: _active, grid: _grid)
      : RecordTable(
          key: _table,
          editor: _editor,
          actions: this,
          isEditing: isEditing,
          isActive: _active,
          isPicture: widget.box.offscreen,
          grid: _grid,
          cellField: _cellField,
          highlight: _highlight,
          canPickPage: _canPickPage,
        );

  Widget _allHidden(bool isEditing) {
    final metrics = NotedMetrics.of(context);
    return SingleChildScrollView(
      padding: EdgeInsets.all(metrics.space4),
      child: Wrap(
        spacing: metrics.space2,
        runSpacing: metrics.space2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('This view hides all fields.', style: NotedTypography.of(context).small),
          if (isEditing)
            for (final field in _editor.hiddenFields)
              OutlinedButton(onPressed: () => _showField(_editor.view!.id, field.id), child: Text('Show "${field.name}"')),
        ],
      ),
    );
  }

  Widget _strip(BuildContext context, String text, {required bool isProblem}) {
    final scheme = Theme.of(context).colorScheme, metrics = NotedMetrics.of(context);
    final color = isProblem ? scheme.error : scheme.onSurfaceVariant;
    return Semantics(
      liveRegion: true,
      child: Container(
        key: collectionNoticeKey,
        padding: EdgeInsets.symmetric(horizontal: metrics.space2, vertical: metrics.space1),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest,
          border: Border(top: BorderSide(color: scheme.outlineVariant)),
        ),
        child: Row(
          children: [
            Icon(isProblem ? Icons.error_outline_rounded : Icons.info_outline_rounded, size: 14, color: color),
            SizedBox(width: metrics.space1),
            Expanded(
              child: Text(
                text,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: NotedTypography.of(context).small.copyWith(color: color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
