// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;

import '../box_api/codec_registry.dart';
import '../model/page.dart';
import 'conflict_copy.dart';
import 'conflict_records.dart';
import 'page_merge.dart';

/// The versions of one page's boxes that this app's own saves of the open page
/// replaced, so a file that brings one back (a sync client puts an older file in
/// place of a newer one) doesn't take the newer text away. A version recorded in
/// the file's box that a save here no longer holds was settled here, and counts
/// as replaced by that save.
///
/// Kept in memory only, as revisions and hashes of the stored bytes: no box data
/// is held or decoded.
final class ReplacedVersions {
  final Map<String, _Box> _boxes = {};

  /// The most replaced versions, and the most files, remembered for a box; the
  /// oldest goes first.
  static const int limit = 200;

  /// Takes in that [page] was saved over [base], the page as it was in the file.
  void saved(NotedPage? base, NotedPage page) {
    for (final n in page.nodes) {
      if (n is! BoxRecord) continue;
      final b = base?.node(n.id);
      final from = b is BoxRecord ? _stateOf(b) : null;
      final to = _stateOf(n);
      // Never replaced here: nothing to remember yet.
      if (!_boxes.containsKey(n.id) && b is BoxRecord && from == to && sameBoxVersion(n, b)) continue;
      final now = _versionOf(n);
      if (now == null) {
        _boxes.remove(n.id);
        continue;
      }
      final before = b is BoxRecord ? _versionOf(b) : null;
      final box = _boxes[n.id] ??= _Box(before ?? now);
      final recorded = _recordedIn(n).toSet();
      final held = {now, ...recorded};
      // Nothing is settled while a record can't be read (0298).
      final file = {?before, if (b is BoxRecord && from != null && to != null) ..._recordedIn(b)};
      final aside = file.difference(held);
      for (final v in aside) {
        box.replaced[v] = true;
      }
      // Shown by a choice made here. One a file brought back stays replaced:
      // the version it took the place of is still open.
      if (!box.shown.contains(now) || (aside.isNotEmpty && recorded.isEmpty)) box.replaced.remove(now);
      box.shown = {now};
      final isBack = box.replaced.containsKey(now) && recorded.contains(box.last);
      if (box.last != now && !isBack) box.replaced.putIfAbsent(box.last, () => false);
      // Open again though the file didn't have it: undone here.
      for (final v in recorded.difference(file)) {
        if (box.replaced.containsKey(v)) box.replaced[v] = false;
      }
      box.states.addAll([?from, ?to]);
      while (box.replaced.length > limit) {
        box.replaced.remove(box.replaced.keys.first);
      }
      while (box.states.length > limit) {
        box.states.remove(box.states.first);
      }
      box.last = now;
    }
  }

  /// [mergePage], where a box of [theirs] in a version this app replaced doesn't
  /// replace the newer one: the newer content stays, with the place, size, layout
  /// and label of [theirs], and the older version is recorded as a conflict.
  /// Content that depends on where its box is (a drawing) is fitted to that place
  /// by its codec ([BoxCodec.mergeFrame]); where nothing here can tell or fit it,
  /// the newer version keeps its own place, as in any conflict.
  ///
  /// When the box in [base] already records that version and nothing was changed
  /// here since, the version of [theirs] is taken, as someone chose it, and the
  /// newer one is recorded: without this two devices would put each other's
  /// choice back without end. A box of [theirs] that records the newer version
  /// itself is merged as usual, as is a sealed one, one without a revision and
  /// one with a record this build can't read.
  ///
  /// A version recorded here stays recorded when a file comes without it that can
  /// be an older one, until it is settled on this device: a file put back reads
  /// the same as one where it was settled. That is a file whose box shows a
  /// version replaced here, or is as it was in a file this device wrote or saved
  /// over; the second takes away what this device itself typed over or settled.
  PageMerge merge(NotedPage base, NotedPage mine, NotedPage theirs, CodecRegistry codecs, {required int theirsTime}) {
    // What to record in the merged box, by id.
    final record = <String, ({BoxRecord? version, List<BoxConflict> others})>{};
    var arrived = theirs;
    for (final m in mine.nodes) {
      if (_boxes[m.id] case final box? when m is BoxRecord) {
        final now = _versionOf(m);
        if (!box.shown.contains(now)) box.replaced.remove(now);
        box.shown = {?now};
      }
    }
    for (final t in theirs.nodes) {
      final b = base.node(t.id);
      final m = mine.node(t.id);
      if (t is! BoxRecord || b is! BoxRecord || m is! BoxRecord) continue;
      _reopen(b, t);
      if (!_older(b, m, t)) {
        final open = _keptOpen(b, m, t);
        if (open.isNotEmpty) record[t.id] = (version: null, others: open);
        continue;
      }
      if (sameBoxContent(m, b) && _records(b, t)) {
        record[t.id] = (version: m, others: [for (final c in m.conflicts) ..._without(c, t)]);
        continue;
      }
      record[t.id] = (version: t, others: t.conflicts);
      final landed = t.landed;
      final placed = b
          .withBounds(t.bounds)
          .withRawLayout(t.rawLayout)
          .withFixedHeight(t.fixedHeight)
          .withRawLabel(t.rawLabel);
      final fitted = fitFrame(t, b, t, placed, codecs, managed: theirs.meta.isManaged, positionFromLayout: false);
      final newer = fitted ?? b;
      arrived = arrived.replaceNode(landed == null ? newer.withoutLanded() : newer.withLanded(landed));
    }
    final merged = mergePage(base, mine, arrived, codecs, theirsTime: theirsTime);
    var page = merged.page;
    for (final MapEntry(key: id, value: add) in record.entries) {
      final r = page.node(id);
      if (r is BoxRecord) page = page.replaceNode(_with(r, add.version, add.others, theirsTime));
    }
    for (final r in page.nodes) {
      if (r is BoxRecord) _boxes[r.id]?.shown.addAll([?_versionOf(r)]);
    }
    if (record.isEmpty) return merged;
    return PageMerge(page, {...merged.conflictedIds, ...record.keys});
  }

