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

  /// The most replaced versions remembered for a box; the oldest goes first.
  static const int limit = 200;

  /// Takes in that [page] was saved over [base], the page as it was in the file.
  void saved(NotedPage? base, NotedPage page) {
    for (final n in page.nodes) {
      if (n is! BoxRecord) continue;
      final b = base?.node(n.id);
      final settled = b is BoxRecord ? _settled(b, n) : const <String>{};
      // Never replaced here: nothing to remember yet.
      if (!_boxes.containsKey(n.id) && b is BoxRecord && settled.isEmpty && sameBoxVersion(n, b)) continue;
      final now = _versionOf(n);
      final before = b is BoxRecord ? _versionOf(b) : null;
      if (now == null) {
        _boxes.remove(n.id);
        continue;
      }
      final box = _boxes[n.id] ??= _Box(before ?? now);
      // Another device's version still in the box's conflicts is not gone from
      // the page, and may be chosen there. One saved here always counts.
      final recorded = {
        for (final c in n.conflicts)
          if (_boxIn(c) case final r?) ?_versionOf(r),
      };
      final replaced = recorded.contains(before) ? null : before;
      for (final v in [...settled, box.last, ?replaced]) {
        if (v == now) continue;
        box.replaced.add(v);
        // One from another device, not seen here before: older than what this
        // save puts over it.
        if (!box.order.containsKey(v)) box.order[v] = ++box.count;
      }
      box.replaced.remove(now);
      while (box.replaced.length > limit) {
        box.replaced.remove(box.replaced.first);
      }
      // An older version that is shown again with the last one recorded was put
      // back by sync: it stays older than that one.
      final place = box.order[now];
      if (place == null ||
          (box.last != now && !recorded.contains(box.last)) ||
          [...settled, ?replaced].any((v) => box.order[v]! > place)) {
        box.order[now] = ++box.count;
      }
      box.last = now;
      box.order.removeWhere((v, _) => !box.knows(v));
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
  /// A newer version that is recorded here stays recorded when the older one
  /// comes back without it, until it is settled on this device: a file put back
  /// reads the same as one where it was settled by keeping the older version.
  PageMerge merge(NotedPage base, NotedPage mine, NotedPage theirs, CodecRegistry codecs, {required int theirsTime}) {
    // What to record in the merged box, by id.
    final record = <String, ({BoxRecord? version, List<BoxConflict> others})>{};
    var arrived = theirs;
    for (final t in theirs.nodes) {
      final b = base.node(t.id);
      final m = mine.node(t.id);
      if (t is! BoxRecord || b is! BoxRecord || m is! BoxRecord) continue;
      if (!_older(b, m, t)) {
        final newer = _newerRecords(b, m, t);
        if (newer.isNotEmpty) record[t.id] = (version: null, others: newer);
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
    if (record.isEmpty) return merged;
    var page = merged.page;
    for (final MapEntry(key: id, value: add) in record.entries) {
      final r = page.node(id);
      if (r is BoxRecord) page = page.replaceNode(_with(r, add.version, add.others, theirsTime));
    }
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
    return before != null && box.knows(before) && box.replaced.contains(_versionOf(t)) && !_records(t, b);
  }

  // The records of [b], the file's box, that [m] still holds and [t] lacks
  // though this app saved them after the version [t] is.
  List<BoxConflict> _newerRecords(BoxRecord b, BoxRecord m, BoxRecord t) {
    final order = _boxes[t.id]?.order;
    final then = order?[_versionOf(t)];
    if (then == null || m.isSealed || ![b, m, t].every(conflictsAllReadable)) return const [];
    return [
      for (final c in m.conflicts)
        if (_boxIn(c) case final v?)
          if ((order![_versionOf(v)] ?? -1) > then && _records(b, v) && !_records(t, v)) c,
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

  // The versions recorded in [b], the file's box, that [n], saved over it,
  // neither shows nor records: settled here, so replaced by this save. None
  // while a record of either can't be read (0298).
  static Set<String> _settled(BoxRecord b, BoxRecord n) {
    if (identical(b, n) || !b.hasRecordedConflicts || ![b, n].every(conflictsAllReadable)) return const {};
    return _recordedIn(b).toSet()
      ..removeAll(_recordedIn(n))
      ..remove(_versionOf(n));
  }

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
  _Box(this.last) : order = {last: 0};

  // The version this app last saved.
  String last;

  // Those its saves replaced before that, in order.
  final Set<String> replaced = {};

  // The place of each known version in the order they were written.
  final Map<String, int> order;
  int count = 0;

  bool knows(String version) => version == last || replaced.contains(version);
}
