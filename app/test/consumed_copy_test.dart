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

  // Codex 2026-12-29 verification-4: a box is believed for what it is on the
  // page now, not for its id; and what else a mark knows after a restart.
  group('verification-4', () {
    final other = box('o', 'test.plain', 'O');
    final now = DateTime.now().millisecondsSinceEpoch;
    BoxRecord placed(BoxRecord v, [String id = 'x']) => BoxRecord.unsealedCopy(v, newId: id);
    // [x] with other content: revision [rev], made at [at].
    BoxRecord changed(BoxRecord x, String text, {String? rev, required int at}) => x.withContent(
      data: RawJson.encode({'text': text}),
      dataVersion: 1,
      snapshotText: text,
      newRev: rev ?? 'rev-$text',
      device: 'PC',
      at: at,
    );
    BoxConflict record(BoxRecord v) => BoxConflict.other(node: v.toRaw(), at: 1);

    // What is asked of [disk] for box [id]: strictly, and whether that is unsure.
    String asked(ConsumedCopy m, NotedPage disk, {NotedPage? of, String id = 'a'}) {
      var unsure = false;
      final from = (of ?? copy).node(id)!;
      final strict = m.required(from, disk, CodecRegistry(), strict: true, unsure: () => unsure = true) as BoxRecord?;
      final asks = strict == null ? 'nothing' : [strict.snapshotText, for (final k in strict.conflicts) k.node == null ? 'deleted' : (readNode(k.node!, fallbackId: '') as BoxRecord).snapshotText].join('+');
      m.required(from, disk, CodecRegistry(), unsure: () => unsure = true);
      return '$asks${unsure ? ', unsure' : ''}';
    }

    ConsumedCopy fresh() => ConsumedCopy('g', copy, 0, merged, merged);
    // B is in X, and the user made an unrelated change with X there.
    ConsumedCopy known(String when) {
      final x = placed(b);
      final here = fresh()..noteEdits(copy, page([a, x]));
      if (when == 'same session') return here..noteEdits(page([a, x]), page([a, x, other]));
      final m = fresh()..takeOwn(here.record);
      if (when == 'after a move') m.carryFrom(here);
      return m..noteEdits(page([a, x]), page([a, x, other]));
    }

    for (final when in ['same session', 'after a restart', 'after a move']) {
      group('R-1, $when: B is in X, a known box;', () {
        final x = placed(b);
        test('X as it was placed: nothing is asked', () {
          expect(asked(known(when), page([a, x])), 'A');
        });
        test('X gone, with other content or of another type: B is asked for', () {
          for (final to in [
            changed(x, 'outside', rev: x.rev, at: before),
            changed(changed(x, 'one', at: before), 'outside', at: before),
            box('x', 'test.other', 'outside', at: after),
          ]) {
            expect(asked(known(when), page([a, to])), 'A+B');
          }
          expect(asked(known(when), page([a])), 'A+B');
        });
        test('X replaced by what may be a later edit: unsure', () {
          for (final to in [
            changed(x, 'outside', rev: x.rev, at: after),
            changed(changed(x, 'one', at: after), 'outside', at: after),
            box('x', 'noted.encrypted', 'outside', at: after),
          ]) {
            expect(asked(known(when), page([a, to])), 'A+B, unsure');
          }
        });
        test('X edited once elsewhere: nothing is asked', () {
          expect(asked(known(when), page([a, changed(x, 'elsewhere', at: after)])), 'A');
        });
        test('X edited twice here: nothing is asked, until it is replaced', () {
          final one = changed(x, 'one', at: after), two = changed(one, 'two', at: after);
          final m = known(when)
            ..noteEdits(page([a, x]), page([a, one]))
            ..noteEdits(page([a, one]), page([a, two]));
          expect(asked(m, page([a, two])), 'A');
          expect(asked(m, page([a, changed(two, 'outside', rev: two.rev, at: before)])), 'A+B');
          expect(asked(m, page([a, changed(two, 'outside', at: after)])), 'A+B, unsure');
        });
        test('X replaced, then edited here: it holds B no more than before', () {
          final not = changed(changed(x, 'one', at: before), 'outside', at: before);
          final m = known(when)..noteEdits(page([a, not]), page([a, changed(not, 'here', at: now + 3600000)]));
          expect(asked(m, page([a, changed(not, 'here', at: now + 3600000)])), 'A+B');
          final maybe = changed(changed(x, 'one', at: after), 'outside', at: after);
          final k = known(when)..noteEdits(page([a, maybe]), page([a, changed(maybe, 'here', at: now + 3600000)]));
          expect(asked(k, page([a, changed(maybe, 'here', at: now + 3600000)])), 'A+B, unsure');
        });
        test('X replaced, then deleted here: that settles nothing', () {
          final not = box('x', 'test.other', 'outside', at: after);
          final m = known(when)..noteEdits(page([a, not]), page([a]));
          expect(asked(m, page([a])), 'A+B');
          expect(m.record.resolved, isEmpty);
          final maybe = changed(changed(x, 'one', at: after), 'outside', at: after);
          final k = known(when)..noteEdits(page([a, maybe]), page([a]));
          expect(asked(k, page([a])), 'A+B, unsure');
          expect(k.record.resolved, isEmpty);
          expect(asked(fresh()..takeOwn(k.record), page([a])), 'A+B, unsure');
        });
        test('X deleted here as it was placed: B is settled, until Undo', () {
          final m = known(when)..noteEdits(page([a, x]), page([a]));
          expect(asked(m, page([a])), 'A');
          expect(asked(fresh()..takeOwn(m.record), page([a])), 'A');
          m.noteEdits(page([a]), page([a, x]));
          expect(asked(m, page([a])), 'A+B');
        });
      });
    }

    test('R-1: between two saves X follows each change on the screen', () {
      final x = placed(b);
      final one = changed(x, 'one', at: after), two = changed(one, 'two', at: after), three = changed(two, 'three', at: after);
      final saved = page([a, x]);
      final m = known('after a restart')
        ..noteEdits(saved, page([a, one]), live: true)
        ..noteEdits(saved, page([a, two]), live: true)
        ..noteEdits(saved, page([a, three]), live: true);
      for (final on in [x, one, two, three]) {
        expect(asked(m, page([a, on])), 'A', reason: on.snapshotText);
      }
    });

    test('R-1: between two saves X is known as the file has it and as it is shown', () {
      final x = placed(b);
      final one = changed(x, 'one', at: after), two = changed(one, 'two', at: after), three = changed(two, 'three', at: after);
      final m = known('after a restart')
        ..noteEdits(page([a, x]), page([a, one]), live: true)
        ..noteEdits(page([a, one]), page([a, two]), live: true)
        ..noteEdits(page([a, two]), page([a, three]), live: true);
      expect(asked(m, page([a, two])), 'A');
      expect(asked(m, page([a, three])), 'A');
      final four = changed(three, 'four', at: after);
      m.noteEdits(page([a, three]), page([a, four]), live: true);
      expect(asked(m, page([a, three])), 'A');
      expect(asked(m, page([a, two])), 'A+B, unsure', reason: 'older than the one the file had last');
    });

    test('R-1: X as it was placed, back after it may have been edited: it holds B', () {
      final x = placed(b), y = box('y', 'test.plain', 'Y', at: after);
      final maybe = changed(changed(x, 'one', at: after), 'two', at: after);
      final m = fresh()
        ..takeOwn(RecoveryConsumed(copyTime: 0))
        ..noteEdits(page([a, maybe, y]), page([a, maybe, y, other]));
      expect(asked(m, page([a, maybe, y])), 'A+B, unsure');
      expect(asked(m, page([a, x, y])), 'A');
    });

    test('R-1: the page put back with B on A, X replaced, and Keep mine: B is settled', () {
      final not = box('x', 'test.other', 'outside', at: after);
      final m = known('same session')..noteEdits(page([copy.node('a')!, not]), page([a, not]));
      expect(asked(m, page([a, not])), 'A');
    });

    group('R-2: the deletion recorded on A', () {
      final deletion = BoxConflict.deleted(at: 5);
      final of = page([a.withConflicts([record(b), deletion])]);
      final left = a.withConflicts([deletion]);
      ConsumedCopy deletedA() => ConsumedCopy('g', of, 0, merged, merged)
        ..noteEdits(of, page([left, placed(b)]))
        ..noteEdits(page([left, placed(b)]), page([placed(b)]));
      ConsumedCopy read(ConsumedCopy m) => ConsumedCopy('g', of, 0, merged, merged)..takeOwn(m.record);

      test('goes with A while B is in X, also after a restart', () {
        for (final m in [deletedA(), read(deletedA())]) {
          expect(asked(m, page([placed(b)]), of: of), 'nothing');
          expect(asked(m, page([other]), of: of), 'B');
        }
      });

      test('is open again with A back', () {
        final m = deletedA()..noteEdits(page([placed(b)]), page([left, placed(b)]));
        final after = read(deletedA())..noteEdits(page([left, placed(b)]), page([left, placed(b), other]));
        for (final k in [m, read(m), after, read(after)]) {
          expect(asked(k, page([other, placed(b)]), of: of), 'A+deleted');
        }
      });

      test('recorded on a version settled before, goes too', () {
        final c = box('c', 'test.plain', 'C').withConflicts([deletion]);
        final deep = page([a.withConflicts([record(b), record(c)])]);
        final m = ConsumedCopy('g', deep, 0, merged, merged)
          ..noteEdits(deep, page([a.withConflicts([record(c)]), placed(b)]))
          ..noteEdits(page([a.withConflicts([record(c)]), placed(b)]), page([a, placed(b)]))
          ..noteEdits(page([a, placed(b)]), page([placed(b)]));
        final again = ConsumedCopy('g', deep, 0, merged, merged)..takeOwn(m.record);
        for (final k in [m, again]) {
          expect(asked(k, page([placed(b)]), of: deep), 'nothing');
          expect(asked(k, page([other]), of: deep), 'B');
        }
      });

      test('settled with Keep mine says nothing about A: A is asked for when it is missing', () {
        final m = ConsumedCopy('g', of, 0, merged, merged)
          ..noteEdits(of, page([left, placed(b)]))
          ..noteEdits(page([left, placed(b)]), page([a, placed(b)]));
        expect(asked(read(m), page([other, placed(b)]), of: of), 'A');
        final y = box('y', 'test.plain', 'Y', at: after);
        expect(asked(read(m), page([y, placed(b)]), of: of), 'A', reason: 'Y says nothing about it');
      });
    });

    group('R-3: X deleted before a restart, D records E', () {
      final d = box('d', 'test.drawing', 'D'), e = box('e', 'test.drawing', 'E');
      final of = page([a.withConflicts([record(b)]), d.withConflicts([record(e)])]);
      final asItWas = page([a, d.withConflicts([record(e)])]);
      final older = page([a.withConflicts([record(b)]), d]);
      ConsumedCopy read() => ConsumedCopy('g', of, 0, merged, merged)..takeOwn(RecoveryConsumed(copyTime: 0, deleted: {'x'}));

      test('E on the first page read: X did not hold it, then or later, also after a move', () {
        final checked = read();
        expect(asked(checked, asItWas, of: of, id: 'd'), 'D+E');
        final noted = read()..noteEdits(asItWas, page([a, d.withConflicts([record(e)]), other]));
        final inBox = read()..noteEdits(page([a, d, placed(e, 'y')]), page([a, d, placed(e, 'y'), other]));
        for (final m in [checked, noted]) {
          final moved = ConsumedCopy('h', of, 0, merged, merged)
            ..takeOwn(m.record)
            ..carryFrom(m);
          for (final k in [m, moved]) {
            expect(asked(k, older, of: of, id: 'd'), 'D+E');
            expect(asked(k, page([a, d]), of: of), 'A+B, unsure', reason: 'X may have held B');
          }
        }
        expect(asked(inBox, older, of: of, id: 'd'), 'D+E');
        final looked = read();
        expect(asked(looked, page([a, d, placed(e, 'y')]), of: of, id: 'd'), 'D');
        expect(asked(looked, older, of: of, id: 'd'), 'D+E');
      });

      test('B on the first page read, then in X, which was replaced and deleted here: X may have held it, also after a move', () {
        final x = placed(b);
        final maybe = changed(changed(x, 'one', at: after), 'outside', at: after);
        final m = read()
          ..noteEdits(older, page([a, d, x]))
          ..noteEdits(page([a, d, maybe]), page([a, d]));
        final moved = ConsumedCopy('h', of, 0, merged, merged)
          ..takeOwn(m.record)
          ..carryFrom(m);
        for (final k in [m, moved]) {
          expect(asked(k, page([a, d]), of: of), 'A+B, unsure');
        }
      });

      test('E gone before the first page read, or the entry read again: unsure', () {
        final m = read();
        expect(asked(m, older, of: of, id: 'd'), 'D+E, unsure');
        expect(asked(m, asItWas, of: of, id: 'd'), 'D+E');
        expect(asked(m, older, of: of, id: 'd'), 'D+E, unsure', reason: 'E may have come back from outside');
        final again = read();
        asked(again, asItWas, of: of, id: 'd');
        again.takeOwn(RecoveryConsumed(copyTime: 0, deleted: {'x'}));
        expect(asked(again, older, of: of, id: 'd'), 'D+E, unsure');
        again.takeOwn(RecoveryConsumed(copyTime: 0, deleted: {'x'}));
        asked(again, asItWas, of: of, id: 'd');
        expect(asked(again, older, of: of, id: 'd'), 'D+E', reason: 'read again, and looked at again');
      });
    });
  });
}
