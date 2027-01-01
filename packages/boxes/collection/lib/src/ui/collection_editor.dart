// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show Bounds, BoxRecord, RawJson, flowDayOf, hasEncryptionMark, newId;

import '../../collection_model.dart';
import 'collection_module.dart';
import 'live_record.dart';
import 'table_selection.dart';

/// Said when a write can't reach the page now.
const String collectionBlockedNotice = "This collection can't be changed now.";

/// Said in a dialog whose box isn't on the screen any more, or can only be
/// read.
const String collectionLeftNotice = "The collection can't be changed from here any more, so nothing was changed.";

/// Said when a text went to a new record, because its own cell is gone or was
/// changed, and the record's name is [CollectionCommands.recoveredName].
const String collectionRecoveredNotice =
    'That value was changed or deleted. Your text is in a new record, '
    '"${CollectionCommands.recoveredName}".';

/// Said instead when the text is in the first field: it is the record's name.
const String collectionRecoveredAsNameNotice = 'That value was changed or deleted. Your text is in a new record.';

/// Said when what a dialog or a menu was opened for is gone.
const String collectionViewGoneNotice = 'This view was deleted, so nothing was changed.';
const String collectionFieldGoneNotice = 'This field was deleted, so nothing was changed.';
const String collectionRecordGoneNotice = 'This record was deleted, so nothing was changed.';
const String collectionSomeRecordGoneNotice = 'A selected record was deleted, so nothing was changed.';

/// What the strip below a box says.
typedef CollectionNotice = ({String text, bool isProblem});

/// The records and fields at the active cell of a selection and at the cell
/// across from it.
typedef _Corners = ({String? record, String? field, String? toRecord, String? toField});

/// How a draft ended.
enum _Commit {
  written,

  /// Its text is in a "Recovered text" record.
  recovered,

  /// It is still open: the text was refused.
  refused,
}

/// One Collection box as it is shown and edited: its data and the page's live
/// record, the shown view with its records, the selection, the one draft, and
/// every write. It has no widgets, so each kind of view can show it.
final class CollectionEditor extends ChangeNotifier {
  CollectionEditor({required this.module, required this.boxId, required CollectionData data}) : _data = data {
    _viewId = module.shownView(data, boxId)?.id;
    _query();
  }

  final CollectionModule module;
  final String boxId;
  late final LiveRecord _live = LiveRecord(module.codec);

  /// The page the box is on; null in a picture.
  CanvasController? canvas;

  /// How often the shown records were worked out, all boxes together, for the
  /// tests that count work.
  @visibleForTesting
  static int queries = 0;

  CollectionData get data => _data;
  CollectionData _data;

  CollectionNotice? get notice => _notice;
  CollectionNotice? _notice;

  // The undo of the change the notice is about.
  CollectionEdit? _noticeOf;

  /// Shows [text] in the strip below the box, until the next write; one about
  /// the last write ([isOfWrite]) until that is undone, too.
  void say(String text, {bool isProblem = true, bool isOfWrite = false}) {
    if (!isOfWrite) _noticeOf = null;
    _notice = (text: text, isProblem: isProblem);
    notifyListeners();
  }

  void clearNotice() {
    if (_notice == null) return;
    _notice = null;
    notifyListeners();
  }

  // Data and writes ------------------------------------------------------------

  /// The page's own data [raw] is what the editor shows.
  void knows(RawJson? raw) => _live.own = raw;

  /// Whether [raw] is what the editor wrote or loaded last.
  bool isOwn(RawJson? raw) => raw != null && identical(raw, _live.own);

  /// Shows [data], which was changed elsewhere. A draft stays open.
  void load(CollectionData data) {
    // What was said of a change goes when that is undone.
    if (_noticeOf case final undo? when _notice != null && undo.applyTo(_data).$1 == data) {
      _notice = null;
      _noticeOf = null;
    }
    _data = data;
    _query();
    notifyListeners();
  }

  CollectionCommands _commandsOn(CollectionData data) =>
      CollectionCommands(data, limits: module.limits, clock: module.clock, pageTitle: (page) => _titles[page]);

  /// The commands on the shown data, to ask what one would do.
  CollectionCommands get commands => _commandsOn(_data);

  bool _writing = false;

