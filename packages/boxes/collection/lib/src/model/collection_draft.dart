// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'collection_cell.dart';
import 'collection_commands.dart';
import 'collection_data.dart';
import 'json_value.dart';
import 'value_reader.dart';

/// Where an editor was opened: its record, its field and the value it started
/// from. The text itself is the editor's.
final class CollectionDraft {
  CollectionDraft._(this.record, this.field, this.type, this._stored, this.startText);

  /// A draft over a cell; null when it is gone or can only be cleared.
  static CollectionDraft? begin(CollectionData data, String record, String field) {
    final at = data.record(record), of = data.field(field);
    if (at == null || of?.type == null) return null;
    final cell = cellOf(of!, at);
    if (!cell.isEditable) return null;
    // A choice is found by typing its name; the text isn't the value.
    final type = of.type!;
    return CollectionDraft._(record, field, type, _storedIn(at, field), type.hasChoices ? '' : cell.plainText);
  }

  static Object? _storedIn(CollectionRecord record, String field) =>
      record.values.containsKey(field) ? record.values[field] : noValue;

  /// The record's id.
  final String record;

  /// The field's id.
  final String field;

  /// The type the field had. In a field of another type the text isn't a value.
  final CollectionFieldType type;

  final Object? _stored;

  /// What the editor starts with. A text equal to it writes nothing.
  final String startText;

  /// Whether the draft can be written where it was typed: its record and field
  /// are there, with the type and the value it started from.
  bool isInPlace(CollectionData data) {
    final at = data.record(record), of = data.field(field);
    return at != null && of?.type == type && jsonEquals(_storedIn(at, field), _stored) && cellOf(of!, at).isEditable;
  }

  /// Writes the draft's [text] to its cell, or to a "Recovered text" record
  /// when that isn't [isInPlace]: it never goes over a value it wasn't typed
  /// over. [makeChoices] makes the choice it names, never when [forced].
  CollectionOutcome commit(CollectionCommands commands, String text, {bool makeChoices = false, bool forced = false}) {
    if (text == startText) return const CollectionUnchanged();
    if (!isInPlace(commands.data)) {
      // An emptied cell leaves no text to keep.
      return text.isEmpty ? const CollectionUnchanged() : _recover(commands, text);
    }
    final of = commands.data.field(field)!;
    if (!of.type!.hasChoices) return commands.commitText(record, field, text, forced: forced);
    if (text.isEmpty) return const CollectionUnchanged();
    final old = cellOf(of, commands.data.record(record)!);
    // A text that names no choice doesn't take the place of a value.
    if (forced && old is! BlankCell && ValueReader(of).read(text) == null) return _recover(commands, text);
    return commands.commitText(record, field, text, add: true, makeChoices: makeChoices && !forced, forced: forced);
  }

  CollectionOutcome _recover(CollectionCommands commands, String text) =>
      commands.addRecovered(field, text, typedFor: type);
}
