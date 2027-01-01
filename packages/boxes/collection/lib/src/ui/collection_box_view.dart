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
import 'early_key.dart';
import 'field_dialogs.dart';
import 'record_cards.dart';
import 'record_form.dart';
import 'record_table.dart';
import 'starting_points.dart';
import 'table_selection.dart';
import 'view_dialogs.dart';

part 'collection_clipboard.dart';
part 'collection_keys.dart';
part 'collection_menus.dart';

/// The key of the strip for limits, refusals and what a paste kept.
const Key collectionNoticeKey = ValueKey('collection-notice');

/// Why records don't move in a sorted view.
const String sortedMoveNotice = "Records can't be moved while the view is sorted.";

/// What was shown and selected when a menu was opened, by ids: the active
/// [field], and the [fields] and [records] of the selected cells.
typedef _Target = ({String? view, String? field, List<String> fields, List<String> records});

// The kind of view that each tool adds.
const Map<CollectionTool, CollectionViewKind> _viewKinds = {
  CollectionTool.addView: CollectionViewKind.table,
  CollectionTool.addCardsView: CollectionViewKind.cards,
  CollectionTool.addFormView: CollectionViewKind.form,
};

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

  // What a menu of the toolbar was last opened on.
  _Target? _toolbarTarget;

  final FocusNode _root = FocusNode(debugLabel: 'Collection', canRequestFocus: false, skipTraversal: true);
  final FocusNode _grid = FocusNode(debugLabel: 'Collection records');
  final FocusNode _cellField = FocusNode(debugLabel: 'Collection cell');
  final GlobalKey<RecordTableState> _table = GlobalKey();
  final GlobalKey<RecordCardsState> _cards = GlobalKey();
  final GlobalKey<CollectionHeaderState> _headerKey = GlobalKey();
  final ValueNotifier<int> _highlight = ValueNotifier(-1);

  late final AppLifecycleListener _lifecycle;
  Timer? _midnight;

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
    _lifecycle = AppLifecycleListener(onResume: _checkDay);
    _watchDay();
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
    _host = host
      ?..contextMenuOpen.addListener(_contextMenuChanged)
      ..toolbarMenuOpen.addListener(_toolbarMenuChanged);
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
    _host?.toolbarMenuOpen.removeListener(_toolbarMenuChanged);
  }

  void _contextMenuChanged() {
    if (_host!.contextMenuOpen.value) _contextTarget = _target;
  }

  void _toolbarMenuChanged() {
    if (_host!.toolbarMenuOpen.value) _toolbarTarget = _target;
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
    _midnight?.cancel();
    _lifecycle.dispose();
    _editor.dispose();
    _highlight.dispose();
    _cellField.dispose();
    _grid.dispose();
    _root.dispose();
    super.dispose();
  }

  static const Duration _dayLook = Duration(minutes: 1);

  // Waits for the next midnight while the shown records change with the day,
  // a minute at most: a timer need not count a sleep, and the clock may be set.
  void _watchDay() {
    if (!_editor.isAboutDay) {
      _midnight?.cancel();
      _midnight = null;
      return;
    }
    if (_midnight != null) return;
    final now = widget.module.clock();
    final next = (now.isUtc ? DateTime.utc : DateTime.new)(now.year, now.month, now.day + 1);
    final left = next.difference(now);
    _midnight = Timer(left < _dayLook ? left : _dayLook, _checkDay);
  }

  void _checkDay() {
    _midnight?.cancel();
    _midnight = null;
    _editor.checkDay();
    _watchDay();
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
    _watchDay();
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
    final field = draft == null ? null : _editor.draftField;
    if (field == null) return;
    if (!(field.type?.hasChoices ?? false)) {
      _highlight.value = -1;
      return;
    }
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
    return draft != null && draft.type.hasChoices;
  }

  // Enter or Tab in a list of choices: takes the one that is highlighted.
  void _takeHighlighted(int rows, int columns, {required bool isTab}) {
    final draft = _editor.draft!, field = _editor.draftField!;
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
    final field = _editor.draftField, record = data.record(draft.record);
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
    final isMore = draft.type == CollectionFieldType.choices;
    if (_pick(choice)) isMore ? _again(draft) : _grid.requestFocus();
  }

  @override
  void createChoice() {
    final draft = _editor.draft;
    if (draft == null) return;
    final isMore = draft.type == CollectionFieldType.choices;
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

  TableSelection _placeAt(int row, int column) => TableSelection(
    row.clamp(0, math.max(0, _editor.records.length - 1)),
    column.clamp(0, math.max(0, _editor.fields.length - 1)),
  );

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
  void run(CollectionTool tool) {
    final host = _host;
    final asked = host?.invocation != null
        ? _contextTarget
        : (host?.toolbarMenuOpen.value ?? false)
        ? _toolbarTarget
        : null;
    _run(tool, asked);
  }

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

  Future<void> _addField() async {
    final view = _editor.view!.id;
    final answer = await _ask(
      (context) => askNewField(
        context,
        problem: (name, type, unit) => _problemOf(_editor.commands.addField(name, type, unit: unit)),
      ),
    );
    if (answer == null || !mounted) return;
    final (name, type, unit) = answer;
    final outcome = _editor.write((commands) => commands.addField(name, type, unit: unit, inView: view));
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
    if (name != null && mounted) _editor.write((commands) => commands.renameField(field.id, name));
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
    if (name != null && mounted) _editor.write((commands) => commands.renameView(id, name));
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

  @override
  void fieldMenu(Rect at) => _fieldMenu(at);

  // The header's buttons of the shown view.
  List<CollectionTool> get _viewTools => [
    CollectionTool.filter,
    CollectionTool.sort,
    if (_editor.view?.kind == CollectionViewKind.cards) CollectionTool.group,
    CollectionTool.fields,
  ];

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
