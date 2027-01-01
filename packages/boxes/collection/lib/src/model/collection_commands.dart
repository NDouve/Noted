// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show flowCsvUnguard, newId;

import 'collection_caps.dart';
import 'collection_cell.dart';
import 'collection_data.dart';
import 'collection_edit.dart';
import 'collection_limits.dart';
import 'collection_names.dart';
import 'csv_writer.dart' show guardedText;
import 'json_value.dart';
import 'type_change.dart';
import 'value_reader.dart';

/// What a command came to.
sealed class CollectionOutcome {
  const CollectionOutcome();
}

/// The changed box and the edit that takes the change back: one undo step.
final class CollectionChanged extends CollectionOutcome {
  const CollectionChanged(
    this.data,
    this.undo, {
    this.records = const [],
    this.item,
    this.kept = 0,
    this.newChoices = const {},
  });

  final CollectionData data;
  final CollectionEdit undo;

  /// The ids of the records that were worked on: they stay where they are
  /// shown until the selection leaves them.
  final List<String> records;

  /// The id of a new field, choice or view.
  final String? item;

  /// How many pasted texts didn't fit their field and became kept texts.
  final int kept;

  /// How many choices a paste made, by the id of their field.
  final Map<String, int> newChoices;
}

/// There was nothing to change.
final class CollectionUnchanged extends CollectionOutcome {
  const CollectionUnchanged();
}

/// Nothing was changed, because of a limit or a rule.
final class CollectionRefused extends CollectionOutcome {
  const CollectionRefused(this.reason, this.limits);

  final CollectionRefusalReason reason;
  final CollectionLimits limits;

  /// The notice for the user, naming the limit.
  String get message => collectionRefusalMessage(reason, limits);
}

/// What to do with the columns of a paste that have no field.
enum PasteColumns { add, leaveOut }

/// The commands on one version of a box. Each gives a whole change or none;
/// [data] stays as it is. Everything is named by its id.
final class CollectionCommands {
  const CollectionCommands(
    this.data, {
    this.limits = const CollectionLimits(),
    this.clock = DateTime.now,
    this.pageTitle,
  });

  final CollectionData data;
  final CollectionLimits limits;

  /// The time a record is made or changed.
  final DateTime Function() clock;

  /// The title of a page by its id, for pasted addresses.
  final String? Function(String page)? pageTitle;

  /// `2026-12-24T10:00:00Z`.
  String get _stamp => '${clock().toUtc().toIso8601String().substring(0, 19)}Z';

  CollectionRefused _refused(CollectionRefusalReason reason) => CollectionRefused(reason, limits);
  CollectionRefused get _gone => _refused(CollectionRefusalReason.gone);

  /// Applies [steps] unless the box would grow past a cap. A box already past
  /// one can change as long as it doesn't grow. A [forced] write is one the
  /// host asks for, or that rescues a text: no cap stops it.
  CollectionOutcome _apply(
    List<CollectionStep> steps, {
    bool forced = false,
    List<String> records = const [],
    String? item,
    int kept = 0,
    Map<String, int> newChoices = const {},
  }) {
    if (steps.isEmpty) return const CollectionUnchanged();
    // The view that is only shown so far is written with the first edit.
    final shown = data.shownViews;
    final first = PutItems(const ViewList(), _atEnd(const ViewList(), shown));
    final writesView = !identical(shown, data.views);
    final (after, undo) = CollectionEdit([if (writesView) first, ...steps]).applyTo(data);
    if (!forced) {
      final reason = overCap(writesView ? first.apply(data).$1 : data, after, limits);
      if (reason != null) return _refused(reason);
    }
    return CollectionChanged(after, undo, records: records, item: item, kept: kept, newChoices: newChoices);
  }

  /// [items] at the end of a list, in order.
  List<Placed<T>> _atEnd<T>(CollectionList<T> list, List<T> items) {
    final there = list.read(data) ?? <T>[];
    var last = there.isEmpty ? null : list.idOf(there.last);
    var at = there.length;
    return [
      for (final item in items)
        () {
          final placed = (item: item, after: last, at: at++);
          last = list.idOf(item);
          return placed;
        }(),
    ];
  }