  /// Runs [change] on the page's data and writes what comes of it. When the
  /// page has other data than the box shows, that is shown first, and only a
  /// change to [oneCell] goes on. [isNewOrder] for a change of what the view
  /// shows: then no record stays where it was. Null when nothing could be
  /// written.
  CollectionOutcome? write(
    CollectionOutcome Function(CollectionCommands commands) change, {
    bool oneCell = false,
    bool isNewOrder = false,
  }) {
    final canvas = this.canvas;
    if (canvas == null || _writing) return null;
    _writing = true;
    _noticeOf = null;
    try {
      switch (_live.check(canvas, boxId, _data)) {
        case LiveState.blocked:
          _notice = (text: collectionBlockedNotice, isProblem: true);
          return null;
        case LiveState.changed:
          _data = _live.outside!;
          _query();
          if (!oneCell) {
            _notice = (text: _changedNotice, isProblem: true);
            return null;
          }
        case LiveState.same:
          break;
      }
      final outcome = change(commands);
      switch (outcome) {
        case CollectionRefused(:final message):
          _notice = (text: message, isProblem: true);
        case CollectionUnchanged():
          _notice = null;
        case CollectionChanged(:final data, :final undo, :final records):
          final record = canvas.editBox(boxId, data, undo: undo);
          if (record == null) {
            _notice = (text: collectionBlockedNotice, isProblem: true);
            return null;
          }
          _live.own = record.data;
          _data = data;
          _beforeSearch = null;
          _noticeOf = undo;
          final said = _saidOf(outcome);
          _notice = said.isEmpty ? null : (text: said, isProblem: false);
          if (isNewOrder) {
            _staying = const {};
          } else if (records.isNotEmpty) {
            _staying = {if (_staying.contains(activeRecord) && records.contains(activeRecord)) ..._staying, ...records};
          }
          _query();
      }
      return outcome;
    } finally {
      _writing = false;
      notifyListeners();
    }
  }

  // The choices a paste made, and the texts it kept.
  static String _saidOf(CollectionChanged change) {
    final kept = change.kept, choices = change.newChoices;
    final made = choices.values.fold(0, (sum, count) => sum + count);
    final to = choices.length == 1 ? change.data.field(choices.keys.single)!.name : '${choices.length} fields';
    return [
      if (made > 0) 'Added $made ${made == 1 ? 'choice' : 'choices'} to $to.',
      if (kept == 1) "1 value doesn't fit its field. It is kept as text.",
      if (kept > 1) "$kept values don't fit their fields. They are kept as text.",
    ].join(' ');
  }

  /// [write] for a dialog, which can outlive the box: what to say there when
  /// nothing was done, and null when it was.
  String? writeFromDialog(CollectionOutcome Function(CollectionCommands commands) change, {bool isNewOrder = false}) {
    if (_hasLeft) return collectionLeftNotice;
    final outcome = write(change, isNewOrder: isNewOrder);
    if (outcome is CollectionChanged || outcome is CollectionUnchanged) return null;
    final problem = _notice?.text ?? collectionBlockedNotice;
    clearNotice();
    return problem;
  }

  /// Whether the box is gone from the screen. Nothing can listen to it then.
  bool get hasLeft => _hasLeft;
  bool _hasLeft = false;

  static final String _changedNotice = collectionRefusalMessage(CollectionRefusalReason.gone, const CollectionLimits());

  // The titles of the pages that can be linked, by id.
  Map<String, String> _titles = const {};

  /// Reads the pages' titles, for a typed or pasted page address.
  Future<void> loadTitles() async {
    try {
      final pages = await notedLinkHost?.pages();
      if (pages != null) _titles = {for (final page in pages) page.id: page.title};
    } on Object {
      // Without titles a page shows its address.
    }
  }

  // View, search and shown records ------------------------------------------------

  String? _viewId;

  /// The view that shows; null in a new box.
  CollectionView? get view => switch (_viewId) {
    null => null,
    final id => _data.view(id),
  };

  String get search => _search;
  String _search = '';

  /// The ids of the shown records, in their order.
  List<String> get records => _records;
  List<String> _records = const [];

  /// The shown fields, in the view's order.
  List<(CollectionField, ViewField)> get fields => _fields;
  List<(CollectionField, ViewField)> _fields = const [];

  /// The fields the view hides.
  List<CollectionField> get hiddenFields => switch (view) {
    null => const [],
    final view => [
      for (final (field, place) in _data.fieldsIn(view, withHidden: true))
        if (place.hidden) field,
    ],
  };

  // The records that are worked on stay where they are, whatever the filter and
  // the sort say, until the selection goes to another one or the view changes.
  Set<String> _staying = const {};

