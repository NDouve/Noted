// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show unawaited;
import 'dart:convert' show base64Encode;

import 'package:flutter/foundation.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart' show AttachmentRef, storeIncomingOrNotify;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../data/refusal.dart';
import '../data/source_table.dart' show TableColumn;
import '../model/json_value.dart' show jsonEquals;
import '../model/report_box.dart';
import '../model/report_source.dart';
import '../model/visual_codec.dart';
import '../model/visual_commands.dart';
import '../model/visual_data.dart';
import '../source/source_reader.dart' show SourceFields;
import '../source/visual_reader.dart';

extension SheetRefOptions on SheetRef {
  /// The same sheet, read in another way.
  SheetRef having({required SheetArea? range, required bool header}) =>
      SheetRef(box: box, sheet: sheet, range: range, header: header);
}

/// What the user does to one Visual. Each change is made to what the page holds
/// at that moment, and is one undo step.
///
/// The page can change before any widget is built again, so nothing here takes
/// the data of a widget.
final class VisualEdits extends ChangeNotifier {
  VisualEdits({required this.canvas, required this.boxId, required this.reader, required this.files});

  final CanvasController canvas;
  final String boxId;
  final VisualReader reader;

  /// Gives the page's images and files; null where there are none.
  final AttachmentStore? Function() files;

  bool _isDisposed = false;

  // The last source asked for: an answer for an older one changes nothing.
  int _asked = 0;
  int _picks = 0;

  // That source while it is being read, how it is kept with the page, and the
  // source that the page had when it was asked for.
  ({ReportSource ref, Future<ReportSource?> Function() keep, ReportSource? instead})? _pending;

  /// [_pending], unless the page got another source since, from another device or
  /// an undo: the pick was made for the old one.
  ({ReportSource ref, Future<ReportSource?> Function() keep, ReportSource? instead})? get _reading {
    final pending = _pending, now = live;
    if (pending == null || now == null) return pending;
    return jsonEquals(now.source?.json, pending.instead?.json) ? pending : null;
  }

  /// Why the last thing the user did changed nothing; null when it did.
  String? get problem => _problem;
  String? _problem;

  /// Whether a file is being read, to become the source.
  bool get isReading => _isReading;
  bool _isReading = false;

  /// The Visual in the page; null when it can't be written: gone, sealed,
  /// switched off, disallowed or unreadable.
  VisualData? get live {
    if (canvas.isDisposed || canvas.readOnly) return null;
    final node = canvas.page.node(boxId);
    if (node is! BoxRecord || node.isSealed || node.typeId != VisualCodec.id) return null;
    return switch (canvas.boxes[boxId]?.data) {
      final VisualData data => data,
      _ => null,
    };
  }

  // The columns that the source has now, the source they are of, and the content
  // of its Sheet.
  SourceFields? _columns;
  ReportSource? _lookedAt;
  Object? _lookedIn;

  VisualData? _offeredFor, _offered;

  /// Reads which columns the source of [data] has now: it can have got some since
  /// it was picked. For [offered].
  Future<void> look(VisualData data) async {
    final source = data.source, sheet = source is SheetRef ? canvas.boxes[source.box]?.data : null;
    // A pick that is under way would be given up for it.
    if (source == null || _picks > 0) return;
    if (jsonEquals(source.json, _lookedAt?.json) && identical(sheet, _lookedIn)) return;
    _lookedAt = source;
    _lookedIn = sheet;
    _columns = _offeredFor = _offered = null;
    final fields = await reader.readFields(source, attachments: files());
    if (_isDisposed || !identical(source, _lookedAt)) return;
    if (fields == null || fields.problem != null) {
      _lookedAt = null;
      return;
    }
    _columns = fields;
    _tell();
  }

  /// [data] with the fields that its source has now, to choose from. They are kept
  /// with the first [change].
  VisualData offered(VisualData data) {
    final columns = _columns;
    if (columns == null || !jsonEquals(data.source?.json, _lookedAt?.json)) return data;
    if (data != _offeredFor) {
      _offeredFor = data;
      // A field that is there already keeps the type the user gave it.
      final types = {for (final field in data.fields) (field.name, field.nth, field.of): field.type};
      _offered = VisualCommands.pickSource(data, columns.source, columns.columns, [
        for (final (i, column) in columns.columns.indexed)
          types[(column.name, column.nth, column.of)] ?? columns.types[i],
      ], years: columns.years);
    }
    return _offered!;
  }

  /// Makes [edit] one undo step. Whether the page has it now.
  bool change(VisualData Function(VisualData now) edit) {
    final now = live;
    if (now == null) return _refuse('This chart can\'t be changed now.');
    final from = offered(now), next = edit(from);
    final step = ReportChange.of(now, next == from ? now : next);
    if (step == null) return _accept();
    if (step.refusal case final refusal?) return _refuse(refusal);
    if (canvas.editBox(boxId, step.data, undo: step.undo) == null) {
      return _refuse('This chart can\'t be changed now.');
    }
    return _accept();
  }

  /// The source the user asked for last: one that is still being read, or else
  /// that of the page.
  ReportSource? get asked => _reading?.ref ?? live?.source;