  /// Moves the items with [ids], in their order, after the one with the id
  /// [after] or before the one with the id [before]; to the start without
  /// either.
  CollectionOutcome _move<T>(
    CollectionList<T> list,
    Set<String> ids,
    String? after,
    String? before, [
    List<CollectionStep> steps = const [],
    List<T>? items,
  ]) {
    final order = [for (final item in items ?? list.read(data) ?? <T>[]) list.idOf(item)];
    final moving = order.where(ids.contains).toList();
    final target = before ?? after;
    var place = target == null ? -1 : order.indexOf(target);
    if (moving.length != ids.length || (target != null && place < 0)) return _gone;
    if (before != null) place--;
    while (place >= 0 && ids.contains(order[place])) {
      place--;
    }
    final anchor = place < 0 ? null : order[place];
    final rest = order.where((id) => !ids.contains(id)).toList();
    final start = anchor == null ? 0 : rest.indexOf(anchor) + 1;
    rest.insertAll(start, moving);
    if (jsonEquals(rest, order)) return const CollectionUnchanged();
    return _apply([
      ...steps,
      MoveItems(list, [
        for (final (i, id) in moving.indexed) (item: id, after: i == 0 ? anchor : moving[i - 1], at: start + i),
      ]),
    ], records: list is RecordList ? moving : const []);
  }

  // Values

  RecordPatch _patch(Map<String, Object?> values) => RecordPatch(values, changed: (_stamp,));

  ValueReader _reader(CollectionField field, {ShortIds? makeChoices, bool typed = false}) =>
      ValueReader(field, makeChoices: makeChoices, typed: typed, pageTitle: pageTitle, limits: limits);

  CollectionStep _putChoices(CollectionField field, List<CollectionChoice> made) =>
      PutItems(ChoiceList(field.id), _atEnd(ChoiceList(field.id), made));

  /// Whether [text] is too long for a cell that held [old]. A cell already
  /// over can change as long as it doesn't grow.
  bool _isTooLong(CollectionCell cell, CollectionCell old) =>
      (cell is TextCell || cell is KeptCell) &&
      cell.text.length > limits.textLength &&
      cell.text.length > old.plainText.length;

  static bool _isSame(CollectionCell old, CollectionCell cell) {
    if (old is BlankCell || cell is BlankCell) return old is BlankCell && cell is BlankCell;
    // An address alone doesn't take the title away.
    if (old is PageCell && cell is PageCell && old.page == cell.page && cell.title.isEmpty) return true;
    return jsonEquals(old.json, cell.json);
  }

  CollectionOutcome _write(
    CollectionRecord record,
    CollectionField field,
    CollectionCell cell, {
    List<CollectionChoice> made = const [],
    bool forced = false,
  }) {
    final old = cellOf(field, record);
    if (_isSame(old, cell)) return const CollectionUnchanged();
    if (cell is! BlankCell && !old.isEditable) return _refused(CollectionRefusalReason.unreadable);
    if (!forced && _isTooLong(cell, old)) return _refused(CollectionRefusalReason.textTooLong);
    return _apply(
      [
        if (made.isNotEmpty) _putChoices(field, made),
        SetValues({
          record.id: _patch({field.id: cell.json}),
        }),
      ],
      forced: forced,
      records: [record.id],
    );
  }