  /// The shown records under the choices that group the cards; null when they
  /// have no groups. [records] has them in the same order.
  List<({CollectionChoice? choice, List<String> records})>? get groups => _groups;
  List<({CollectionChoice? choice, List<String> records})>? _groups;

  // The shown records as the filter and the sort give them.
  List<String> _ungrouped = const [];

  /// Whether the shown records at [row] and [other] are in one group, or there
  /// are no groups.
  bool isOneGroup(int row, int other) {
    final groups = _groups;
    if (groups == null) return true;
    int groupOf(int row) {
      var left = row;
      return groups.indexWhere((group) => (left -= group.records.length) < 0);
    }

    return groupOf(row) == groupOf(other);
  }

  Map<String, int>? _rows;

  /// The place of a record among the shown ones, or -1.
  int rowOf(String record) => (_rows ??= {for (final (i, id) in _records.indexed) id: i})[record] ?? -1;

  int columnOf(String field) => _fields.indexWhere((at) => at.$1.id == field);

  /// Whether the view's order isn't the saved one.
  bool get isSorted => view?.sort.any((sort) => _data.field(sort.field)?.type != null) ?? false;

  // The day the shown records were worked out for.
  int _day = 0;

  /// Whether the shown records change with the day.
  bool get isAboutDay => switch (view) {
    null => false,
    final view => isAboutToday(_data, view),
  };

  /// Works the shown records out again when they are another day's.
  void checkDay() {
    if (!isAboutDay || flowDayOf(module.clock()) == _day) return;
    // What is typed in stays in sight.
    if (_draft case final draft?) _staying = {..._staying, draft.record};
    _query();
    notifyListeners();
  }

  void _query() {
    if (_viewId == null || this.view == null) {
      _viewId = module.shownView(_data, boxId)?.id;
      _isOpen = false;
    }
    if (_draft case final draft?) {
      final now = _data.field(draft.field);
      if (now?.type == draft.type) _draftField = now;
    }
    final view = this.view, before = _records, ids = _ids;
    _groups = null;
    if (view == null) {
      _records = const [];
      _fields = const [];
    } else {
      queries++;
      if (_staying.isNotEmpty) _staying = {..._staying.where((id) => _data.placeOf(id) >= 0)};
      _fields = _data.fieldsIn(view);
      final previous = _ungrouped, today = module.clock();
      _day = flowDayOf(today);
      final shown = recordsIn(
        _data,
        view,
        today: today,
        search: _search,
        staying: _staying,
        // Unsorted, a record stays where it is saved.
        previous: _staying.isEmpty
            ? const []
            : isSorted
            ? previous
            : [for (final record in _data.records) record.id],
      );
      _records = shown.records;
      _groups = shown.groups;
      _ungrouped = shown.ungrouped;
    }
    _rows = null;
    _selection = _placed(ids, _selection, before);
  }

  /// Shows the view [id]. False when it doesn't show after.
  bool showView(String id) {
    if (!commitDraft() || _data.view(id) == null) return false;
    if (id == _viewId) return true;
    _leftAt[_viewId!] = _selection;
    _isOpen = false;
    _viewId = id;
    module.showsView(boxId, id);
    _staying = const {};
    _beforeSearch = null;
    _ids = null;
    _selection = _leftAt[id] ?? TableSelection.start;
    _query();
    notifyListeners();
    return true;
  }

  /// Which record and field were active in each view, this session.
  final Map<String, TableSelection> _leftAt = {};

  /// How far each view is scrolled, this session.
  final Map<String, Offset> scrolls = {};

  // Form ---------------------------------------------------------------------------

  /// Whether one record shows, the active one, as a form. Cards have no
  /// editor, so a draft that is open there, because its own view was deleted
  /// elsewhere, has the form's.
  bool get isForm => _isOpen || switch (view?.kind) {
    CollectionViewKind.form => true,
    CollectionViewKind.cards => _draft != null,
    _ => false,
  };

  /// Whether the records show as cards. The selection is one record then, and
  /// no field is active.
  bool get isCards => !isForm && view?.kind == CollectionViewKind.cards;

  /// Whether that is over a view of another kind.
  bool get isRecordOpen => _isOpen;
  bool _isOpen = false;

  // The field that was active when the record was opened.
  String? _openedAt;

