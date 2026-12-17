// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The held-version rule (run 2026-12-17-01, design t2b-held-version, Part A):
// a truth table for `heldVersion`, `sameVersion`, `mayHold` and `placedAs`, and
// a property over generated pairs of one box's versions: the conflict-copy
// merge verifies, the consumed copy is held, and no version is lost.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

String _sealText(String box, String rev) => '{"box":"$box","rev":"$rev","at":1000,"by":"steward"}';

// A box record as stored; [rev] and [baseRev] null leave the key out.
BoxRecord _rec({
  String id = 'a',
  String data = '"A"',
  String? rev = 'r1',
  String? baseRev,
  String? seal,
  String type = 'test.plain',
}) {
  final noted = [
    '"type":"$type","v":1',
    if (rev != null) '"rev":"$rev"',
    '"data":$data',
    if (baseRev != null) '"baseRev":"$baseRev"',
    if (seal != null) '"seal":$seal',
  ].join(',');
  final raw = RawJson.trusted(
    '{"id":"$id","type":"text","x":0,"y":0,"width":100,"height":50,"text":${jsonEncode('snap:$data')},"noted":{$noted}}',
  );
  return readNode(raw, fallbackId: id) as BoxRecord;
}

NotedPage _page(List<CanvasNode> nodes) {
  var p = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
  for (final n in nodes) {
    p = p.insertNode(n);
  }
  return p;
}

