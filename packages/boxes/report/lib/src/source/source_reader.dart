// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../data/data_field.dart';
import '../data/refusal.dart';
import '../data/run_token.dart';
import '../data/source_table.dart';
import '../model/report_box.dart';
import '../model/report_source.dart';
import 'page_report.dart';
import 'page_source.dart';
import 'visual_state.dart';

/// The columns of a source and the types of their values, for the setup.
final class SourceFields {
  const SourceFields(this.source, this.columns, this.types, this.years) : problem = null;

  const SourceFields.failed(this.source, VisualState this.problem)
    : columns = const [],
      types = const [],
      years = const {};

  /// The source as it is to be stored: with the delimiter that was found.
  final ReportSource source;
  final List<TableColumn> columns;
  final List<FieldType> types;

  /// The places of the columns that read as years.
  final Set<int> years;

  /// Why there are none.
  final VisualState? problem;
}

/// What a box on the page reads of a source, kept up to date: it asks again when
/// the source or a slicer changes, and gives up what is out of date.
///
/// It tells its listeners when [state] changes, but not in [show].
abstract class SourceReader<D extends ReportData, S extends Object> extends ChangeNotifier {
  SourceReader(this.report) {
    report.add(this);
  }

  final PageReport report;

  /// How long an old result may stay while the next is worked out.
  static const Duration patience = Duration(milliseconds: 300);

  /// What the box shows: null before there is anything to say.
  S? get state => _state;
  S? _state;

  /// [state] when it answers what the box asks now; null while that is worked
  /// out.
  S? get settled => _isSettled ? _state : null;
  bool _isSettled = false;

  D? _data;
  PageSource? _source, _candidate;
  Object? _question;
  RunToken? _run, _fieldsRun;
  Timer? _late;
  bool _isQuiet = false, _isDisposed = false;

  /// Shows [data], with the page's files. Cheap when neither changed.
  void show(D data, {AttachmentStore? attachments}) {
    if (_isDisposed) return;
    _isQuiet = true;
    report.attachments = attachments;
    if (!identical(data, _data)) {
      _data = data;
      final before = _source;
      look();
      // The source that was looked into is picked, or another one is.
      if (!identical(_source, before)) {
        _drop(_candidate);
        _candidate = null;
      }
      report.schedule();
    }
    _isQuiet = false;
  }

  /// The columns of [ref], which the user is about to pick; [show] then finds it
  /// read already. Null when the box went away or another source was asked for.
  Future<SourceFields?> readFields(ReportSource ref, {AttachmentStore? attachments}) async {
    if (_isDisposed) return null;
    report.attachments = attachments;
    _fieldsRun?.cancel();
    final run = _fieldsRun = RunToken(), old = _candidate;
    final source = _candidate = report.use(ref, this);
    _drop(old);
    while (source.table == null) {
      if (source.isDisposed) return null;
      final isAsked = source.ask(ref);
      if (isAsked && source.problem != null && !source.isDue) break;
      await source.next;
      if (run.isCancelled) return null;
      if (isAsked && source.problem != null) break;
    }
    final table = source.table;
    if (table == null) return SourceFields.failed(ref, _problemIn(ref, source.problem!));
    try {
      final types = await inferTypes(table, token: run, limits: report.limits);
      if (types == null || run.isCancelled) return null;
      final years = await yearColumns(table, types, token: run);
      if (years == null || run.isCancelled) return null;
      final stored = ref is FileRef && ref.isCsv ? ref.having(delimiter: source.delimiter) : ref;
      return SourceFields(stored, table.columns, types, years);
    } on ReportRefusal catch (refusal) {
      return SourceFields.failed(ref, stateOfRefusal(refusal));
    }
  }

  /// [problem] as a box says it that has the source as [ref].
  static SourceProblem _problemIn(ReportSource ref, SourceProblem problem) =>
      problem is FileNotFound && ref is FileRef ? FileNotFound(ref.name) : problem;