  /// Shows the active record as a form, over the view.
  void openRecord() {
    if (!commitDraft() || isForm || activeRecord == null) return;
    _openedAt = activeField?.id;
    _isOpen = true;
    select(_selection);
  }

  /// Goes back to the view, to the cell the record was opened at; in the row
  /// of the record that shows now.
  void closeRecord() {
    if (!_isOpen || !commitDraft()) return;
    _isOpen = false;
    final column = columnOf(_openedAt ?? '');
    select(TableSelection(_selection.row, column < 0 ? _selection.column : column));
  }

  /// Shows the records that have [text]. Without one, the record that was
  /// selected before the search is again, unless another one was picked since.
  void setSearch(String text) {
    if (text == _search) return;
    if (_search.isEmpty) _beforeSearch = _ids ?? _idsOf(_selection);
    _search = text;
    _staying = const {};
    if (text.isEmpty) {
      _ids = _beforeSearch ?? _ids;
      _beforeSearch = null;
      _reveals++;
    }
    _query();
    notifyListeners();
  }

  // The records and fields that were selected when the search began.
  _Corners? _beforeSearch;

  // Selection --------------------------------------------------------------------

  TableSelection get selection => _selection;
  TableSelection _selection = TableSelection.start;

  // The records and fields at the selection's corners, so it stays on them.
  _Corners? _ids;

  /// Counts the times the active end of the selection is to be scrolled to.
  int get reveals => _reveals;
  int _reveals = 0;

  void reveal() {
    _reveals++;
    notifyListeners();
  }

  String? _recordAt(int row) => row >= 0 && row < _records.length ? _records[row] : null;
  String? _fieldAt(int column) => column >= 0 && column < _fields.length ? _fields[column].$1.id : null;

  String? get activeRecord => _recordAt(_selection.row);

  /// The field of the active cell; null without one, as in cards.
  CollectionField? get activeField =>
      !isCards && _selection.column < _fields.length ? _fields[_selection.column].$1 : null;

  /// The value of the active cell; null without one.
  CollectionCell? get activeCell {
    final record = activeRecord, field = activeField;
    return record == null || field == null ? null : cellOf(field, _data.record(record)!);
  }

  /// The selected records, in their shown order.
  List<String> get selectedRecords => _records.isEmpty
      ? const []
      : _records.sublist(math.min(_selection.top, _records.length), math.min(_selection.bottom + 1, _records.length));

  List<String> get selectedFields => [
    for (var i = _selection.left; i <= _selection.right && i < _fields.length; i++) _fields[i].$1.id,
  ];

  // Where [ids] are now; a record or field that is gone leaves its place to the
  // next one. A range whose records aren't the ones it had becomes one cell, and
  // so does any range where one record shows as the selected one: in a form and
  // in cards, whatever led there. Every selection that can be a range comes
  // through here.
  TableSelection _placed(_Corners? ids, TableSelection old, List<String> before) {
    int row(String? id, int at) => switch (id == null ? -1 : rowOf(id)) {
      -1 => at.clamp(0, math.max(0, _records.length - 1)),
      final now => now,
    };
    int column(String? id, int at) => switch (id == null ? -1 : columnOf(id)) {
      -1 => at.clamp(0, math.max(0, _fields.length - 1)),
      final now => now,
    };
    var now = TableSelection.range(
      row(ids?.record, old.row),
      column(ids?.field, old.column),
      row(ids?.toRecord, old.toRow),
      column(ids?.toField, old.toColumn),
    );
    if (now.top != now.bottom) {
      final count = now.bottom - now.top;
      var same = count == old.bottom - old.top && old.bottom < before.length;
      for (var i = 0; same && i <= count; i++) {
        same = before[old.top + i] == _records[now.top + i];
      }
      if (!same) now = TableSelection(now.row, now.column);
    }
    if (isForm) now = TableSelection(now.row, now.column);
    if (isCards) now = TableSelection(now.row, 0);
    _ids = _idsOf(now);
    return now;
  }

  _Corners _idsOf(TableSelection at) => (
    record: _recordAt(at.row),
    field: _fieldAt(at.column),
    toRecord: _recordAt(at.toRow),
    toField: _fieldAt(at.toColumn),
  );

  /// Selects [to], a place among the records shown now, after the draft is
  /// written. False when that isn't selected, as [commitDraft] says.
  bool select(TableSelection to, {bool show = true}) {
    final ids = _idsOf(to), before = _records;
    if (!commitDraft()) return false;
    _beforeSearch = null;
    // The write may have moved or taken what was meant.
    _selection = _placed(ids, to, before);
    if (_staying.isNotEmpty && !_staying.contains(activeRecord)) {
      _staying = const {};
      _query();
    }
    if (show) _reveals++;
    notifyListeners();
    return true;
  }

