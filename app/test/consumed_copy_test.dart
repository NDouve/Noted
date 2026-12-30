// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The mark of a merged conflict copy (ConsumedCopy), read back from its entry:
// a placed version whose box was encrypted since can't be compared, so the mark
// says it is unsure, and neither asks for the version nor drops it.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/consumed_copy.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  final merged = DateTime.utc(2026, 12, 29, 10);
  final before = merged.millisecondsSinceEpoch - 1,
      after = merged.millisecondsSinceEpoch + 1;

  BoxRecord box(String id, String type, String text, {int? at}) =>
      BoxRecord.create(
        id: id,
        typeId: type,
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 40),
        data: RawJson.encode({'text': text}),
        snapshotText: text,
        rev: 'rev-0',
      ).withContent(
        data: RawJson.encode({'text': text}),
        dataVersion: 1,
        snapshotText: text,
        newRev: 'rev-$text',
        device: 'PC',
        at: at,
      );

  NotedPage page(List<CanvasNode> nodes) => nodes.fold(
    NotedPage.create(PageMeta.create(id: 'p', title: 'P', order: 0)),
    (p, n) => p.insertNode(n),
  );

  final a = box('a', 'test.plain', 'A');
  final b = box('b', 'test.plain', 'B');
  final copy = page([
    a.withConflicts([BoxConflict.other(node: b.toRaw(), at: 1)]),
  ]);

  // What the re-check asks of [x] beside A: how often it is unsure, and whether
  // it still asks for B.
  (int, bool) asked(BoxRecord x, {required bool strict}) {
    final mark = ConsumedCopy('g', copy, 0, merged, merged)
      ..takeOwn(RecoveryConsumed(copyTime: 0));
    var unsure = 0;
    final need = mark.required(
      copy.node('a')!,
      page([a, x]),
      CodecRegistry(),
      strict: strict,
      unsure: () => unsure++,
    );
    return (unsure, (need! as BoxRecord).conflicts.isNotEmpty);
  }

  test('a box encrypted since the merge may hold the placed version: unsure, not asked for', () {
    final x = box('x', 'noted.encrypted', 'sealed', at: after);
    expect(asked(x, strict: false), (1, false));
    expect(asked(x, strict: true), (0, true));
  });

  test('a box of another type, or last edited before the merge, holds nothing: B is asked for', () {
    expect(asked(box('x', 'test.other', 'x', at: after), strict: false), (
      0,
      true,
    ));
    expect(asked(box('x', 'test.plain', 'x', at: before), strict: false), (
      0,
      true,
    ));
    expect(asked(box('x', 'test.plain', 'x'), strict: false), (0, true));
  });

  group('after a restart, a change the user makes here', () {
    final now = DateTime.now().millisecondsSinceEpoch;
    ConsumedCopy read() =>
        ConsumedCopy('g', copy, 0, merged, merged)
          ..takeOwn(RecoveryConsumed(copyTime: 0));
    int unsure(ConsumedCopy mark, NotedPage disk) {
      var times = 0;
      mark.required(
        copy.node('a')!,
        disk,
        CodecRegistry(),
        unsure: () => times++,
      );
      return times;
    }

    // [box] as edited an hour from now, so after the mark is read.
    BoxRecord here(String id, String text) =>
        box(id, 'test.plain', text, at: now + 3600000);

    test('makes no box that may hold B', () {
      final mark = read()..noteEdits(page([a]), page([a, here('n', 'new')]));
      expect(unsure(mark, page([a, here('n', 'new')])), 0);
      expect(
        unsure(mark, page([a, here('n', 'new'), here('o', 'outside')])),
        1,
      );
    });

    test('leaves a box that was there one that may, also once the entry is read again and the file lost it', () {
      final x = box('x', 'test.plain', 'x', at: after);
      final mark = read()..noteEdits(page([a, x]), page([a, here('x', 'x 2')]));
      expect(unsure(mark, page([a, here('x', 'x 2')])), 1);
      mark
        ..takeOwn(RecoveryConsumed(copyTime: 0))
        ..noteEdits(page([a]), page([a, here('x', 'x 3')]));
      expect(unsure(mark, page([a, here('x', 'x 3')])), 1);
    });

    test('leaves it so while A still records B', () {
      final x = box('x', 'test.plain', 'x', at: after);
      final recording = copy.node('a')!;
      final mark = read()
        ..noteEdits(page([recording, x]), page([recording, here('x', 'x 2')]));
      expect(unsure(mark, page([a, here('x', 'x 2')])), 1);
    });

    test('and puts B in makes one that may, once the entry is read again', () {
      final mark = read()
        ..noteEdits(page([copy.node('a')!]), page([a, here('n', 'edited twice')]))
        ..takeOwn(RecoveryConsumed(copyTime: 0));
      expect(unsure(mark, page([a, here('n', 'edited twice')])), 1);
    });

    test('that brings a box last edited before the restart leaves it one that may', () {
      final x = box('x', 'test.plain', 'x', at: after);
      final mark = read()..noteEdits(page([a]), page([a, x]));
      expect(unsure(mark, page([a, x])), 1);
    });
  });

  // Without a restart the box is known by its id, whatever type it gets.
  test('the box B was placed in, or A itself, encrypted later: B is asked for only while that box is missing', () {
    final mark = ConsumedCopy('g', copy, 0, merged, merged);
    final x = box('x', 'test.plain', 'x edited twice', at: after);
    mark.noteEdits(copy, page([a, x]));
    final sealedX = box('x', 'noted.encrypted', 'sealed', at: after);
    final sealedA = box('a', 'noted.encrypted', 'sealed A', at: after);
    mark.noteEdits(page([a, x]), page([sealedA, sealedX]));
    bool asksFor(NotedPage disk) => switch (mark.required(copy.node('a')!, disk, CodecRegistry())) {
      final BoxRecord need => need.conflicts.any((k) => k.node == b.toRaw()),
      _ => false,
    };
    expect(asksFor(page([sealedA, sealedX])), isFalse);
    expect(asksFor(page([a, x])), isFalse);
    expect(asksFor(page([sealedA])), isTrue);
    expect(asksFor(page([a])), isTrue);
  });

  // Codex 2026-12-29 discovery-2, R-1, R-2 and R-4: what each version of the
  // copy still needs, by its own evidence.
  group('after a restart, each version by its own evidence', () {
    final c = box('c', 'test.plain', 'C');
    final other = box('o', 'test.plain', 'O');
    BoxConflict record(BoxRecord v) => BoxConflict.other(node: v.toRaw(), at: 1);

    // [v] in a box of its own, [id].
    BoxRecord placed(BoxRecord v, [String id = 'x']) => BoxRecord.unsealedCopy(v, newId: id);

    // What the re-check asks of [disk] for the box [id] of [of], and whether it
    // is unsure.
    (BoxRecord?, bool) need(NotedPage of, NotedPage disk, {String id = 'a', bool strict = false, ConsumedCopy? mark}) {
      final m = mark ?? (ConsumedCopy('g', of, 0, merged, merged)..takeOwn(RecoveryConsumed(copyTime: 0)));
      var unsure = false;
      final n = m.required(of.node(id)!, disk, CodecRegistry(), strict: strict, unsure: () => unsure = true);
      return (n as BoxRecord?, unsure);
    }

    List<RawJson?> records(BoxRecord? n) => [for (final k in n?.conflicts ?? const <BoxConflict>[]) k.node];

    test('R-1: B is in X, A is gone and nobody deleted it here: A is asked for, with C', () {
      final both = page([a.withConflicts([record(b), record(c)])]);
      final (n, unsure) = need(both, page([other, placed(b)]));
      expect(n?.snapshotText, 'A');
      expect(records(n), [c.toRaw()]);
      expect(unsure, isFalse);
      final (alone, _) = need(copy, page([other, placed(b)]));
      expect(alone?.snapshotText, 'A');
      expect(records(alone), isEmpty);
    });

    test('R-1: the same after a move, and in the session that merged it', () {
      final both = page([a.withConflicts([record(b), record(c)])]);
      final here = ConsumedCopy('g', both, 0, merged, merged)
        ..noteEdits(both, page([a.withConflicts([record(c)]), placed(b)]));
      final moved = ConsumedCopy('h', both, 0, merged, merged)
        ..takeOwn(here.record)
        ..carryFrom(here);
      for (final mark in [here, moved]) {
        final (n, _) = need(both, page([other, placed(b)]), mark: mark);
        expect(n?.snapshotText, 'A');
        expect(records(n), [c.toRaw()]);
      }
    });

    test('R-2: a box with B\'s revision and other content is not B', () {
      final x = placed(b).withContent(
        data: RawJson.encode({'text': 'changed outside'}),
        dataVersion: 1,
        snapshotText: 'changed outside',
        newRev: b.rev!,
        device: 'PC',
        at: before,
      );
      expect(x.rev, b.rev);
      final (n, unsure) = need(copy, page([a, x]));
      expect(records(n), [b.toRaw()]);
      expect(unsure, isFalse);
    });

    test('R-2: a box that names B as its base, and that B names as its own, is not B\'s next edit', () {
      BoxRecord on(String id, String rev, String base, String text) => BoxRecord.create(
        id: id,
        typeId: 'test.plain',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 40),
        data: RawJson.encode({'text': text}),
        snapshotText: text,
        rev: base,
      ).withContent(data: RawJson.encode({'text': text}), dataVersion: 1, snapshotText: text, newRev: rev, device: 'PC', at: before);
      final loop = on('b', 'r1', 'r2', 'B');
      final of = page([a.withConflicts([record(loop)])]);
      final (n, _) = need(of, page([a, on('x', 'r2', 'r1', 'X')]));
      expect(records(n), [loop.toRaw()]);
    });

    test('R-2: an edit of a revision that two versions share holds neither for certain', () {
      final twin = b.withContent(
        data: RawJson.encode({'text': 'twin'}),
        dataVersion: 1,
        snapshotText: 'twin',
        newRev: b.rev!,
        device: 'PC',
        at: before,
      );
      final of = page([a.withConflicts([record(b), record(twin)])]);
      final x = placed(b).withContent(
        data: RawJson.encode({'text': 'X'}),
        dataVersion: 1,
        snapshotText: 'X',
        newRev: 'rev-X',
        device: 'PC',
        at: after,
      );
      expect(need(of, page([a, x])).$2, isTrue);
      expect(records(need(of, page([a, x]), strict: true).$1), [b.toRaw(), twin.toRaw()]);
      expect(need(copy, page([a, x])).$2, isFalse, reason: 'B alone has that revision');
    });

    test('R-3: A deleted with B in X: the saved mark settles A and still owes B', () {
      final mark = ConsumedCopy('g', copy, 0, merged, merged)..noteEdits(copy, page([placed(b)]));
      final read = ConsumedCopy('g', copy, 0, merged, merged)..takeOwn(mark.record);
      expect(need(copy, page([placed(b)]), mark: read).$1, isNull);
      final (n, unsure) = need(copy, page([other]), mark: read);
      expect(n?.snapshotText, 'B');
      expect(records(n), isEmpty);
      expect(unsure, isFalse);
    });

    test('R-3: then X deleted after the restart: nothing is owed, also once the entry is read again', () {
      final mark = ConsumedCopy('g', copy, 0, merged, merged)..noteEdits(copy, page([placed(b)]));
      final read = ConsumedCopy('g', copy, 0, merged, merged)..takeOwn(mark.record);
      read.noteEdits(page([other, placed(b)]), page([other]));
      expect(need(copy, page([other]), mark: read), (null, false));
      final again = ConsumedCopy('g', copy, 0, merged, merged)..takeOwn(read.record);
      expect(need(copy, page([other]), mark: again), (null, false));
    });

    test('R-3: A shows another version, the copy\'s is in X, edited twice; A deleted: A is not asked for', () {
      final of = page([a]);
      final shown = box('a', 'test.plain', 'A in the original');
      final x = box('x', 'test.plain', 'X 2', at: after);
      final mark = ConsumedCopy('g', of, 0, merged, merged)
        ..noteEdits(page([shown.withConflicts([record(a)])]), page([shown, x]))
        ..noteEdits(page([shown, x]), page([x]));
      final read = ConsumedCopy('g', of, 0, merged, merged)..takeOwn(mark.record);
      expect(need(of, page([x]), mark: read), (null, true));
      expect(need(of, page([shown, other]), mark: read).$1?.snapshotText, 'A', reason: 'X is gone: it is owed');
    });

    test('R-3: A back on the page the user changes is no longer deleted', () {
      final mark = ConsumedCopy('g', copy, 0, merged, merged)..noteEdits(copy, page([placed(b)]));
      final read = ConsumedCopy('g', copy, 0, merged, merged)..takeOwn(mark.record);
      read.noteEdits(page([a, placed(b)]), page([a, placed(b), other]));
      expect(need(copy, page([other, placed(b)]), mark: read).$1?.snapshotText, 'A');
    });

    group('R-4: a box the copy brought in whole', () {
      final note = box('n', 'test.note', 'N');
      for (final type in ['test.drawing', 'test.note']) {
        final d = box('d', type, 'D');
        final of = page([note, d]);
        final x = box('x', 'test.note', 'X', at: after);
        test('$type, missing: an unrelated test.note deleted, edited or there says nothing about it', () {
          final mark = ConsumedCopy('g', of, 0, merged, merged)
            ..takeOwn(RecoveryConsumed(copyTime: 0))
            ..noteEdits(page([note, d, x]), page([note, d]));
          final again = ConsumedCopy('g', of, 0, merged, merged)..takeOwn(mark.record);
          final older = ConsumedCopy('g', of, 0, merged, merged)..takeOwn(RecoveryConsumed(copyTime: 0, deleted: {'x'}));
          for (final m in [mark, again, older]) {
            final (n, unsure) = need(of, page([note]), id: 'd', mark: m);
            expect(n?.snapshotText, 'D');
            expect(unsure, isFalse);
          }
          expect(need(of, page([note, x]), id: 'd').$1?.snapshotText, 'D');
          expect(mark.record.deleted, isEmpty, reason: 'nothing was missing when X was deleted');
        });
      }
    });

    test('R-4: a box deleted while B is on A says nothing about B', () {
      final x = box('x', 'test.plain', 'X', at: after);
      final mark = ConsumedCopy('g', copy, 0, merged, merged)
        ..takeOwn(RecoveryConsumed(copyTime: 0))
        ..noteEdits(page([copy.node('a')!, x]), page([copy.node('a')!]));
      final again = ConsumedCopy('g', copy, 0, merged, merged)..takeOwn(mark.record);
      for (final m in [mark, again]) {
        final (n, unsure) = need(copy, page([a]), mark: m);
        expect(records(n), [b.toRaw()]);
        expect(unsure, isFalse);
      }
    });

    // The limit: of a box deleted while B was missing only the id is known.
    test('R-4: a box of B\'s type deleted while B is missing may have held it: unsure', () {
      final x = box('x', 'test.plain', 'X', at: after), z = box('z', 'test.other', 'Z', at: after);
      ConsumedCopy without(BoxRecord gone) => ConsumedCopy('g', copy, 0, merged, merged)
        ..takeOwn(RecoveryConsumed(copyTime: 0))
        ..noteEdits(page([a, gone]), page([a]));
      expect(need(copy, page([a]), mark: without(x)).$2, isTrue);
      expect(need(copy, page([a]), mark: without(z)).$2, isFalse);
    });
  });
}
