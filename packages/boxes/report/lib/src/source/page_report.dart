// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../data/report_limits.dart';
import '../model/report_source.dart';
import 'page_source.dart';
import 'source_reader.dart';

/// The sources that the Visuals and Slicers of one page read: each is read and
/// parsed once, however many read it.
///
/// It does its work at most once a frame, by a clock of its own, so that it also
/// works where no frame comes. What can't be read any more is dropped at once.
final class PageReport {
  /// The one of a page.
  factory PageReport.of(PageBoxes boxes) => _ofPage[boxes] ??= PageReport._(boxes);

  /// For a box that isn't on a page: only a file can be read.
  factory PageReport.withoutPage() => PageReport._(null);

  PageReport._(this.boxes);

  static final Expando<PageReport> _ofPage = Expando();

  final PageBoxes? boxes;

  // Only a test sets the clock or the limits, or reads the counts.

  /// The time `TODAY()` and `NOW()` read.
  DateTime Function() clock = DateTime.now;

  ReportLimits limits = const ReportLimits();

  /// How often a source was read, and how often a question was answered.
  int loads = 0;
  int queries = 0;

  final List<PageSource> _sources = [];
  final Set<SourceReader> _readers = {};
  Timer? _pause;
  bool _isDue = false, _isQueued = false;

  /// The page's images and files: the last a reader brought.
  AttachmentStore? get attachments => _attachments;
  AttachmentStore? _attachments;
  Listenable? _files;

  set attachments(AttachmentStore? store) {
    if (store == null || identical(store, _attachments)) return;
    _attachments = store;
    // A getter can give a new one each time.
    final files = store.changes;
    if (identical(files, _files)) return;
    if (_readers.isNotEmpty) {
      _files?.removeListener(_filesChanged);
      files.addListener(_filesChanged);
    }
    _files = files;
    _filesChanged();
  }

  // Readers.

  void add(SourceReader reader) {
    if (_readers.isEmpty) {
      boxes?.changes.addListener(_pageChanged);
      _files?.addListener(_filesChanged);
    }
    _readers.add(reader);
  }

  void remove(SourceReader reader) {
    _readers.remove(reader);
    if (_readers.isNotEmpty) return;
    boxes?.changes.removeListener(_pageChanged);
    _files?.removeListener(_filesChanged);
    _pause?.cancel();
    _pause = null;
  }

  /// The source [ref] names, for [reader] until it is released.
  PageSource use(ReportSource ref, SourceReader reader) {
    var source = _sources.where((source) => source.serves(ref)).firstOrNull;
    if (source == null) {
      _sources.add(source = PageSource(this, ref));
    } else {
      source.offer(ref);
    }
    source.users.add(reader);
    schedule();
    return source;
  }

  void release(PageSource source, SourceReader reader) {
    source.users.remove(reader);
    if (source.users.isNotEmpty) return;
    _sources.remove(source);
    source.dispose();
  }

  void _pageChanged() {
    _look();
    schedule();
  }

  void _look() {
    for (final source in List.of(_sources)) {
      source.look();
    }
    for (final reader in List.of(_readers)) {
      reader.look();
    }
  }

  void _filesChanged() {
    for (final source in _sources) {
      source.filesChanged();
    }
    schedule();
  }

  static const Duration _frame = Duration(milliseconds: 16);

  /// Reads and calculates what changed, soon: never while a widget is built, and
  /// a frame after the last time.
  void schedule() {
    _isDue = true;
    if (_isQueued || _pause != null) return;
    _isQueued = true;
    scheduleMicrotask(() {
      _isQueued = false;
      _work();
    });
  }

  void _work() {
    if (!_isDue || _readers.isEmpty) return;
    _isDue = false;
    _pause = Timer(_frame, () {
      _pause = null;
      _work();
    });
    // The day may have changed, and the page has not.
    if (_sources.any((source) => source.isOfAnotherDay)) _look();
    for (final source in List.of(_sources)) {
      source.load();
    }
    for (final reader in List.of(_readers)) {
      reader.work();
    }
  }

  // Snapshots.

  int _snapshotCommits = 0;
  final Map<String, int> _settled = {};

  /// Commits a snapshot. It isn't an edit of the user, so it gives no other
  /// snapshot a reason to be written: two devices that see different results,
  /// such as another `TODAY()`, would otherwise write for ever.
  void commitSnapshot(void Function() commit) {
    final before = boxes?.localRevision ?? 0;
    commit();
    _snapshotCommits += (boxes?.localRevision ?? 0) - before;
  }

  /// [PageBoxes.localRevision] without the snapshots written by [commitSnapshot].
  int get _edits => (boxes?.localRevision ?? 0) - _snapshotCommits;

  /// Whether the user changed the page since [boxId] last settled.
  bool isEditedSince(String boxId) => _edits > (_settled[boxId] ?? 0);

  void markSettled(String boxId) => _settled[boxId] = _edits;
}