  /// Writes a typed [text]. One that doesn't fit the field is refused with
  /// what to type; a [forced] one becomes a kept text. [makeChoices] makes the
  /// choices it names that aren't there; [add] adds them to several choices
  /// there are instead of taking their place.
  ///
  /// A [forced] commit is one the host asks for (a page switch, an exit): it
  /// takes the box over a cap before it loses a text. An open editor commits
  /// through `CollectionDraft`.
  CollectionOutcome commitText(
    String record,
    String field,
    String text, {
    bool makeChoices = false,
    bool add = false,
    bool forced = false,
  }) {
    final at = data.record(record), of = data.field(field);
    if (at == null || of == null) return _gone;
    if (text.isEmpty) return clear([record], [field]);
    final old = cellOf(of, at);
    if (!old.isEditable || of.type == null) return _refused(CollectionRefusalReason.unreadable);
    if (text == old.plainText) return const CollectionUnchanged();
    final reader = _reader(of, typed: true, makeChoices: makeChoices ? ShortIds(data) : null);
    var cell = reader.read(text);
    if (cell == null && !forced) return _refused(reader.misfit);
    if (add && old is ChoicesCell && cell is ChoicesCell && !cell.isSingle) {
      cell = ChoicesCell({...old.choices, ...cell.choices}.toList());
    }
    return _write(at, of, cell ?? KeptCell(text), made: reader.made, forced: forced);
  }

  /// Sets a picked value: a date, a checkbox, choices or a page.
  CollectionOutcome setCell(String record, String field, CollectionCell cell) {
    final at = data.record(record), of = data.field(field);
    if (at == null || of == null) return _gone;
    if (cell is BlankCell || identical(cell.json, noValue)) return clear([record], [field]);
    if (readStored(of, cell.json).runtimeType != cell.runtimeType) {
      throw ArgumentError.value(cell, 'cell', 'Not a value of the field.');
    }
    return _write(at, of, cell);
  }

  /// Empties the cells of [records] in [fields], those that can't be read
  /// included.
  CollectionOutcome clear(List<String> records, List<String> fields) => _clear(records, fields, isCut: false);

  /// What a cut takes after `copyValues`: [clear], but a value that isn't read,
  /// or one in a field of a type this version doesn't know, stays, because the
  /// copy can't carry it.
  CollectionOutcome cut(List<String> records, List<String> fields) => _clear(records, fields, isCut: true);

  CollectionOutcome _clear(List<String> records, List<String> fields, {required bool isCut}) {
    final patches = <String, RecordPatch>{};
    for (final id in records) {
      final record = data.record(id);
      final values = {
        for (final field in fields)
          if (record != null && record.values.containsKey(field) && !(isCut && !_isCarried(record, field)))
            field: noValue,
      };
      if (values.isNotEmpty) patches[id] = _patch(values);
    }
    return _apply([if (patches.isNotEmpty) SetValues(patches)], records: [...patches.keys]);
  }

  bool _isCarried(CollectionRecord record, String field) {
    final of = data.field(field);
    return of?.type != null && cellOf(of!, record).isEditable;
  }

  /// How many columns of [rows] have no field when pasted over [fields].
  static int extraColumns(List<List<String>> rows, List<String> fields) {
    final width = rows.fold(0, (most, row) => row.length > most ? row.length : most);
    return width > fields.length ? width - fields.length : 0;
  }

