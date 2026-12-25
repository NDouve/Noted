// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'collection_cell.dart';
import 'collection_data.dart';
import 'collection_edit.dart' show RecordPatch;
import 'collection_limits.dart';
import 'json_value.dart';
import 'value_reader.dart';

/// What giving a field another type would do, for the dialog that asks.
/// `CollectionCommands.changeType` does it.
final class CollectionTypeChange {
  CollectionTypeChange._(this.data, this.field, this.to);

  /// How many examples each list has at most.
  static const int examples = 5;

  /// What it was worked out from.
  final CollectionData data;
  final CollectionField field;
  final CollectionFieldType to;

  /// How many values the new type can hold.
  int get converted => _converted;
  int _converted = 0;

  /// How many it can't, and the first ones. They become kept texts.
  int get kept => _kept;
  int _kept = 0;
  List<String> get firstKept => List.unmodifiable(_firstKept);
  final List<String> _firstKept = [];

  /// How many of the [converted] are written differently, and the first ones
  /// as they were and will be.
  int get rewritten => _rewritten;
  int _rewritten = 0;
  List<(String, String)> get firstRewritten => List.unmodifiable(_firstRewritten);
  final List<(String, String)> _firstRewritten = [];

  /// How many values this version doesn't read. They stay as they are.
  int get unreadable => _unreadable;
  int _unreadable = 0;

  /// How many page titles won't be kept, and the first ones.
  int get lostTitles => _lostTitles;
  int _lostTitles = 0;
  List<String> get firstLostTitles => List.unmodifiable(_firstLostTitles);
  final List<String> _firstLostTitles = [];

  /// The choices that would be made.
  List<CollectionChoice> get newChoices => _newChoices;
  List<CollectionChoice> _newChoices = const [];

  /// The names that differ from their choice's only in case.
  List<String> get mergedNames => _mergedNames;
  List<String> _mergedNames = const [];

  /// The new values, by record id, for the records that change.
  Map<String, RecordPatch> get patches => _patches;
  final Map<String, RecordPatch> _patches = {};
}

/// What giving [field] the type [to] would do. The patches set the time of
/// change to [stamp].
CollectionTypeChange planTypeChange(
  CollectionData data,
  CollectionField field,
  CollectionFieldType to, {
  required CollectionLimits limits,
  required String stamp,
  String? Function(String page)? pageTitle,
}) {
  final change = CollectionTypeChange._(data, field, to);
  final from = field.type!;
  final reader = ValueReader(
    field.copyWith(typeName: to.name),
    makeChoices: to.hasChoices ? ShortIds(data) : null,
    pageTitle: pageTitle,
    limits: limits,
  );
  for (final record in data.records) {
    if (!record.values.containsKey(field.id)) continue;
    final old = cellOf(field, record);
    if (old is UnreadableCell) {
      change._unreadable++;
      continue;
    }
    final text = old.plainText;
    if (text.isEmpty) continue;
    // Text to text stays as it is, whatever it holds.
    final read = switch (old) {
      TextCell() when from.isText && to.isText => old,
      ChoicesCell(:final choices) when to == CollectionFieldType.choices => ChoicesCell(choices),
      ChoicesCell(:final choices) when to == CollectionFieldType.choice =>
        choices.length == 1 ? ChoicesCell.single(choices.single) : null,
      _ => reader.read(text),
    };
    if (read == null) {
      change._kept++;
      if (change._firstKept.length < CollectionTypeChange.examples) change._firstKept.add(text);
      if (old is KeptCell) continue;
    } else {
      change._converted++;
      if (read.plainText != text) {
        change._rewritten++;
        if (change._firstRewritten.length < CollectionTypeChange.examples) {
          change._firstRewritten.add((text, read.plainText));
        }
      }
    }
    // No other type has a place for a page's title.
    if (old case PageCell(:final title) when title.isNotEmpty) {
      change._lostTitles++;
      if (change._firstLostTitles.length < CollectionTypeChange.examples) change._firstLostTitles.add(title);
    }
    final stored = (read ?? KeptCell(text)).json;
    if (jsonEquals(stored, record.values[field.id])) continue;
    change._patches[record.id] = RecordPatch({field.id: stored}, changed: (stamp,));
  }
  change
    .._newChoices = List.unmodifiable(reader.made)
    .._mergedNames = List.unmodifiable(reader.merged);
  return change;
}