  // Selects the record with the id [record], in its first field.
  void _goTo(String record) {
    final row = rowOf(record);
    if (row < 0) return;
    _beforeSearch = null;
    _selection = TableSelection(row, 0);
    _ids = _idsOf(_selection);
    _reveals++;
    notifyListeners();
  }

  /// Adds a blank record at the end and selects it.
  void addRecord() {
    if (!commitDraft()) return;
    if (write((commands) => commands.addRecord()) case CollectionChanged(records: [final id])) _goTo(id);
  }

  // Draft --------------------------------------------------------------------------

  CollectionDraft? get draft => _draft;
  CollectionDraft? _draft;

  /// The field of the draft; as it was last, when it was deleted or got another
  /// type elsewhere.
  CollectionField? get draftField => _draftField;
  CollectionField? _draftField;

  /// The ids of the choices the draft's cell has.
  Set<String> get draftChoices {
    final draft = _draft;
    if (draft == null || !draft.isInPlace(_data)) return const {};
    return switch (cellOf(_data.field(draft.field)!, _data.record(draft.record)!)) {
      ChoicesCell(:final choices) => {for (final choice in choices) choice.id},
      _ => const {},
    };
  }

  /// What is typed in the draft. The editors of a cell show it; typing changes
  /// nothing else.
  final TextEditingController text = TextEditingController();

  /// Whether the draft was begun by typing, so an arrow writes it and moves on.
  bool isTyping = false;

  /// Opens a draft over the active cell, with [typed] instead of its text.
  bool beginDraft({String? typed}) {
    final canvas = this.canvas, record = activeRecord, field = activeField;
    if (canvas == null || canvas.readOnly || record == null || field == null || _draft != null) return false;
    final draft = CollectionDraft.begin(_data, record, field.id);
    if (draft == null) {
      say(
        collectionRefusalMessage(
          field.type == null ? CollectionRefusalReason.unknownType : CollectionRefusalReason.unreadable,
          module.limits,
        ),
      );
      return false;
    }
    _draft = draft;
    _draftField = field;
    // In a form the arrows are the text's.
    isTyping = typed != null && !isForm;
    final start = typed ?? draft.startText;
    text.value = TextEditingValue(
      text: start,
      selection: TextSelection.collapsed(offset: start.length),
    );
    if (field.type == CollectionFieldType.page) unawaited(loadTitles());
    _selection = TableSelection(_selection.row, _selection.column);
    _ids = _idsOf(_selection);
    _notice = null;
    _reveals++;
    canvas.addEditorCommit(_hostCommit, boxId: boxId);
    notifyListeners();
    return true;
  }

  /// Ends the draft without writing it.
  void dropDraft() {
    if (_draft == null) return;
    _endDraft();
    _notice = null;
    notifyListeners();
  }

  void _endDraft() {
    _draft = null;
    isTyping = false;
    canvas?.removeEditorCommit(_hostCommit);
  }

  // The host asks for it before a page switch, an exit or a delete: a text is
  // kept whatever it is then.
  void _hostCommit() => _commit(forced: true);

  /// Writes the draft, if there is one. [makeChoices] makes the choice it
  /// names.
  ///
  /// False when what waits for it must stop: the draft was refused and stays
  /// open, or its text went to a "Recovered text" record. That one is active
  /// then, not what the user meant to act on.
  bool commitDraft({bool makeChoices = false}) => _commit(makeChoices: makeChoices) == _Commit.written;

  _Commit _commit({bool makeChoices = false, bool forced = false}) {
    final draft = _draft;
    if (draft == null) return _Commit.written;
    if (_writing) return _Commit.refused;
    final typed = text.text;
    final outcome = write(
      (commands) => draft.commit(commands, typed, makeChoices: makeChoices, forced: forced),
      oneCell: true,
    );
    if (outcome == null || outcome is CollectionRefused) return _Commit.refused;
    _endDraft();
    if (outcome case CollectionChanged(records: [final id], data: final written) when id != draft.record) {
      _sayRecovered(written.record(id)!);
      _goTo(id);
      return _Commit.recovered;
    }
    notifyListeners();
    return _Commit.written;
  }