  /// Pastes [rows] of texts over [records] and [fields], both from the active
  /// cell on and in their shown order. Rows past the last record become new
  /// ones at the end. Texts that don't fit are kept ones; missing choices are
  /// made. With more columns than fields it is refused until [more] says what
  /// to do with them.
  ///
  /// A cell whose text is what `copyValues` gives for it isn't touched. A blank
  /// leaves a value that isn't read, and one in a field of an unknown type.
  CollectionOutcome paste(
    List<List<String>> rows, {
    required List<String> records,
    required List<String> fields,
    PasteColumns? more,
  }) {
    final extra = extraColumns(rows, fields);
    if (extra > 0 && more == null) return _refused(CollectionRefusalReason.tooManyColumns);
    final fresh = rows.length - records.length;
    if (fresh > 0 && data.records.length + fresh > limits.records) {
      return _refused(CollectionRefusalReason.tooManyRecords);
    }
    final ids = ShortIds(data);
    final targets = <CollectionField>[];
    for (final id in fields) {
      final field = data.field(id);
      if (field == null) return _gone;
      targets.add(field);
    }
    final added = <CollectionField>[];
    if (more == PasteColumns.add) {
      final names = [for (final field in data.fields) field.name];
      if (names.length + extra > limits.fields) return _refused(CollectionRefusalReason.tooManyFields);
      for (var i = 0; i < extra; i++) {
        final name = freeName('Column ${names.length + 1}', names);
        names.add(name);
        added.add(CollectionField.of(CollectionFieldType.text, id: ids.next(), name: name));
      }
      targets.addAll(added);
    }
    final readers = [for (final field in targets) _reader(field, makeChoices: ids)];
    final patches = <String, RecordPatch>{};
    final put = <CollectionRecord>[];
    final worked = <String>[];
    final stamp = _stamp;
    var kept = 0;
    for (final (down, row) in rows.indexed) {
      final record = down < records.length ? data.record(records[down]) : null;
      if (down < records.length && record == null) return _gone;
      final values = <String, Object?>{};
      for (var across = 0; across < row.length && across < targets.length; across++) {
        final field = targets[across], text = flowCsvUnguard(row[across]);
        final old = record == null ? const BlankCell() : cellOf(field, record);
        // Its own copy changes nothing, though the text may read otherwise.
        if (row[across] == guardedText(old)) continue;
        final cell = readers[across].readOrKeep(text);
        if (_isSame(old, cell)) continue;
        if (!old.isEditable || field.type == null) {
          if (cell is BlankCell) continue;
          return _refused(CollectionRefusalReason.unreadable);
        }
        if (_isTooLong(cell, old)) return _refused(CollectionRefusalReason.textTooLong);
        if (cell is KeptCell) kept++;
        values[field.id] = cell.json;
      }
      if (record != null) {
        worked.add(record.id);
        if (values.isNotEmpty) patches[record.id] = RecordPatch(values, changed: (stamp,));
      } else {
        put.add(
          CollectionRecord(
            id: newId(),
            made: stamp,
            values: Map.unmodifiable(values..removeWhere((_, value) => identical(value, noValue))),
          ),
        );
        worked.add(put.last.id);
      }
    }
    return _apply(
      [
        if (added.isNotEmpty) PutItems(const FieldList(), _atEnd(const FieldList(), added)),
        for (final reader in readers)
          if (reader.made.isNotEmpty) _putChoices(reader.field, reader.made),
        if (patches.isNotEmpty) SetValues(patches),
        if (put.isNotEmpty) PutItems(const RecordList(), _atEnd(const RecordList(), put)),
      ],
      records: worked,
      kept: kept,
      newChoices: {
        for (final reader in readers)
          if (reader.made.isNotEmpty) reader.field.id: reader.made.length,
      },
    );
  }

  // Records

  /// Adds a blank record right after the one with the id [after], or last.
  CollectionOutcome addRecord({String? after}) {
    final place = after == null ? data.records.length - 1 : data.placeOf(after);
    if (after != null && place < 0) return _gone;
    final record = CollectionRecord(id: newId(), made: _stamp);
    return _apply(
      [
        PutItems(const RecordList(), [(item: record, after: place < 0 ? null : data.records[place].id, at: place + 1)]),
      ],
      records: [record.id],
    );
  }

