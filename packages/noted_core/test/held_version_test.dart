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
  List<String>? conflicts,
  bool landed = false,
}) {
  final noted = [
    '"type":"$type","v":1',
    if (rev != null) '"rev":"$rev"',
    '"data":$data',
    if (baseRev != null) '"baseRev":"$baseRev"',
    if (seal != null) '"seal":$seal',
    if (conflicts != null) '"conflicts":[${conflicts.join(',')}]',
    if (landed) '"landed":{"at":1}',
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
      expect(versionOf(a, a), Held.same);
      expect(sameVersion(a, _rec()), isTrue);
    });

    test('other content is none, whatever the revisions', () {
      expect(versionOf(_rec(data: '"B"'), _rec()), Held.none);
      expect(versionOf(_rec(data: '"B"', rev: null), _rec(rev: null)), Held.none);
      expect(versionOf(_rec(type: 'test.other'), _rec()), Held.none);
    });

    test('another revision with the same content is none', () {
      expect(versionOf(_rec(rev: 'r2'), _rec()), Held.none);
      expect(sameVersion(_rec(rev: 'r2'), _rec()), isFalse);
    });

    test('a holder with no rev does not hold a source that has one (run-diff-7 R-2)', () {
      final c = _rec();
      final d = _rec(rev: null);
      expect(versionOf(d, c), Held.none);
      // The other way round any rev of the holder is accepted.
      expect(versionOf(c, d), Held.same);
      expect(sameVersion(c, d), isFalse);
      expect(mayHold(d, c), isTrue);
      // Both without a rev: the content decides.
      expect(versionOf(_rec(rev: null), _rec(rev: null)), Held.same);
    });

    test('a sealed source needs the same seal text, sealed state and certification', () {
      final s = _rec(rev: 's1', seal: _sealText('a', 's1'));
      expect(versionOf(s, s), Held.same);
      // Seal stripped.
      expect(versionOf(_rec(rev: 's1'), s), Held.none);
      // Another seal (same box, another time).
      expect(versionOf(_rec(rev: 's1', seal: _sealText('a', 'sX')), s), Held.none);
      // The seal names another id: not sealed (a copy), though the text is the same.
      final named = _sealText('zzz', 's1');
      expect(versionOf(_rec(rev: 's1', seal: named), _rec(rev: 's1', seal: named)), Held.same);
      // The holder's seal is the source's text but the holder sits under another id.
      final other = _rec(id: 'n', rev: 's1', seal: _sealText('a', 's1'));
      expect(other.isSealed, isFalse);
      expect(versionOf(other, s), Held.none);
    });

    test('an unsealed source is held by a sealed holder', () {
      final c = _rec(rev: 's1');
      final d = _rec(rev: 's1', seal: _sealText('a', 's1'));
      expect(versionOf(d, c), Held.same);
      expect(versionOf(c, d), Held.none);
    });

    test('collided drops the sealed state and the certification, not the seal text', () {
      final s = _rec(rev: 's1', seal: _sealText('a', 's1'));
      final moved = _rec(id: 'n', rev: 's1', seal: _sealText('a', 's1'));
      expect(versionOf(moved, s), Held.none);
      expect(versionOf(moved, s, collided: true), Held.same);
      final other = _rec(id: 'n', rev: 's1', seal: _sealText('a', 'sX'));
      expect(versionOf(other, s, collided: true), Held.none);
      expect(versionOf(_rec(id: 'n', rev: 's1'), s, collided: true), Held.none);
    });

    test('a successor was edited from the source (baseRev), both with a rev', () {
      final c = _rec();
      final d = _rec(data: '"B"', rev: 'r2', baseRev: 'r1');
      expect(versionOf(d, c), Held.successor);
      expect(versionOf(c, d), Held.none);
      expect(sameVersion(d, c), isFalse);
    });

    test('a record with baseRev == the source rev and no rev of its own is not a successor (R-4)', () {
      final c = _rec();
      final d = _rec(data: '"B"', rev: null, baseRev: 'r1');
      expect(versionOf(d, c), Held.none);
    });

    test('two records that name each other are a cycle, not an ancestry', () {
      final c = _rec(rev: 'r1', baseRev: 'r2');
      final d = _rec(data: '"B"', rev: 'r2', baseRev: 'r1');
      expect(versionOf(d, c), Held.none);
      expect(versionOf(c, d), Held.none);
    });

    test('a sealed source has no successor', () {
      final c = _rec(rev: 's1', seal: _sealText('a', 's1'));
      final d = _rec(data: '"B"', rev: 's2', baseRev: 's1', seal: _sealText('a', 's1'));
      expect(c.isSealed, isTrue);
      expect(versionOf(d, c), Held.none);
    });

    test('a source with a seal naming another id has a successor with the same seal only', () {
      final foreign = _sealText('zzz', 'r1');
      final c = _rec(seal: foreign);
      expect(c.isSealed, isFalse);
      expect(versionOf(_rec(data: '"B"', rev: 'r2', baseRev: 'r1', seal: foreign), c), Held.successor);
      expect(versionOf(_rec(data: '"B"', rev: 'r2', baseRev: 'r1'), c), Held.none);
    });

    test('a sealed holder can be the successor of an unsealed source', () {
      final c = _rec();
      final d = _rec(data: '"B"', rev: 'r2', baseRev: 'r1', seal: _sealText('a', 'r2'));
      expect(versionOf(d, c), Held.successor);
    });
  });

  group('mayHold and placedAs', () {
    final sealed = _rec(rev: 's1', seal: _sealText('a', 's1'));
    final copy = BoxRecord.unsealedCopy(sealed, newId: 'n');

    test('mayHold ignores the seal, as the old sameBoxVersion did', () {
      expect(mayHold(copy, sealed), isTrue);
      expect(mayHold(_rec(rev: 's1'), sealed), isTrue);
      expect(versionOf(copy, sealed), Held.none);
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

  // Design t3-held-version, revision 3, §6: one table through heldVersion.
  group('heldVersion over a page (the design table)', () {
    // The recorded form of [b] in a box's `conflicts`.
    String entry(BoxRecord b) => '{"node":${b.toRaw().text},"at":1}';
    ForeignNode foreign(String id, {String text = 'f'}) =>
        readNode(RawJson.trusted('{"id":"$id","type":"text","x":0,"y":0,"width":9,"height":9,"text":"$text"}'), fallbackId: id)
            as ForeignNode;
    Holding one(Want w, List<CanvasNode> cands, HeldUse use, {Map<String, Set<RawJson>> carriers = const {}, Set<String> madeHere = const {}, Set<String> fileIds = const {}}) =>
        heldVersion([w], cands, use: use, carriers: carriers, madeHere: madeHere, fileIds: fileIds).single;

    final c = _rec(id: 'a', data: '"C"', rev: 'c1');
    final b = _rec(id: 'a', data: '"B"', rev: 'b1', conflicts: [entry(c)]);
    final preMerge = _rec(id: 'a', data: '"A"', rev: 'a1');

    test('R-1: a settled parent keeps its nested alternative: unheld while nothing holds it', () {
      // B was resolved away (Keep this version); C is not settled. The revert
      // brought back the pre-merge A and the placed X is gone.
      final h = one(Want(b, resolved: true), [preMerge], HeldUse.retire);
      expect(h.held, Held.none);
      expect(h.unheld.map((e) => e.text), [entry(c)]);
      // C placed as X: held by 5(b), the want is satisfied.
      final x = BoxRecord.unsealedCopy(c, newId: 'x');
      final held = one(Want(b, resolved: true), [preMerge, x], HeldUse.retire);
      expect(held.held, Held.same);
      expect(held.unheld, isEmpty);
      // C settled as well: nothing is required.
      expect(one(Want(b, resolved: true, resolvedEntries: {RawJson.trusted(entry(c))}), [preMerge], HeldUse.retire).unheld, isEmpty);
    });

    test('R-2 and R-5: an incomplete candidate is not claimed; the complete one is, in either order', () {
      final xb = _rec(id: 'x', data: '"X"', rev: 'x1', conflicts: [entry(_rec(id: 'x', data: '"B"', rev: 'b1'))]);
      final y = _rec(id: 'y', data: '"X"', rev: 'x1'); // the same version, without B
      final z = BoxRecord.unsealedCopy(xb, newId: 'z');
      final fx = foreign('x');
      for (final cands in [
        [y, fx, z],
        [z, fx, y],
      ]) {
        final h = one(Want(xb), cands, HeldUse.select);
        expect(cands[h.at!], same(z), reason: 'Y lacks B, so only Z holds the want');
        expect(h.held, Held.same);
      }
      expect(one(Want(xb), [y, fx], HeldUse.select).held, Held.none, reason: 'recorded again, never skipped');
      expect(one(Want(xb), [y, fx], HeldUse.select).unheld, hasLength(1));
    });

    test('rule 8: claims are one to one, own id first', () {
      final w1 = _rec(id: 'a', data: '"A"', rev: 'r1');
      final w2 = _rec(id: 'q', data: '"A"', rev: 'r1');
      final d1 = _rec(id: 'a', data: '"A"', rev: 'r1');
      final r = heldVersion([Want(w2), Want(w1)], [d1], use: HeldUse.select);
      expect(r[1].at, 0, reason: 'the candidate at its own id is claimed first');
      expect(r[0].held, Held.none, reason: 'one candidate holds one want');
    });

    test('R-3: an unreadable nested entry counts only by its raw bytes', () {
      final future = RawJson.trusted('{"future":true}');
      final bFuture = _rec(id: 'a', data: '"B"', rev: 'b1', conflicts: ['{"future":true}']);
      final bare = _rec(id: 'a', data: '"B"', rev: 'b1');
      final h = one(Want(bFuture), [bare], HeldUse.hold);
      expect(h.held, Held.none);
      expect(h.unheld, [future]);
      expect(one(Want(bFuture), [bFuture], HeldUse.hold).held, Held.same);
      // The entry is read bytes, never through the filtering getter.
      expect(conflictEntries(bFuture), [future]);
      expect(bFuture.conflicts, isEmpty);
    });

    test('N3: C unreadable and held by 5(a): no false "older version"', () {
      final future = RawJson.trusted('{"future":true}');
      final bC = _rec(id: 'a', data: '"B"', rev: 'b1', conflicts: ['{"future":true}']);
      final diskA = _rec(id: 'a', data: '"A"', rev: 'a1', conflicts: ['{"future":true}']);
      final h = one(Want(bC, resolved: true), [diskA], HeldUse.retire);
      expect(h.held, Held.same);
      expect(h.unheld, isEmpty);
      expect(one(Want(bC, resolved: true), [preMerge], HeldUse.retire).unheld, [future]);
    });

    test('DR2 R-2: B and C are exempt as versions; D, nested in C, stays required', () {
      final d = _rec(id: 'a', data: '"D"', rev: 'd1');
      final cD = _rec(id: 'a', data: '"C"', rev: 'c1', conflicts: [entry(d)]);
      final bC = _rec(id: 'a', data: '"B"', rev: 'b1', conflicts: [entry(cD)]);
      final settled = {RawJson.trusted(entry(cD))};
      final bare = _rec(id: 'a', data: '"A"', rev: 'a1'); // the revert
      final h = one(Want(bC, resolved: true, resolvedEntries: settled), [bare], HeldUse.retire);
      expect(h.held, Held.none);
      expect(h.unheld.map((e) => e.text), [entry(d)], reason: 'D itself, never its settled parent again');
      // D recorded on A: held by 5(a) (A's own elements), nothing is unheld.
      final recorded = _rec(id: 'a', data: '"A"', rev: 'a1', conflicts: [entry(d)]);
      expect(one(Want(bC, resolved: true, resolvedEntries: settled), [recorded], HeldUse.retire).held, Held.same);
    });

    test('H3: a landed marker on the want needs one on the holder', () {
      final w = _rec(id: 'a', landed: true);
      expect(one(Want(w), [_rec(id: 'a')], HeldUse.retire).held, Held.none);
      expect(one(Want(w), [_rec(id: 'a', landed: true)], HeldUse.retire).held, Held.same);
    });

    test('H4: a nested readable alternative shown bare is unheld (5b fails), then recorded', () {
      final bRec = _rec(id: 'a', data: '"B"', rev: 'b1');
      final cNested = _rec(id: 'a', data: '"C"', rev: 'c1', conflicts: [entry(bRec)]);
      final shown = _rec(id: 'a', data: '"C"', rev: 'c1'); // C displayed bare
      expect(one(Want(cNested), [shown], HeldUse.hold).held, Held.none);
      final other = _rec(id: 'q', data: '"B"', rev: 'b1');
      expect(one(Want(cNested), [shown, other], HeldUse.hold).held, Held.same, reason: 'B is on the page: 5(b)');
    });

    test('recorded: a holder that records the version (either form) holds it for hold and retire only', () {
      final x = _rec(id: 'a', data: '"X"', rev: 'x1', conflicts: [entry(c)]);
      final holder = _rec(id: 'a', data: '"A"', rev: 'a1', conflicts: [entry(x), entry(_rec(id: 'a', data: '"X"', rev: 'x1')), entry(c)]);
      expect(one(Want(x), [holder], HeldUse.select).held, Held.none);
      expect(one(Want(x), [holder], HeldUse.hold).held, isNot(Held.none));
    });

    test('foreign node: same but for the id, or recorded', () {
      final f = foreign('f1');
      final g = foreign('g1', text: 'other');
      expect(one(Want(f), [g], HeldUse.select).held, Held.none);
      final copy = readNode(RawJson.trusted(f.raw.text.replaceFirst('"f1"', '"n9"')), fallbackId: 'n9');
      expect(one(Want(f), [copy], HeldUse.select).held, Held.same);
      final box = _rec(id: 'a', conflicts: ['{"node":${f.raw.text},"at":1}']);
      expect(one(Want(f), [box], HeldUse.hold).held, Held.recorded);
    });

    test('compare is a single candidate: same or successor, no completeness', () {
      final w = _rec(id: 'a', conflicts: [entry(c)]);
      expect(one(Want(w), [_rec(id: 'a')], HeldUse.compare).held, Held.same);
      final succ = _rec(id: 'a', data: '"S"', rev: 'r2', baseRev: 'r1');
      expect(one(Want(_rec(id: 'a')), [succ], HeldUse.compare).held, Held.successor);
      expect(one(Want(_rec(id: 'a')), const [], HeldUse.compare).held, Held.none);
    });

    group('carry (rule 3)', () {
      final rec = _rec(id: 'a', data: '"B"', rev: 'b1');
      CanvasNode u() => _rec(id: 'u', data: '"unrelated"', rev: 'u1');
      Held carry(CanvasNode d, {Map<String, Set<RawJson>> carriers = const {}, Set<String> madeHere = const {}, Set<String> fileIds = const {'a'}}) =>
          one(Want(rec), [d], HeldUse.carry, carriers: carriers, madeHere: madeHere, fileIds: fileIds).held;

      test('R-4: an unrelated note made this session carries nothing; of unknown origin it does (today\'s clause)', () {
        expect(carry(u(), madeHere: {'u'}), Held.none);
        expect(carry(u()), Held.carried, reason: 'unknown origin: the type clause');
        expect(carry(u(), fileIds: {'a', 'u'}), Held.none, reason: 'a box the file held is not a placed copy');
      });

      test('B1a: a placed copy edited twice carries by the command\'s carriers, not by the type', () {
        final x = _rec(id: 'x', data: '"edited twice"', rev: 'x3', baseRev: 'x2');
        expect(carry(x, madeHere: {'x'}, carriers: {'x': {rec.toRaw()}}), Held.carried);
        expect(carry(x, madeHere: {'x'}), Held.none, reason: 'no carriers entry, made here: none');
        expect(carry(x, madeHere: {'x'}, carriers: {'x': {RawJson.trusted('{}')}}), Held.none);
      });

      test('B1b: the version relations carry too (exact copy, edited from the recorded rev, same content)', () {
        expect(carry(BoxRecord.unsealedCopy(rec, newId: 'x'), madeHere: {'x'}), Held.same, reason: 'the exact copy is the version itself');
        expect(carry(_rec(id: 'x', data: '"S"', rev: 'x2', baseRev: 'b1'), madeHere: {'x'}), Held.successor);
        // Settings rewritten by Place both (rawBoxForCopy): baseRev names the recorded rev.
        expect(carry(_rec(id: 'x', data: '"S"', rev: null, baseRev: 'b1'), madeHere: {'x'}), Held.carried);
        expect(carry(_rec(id: 'x', data: '"B"', rev: null), madeHere: {'x'}), Held.carried, reason: 'mayHold');
      });

      test('B1c: after a restart the copy is of unknown origin: the type clause, today\'s behaviour', () {
        final x = _rec(id: 'x', data: '"edited twice"', rev: 'x3', baseRev: 'x2');
        expect(carry(x), Held.carried);
      });

      test('carry never claims the box\'s own id and checks no completeness', () {
        final withAlt = _rec(id: 'a', data: '"B"', rev: 'b1', conflicts: [entry(c)]);
        expect(one(Want(withAlt), [_rec(id: 'x', data: '"B"', rev: 'b1')], HeldUse.carry).held, Held.same);
      });
    });

    // Discovery R-2: a successor holds a recorded alternative only through that
    // alternative's own version. B kept the revision R another editor's content
    // changed; A was edited from the original content at R, so A never held B.
    test('discovery R-2: an edit from the shared revision does not hold the alternative that kept it', () {
      final bAlt = _rec(id: 'a', data: '"B"', rev: 'r0'); // other content, the revision R kept
      final a = _rec(id: 'a', data: '"A"', rev: 'r1', baseRev: 'r0'); // edited from the original at R
      final withB = _rec(id: 'a', data: '"A"', rev: 'r1', baseRev: 'r0', conflicts: [entry(bAlt)]);
      final h = one(Want(withB), [a], HeldUse.retire);
      expect(h.held, Held.none, reason: 'bare A never contained B');
      expect(h.unheld.map((e) => e.text), [entry(bAlt)]);
      // The version that really is B's later edit still holds B (a plain successor of a top-level want).
      final later = _rec(id: 'q', data: '"B2"', rev: 'r2', baseRev: 'r0');
      expect(one(Want(bAlt), [later], HeldUse.retire).held, Held.successor, reason: 'a top-level successor is as before');
    });

    // RB-2: a chain of recorded versions nested 30 deep, every candidate the same
    // version at every level, the last element held by nothing: the check ends at once.
    test('RB-2: a nested chain 30 deep over several candidates finishes under a second', () {
      var inner = _rec(id: 'a', data: '"L"', rev: 'l', conflicts: ['{"future":1}']);
      for (var i = 0; i < 30; i++) {
        inner = _rec(id: 'a', data: '"L"', rev: 'l', conflicts: [entry(inner)]);
      }
      final cands = [for (var i = 0; i < 4; i++) _rec(id: 'c$i', data: '"L"', rev: 'l')];
      final sw = Stopwatch()..start();
      final h = one(Want(inner), cands, HeldUse.retire);
      expect(h.held, Held.none);
      expect(sw.elapsedMilliseconds, lessThan(1000));
    });

    // RV2-2: B was placed as a box and edited: the edit holds B through its
    // `baseRev` unless the box recording B shares B's revision with other content.
    test('RV2-2: a Place-both copy edited later retires the version it came from', () {
      final bAlt = _rec(id: 'a', data: '"B"', rev: 'rb');
      final a = _rec(id: 'a', data: '"A"', rev: 'r1', conflicts: [entry(bAlt)]);
      final edited = _rec(id: 'x', data: '"B2"', rev: 'r2', baseRev: 'rb');
      final h = one(Want(a), [_rec(id: 'a', data: '"A"', rev: 'r1', conflicts: [entry(bAlt)]), edited], HeldUse.retire);
      expect(h.held, Held.same);
      expect(h.unheld, isEmpty);
      // Bare A: B is held only through the edit.
      final bare = one(Want(a), [_rec(id: 'a', data: '"A"', rev: 'r1'), edited], HeldUse.retire);
      expect(bare.unheld, isEmpty, reason: 'the edit of the placed B holds B');
      // The box recording B shares its revision with other content: not evidence,
      // unless the controller knows the edit as B's own copy.
      final shared = _rec(id: 'a', data: '"A"', rev: 'r1', baseRev: 'rb', conflicts: [entry(bAlt)]);
      final bareShared = _rec(id: 'a', data: '"A"', rev: 'r1', baseRev: 'rb');
      expect(one(Want(shared), [bareShared, edited], HeldUse.retire).unheld, isNotEmpty);
      expect(one(Want(shared), [bareShared, edited], HeldUse.retire, carriers: {'x': {bAlt.toRaw()}}).unheld, isEmpty);
    });

    // Discovery R-4: for `select` an alternative held only by a separate
    // candidate is not counted (the re-check would not see which one it was).
    test('discovery R-4: select needs the holder itself to hold the alternative', () {
      final bAlt = _rec(id: 'x', data: '"B"', rev: 'b1');
      final xb = _rec(id: 'x', data: '"X"', rev: 'x1', conflicts: [entry(bAlt)]);
      final y = _rec(id: 'y', data: '"X"', rev: 'x1');
      final z = _rec(id: 'z', data: '"B"', rev: 'b1'); // B as a box of its own
      expect(one(Want(xb), [y, z], HeldUse.select).held, Held.none, reason: 'Y lacks B itself');
      expect(one(Want(xb), [y, z], HeldUse.hold).held, Held.same, reason: 'hold still counts the separate B');
    });
  });

  group('the raw conflicts field', () {
    test('conflictEntries lists every element; a field that is not an array is one opaque element', () {
      final r = _rec(conflicts: ['{"future":true}', '{"node":{"a":1},"at":2}']);
      expect(conflictEntries(r), hasLength(2));
      expect(withConflictEntries(r, conflictEntries(r)).toRaw().text, r.toRaw().text);
      final opaque = readNode(
        RawJson.trusted('{"id":"o","type":"text","x":0,"y":0,"width":9,"height":9,"noted":{"type":"t","v":1,"conflicts":{"x":1}}}'),
        fallbackId: 'o',
      ) as BoxRecord;
      expect(conflictEntries(opaque), hasLength(1));
      expect(conflictsOpaque(opaque), isTrue);
      expect(withConflictEntries(opaque, const []).toRaw(), opaque.toRaw(), reason: 'never rewritten');
      final added = addConflictEntries(opaque, [BoxConflict.other(node: _rec(id: 'o', data: '"Q"').toRaw(), at: 1)]);
      expect(added.box.toRaw(), opaque.toRaw());
      expect(added.beside, hasLength(1), reason: 'the version goes beside the box, with a fresh id');
      expect((added.beside.single as BoxRecord).id, isNot('o'));
    });

    test('withConflictEntries keeps an unreadable element and every other byte', () {
      final r = _rec(conflicts: ['{"future":true}']);
      final more = BoxConflict.other(node: _rec(id: 'a', data: '"Q"').toRaw(), at: 3);
      final w = withConflictEntries(r, [...conflictEntries(r), more.raw]);
      expect(conflictEntries(w), hasLength(2));
      expect(conflictEntries(w).first.text, '{"future":true}');
      expect(withConflictEntries(w, const []).noted.containsKey('conflicts'), isFalse);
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

    // H5 (revision 3): the same property with a `conflicts` field on either side
    // that is none, readable, unreadable (a newer format's) or nested. Every raw
    // element of either side is on the merged box, and the merge verifies.
    test('every element of either side\'s conflicts survives the merge, by its raw bytes', () {
      final readableBox = _rec(id: 'a', data: '"R"', rev: 'rr');
      final nestedBox = _rec(id: 'a', data: '"N"', rev: 'rn', conflicts: ['{"node":${readableBox.toRaw().text},"at":2}']);
      final variants = <List<String>?>[
        null,
        ['{"node":${readableBox.toRaw().text},"at":1}'],
        ['{"future":true}'],
        ['{"node":${nestedBox.toRaw().text},"at":3}'],
        ['{"future":true}', '{"node":${readableBox.toRaw().text},"at":1}'],
      ];
      final failures = <String>[];
      var n = 0;
      for (final oc in variants) {
        for (final cc in variants) {
          for (final cData in ['"A"', '"B"']) {
            n++;
            final o = _rec(rev: 'r1', conflicts: oc);
            final c = _rec(rev: cData == '"A"' ? 'r1' : 'r2', data: cData, conflicts: cc);
            final original = _page([o]);
            final copy = _page([c]);
            final m = mergeConflictCopy(original, copy, CodecRegistry(), copyTime: 9, topOfChain: false);
            final disk = readPage(writePage(m.page));
            // On the displayed box, or on a box kept whole beside it (raw).
            final have = [
              for (final b in disk.nodes.whereType<BoxRecord>()) ...conflictEntries(b),
            ];
            for (final side in [o, c]) {
              for (final e in conflictEntries(side)) {
                if (!have.contains(e)) failures.add('dropped ${e.text.substring(0, 12)} of ${side.rev} ($oc + $cc)');
              }
            }
            final v = verifyConflictCopyMerge(disk, original, copy, topOfChain: false);
            if (v != null) failures.add('verify ($oc + $cc $cData): $v');
            final h = consumedCopyHeld(disk, copy, topOfChain: false);
            if (h != null) failures.add('held ($oc + $cc $cData): $h');
          }
        }
      }
      expect(n, 50);
      expect(failures.take(8).toList(), isEmpty, reason: '${failures.length} failures in $n merges');
    });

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
