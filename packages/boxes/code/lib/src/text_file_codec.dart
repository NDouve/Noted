// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// No widgets: the data side. It imports noted_box_attachments (for
// AttachmentRef, whose package also holds widgets) and noted_canvas (for
// cleanNameForDisplay), so it is not loadable without Flutter.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart' show cleanNameForDisplay;
import 'package:noted_core/noted_core.dart';

import 'json_equal.dart';
import 'text_encoding.dart';

/// How much of a file's text the box keeps as its preview, and how much of
/// the text a snapshot shows: 16 KiB.
const int textFilePreviewBytes = 16 * 1024;

/// The preview of [text]: its first 16 KiB, cut at a character boundary.
String textFilePreview(String text) => cutUtf8Text(text, textFilePreviewBytes);

/// A text file box's content.
final class TextFileData {
  const TextFileData({
    required this.file,
    this.preview = '',
    this.draft,
    this.draftBy,
    this.extra = const {},
    this.fileExtra = const {},
  });

  /// The file the box is saved as (a new content-hash file on every save).
  final AttachmentRef file;

  /// The first 16 KiB of the file's text, for the snapshot (the codec can't
  /// read the folder).
  final String preview;

  /// The editor's whole text (LF line breaks) while it isn't written to a file
  /// yet; null once it is.
  final String? draft;

  /// The install that wrote [draft] (an opaque id).
  final String? draftBy;

  /// Keys this version doesn't know, written back unchanged.
  final Map<String, Object?> extra;

  /// Keys of [file]'s object this version doesn't know, written back
  /// unchanged. They describe the file they came with, so a [copyWith] to a
  /// file with another hash drops them.
  final Map<String, Object?> fileExtra;

  TextFileData copyWith({
    AttachmentRef? file,
    String? preview,
    String? draft,
    String? draftBy,
    bool clearDraft = false,
  }) => TextFileData(
    file: file ?? this.file,
    preview: preview ?? this.preview,
    draft: clearDraft ? null : (draft ?? this.draft),
    draftBy: clearDraft ? null : (draftBy ?? this.draftBy),
    extra: extra,
    fileExtra: file == null || file.hash == this.file.hash
        ? fileExtra
        : const {},
  );
}

// The base64 of embedded bytes, kept per bytes object: encoding a 1 MiB file
// on every keystroke would be most of the cost of a commit.
final Expando<String> _base64Cache = Expando<String>('embedded base64');

/// How many times [TextFileCodec.decode] ran (a test counts them).
@visibleForTesting
int debugDecodes = 0;

/// How many times embedded bytes were base64-encoded (a test counts them).
@visibleForTesting
int debugBase64Encodes = 0;

String _base64Of(Uint8List bytes) => _base64Cache[bytes] ??= () {
  debugBase64Encodes++;
  return base64Encode(bytes);
}();

Map<String, Object?> _refJson(AttachmentRef r) => {
  'name': r.name,
  'size': r.size,
  'hash': r.hash,
  'file': ?r.file,
  if (r.bytes != null) 'data': _base64Of(r.bytes!) else 'data': ?r.damagedData,
};

const Set<String> _known = {'file', 'preview', 'draft', 'draftBy'};
const Set<String> _knownFileKeys = {'name', 'size', 'hash', 'file', 'data'};

/// The data side of the text file box (`noted.textfile`).
final class TextFileCodec extends BoxCodec<TextFileData> {
  const TextFileCodec();

  static const String id = 'noted.textfile';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  @override
  BoxSizing get sizing => BoxSizing.fixed;

  /// An empty, embedded `untitled.txt`.
  @override
  TextFileData create() {
    final empty = Uint8List(0);
    return TextFileData(
      file: AttachmentRef(
        name: 'untitled.txt',
        size: 0,
        hash: contentHash(empty),
        bytes: empty,
      ),
    );
  }

  @override
  TextFileData decode(Object? json, int storedVersion) {
    debugDecodes++;
    if (json is! Map) {
      throw const FormatException('A text file holds an object.');
    }
    final file = AttachmentRef.fromJson(json['file']);
    if (file == null) {
      throw const FormatException('A text file needs its file.');
    }
    final preview = json['preview'];
    final draft = json['draft'];
    final draftBy = json['draftBy'];
    return TextFileData(
      file: file,
      preview: preview is String ? preview : '',
      draft: draft is String ? draft : null,
      draftBy: draft is String && draftBy is String ? draftBy : null,
      extra: _extraKeys(json),
      fileExtra: extraKeys(json['file']! as Map, _knownFileKeys),
    );
  }