  /// Adds a record at the end with a rescued [text] in the field [field]. When
  /// that one is gone, or is the first, the text is in the first field;
  /// otherwise the first says [recoveredName]. No cap stops it. Only a field of
  /// the type [typedFor] reads it as a value; any other one keeps it as it is.
  CollectionOutcome addRecovered(String field, String text, {CollectionFieldType? typedFor}) {
    CollectionField? name = data.fields.firstOrNull;
    final fields = <CollectionField>[];
    if (name == null) {
      name = CollectionField.of(CollectionFieldType.text, id: ShortIds(data).next(), name: 'Name');
      fields.add(name);
    }
    final own = data.field(field) ?? name;
    CollectionCell read(CollectionField of, String text) => _reader(of, typed: true).readOrKeep(text);
    final isValue = own.type == typedFor || (own.type?.isText ?? false);
    final record = CollectionRecord(
      id: newId(),
      made: _stamp,
      values: Map.unmodifiable({
        if (own.id != name.id) name.id: read(name, recoveredName).json,
        own.id: (isValue ? read(own, text) : KeptCell(text)).json,
      }),
    );
    return _apply(
      [
        if (fields.isNotEmpty) PutItems(const FieldList(), _atEnd(const FieldList(), fields)),
        PutItems(const RecordList(), _atEnd(const RecordList(), [record])),
      ],
      forced: true,
      records: [record.id],
    );
  }

  /// The name of the record that takes a text whose cell is gone.
  static const String recoveredName = 'Recovered text';

  /// Copies the records with [ids], in saved order, after the last of them.
  CollectionOutcome duplicateRecords(Set<String> ids) {
    final sources = [
      for (final record in data.records)
        if (ids.contains(record.id)) record,
    ];
    if (sources.isEmpty) return _gone;
    if (data.records.length + sources.length > limits.records) return _refused(CollectionRefusalReason.tooManyRecords);
    final stamp = _stamp;
    var after = sources.last.id;
    var at = data.placeOf(after) + 1;
    final placed = <Placed<CollectionRecord>>[];
    for (final source in sources) {
      final copy = CollectionRecord(id: newId(), made: stamp, values: source.values, extra: source.extra);
      placed.add((item: copy, after: after, at: at++));
      after = copy.id;
    }
    return _apply([PutItems(const RecordList(), placed)], records: [for (final place in placed) place.item.id]);
  }

  CollectionOutcome deleteRecords(Set<String> ids) =>
      ids.any((id) => data.placeOf(id) >= 0) ? _apply([TakeItems(const RecordList(), ids)]) : _gone;

  /// Moves records, in their saved order, right [after] or [before] another;
  /// to the start without either.
  CollectionOutcome moveRecords(Set<String> ids, {String? after, String? before}) =>
      _move(const RecordList(), ids, after, before);

  // Fields

  CollectionRefusalReason? _nameProblem(String name, Iterable<String> others, CollectionRefusalReason taken) {
    if (!isCollectionName(name)) return CollectionRefusalReason.badName;
    return others.any((other) => foldCase(other) == foldCase(name)) ? taken : null;
  }

  CollectionRefusalReason? _fieldNameProblem(String name, [String? except]) => _nameProblem(name, [
    for (final field in data.fields)
      if (field.id != except) field.name,
  ], CollectionRefusalReason.fieldNameTaken);

  static String? _unitOf(String? unit) => unit == null || unit.trim().isEmpty ? null : unit.trim();

  /// Adds a field right after the one with the id [after], or last; with
  /// [inView], after it in that view too.
  CollectionOutcome addField(String name, CollectionFieldType type, {String? unit, String? after, String? inView}) {
    final given = name.trim(), of = _unitOf(unit);
    if (_fieldNameProblem(given) case final reason?) return _refused(reason);
    if (of != null && !isCollectionUnit(of)) return _refused(CollectionRefusalReason.badUnit);
    final field = CollectionField.of(type, id: ShortIds(data).next(), name: given, unit: of);
    final place = after == null ? data.fields.length - 1 : data.fields.indexWhere((field) => field.id == after);
    if (after != null && place < 0) return _gone;
    final view = inView == null ? null : data.view(inView);
    if (inView != null && view == null) return _gone;
    return _apply([
      PutItems(const FieldList(), [(item: field, after: place < 0 ? null : data.fields[place].id, at: place + 1)]),
      if (view != null && after != null) ...[
        ?_listFields(view, after),
        PutItems(ViewFieldList(view.id), [(item: ViewField(field.id), after: after, at: view.fields.length)]),
      ],
    ], item: field.id);
  }

