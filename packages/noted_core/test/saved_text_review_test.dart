// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

const _d = RawJson.trusted('{"kind":"x"}');
BoxRecord _base(String type) => BoxRecord.create(
  id: 'v',
  typeId: type,
  dataVersion: 7,
  bounds: const Bounds(0, 0, 100, 50),
  data: _d,
  snapshotText: 'old',
  rev: 'r0',
  device: 'A',
  at: 1,
);
BoxRecord _w(BoxRecord b, String text, String rev, int? at) =>
    b.withContent(data: _d, dataVersion: 7, snapshotText: text, newRev: rev, device: 'B', at: at);
NotedPage _p(BoxRecord b) =>
    NotedPage.fromParts(RawObject.parse('{}'), PageMeta.create(id: 'p', title: 'T', order: 0), [b]);
PageMerge _m(NotedPage o, NotedPage c, [CodecRegistry? codecs]) =>
    mergeConflictCopy(o, c, codecs ?? CodecRegistry(), copyTime: 9, topOfChain: true);
BoxRecord _box(NotedPage p) => p.node('v')! as BoxRecord;

/// The type of the random boxes, when it says its saved text is derived.
class _Derived extends BoxCodec<Object?> {
  @override
  String get typeId => 't.t';
  @override
  int get dataVersion => 7;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Object? create() => null;
  @override
  Object? decode(Object? json, int storedVersion) => json;
  @override
  Object? encode(Object? data) => data;
  @override
  String snapshotText(Object? data) => '';
  @override
  AiExposure aiExposure(Object? data) => const AiHidden();
  @override
  bool get savedTextIsDerived => true;
}

void main() {
  test('unknown type: a text edit by another app is not dropped', () {
    final base = _base('future.type');
    // Another Canvas app edits only `text`: rev, device and at stay.
    final f = base.fields.set('text', const RawJson.trusted('"typed by the user"'));
    final outside = BoxRecord.tryRead(f, f.toRaw())!;
    // Another device rewrote the saved text twice.
    final other = _w(_w(base, 'auto1', 'r1', 2), 'auto2', 'r2', 3);
    for (final (o, c) in [(outside, other), (other, outside)]) {
      final merged = _m(_p(o), _p(c)).page;
      final held =
          _box(merged).snapshotText == 'typed by the user' ||
          _box(merged).conflicts.any((k) => k.node!.text.contains('typed by the user'));
      printOnFailure(
        'text=${_box(merged).snapshotText} conflicts=${_box(merged).conflicts.length} '
        'verify=${verifyConflictCopyMerge(merged, _p(o), _p(c), topOfChain: true)} '
        'held=${consumedCopyHeld(merged, _p(outside), topOfChain: true)}',
      );
      expect(held, isTrue);
    }
  });

  for (final derived in [true, false]) {
    test('random: order, three devices, idempotence, verify, ${derived ? 'derived text' : 'no codecs'}', () {
      final codecs = CodecRegistry();
      if (derived) codecs.register(_Derived());
      final rnd = Random(20261225);
      final fails = <String>[];
      // How often each comparison of two merges' texts was reached.
      var ordered = 0, three = 0;
      for (var n = 0; n < 3000; n++) {
        final base = _base('t.t');
        var i = 0;
        NotedPage dev() {
          var b = base;
          for (var k = rnd.nextInt(3); k > 0; k--) {
            // Mostly after the base's time (1); at times without one or before.
            final at = rnd.nextInt(8) > 0 ? 2 + rnd.nextInt(3) : (rnd.nextBool() ? rnd.nextInt(2) : null);
            b = _w(b, 't${rnd.nextInt(3)}', 'r$n-${i++}-${rnd.nextInt(99)}', at);
          }
          return _p(b);
        }

        final a = dev(), b = dev(), c = dev();
        final ab = _m(a, b, codecs), ba = _m(b, a, codecs);
        for (final (o, cp, m) in [(a, b, ab), (b, a, ba)]) {
          final v = verifyConflictCopyMerge(m.page, o, cp, topOfChain: true, codecs: codecs);
          if (v != null) fails.add('$n verify $v');
          final h = consumedCopyHeld(m.page, cp, topOfChain: true, codecs: codecs);
          if (h != null) fails.add('$n held $h');
          final again = _m(m.page, cp, codecs);
          if (_box(again.page).toRaw() != _box(m.page).toRaw()) fails.add('$n not idempotent');
        }
        if (ab.conflictedIds.isEmpty) {
          if (_box(a).snapshotText != _box(b).snapshotText) ordered++;
          if (_box(ab.page).snapshotText != _box(ba.page).snapshotText) fails.add('$n order');
        }
        final x = _m(_m(a, b, codecs).page, c, codecs), y = _m(a, _m(b, c, codecs).page, codecs);
        // Grouping can matter after a write without a later time than the base's
        // (no time, or a clock behind): a direct descendant beats the base by
        // revision, a later one only by time.
        final skewed = [a, b, c].any((p) => _box(p).rev != base.rev && (_box(p).editedAt ?? 0) <= 1);
        if (!skewed && x.conflictedIds.isEmpty && y.conflictedIds.isEmpty) {
          if ({for (final p in [a, b, c]) _box(p).snapshotText}.length > 1) three++;
          if (_box(x.page).snapshotText != _box(y.page).snapshotText) fails.add('$n three');
        }
      }
      expect(fails, isEmpty, reason: fails.take(10).join('\n'));
      // With derived text, differing texts merge, so the comparisons can fail.
      if (derived) expect(min(ordered, three), greaterThan(500), reason: '$ordered $three');
    });
  }
}