  @override
  Object? encode(TextFileData data) => {
    'file': {..._refJson(data.file), ...data.fileExtra},
    'preview': data.preview,
    'draft': ?data.draft,
    'draftBy': ?data.draftBy,
    ...data.extra,
  };

  /// The file's folder file, if it keeps one there.
  @override
  List<String> folderFiles(TextFileData data) {
    final f = data.file.file;
    return data.file.isEmbedded || f == null || f.isEmpty ? const [] : [f];
  }

  @override
  List<BoxAttachment> attachments(TextFileData data) => [data.file.asBoxAttachment];

  @override
  TextFileData? embedAttachment(TextFileData data, String hash, Uint8List bytes) {
    final file = data.file.embeddedAgain(hash, bytes);
    return file == null ? null : data.copyWith(file: file);
  }

  /// `[text file: <name>]`, a line break, then the draft if there is one, else
  /// the preview; cut at 16 KiB with the size of the whole.
  @override
  String snapshotText(TextFileData data) {
    final head =
        '[text file: ${cleanNameForDisplay(data.file.name, maxLength: 1 << 20)}]';
    final draft = data.draft;
    final body = draft ?? data.preview;
    final shown = textFilePreview(body);
    final total = draft != null ? utf8Length(draft) : data.file.size;
    final cut =
        shown.length < body.length ||
        (draft == null && total > utf8Length(shown));
    return cut
        ? '$head\n$shown\n… (${formatByteSize(total)} in all)'
        : '$head\n$shown';
  }

  /// Never: an empty text file is removed only by Delete (with undo).
  @override
  bool isEmpty(TextFileData data) => false;

  @override
  AiExposure aiExposure(TextFileData data) => AiText(snapshotText(data));

  /// The file (with its unknown keys), preview, draft and draft owner merge as one value; unknown keys
  /// merge one by one. A side equal to the base gives way to the other.
  @override
  MergeResult<TextFileData> merge(
    TextFileData base,
    TextFileData mine,
    TextFileData theirs,
  ) {
    bool sameUnit(TextFileData a, TextFileData b) =>
        a.file == b.file &&
        jsonDeepEquals(a.fileExtra, b.fileExtra) &&
        a.preview == b.preview &&
        a.draft == b.draft &&
        a.draftBy == b.draftBy;
    final TextFileData unit;
    if (sameUnit(mine, base)) {
      unit = theirs;
    } else if (sameUnit(theirs, base) || sameUnit(mine, theirs)) {
      unit = mine;
    } else {
      return Conflicted<TextFileData>();
    }
    final extra = <String, Object?>{};
    final keys = {...base.extra.keys, ...mine.extra.keys, ...theirs.extra.keys};
    for (final k in keys) {
      final b = base.extra.containsKey(k),
          m = mine.extra.containsKey(k),
          t = theirs.extra.containsKey(k);
      final bv = base.extra[k], mv = mine.extra[k], tv = theirs.extra[k];
      bool same(bool pa, Object? a, bool pb, Object? b) =>
          pa == pb && (!pa || jsonDeepEquals(a, b));
      final bool present;
      final Object? value;
      if (same(m, mv, b, bv)) {
        present = t;
        value = tv;
      } else if (same(t, tv, b, bv) || same(m, mv, t, tv)) {
        present = m;
        value = mv;
      } else {
        return Conflicted<TextFileData>();
      }
      if (present) extra[k] = value;
    }
    return Merged(
      TextFileData(
        file: unit.file,
        preview: unit.preview,
        draft: unit.draft,
        draftBy: unit.draftBy,
        extra: extra,
        fileExtra: unit.fileExtra,
      ),
    );
  }

  /// Reads and writes the page's assets folder.
  @override
  Set<BoxPermission> get permissions => {attachmentsPermission};
}

Map<String, Object?> _extraKeys(Map<Object?, Object?> json) =>
    extraKeys(json, _known);

/// A text file box's undoable change: the data to swap in. [apply] returns the
/// data it replaces as the inverse, so a redo after a save that finished later
/// gives the saved data.
final class TextFileEdit implements BoxEdit {
  const TextFileEdit(this.data);

  final TextFileData data;

  @override
  (Object?, BoxEdit) apply(Object? current) =>
      (data, TextFileEdit(current! as TextFileData));
}