  CollectionOutcome renameField(String id, String name) {
    final field = data.field(id), given = name.trim();
    if (field == null) return _gone;
    if (given == field.name) return const CollectionUnchanged();
    if (_fieldNameProblem(given, id) case final reason?) return _refused(reason);
    return _apply([SetField(id, name: given)]);
  }

  /// Sets what a number counts; blank for nothing.
  CollectionOutcome setUnit(String id, String? unit) {
    final field = data.field(id), given = _unitOf(unit);
    if (field == null) return _gone;
    if (given == field.unit) return const CollectionUnchanged();
    if (given != null && !isCollectionUnit(given)) return _refused(CollectionRefusalReason.badUnit);
    return _apply([SetField(id, unit: (given,))]);
  }

  /// Sets the name and the unit of a field, as one step.
  CollectionOutcome editField(String id, {required String name, required String? unit}) {
    final field = data.field(id), given = name.trim(), of = _unitOf(unit);
    if (field == null) return _gone;
    final isRenamed = given != field.name, isOther = of != field.unit;
    if (!isRenamed && !isOther) return const CollectionUnchanged();
    if (isRenamed) {
      if (_fieldNameProblem(given, id) case final reason?) return _refused(reason);
    }
    if (isOther && of != null && !isCollectionUnit(of)) return _refused(CollectionRefusalReason.badUnit);
    return _apply([SetField(id, name: isRenamed ? given : null, unit: isOther ? (of,) : null)]);
  }

  /// Moves a field in the box's own order, whose first field names the
  /// records.
  CollectionOutcome moveField(String id, {String? after, String? before}) =>
      _move(const FieldList(), {id}, after, before);

  /// How many records have a value in a field: deleting it asks first.
  int valueCount(String field) => data.records.where((record) => record.values.containsKey(field)).length;

  /// Deletes a field with its values and its place in every view.
  CollectionOutcome deleteField(String id) {
    if (data.field(id) == null) return _gone;
    if (data.fields.length == 1) return _refused(CollectionRefusalReason.lastField);
    return _apply([
      SetValues({
        for (final record in data.records)
          if (record.values.containsKey(id)) record.id: RecordPatch({id: noValue}),
      }),
      for (final view in data.shownViews) ...[
        TakeFieldUses(view.id, id),
        TakeItems(ViewFieldList(view.id), {id}),
      ],
      TakeItems(const FieldList(), {id}),
    ]);
  }

  /// What giving a field the type [to] would do; null when it is gone, has a
  /// type this version doesn't know, or has that type.
  CollectionTypeChange? typeChange(String id, CollectionFieldType to) {
    final field = data.field(id);
    if (field?.type == null || field!.type == to) return null;
    return planTypeChange(data, field, to, limits: limits, stamp: _stamp, pageTitle: pageTitle);
  }

  /// Does a [change] that [typeChange] worked out on this [data].
  CollectionOutcome changeType(CollectionTypeChange change) {
    if (!identical(change.data, data)) return _gone;
    return _apply([
      SetField(change.field.id, typeName: change.to.name),
      if (change.newChoices.isNotEmpty) _putChoices(change.field, change.newChoices),
      if (change.patches.isNotEmpty) SetValues(change.patches),
    ]);
  }

  // Choices

  CollectionRefusalReason? _choiceNameProblem(CollectionField field, String name, [String? except]) {
    if (!isChoiceName(name)) return CollectionRefusalReason.badChoiceName;
    final taken = field.choices.any((choice) => choice.id != except && foldCase(choice.name) == foldCase(name));
    return taken ? CollectionRefusalReason.choiceNameTaken : null;
  }

  CollectionOutcome addChoice(String field, String name) {
    final of = data.field(field), given = name.trim();
    if (of == null) return _gone;
    if (_choiceNameProblem(of, given) case final reason?) return _refused(reason);
    final choice = CollectionChoice(id: ShortIds(data).next(), name: given);
    return _apply([
      _putChoices(of, [choice]),
    ], item: choice.id);
  }