void main() {
  group('heldVersion truth table', () {
    test('the same record is the same version', () {
      final a = _rec();
      expect(heldVersion(a, a), Held.same);
      expect(sameVersion(a, _rec()), isTrue);
    });

    test('other content is none, whatever the revisions', () {
      expect(heldVersion(_rec(data: '"B"'), _rec()), Held.none);
      expect(heldVersion(_rec(data: '"B"', rev: null), _rec(rev: null)), Held.none);
      expect(heldVersion(_rec(type: 'test.other'), _rec()), Held.none);
    });

    test('another revision with the same content is none', () {
      expect(heldVersion(_rec(rev: 'r2'), _rec()), Held.none);
      expect(sameVersion(_rec(rev: 'r2'), _rec()), isFalse);
    });

    test('a holder with no rev does not hold a source that has one (run-diff-7 R-2)', () {
      final c = _rec();
      final d = _rec(rev: null);
      expect(heldVersion(d, c), Held.none);
      // The other way round any rev of the holder is accepted.
      expect(heldVersion(c, d), Held.same);
      expect(sameVersion(c, d), isFalse);
      expect(mayHold(d, c), isTrue);
      // Both without a rev: the content decides.
      expect(heldVersion(_rec(rev: null), _rec(rev: null)), Held.same);
    });

    test('a sealed source needs the same seal text, sealed state and certification', () {
      final s = _rec(rev: 's1', seal: _sealText('a', 's1'));
      expect(heldVersion(s, s), Held.same);
      // Seal stripped.
      expect(heldVersion(_rec(rev: 's1'), s), Held.none);
      // Another seal (same box, another time).
      expect(heldVersion(_rec(rev: 's1', seal: _sealText('a', 'sX')), s), Held.none);
      // The seal names another id: not sealed (a copy), though the text is the same.
      final named = _sealText('zzz', 's1');
      expect(heldVersion(_rec(rev: 's1', seal: named), _rec(rev: 's1', seal: named)), Held.same);
      // The holder's seal is the source's text but the holder sits under another id.
      final other = _rec(id: 'n', rev: 's1', seal: _sealText('a', 's1'));
      expect(other.isSealed, isFalse);
      expect(heldVersion(other, s), Held.none);
    });

    test('an unsealed source is held by a sealed holder', () {
      final c = _rec(rev: 's1');
      final d = _rec(rev: 's1', seal: _sealText('a', 's1'));
      expect(heldVersion(d, c), Held.same);
      expect(heldVersion(c, d), Held.none);
    });

    test('collided drops the sealed state and the certification, not the seal text', () {
      final s = _rec(rev: 's1', seal: _sealText('a', 's1'));
      final moved = _rec(id: 'n', rev: 's1', seal: _sealText('a', 's1'));
      expect(heldVersion(moved, s), Held.none);
      expect(heldVersion(moved, s, collided: true), Held.same);
      final other = _rec(id: 'n', rev: 's1', seal: _sealText('a', 'sX'));
      expect(heldVersion(other, s, collided: true), Held.none);
      expect(heldVersion(_rec(id: 'n', rev: 's1'), s, collided: true), Held.none);
    });

    test('a successor was edited from the source (baseRev), both with a rev', () {
      final c = _rec();
      final d = _rec(data: '"B"', rev: 'r2', baseRev: 'r1');
      expect(heldVersion(d, c), Held.successor);
      expect(heldVersion(c, d), Held.none);
      expect(sameVersion(d, c), isFalse);
    });

    test('a record with baseRev == the source rev and no rev of its own is not a successor (R-4)', () {
      final c = _rec();
      final d = _rec(data: '"B"', rev: null, baseRev: 'r1');
      expect(heldVersion(d, c), Held.none);
    });

    test('two records that name each other are a cycle, not an ancestry', () {
      final c = _rec(rev: 'r1', baseRev: 'r2');
      final d = _rec(data: '"B"', rev: 'r2', baseRev: 'r1');
      expect(heldVersion(d, c), Held.none);
      expect(heldVersion(c, d), Held.none);
    });

    test('a sealed source has no successor', () {
      final c = _rec(rev: 's1', seal: _sealText('a', 's1'));
      final d = _rec(data: '"B"', rev: 's2', baseRev: 's1', seal: _sealText('a', 's1'));
      expect(c.isSealed, isTrue);
      expect(heldVersion(d, c), Held.none);
    });

    test('a source with a seal naming another id has a successor with the same seal only', () {
      final foreign = _sealText('zzz', 'r1');
      final c = _rec(seal: foreign);
      expect(c.isSealed, isFalse);
      expect(heldVersion(_rec(data: '"B"', rev: 'r2', baseRev: 'r1', seal: foreign), c), Held.successor);
      expect(heldVersion(_rec(data: '"B"', rev: 'r2', baseRev: 'r1'), c), Held.none);
    });

    test('a sealed holder can be the successor of an unsealed source', () {
      final c = _rec();
      final d = _rec(data: '"B"', rev: 'r2', baseRev: 'r1', seal: _sealText('a', 'r2'));
      expect(heldVersion(d, c), Held.successor);
    });
  });

  group('mayHold and placedAs', () {
    final sealed = _rec(rev: 's1', seal: _sealText('a', 's1'));
    final copy = BoxRecord.unsealedCopy(sealed, newId: 'n');

    test('mayHold ignores the seal, as the old sameBoxVersion did', () {
      expect(mayHold(copy, sealed), isTrue);
      expect(mayHold(_rec(rev: 's1'), sealed), isTrue);
      expect(heldVersion(copy, sealed), Held.none);
    });

    test('mayHold: equal revs when both are present, content always', () {
      expect(mayHold(_rec(rev: 'r2'), _rec()), isFalse);
      expect(mayHold(_rec(rev: null), _rec()), isTrue);
      expect(mayHold(_rec(), _rec(rev: null)), isTrue);
      expect(mayHold(_rec(data: '"B"'), _rec()), isFalse);
    });

    test('placedAs matches a sealed record by its unsealed copy', () {
      expect(placedAs(copy, sealed), isTrue);
      // Not itself: another id is required.
      expect(placedAs(sealed, sealed), isFalse);
      // Another revision or content is not the copy.
      expect(placedAs(BoxRecord.unsealedCopy(_rec(rev: 's9', seal: _sealText('a', 's9')), newId: 'n'), sealed), isFalse);
      expect(placedAs(BoxRecord.unsealedCopy(_rec(data: '"B"', rev: 's1'), newId: 'n'), sealed), isFalse);
      // A holder without a rev doesn't hold a source with one.
      expect(placedAs(_rec(id: 'n', rev: null), sealed), isFalse);
    });

    test('carriedBy: the exact copy, or a copy edited from the recorded rev (settings rewritten), seals ignored', () {
      expect(carriedBy(copy, sealed), isTrue, reason: 'the exact copy');
      // commitBox / rawBoxForCopy: a new rev, baseRev = the recorded rev, other content.
      final rewritten = _rec(id: 'n', data: '"B"', rev: 'r9', baseRev: 's1');
      expect(carriedBy(rewritten, sealed), isTrue);
      expect(placedAs(rewritten, sealed), isFalse, reason: 'placedAs stays exact');
      // Not the same id, not another lineage, not a record without a rev.
      expect(carriedBy(_rec(id: 'a', data: '"B"', rev: 'r9', baseRev: 's1'), sealed), isFalse);
      expect(carriedBy(_rec(id: 'n', data: '"B"', rev: 'r9', baseRev: 'other'), sealed), isFalse);
      expect(carriedBy(_rec(id: 'n', data: '"B"', rev: 'r9', baseRev: 's1'), _rec(rev: null)), isFalse);
      expect(carriedBy(_rec(id: 'n', data: '"B"', rev: 'r9'), sealed), isFalse);
    });

    test('claimByRev is the rev alone', () {
      expect(claimByRev(_rec(data: '"B"'), _rec()), isTrue);
      expect(claimByRev(_rec(rev: null), _rec()), isFalse);
      expect(claimByRev(_rec(), _rec(rev: null)), isFalse);
    });
  });

  group('readRecorded', () {
    test('reads a recorded box, and nothing from a deletion or a foreign node', () {
      final x = _rec(data: '"B"', rev: 'r2');
      expect(readRecorded(BoxConflict.other(node: x.toRaw(), at: 1))?.rev, 'r2');
      expect(readRecorded(BoxConflict.deleted(at: 1)), isNull);
      expect(readRecorded(BoxConflict.other(node: RawJson.trusted('"text"'), at: 1)), isNull);
      expect(readRecorded(BoxConflict.other(node: RawJson.trusted('{"id":"q"}'), at: 1)), isNull);
    });
  });

  group('agreement and no loss (every pair of generated versions)', () {
    // Every version of one box: rev and baseRev in {none, r1, r2}, content in
    // {A, B}, seal in {none, certified, changed after sealing, naming another id}.
    final versions = <BoxRecord>[
      for (final rev in <String?>[null, 'r1', 'r2'])
        for (final baseRev in <String?>[null, 'r1', 'r2'])
          for (final data in ['"A"', '"B"'])
            for (final seal in ['none', 'certified', 'changed', 'foreign'])
              if (!(seal == 'certified' && rev == null))
                _rec(
                  rev: rev,
                  baseRev: baseRev,
                  data: data,
                  seal: switch (seal) {
                    'certified' => _sealText('a', rev!),
                    'changed' => _sealText('a', 'sx'),
                    'foreign' => _sealText('zzz', rev ?? 'r1'),
                    _ => null,
                  },
                ),
    ];

    // The test's own definition of a true successor (not the helper's): [d] was
    // edited from [c], both have a rev, and they don't name each other.
    bool isAncestry(BoxRecord d, BoxRecord c) =>
        d.rev != null &&
        c.rev != null &&
        d.rev != c.rev &&
        d.baseRev == c.rev &&
        c.baseRev != d.rev &&
        !c.isSealed &&
        (c.noted['seal'] == null || d.noted['seal']?.text == c.noted['seal']!.text);

    bool preserved(BoxRecord v, BoxRecord shown) {
      final recorded = [
        shown,
        for (final k in shown.conflicts)
          if (readRecorded(k) != null) readRecorded(k)!,
      ];
      return recorded.any(
        (x) => sameBoxContent(x, v) && (v.noted['seal'] == null || x.noted['seal']?.text == v.noted['seal']!.text),
      );
    }

    test('the merge verifies, the copy is held, and each version is displayed or recorded', () {
      var pairs = 0;
      final failures = <String>[];
      for (final o in versions) {
        for (final c in versions) {
          pairs++;
          final original = _page([o]);
          final copy = _page([c]);
          final m = mergeConflictCopy(original, copy, CodecRegistry(), copyTime: 9, topOfChain: false);
          final disk = readPage(writePage(m.page));
          String name(BoxRecord x) =>
              '(${x.rev}/${x.baseRev}/${x.data!.text}/${x.noted['seal']?.text.substring(0, 15)})';
          final why = '${name(o)} + ${name(c)}';
          final v = verifyConflictCopyMerge(disk, original, copy, topOfChain: false);
          if (v != null) failures.add('verify $why: $v');
          final h = consumedCopyHeld(disk, copy, topOfChain: false);
          if (h != null) failures.add('held $why: $h');
          final shown = disk.node('a')! as BoxRecord;
          // Only a version that is the other's ancestor may go unrecorded; a
          // lost successor is a failure.
          if (!isAncestry(c, o) && !preserved(o, shown)) failures.add('lost the original $why');
          if (!isAncestry(o, c) && !preserved(c, shown)) failures.add('lost the copy $why');
        }
      }
      expect(pairs, greaterThan(4000));
      expect(failures.take(12).toList(), isEmpty, reason: '${failures.length} failures in $pairs pairs');
    });
  });
}
