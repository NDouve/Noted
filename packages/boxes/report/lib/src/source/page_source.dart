// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io' show FileSystemException;

import 'package:flutter/foundation.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart'
    show AttachmentRef, attachmentNameInvalid, readAttachment;
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../data/delimited_table.dart';
import '../data/json_table.dart';
import '../data/refusal.dart';
import '../data/run_token.dart';
import '../data/source_table.dart';
import '../model/report_source.dart';
import 'page_report.dart';
import 'sheet_source_table.dart';
import 'source_label.dart';
import 'source_reader.dart';
import 'visual_state.dart';

/// One source of a page, read once for all its [users].
final class PageSource {
  PageSource(this.report, this._ref) {
    if (_ref is SheetRef) {
      look();
    } else {
      _isStale = true;
    }
  }

  final PageReport report;

  /// A [SheetRef] or a [FileRef].
  ReportSource _ref;
  final List<SourceReader> users = [];

  /// The rows; null while they are read, and when there is a [problem].
  SourceTable? get table => _table;
  SourceTable? _table;

  /// Why there are none. It stays while a file is looked for again.
  SourceProblem? get problem => _problem;
  SourceProblem? _problem;

  /// The name of the sheet with its range, never the title of its box: that holds
  /// text of its cells. Known with [table]. Empty for a file, which each box can
  /// have under a name of its own.
  String get name => _name;
  String _name = '';

  /// See [VisualReady.sourceNote].
  String? get note => _note;
  String? _note;

  /// Another one for each content, so that a result can be told from an old one.
  int get version => _version;
  int _version = 0;

  /// The delimiter of a CSV file, once it is read.
  String? get delimiter => switch (_table) {
    DelimitedTable(:final delimiter) => delimiter,
    _ => null,
  };

  bool _isStale = false;
  RunToken? _run;
  SheetData? _data;
  DateTime? _day;
  bool _changedSince = false;
  Completer<void>? _next;

  /// Completes with the next [table] or [problem].
  Future<void> get next => (_next ??= Completer()).future;

  /// Whether this is what [other] reads.
  bool serves(ReportSource other) {
    final ref = _ref;
    if (ref is SheetRef) return sameSource(ref, other);
    if (ref is! FileRef || other is! FileRef || ref.hash != other.hash || ref.isCsv != other.isCsv) return false;
    if (!ref.isCsv) return true;
    return ref.header == other.header &&
        (ref.delimiter == other.delimiter || (ref.delimiter == null && other.delimiter == delimiter));
  }

  /// Another box has the same file, perhaps in a place where it can be read.
  void offer(ReportSource other) {
    if (other is! FileRef || _isAsked || !(_isAway || _problem is BadFile) || _isAt(other)) return;
    _ref = other;
    _isStale = true;
  }

  /// The user picked [other], which this serves: what is read next is the file
  /// there, whatever the boxes [offer] meanwhile. False while another pick is
  /// read: ask again after [next].
  bool ask(ReportSource other) {
    if (other is! FileRef || _table != null) return true;
    if (!_isAt(other)) {
      if (_isAsked) return false;
      _ref = other;
      _isStale = true;
    }
    if (_isStale) {
      // It reads the file where it was.
      _run?.cancel();
      _run = null;
      report.schedule();
    }
    _isAsked = isDue;
    return true;
  }

  bool _isAsked = false;

  bool _isAt(FileRef other) {
    final ours = (_ref as FileRef).file;
    return ours['file'] == other.file['file'] && ours['data'] == other.file['data'];
  }

  /// Whether a read is under way or about to be, so that [problem] is an old one.
  bool get isDue => _isStale || _run != null;

  /// Whether the file may still come.
  bool get _isAway => _problem is SourceSyncing || _problem is SourceDamaged;

  /// Looks at the Sheet box after a change of the page: at once, so that nothing
  /// of a source that can't be read any more stays on the screen. Reads nothing.
  ///
  /// `TODAY()` and `NOW()` are calculated again with the Sheet, and at the first
  /// look on another day.
  void look() {
    final ref = _ref;
    if (ref is! SheetRef) return;
    final (data, problem) = _sheet(ref);
    if (problem != null) {
      if (_data == null && _problem.runtimeType == problem.runtimeType) return;
      _drop();
      _data = null;
      _problem = problem;
      _tell();
    } else if (!identical(data, _data)) {
      _drop();
      _data = data;
      _isStale = true;
    } else if (isOfAnotherDay) {
      _day = _today();
      if (!readsClock(data!)) return;
      _drop();
      _isStale = true;
    }
  }

  (SheetData?, SourceProblem?) _sheet(SheetRef ref) {
    final box = report.boxes?[ref.box];
    return switch (box?.state) {
      null || PageBoxState.gone => (null, const SourceGone()),
      PageBoxState.encrypted => (null, const SourceEncrypted()),
      _ when box!.typeId != SheetCodec.id => (null, const SourceGone()),
      PageBoxState.notAllowed => (null, const SourceNotAllowed()),
      PageBoxState.off => (null, const SourceOff()),
      PageBoxState.unreadable => (null, const SourceUnreadable()),
      PageBoxState.live => switch (box.data) {
        final SheetData data when data.indexOf(ref.sheet) >= 0 => (data, null),
        SheetData() => (null, const SourceGone()),
        _ => (null, const SourceUnreadable()),
      },
    };
  }