  CollectionOutcome renameChoice(String field, String id, String name) {
    final of = data.field(field), given = name.trim();
    final choice = of?.choice(id);
    if (of == null || choice == null) return _gone;
    if (choice.name == given) return const CollectionUnchanged();
    if (_choiceNameProblem(of, given, id) case final reason?) return _refused(reason);
    return _apply([SetChoiceName(field, id, given)]);
  }

  CollectionOutcome moveChoice(String field, String id, {String? after, String? before}) =>
      _move(ChoiceList(field), {id}, after, before);

  static Object? _without(Object? stored, String choice) {
    if (stored == choice) return noValue;
    if (stored is! List || !stored.contains(choice)) return stored;
    final left = stored.where((id) => id != choice).toList();
    return left.isEmpty ? noValue : List<Object?>.unmodifiable(left);
  }

  /// The records that have a choice, for the question before it is deleted.
  int choiceUses(String field, String id) => _usesOf(field, id).length;

  Map<String, Object?> _usesOf(String field, String id) {
    final of = data.field(field);
    if (!(of?.type?.hasChoices ?? false)) return const {};
    return {
      for (final record in data.records)
        if (record.values[field] case final stored?
            when !identical(_without(stored, id), stored) && cellOf(of!, record) is ChoicesCell)
          record.id: _without(stored, id),
    };
  }

  /// Deletes a choice, from the records that have it and from filter rules
  /// too. A value that isn't read stays as it is.
  CollectionOutcome deleteChoice(String field, String id) {
    if (data.field(field)?.choice(id) == null) return _gone;
    final uses = _usesOf(field, id);
    final swaps = {
      for (final view in data.shownViews)
        view.id: [
          for (final (at, rule) in (view.filter?.rules ?? const <CollectionRule>[]).indexed)
            if (rule.field == field && !identical(_without(rule.value, id), rule.value))
              (
                at: at,
                from: rule,
                to: rule.withValue(switch (_without(rule.value, id)) {
                  final left when identical(left, noValue) => rule.value is List ? const <Object?>[] : null,
                  final left => left,
                }),
              ),
        ],
    };
    return _apply([
      if (uses.isNotEmpty)
        SetValues({
          for (final MapEntry(key: record, :value) in uses.entries) record: _patch({field: value}),
        }),
      for (final MapEntry(key: view, :value) in swaps.entries)
        if (value.isNotEmpty) SwapRules(view, value),
      TakeItems(ChoiceList(field), {id}),
    ]);
  }

  // Views

  CollectionRefusalReason? _viewNameProblem(String name, [String? except]) => _nameProblem(name, [
    for (final view in data.shownViews)
      if (view.id != except) view.name,
  ], CollectionRefusalReason.viewNameTaken);

  /// Adds a view right after the one with the id [after], or last.
  CollectionOutcome addView(String name, CollectionViewKind kind, {String? after}) {
    final given = name.trim(), views = data.shownViews;
    if (_viewNameProblem(given) case final reason?) return _refused(reason);
    final place = after == null ? views.length - 1 : views.indexWhere((view) => view.id == after);
    if (after != null && place < 0) return _gone;
    final id = ShortIds(data).next();
    return _apply([
      PutItems(const ViewList(), [
        (item: CollectionView.of(kind, id: id, name: given), after: place < 0 ? null : views[place].id, at: place + 1),
      ]),
    ], item: id);
  }

  CollectionOutcome renameView(String id, String name) {
    final view = data.view(id), given = name.trim();
    if (view == null) return _gone;
    if (given == view.name) return const CollectionUnchanged();
    if (_viewNameProblem(given, id) case final reason?) return _refused(reason);
    return _apply([SetView(id, name: given)]);
  }

  CollectionOutcome moveView(String id, {String? after, String? before}) =>
      _move(const ViewList(), {id}, after, before);