  void _drop(PageSource? source) {
    if (source != null) report.release(source, this);
  }

  // What a kind of box asks.

  /// Why [data] asks nothing, whatever its source is like.
  @protected
  VisualState? blockedBy(D data);

  /// What to read; null when the page has nothing for it, for [missing].
  @protected
  ReportSource? targetOf(D data);

  @protected
  VisualState get missing;

  /// What the source is called in [data]: a file as the box has it, or else
  /// [name], that of the sheet.
  @protected
  String sourceNameIn(D data, String name) => switch (targetOf(data)) {
    final FileRef file => file.name,
    _ => name,
  };

  /// What the answer depends on, the source aside. Equal questions have one
  /// answer.
  @protected
  Object questionOf(D data);

  /// The state that answers [question]. Null when the run was cancelled.
  @protected
  Future<S?> answer(D data, Object question, PageSource source, SourceTable table, RunToken run);

  /// [state] for [data] and the page as they are now, when only names changed;
  /// null when it is as it was.
  @protected
  S? renamed(S state, D data);

  @protected
  S blocked(VisualState why);

  // Changes.

  /// The page or the box changed. Shows at once what can't be read any more, and
  /// calculates nothing.
  void look() {
    final data = _data;
    if (data == null) return;
    var why = blockedBy(data);
    final target = why == null ? targetOf(data) : null;
    if (why == null && target == null) why = missing;
    final old = _source;
    if (target == null || !(old?.serves(target) ?? false)) {
      _source = target == null ? null : report.use(target, this);
      _drop(old);
    } else {
      old!.offer(target);
    }
    final source = _source;
    if (source?.problem case final problem?) why ??= _problemIn(target!, problem);
    if (why != null) {
      _stop();
      _question = null;
      _settle(blocked(why));
      return;
    }
    final question = (source, source!.version, questionOf(data));
    if (question == _question) {
      if (!_isSettled) return;
      final next = renamed(_state!, data);
      if (next == null) return;
      _state = next;
      _tell();
      return;
    }
    _stop();
    _question = question;
    _isSettled = false;
    _late ??= Timer(patience, () {
      _late = null;
      _state = blocked(const Calculating());
      _tell();
    });
  }

  /// [source] was read, or can't be.
  void sourceChanged(PageSource source) {
    if (!identical(source, _source)) return;
    look();
    work();
  }

  /// Answers the question of [look], once its source is read.
  void work() {
    final source = _source, table = source?.table;
    final question = _question;
    if (question == null || _isSettled || _run != null || table == null) return;
    unawaited(_answer(question, source!, table, _run = RunToken()));
  }

  Future<void> _answer(Object question, PageSource source, SourceTable table, RunToken run) async {
    final (_, _, asked) = question as (PageSource, int, Object);
    S? state;
    try {
      state = await answer(_data!, asked, source, table, run);
    } on ReportRefusal catch (refusal) {
      state = blocked(stateOfRefusal(refusal));
    } on Object catch (e) {
      debugPrint('Noted: a chart failed: ${e.runtimeType}');
      state = blocked(const ReadingFailed());
    }
    if (run.isCancelled || state == null) return;
    _run = null;
    // Only names can have changed since.
    _settle(renamed(state, _data!) ?? state);
  }

  void _stop() {
    _run?.cancel();
    _run = null;
  }

  void _settle(S state) {
    _late?.cancel();
    _late = null;
    final isSame = _isSettled && _state == state;
    _isSettled = true;
    _state = state;
    if (!isSame) _tell();
  }

  void _tell() {
    if (!_isQuiet && !_isDisposed) notifyListeners();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _stop();
    _fieldsRun?.cancel();
    _late?.cancel();
    _drop(_source);
    _drop(_candidate);
    _source = _candidate = null;
    report.remove(this);
    super.dispose();
  }
}