  // Whether [t], in the file, is a version this app replaced on the way to [b],
  // the version it last knew there.
  bool _older(BoxRecord b, BoxRecord m, BoxRecord t) {
    final box = _boxes[t.id];
    if (box == null || m.isSealed) return false;
    if (sameBoxContent(t, b) || sameBoxContent(t, m)) return false;
    if (![b, m, t].every(conflictsAllReadable)) return false;
    final before = _versionOf(b);
    return before != null && box.knows(before) && box.replaced.containsKey(_versionOf(t)) && !_records(t, b);
  }

  // A version [t] records that [b], the box in the file before it, didn't have is
  // open again: another device may have undone its settlement.
  void _reopen(BoxRecord b, BoxRecord t) {
    final replaced = _boxes[t.id]?.replaced;
    if (replaced == null || !t.hasRecordedConflicts) return;
    for (final v in _recordedIn(t).toSet().difference({?_versionOf(b), ..._recordedIn(b)})) {
      if (replaced.containsKey(v)) replaced[v] = false;
    }
  }

  // The records of [b], the file's box, that [m] still holds and [t] lacks,
  // when [t] can be older than they are.
  List<BoxConflict> _keptOpen(BoxRecord b, BoxRecord m, BoxRecord t) {
    final box = _boxes[t.id];
    if (box == null || m.isSealed || t.isSealed || ![b, m, t].every(conflictsAllReadable)) return const [];
    final older = box.replaced.containsKey(_versionOf(t));
    if (!older && !box.states.contains(_stateOf(t))) return const [];
    return [
      for (final c in m.conflicts)
        if (_boxIn(c) case final v?)
          if (_records(b, v) && !_records(t, v) && (older || box.replaced[_versionOf(v)] != true)) c,
    ];
  }

  // [r] with [version] recorded, and with [others], the records it had: each only
  // when [r] doesn't have it.
  static BoxRecord _with(BoxRecord r, BoxRecord? version, List<BoxConflict> others, int at) {
    final all = [...r.conflicts];
    for (final c in others.expand((c) => _without(c, r))) {
      if (!holdsRecord(all, c)) all.add(c);
    }
    if (version != null && !sameBoxVersion(version, r) && !all.any((c) => _isVersion(c, version))) {
      all.add(BoxConflict.other(node: version.withoutConflicts().toRaw(), at: at, device: version.device));
    }
    return r.withConflicts(flatRecords(r, all));
  }

  // [c], or the versions recorded inside it when it is [version], which stay
  // open; a plain deletion in there holds nothing (0320).
  static Iterable<BoxConflict> _without(BoxConflict c, BoxRecord version) => _isVersion(c, version)
      ? c.inner.where((i) => i.node != null).expand((i) => _without(i, version))
      : [c];

  // What [box] shows and records, whatever the order: a hash when it records
  // anything. Null when that can't be told.
  static String? _stateOf(BoxRecord box) {
    final shown = _versionOf(box);
    if (shown == null || !box.hasRecordedConflicts) return shown;
    if (!conflictsAllReadable(box)) return null;
    return _states[box] ??= () {
      final recorded = [
        for (final c in box.conflicts)
          switch (_boxIn(c)) {
            final v? => _versionOf(v) ?? v.toRaw().text,
            null => c.node?.text ?? '',
          },
      ]..sort();
      return '${sha256.convert(utf8.encode(jsonEncode([shown, ...recorded])))}';
    }();
  }

  static final Expando<String> _states = Expando('box state');

  // Each version recorded in [box], and inside those; not a sealed one.
  static Iterable<String> _recordedIn(BoxRecord box) sync* {
    for (final c in box.conflicts) {
      final v = _boxIn(c);
      if (v == null) continue;
      if (_versionOf(v) case final version?) yield version;
      yield* _recordedIn(v);
    }
  }

  static bool _records(BoxRecord box, BoxRecord version) => box.conflicts.any((c) => _isVersion(c, version));

  static bool _isVersion(BoxConflict c, BoxRecord version) {
    final b = _boxIn(c);
    return b != null && sameBoxVersion(b, version);
  }

  static BoxRecord? _boxIn(BoxConflict c) {
    final node = c.node;
    final box = node == null ? null : readNode(node, fallbackId: '');
    return box is BoxRecord ? box : null;
  }

  // The revision and a hash of the content (0199); null for a box without a
  // revision and for a sealed one.
  static String? _versionOf(BoxRecord b) {
    if (b.rev == null || b.isSealed) return null;
    return _versions[b] ??=
        '${b.rev} ${sha256.convert(utf8.encode(jsonEncode([b.typeId, b.dataVersion, b.data?.text, b.snapshotText])))}';
  }

  // A box is the same object from save to save until it changes.
  static final Expando<String> _versions = Expando('box version');
}

final class _Box {
  _Box(this.last) : shown = {last};

  // The version this app last saved.
  String last;

  // What the page showed at the last save or merge, and what that merge gave. A
  // version not in it was chosen since, by typing, settling or an undo.
  Set<String> shown;

  // The versions replaced since this app saved or read them, the oldest first,
  // and whether that was here: a save that typed over it, or settled it.
  final Map<String, bool> replaced = {};

  // The box in each file a save here wrote or saved over
  // ([ReplacedVersions._stateOf]).
  final Set<String> states = {};

  bool knows(String version) => version == last || replaced.containsKey(version);
}