  /// Whether the Sheet was last calculated, or looked at, before today.
  bool get isOfAnotherDay => _ref is SheetRef && _table != null && _day != _today();

  DateTime _today() {
    final now = report.clock();
    return DateTime(now.year, now.month, now.day);
  }

  /// A file came or went.
  void filesChanged() {
    if (_ref is! FileRef) return;
    if (_run != null) {
      _changedSince = true;
    } else if (_isAway) {
      _isStale = true;
    }
  }

  void _drop() {
    _version++;
    _run?.cancel();
    _run = null;
    _isStale = false;
    _table = null;
    _problem = null;
    _note = null;
  }

  /// Reads the source when it changed.
  void load() {
    if (_isStale) unawaited(_load());
  }

  Future<void> _load() async {
    _isStale = false;
    _changedSince = false;
    _run?.cancel();
    final run = _run = RunToken();
    final before = _problem;
    report.loads++;
    SourceTable? table;
    SourceProblem? problem;
    try {
      table = switch (_ref) {
        final SheetRef ref => await _readSheet(ref, _data!, run),
        final FileRef ref => await _readFile(ref, run),
        FileHashRef() => throw const SourceGone(isFile: true),
      };
    } on SourceProblem catch (e) {
      problem = e;
    } on ReportRefusal catch (refusal) {
      problem = switch (stateOfRefusal(refusal)) {
        final SourceProblem problem => problem,
        _ => BadFile(refusal.sentence),
      };
    } on Object catch (e) {
      debugPrint('Noted: reading the source of a visual failed: ${e.runtimeType}');
      problem = const SourceUnreadable();
    }
    if (run.isCancelled) return;
    _run = null;
    // A damaged file was set aside, so it is gone: it won't come by itself.
    if (problem is SourceSyncing && before is SourceDamaged) problem = before;
    if (problem is SourceSyncing && _changedSince) return _load();
    _table = table;
    _problem = problem;
    _tell();
  }

  void _tell() {
    final wasAsked = _isAsked;
    _isAsked = false;
    _next?.complete();
    _next = null;
    for (final user in List.of(users)) {
      user.sourceChanged(this);
    }
    // What was picked can't be read, and a box offered its own place again.
    if (wasAsked && _isStale) report.schedule();
  }

  Future<SourceTable?> _readSheet(SheetRef ref, SheetData data, RunToken run) async {
    _day = _today();
    final range = switch (ref.range) {
      null => null,
      final range => CellRange(0, range.top, range.left, range.bottom, range.right),
    };
    final table = SheetTable.of(data, ref.sheet, range: range, header: ref.header)!;
    report.limits.checkTable(table.rowCount, table.columnCount);
    final status = await table.calculate(clock: report.clock, isCancelled: () => run.isCancelled);
    if (run.isCancelled) return null;
    final sheet = data.sheets[data.indexOf(ref.sheet)];
    _name = ref.range == null ? sheet.name : '${sheet.name}, ${areaText(ref.range)}';
    _note = status == CalculationStatus.done
        ? null
        : 'The Sheet has too many calculations, so its formulas have no values.';
    return SheetSourceTable.read(table, sheet, range, run);
  }

  Future<SourceTable?> _readFile(FileRef ref, RunToken run) async {
    // Before a byte is decoded or read.
    if (ref.file case {'data': final String data}) report.limits.checkFile(data.length ~/ 4 * 3 - 2);
    if (ref.file case {'size': final int size}) report.limits.checkFile(size);
    final file = AttachmentRef.fromJson(ref.file);
    if (file == null) throw const BadFile('The box doesn\'t say where its file is.');
    if (attachmentNameInvalid(file)) throw BadFile('File not found: ${file.name}');
    final AttachmentState state;
    final Uint8List? bytes;
    try {
      (:state, :bytes) = await readAttachment(file, report.attachments);
    } on FileSystemException catch (e) {
      debugPrint('Noted: reading the file of a visual failed: ${e.runtimeType}');
      throw const SourceSyncing();
    }
    if (bytes == null) throw state == AttachmentState.damaged ? const SourceDamaged() : const SourceSyncing();
    if (run.isCancelled) return null;
    return ref.isCsv
        ? await DelimitedTable.parse(
            bytes,
            delimiter: ref.delimiter,
            hasHeader: ref.header,
            token: run,
            limits: report.limits,
          )
        : await JsonTable.parse(bytes, token: run, limits: report.limits);
  }

  /// Whether nobody uses the source any more: it will never have a [table].
  bool get isDisposed => _isDisposed;
  bool _isDisposed = false;

  void dispose() {
    _isDisposed = true;
    _run?.cancel();
    _next?.complete();
    _next = null;
  }
}
