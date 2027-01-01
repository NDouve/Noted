// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:appflowy_editor/appflowy_editor.dart' show Document;
import 'package:noted_core/noted_core.dart';

import 'note_codec.dart';

/// How the data of a box type that shows a note document gives its note and
/// takes another one, so an editing session can be a page undo step
/// (`NoteEditorOptions.pageUndo`).
final class NotePageUndo {
  const NotePageUndo({required this.noteOf, required this.withNote});

  /// The note document in the box's decoded data.
  final NoteData Function(Object? data) noteOf;

  /// The box's data with the document of `note` in place of its own, every
  /// other key kept.
  final Object? Function(Object? data, NoteData note) withNote;
}

/// The plain note box's [NotePageUndo].
const NotePageUndo plainNotePageUndo = NotePageUndo(noteOf: _noteOf, withNote: _withNote);

NoteData _noteOf(Object? data) => data! as NoteData;

NoteData _withNote(Object? data, NoteData note) =>
    NoteData({..._noteOf(data).document, 'document': note.document['document']});

/// A page undo step that puts a box's note document back. Holds the encoded
/// data once, whatever was typed in between.
final class NoteDocumentEdit implements BoxEdit {
  const NoteDocumentEdit(this._how, this._data);

  final NotePageUndo _how;

  /// Data whose `document` is put back; its other keys are ignored.
  final RawJson _data;

  @override
  (Object? data, BoxEdit inverse) apply(Object? data) => (
    _how.withNote(data, NoteData(_data.decode()! as Map<String, Object?>)),
    NoteDocumentEdit(_how, RawJson.encode({'document': _how.noteOf(data).document['document']})),
  );
}

/// Whether [saved], a box's stored data, holds the same note as [now], the
/// document an editor wrote. [saved] is read as the editor reads it, so a
/// document another writer spelled differently is the same, and so are heights
/// a table measured (0066).
bool sameNoteDocument(RawJson saved, NoteData now) {
  final data = saved.decode();
  if (data is! Map<String, Object?>) return false;
  return _same(Document.fromJson(data).toJson()['document'], now.document['document']);
}

const Set<String> _measured = {'height', 'colsHeight'};

bool _same(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is Map && b is Map) {
    for (final key in {...a.keys, ...b.keys}) {
      if (!_measured.contains(key) && !_same(a[key], b[key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_same(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}
