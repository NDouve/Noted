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
PageMerge _m(NotedPage o, NotedPage c) => mergeConflictCopy(o, c, CodecRegistry(), copyTime: 9, topOfChain: true);
BoxRecord _box(NotedPage p) => p.node('v')! as BoxRecord;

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

  test('random: order, three devices, idempotence, verify', () {
    final rnd = Random(20261225);
    final fails = <String>[];
    for (var n = 0; n < 3000; n++) {
      final base = _base('t.t');
      var i = 0;
      NotedPage dev() {
        var b = base;
        for (var k = rnd.nextInt(3); k > 0; k--) {
          b = _w(b, 't${rnd.nextInt(3)}', 'r$n-${i++}-${rnd.nextInt(99)}', rnd.nextBool() ? rnd.nextInt(4) : null);
        }
        return _p(b);
      }

      final a = dev(), b = dev(), c = dev();
      final ab = _m(a, b), ba = _m(b, a);
      for (final (o, cp, m) in [(a, b, ab), (b, a, ba)]) {
        final v = verifyConflictCopyMerge(m.page, o, cp, topOfChain: true);
        if (v != null) fails.add('$n verify $v');
        final h = consumedCopyHeld(m.page, cp, topOfChain: true);
        if (h != null) fails.add('$n held $h');
        final again = _m(m.page, cp);
        if (_box(again.page).toRaw() != _box(m.page).toRaw()) fails.add('$n not idempotent');
      }
      if (ab.conflictedIds.isEmpty && _box(ab.page).snapshotText != _box(ba.page).snapshotText) fails.add('$n order');
      final x = _m(_m(a, b).page, c), y = _m(a, _m(b, c).page);
      if (x.conflictedIds.isEmpty &&
          y.conflictedIds.isEmpty &&
          _box(x.page).snapshotText != _box(y.page).snapshotText) {
        fails.add('$n three');
      }
    }
    expect(fails, isEmpty, reason: fails.take(10).join('\n'));
  });
}