  /// Reads [ref] and makes it the source, with what its columns are named and
  /// hold. The sheet it is already keeps its range and header row.
  Future<bool> pick(SheetRef ref) {
    final now = asked;
    final isSame = now is SheetRef && now.box == ref.box && now.sheet == ref.sheet;
    final next = isSame ? now : ref;
    return _pick(next, () async => next);
  }

  /// Reads the source [asked] for in another way. The options that are being
  /// read already stay in it.
  Future<bool> pickOption(ReportSource Function(ReportSource now) option) async {
    final now = asked;
    if (now == null) return false;
    final next = option(now);
    return _pick(next, _reading?.keep ?? () async => next);
  }

  /// Asks for a CSV or JSON file, keeps it with the page and makes it the
  /// source. A file that isn't a table isn't kept.
  Future<bool> pickFile() async {
    final store = files();
    if (store == null) return _refuse('This page can\'t keep files.');
    // What is being read goes on until a file is chosen.
    final picked = await store.pick(imagesOnly: false);
    if (_isDisposed || picked.isEmpty) return false;
    final file = picked.first;
    final isCsv = switch (file.extension) {
      'csv' || 'tsv' || 'txt' => true,
      'json' => false,
      _ => null,
    };
    if (isCsv == null) return _refuse('Pick a CSV or JSON file.');
    try {
      reader.report.limits.checkFile(file.bytes.length);
    } on ReportRefusal catch (refusal) {
      return _refuse(refusal.sentence);
    }
    _isReading = true;
    _tell();
    // Read from memory first. The stored file has the same hash, so it isn't
    // read again.
    final read = AttachmentRef(name: file.name, size: file.bytes.length, hash: contentHash(file.bytes));
    // The file it is already keeps how it is read.
    final now = asked;
    final same = now is FileRef && now.hash == read.hash && now.isCsv == isCsv ? now : null;
    final ref = FileRef(
      file: {...read.toJson(), 'data': base64Encode(file.bytes)},
      isCsv: isCsv,
      delimiter: same?.delimiter,
      header: same?.header ?? true,
    );
    try {
      return await _pick(ref, () async {
        final kept = await storeIncomingOrNotify(file, store);
        return kept == null ? null : FileRef(file: kept.toJson(), isCsv: isCsv);
      });
    } finally {
      _isReading = false;
      _tell();
    }
  }

  Future<bool> _pick(ReportSource ref, Future<ReportSource?> Function() keep) async {
    final asked = ++_asked;
    _pending = (ref: ref, keep: keep, instead: live?.source);
    _tell();
    try {
      return await _read(ref, keep, asked);
    } finally {
      if (asked == _asked && _pending != null) {
        _pending = null;
        _tell();
      }
    }
  }

  Future<bool> _read(ReportSource ref, Future<ReportSource?> Function() keep, int asked) async {
    // Gives up a [look] that is under way.
    _lookedAt = _columns = null;
    final SourceFields? fields;
    _picks++;
    try {
      fields = await reader.readFields(ref, attachments: files());
    } finally {
      _picks--;
    }
    if (fields == null || _isDisposed || asked != _asked || _reading == null) return false;
    if (fields.problem case final problem?) return _refuse(problem.text ?? '');
    if (fields.columns.isEmpty) return _refuse('There is nothing in it yet.');
    final ReportSource? kept;
    try {
      kept = await keep();
    } on Exception catch (e) {
      debugPrint('Noted: keeping the file of a visual failed: ${e.runtimeType}');
      return !_isDisposed && _refuse('The file couldn\'t be kept with the page.');
    }
    if (kept == null || _isDisposed || asked != _asked || _reading == null) return false;
    final source = switch ((kept, fields.source)) {
      (final FileRef kept, final FileRef read) => FileRef(
        file: kept.file,
        isCsv: read.isCsv,
        delimiter: read.delimiter,
        header: read.header,
      ),
      (_, final read) => read,
    };
    return change((now) => VisualCommands.pickSource(now, source, fields!.columns, fields.types, years: fields.years));
  }

  /// Makes [range] the part of the sheet that is read, without reading it: the
  /// page is about to be saved or left. The fields stay, and one that isn't in it
  /// any more is named by the box. What is being read already goes on, with the
  /// range.
  void pickRangeUnread(SheetArea? range) {
    final source = live?.source, reading = _reading?.ref;
    if (source is! SheetRef) return;
    if (source.range != range) {
      change(
        (now) => VisualCommands.pickSource(
          now,
          source.having(range: range, header: source.header),
          [for (final field in now.fields) TableColumn(field.name, field.nth, field.of)],
          [for (final field in now.fields) field.type],
        ),
      );
    }
    if (reading is SheetRef && reading.box == source.box && reading.sheet == source.sheet) {
      unawaited(pickOption((_) => reading.having(range: range, header: reading.header)));
    }
  }

  /// Says something through the page's notice, when the box may be gone from the
  /// screen.
  void Function(String message)? get notice => files()?.notify;

  /// Says why nothing was changed.
  bool refuse(String why) => _refuse(why);

  bool _refuse(String why) {
    _problem = why;
    _tell();
    return false;
  }

  bool _accept() {
    if (_problem != null) {
      _problem = null;
      _tell();
    }
    return true;
  }

  void _tell() {
    if (!_isDisposed) notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    super.dispose();
  }
}