  // Only a record with a value beside the text is named for its being
  // recovered.
  void _sayRecovered(CollectionRecord added) {
    final text = added.values.length > 1 ? collectionRecoveredNotice : collectionRecoveredAsNameNotice;
    _notice = (text: text, isProblem: false);
  }

  /// Writes a value picked for the draft's cell: [cell] over the value the
  /// draft started from, else [name] as a typed text would be. False as for
  /// [commitDraft].
  bool commitPicked(CollectionCell cell, String name) {
    final draft = _draft;
    if (draft == null) return true;
    final outcome = write(
      (commands) => draft.isInPlace(commands.data)
          ? commands.setCell(draft.record, draft.field, cell)
          // Taking a choice away from a value that changed takes nothing.
          : name.isEmpty
          ? const CollectionUnchanged()
          : commands.addRecovered(draft.field, name, typedFor: draft.type),
      oneCell: true,
    );
    if (outcome == null || outcome is CollectionRefused) return false;
    _endDraft();
    if (outcome case CollectionChanged(records: [final id], data: final written) when id != draft.record) {
      _sayRecovered(written.record(id)!);
      _goTo(id);
      return false;
    }
    notifyListeners();
    return true;
  }

  /// The box goes from the screen: an open draft is written once the frame is
  /// over. When the box can't be written any more, its text goes to a new box
  /// below it, or where none can be made [messenger] offers it.
  void leave(ScaffoldMessengerState? messenger) {
    _hasLeft = true;
    final draft = _draft, canvas = this.canvas;
    canvas?.removeEditorCommit(_hostCommit);
    if (draft == null || canvas == null) return;
    final typed = text.text, data = _data, live = _live, id = boxId, commandsOn = _commandsOn;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final now = switch (live.check(canvas, id, data)) {
        LiveState.blocked => null,
        LiveState.changed => live.outside!,
        LiveState.same => data,
      };
      if (now != null) {
        final outcome = draft.commit(commandsOn(now), typed, forced: true);
        if (outcome is! CollectionChanged || canvas.editBox(id, outcome.data, undo: outcome.undo) != null) return;
      }
      if (typed != draft.startText && typed.isNotEmpty && !_keepBeside(canvas, typed)) _offerText(messenger, typed);
    });
  }

  // Sync brought a box this version can't read, or not write, over the one with
  // the open text: that box stays as it is, and the text goes to a "Recovered
  // text" record of a new one below it. None beside a sealed or encrypted box,
  // whose text must not be written in the clear.
  bool _keepBeside(CanvasController canvas, String typed) {
    final codec = module.codec, box = canvas.page.node(boxId);
    if (box is! BoxRecord || box.isSealed || hasEncryptionMark(box) || box.typeId != codec.typeId) return false;
    if (!canvas.modules.codecs.isEnabled(codec.typeId)) return false;
    final text = CollectionField.of(CollectionFieldType.text, id: 'text', name: 'Text');
    final empty = codec.create().withFields([
      CollectionField.of(CollectionFieldType.text, id: 'name', name: 'Name'),
      text,
    ]);
    final outcome = _commandsOn(empty).addRecovered(text.id, typed);
    if (outcome is! CollectionChanged) return false;
    final added = BoxRecord.create(
      id: newId(),
      typeId: codec.typeId,
      dataVersion: codec.dataVersion,
      bounds: Bounds(box.bounds.x, box.bounds.bottom + 16, newCollectionBoxSize.width, newCollectionBoxSize.height),
      data: RawJson.encode(codec.encode(outcome.data)),
      snapshotText: codec.snapshotText(outcome.data),
      rev: newId(),
      device: canvas.deviceName,
    );
    canvas.insertBox(added);
    // Refused on a read-only page or for a disallowed type.
    return canvas.page.node(added.id) != null;
  }

  @override
  void dispose() {
    text.dispose();
    super.dispose();
  }
}

/// Says that a typed [text] couldn't be written, and offers to copy it.
void _offerText(ScaffoldMessengerState? messenger, String text) {
  if (messenger == null || !messenger.mounted) return;
  messenger.showSnackBar(
    SnackBar(
      content: const Text("The collection can't be changed any more, so your text wasn't saved."),
      duration: const Duration(seconds: 20),
      action: SnackBarAction(
        label: 'Copy text',
        onPressed: () => unawaited(Clipboard.setData(ClipboardData(text: text))),
      ),
    ),
  );
}