  CollectionOutcome deleteView(String id) {
    if (data.view(id) == null) return _gone;
    if (data.shownViews.length == 1) return _refused(CollectionRefusalReason.lastView);
    return _apply([
      TakeItems(const ViewList(), {id}),
    ]);
  }

  /// Lists the fields that [view] shows after its listed ones, as far as
  /// [field] (all of them without it), so that they keep their order. Null
  /// when they are listed.
  PutItems<ViewField>? _listFields(CollectionView view, [String? field]) {
    if (field != null && view.fieldOf(field) != null) return null;
    final places = <ViewField>[];
    for (final (_, place) in data.fieldsIn(view, withHidden: true)) {
      if (view.fieldOf(place.id) == null) places.add(place);
      if (place.id == field) break;
    }
    if (places.isEmpty) return null;
    return PutItems(ViewFieldList(view.id), [
      for (final (i, place) in places.indexed)
        (item: place, after: i == 0 ? view.fields.lastOrNull?.id : places[i - 1].id, at: view.fields.length + i),
    ]);
  }

  /// Moves a field in one view, right [after] or [before] another; to the
  /// start without either.
  CollectionOutcome moveFieldInView(String view, String field, {String? after, String? before}) {
    final of = data.view(view);
    if (of == null || data.field(field) == null) return _gone;
    final list = _listFields(of);
    return _move(ViewFieldList(view), {field}, after, before, [?list], [
      ...of.fields,
      if (list != null)
        for (final place in list.placed) place.item,
    ]);
  }

  CollectionOutcome _setViewField(
    String view,
    String field,
    SetViewField Function() step,
    bool Function(ViewField old) isSame,
  ) {
    final of = data.view(view);
    if (of == null || data.field(field) == null) return _gone;
    if (isSame(of.fieldOf(field) ?? ViewField(field))) return const CollectionUnchanged();
    return _apply([?_listFields(of, field), step()]);
  }

  CollectionOutcome setHidden(String view, String field, {required bool hidden}) =>
      _setViewField(view, field, () => SetViewField(view, field, hidden: hidden), (old) => old.hidden == hidden);

  /// Sets a column's width, in page units; null for the default.
  CollectionOutcome setWidth(String view, String field, double? width) =>
      _setViewField(view, field, () => SetViewField(view, field, width: (width,)), (old) => old.width == width);

  CollectionOutcome setSort(String view, List<CollectionSort> sort) {
    final old = data.view(view);
    if (old == null) return _gone;
    if (old.copyWith(sort: sort) == old) return const CollectionUnchanged();
    return _apply([SetView(view, sort: List.unmodifiable(sort))]);
  }

  /// Sets the filter; null for none, as one without rules is.
  CollectionOutcome setFilter(String view, CollectionFilter? filter) {
    final old = data.view(view);
    if (old == null) return _gone;
    final given = filter == null || filter.rules.isEmpty
        ? null
        : filter.withRules([for (final rule in filter.rules) rule.withValue(freezeJson(rule.value))]);
    if (given == old.filter) return const CollectionUnchanged();
    return _apply([SetView(view, filter: (given,))]);
  }

  /// Groups the cards by the choice field [field]; null for no groups.
  CollectionOutcome setGroup(String view, String? field) {
    final old = data.view(view);
    if (old == null || (field != null && data.field(field) == null)) return _gone;
    return old.group == field ? const CollectionUnchanged() : _apply([SetView(view, group: (field,))]);
  }

  // Start

  /// Fills a new box with the fields, views and records of [content]: a
  /// starting point, or pasted rows. A box with fields has been started.
  CollectionOutcome start(CollectionData content) {
    if (data.fields.isNotEmpty) return _gone;
    return _apply([
      if (content.fields.isNotEmpty) PutItems(const FieldList(), _atEnd(const FieldList(), content.fields)),
      if (content.views.isNotEmpty) PutItems(const ViewList(), _atEnd(const ViewList(), content.views)),
      if (content.records.isNotEmpty) PutItems(const RecordList(), _atEnd(const RecordList(), content.records)),
    ]);
  }
}
