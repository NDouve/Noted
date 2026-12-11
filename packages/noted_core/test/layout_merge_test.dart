// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/layout_support.dart';
import 'support/page_gen.dart';

CodecRegistry _codecs() => CodecRegistry()..register(const PlainCodec());

PageMerge _merge(NotedPage base, NotedPage mine, NotedPage theirs) =>
    mergePage(base, mine, theirs, _codecs(), theirsTime: 1000);

BoxRecord _at(BoxRecord b, Bounds bounds) => b.withBounds(bounds);

BoxRecord _box(NotedPage p, String id) => p.node(id)! as BoxRecord;

BoxRecord _pin(BoxRecord b, {String rev = 'pin-rev'}) =>
    b.withLayoutChange(b.layout!.withPinned(true).toRaw(), newRev: rev);

BoxRecord _hold(BoxRecord b, Bounds at, {String rev = 'hold-rev'}) =>
    b.withLayoutChange(null, newRev: rev).withBounds(at);

void main() {
  final a = layoutBox('a', 'a', y: 0, height: 80);
  final z = layoutBox('z', 'z', y: 104, height: 80);
  final base = managedPage([a, z]);

  group('three-way merge of layout', () {
    test('a drag on theirs against a reflow on mine gives held, their geometry, no mismatch', () {
      final dragged = _hold(z, const Bounds(40, 600, 300, 80));
      final reflowed = managedPage([a, _at(z, const Bounds(0, 200, 760, 80))]);
      final r = _merge(base, reflowed, managedPage([a, dragged])).page;
      final m = _box(r, 'z');
      expect(m.rawLayout, isNull);
      expect(m.bounds, const Bounds(40, 600, 300, 80));
      expect(reflowManaged(r).node('z')!.toRaw(), m.toRaw());
    });

    test('a steward area move on theirs against growth on mine', () {
      final moved = z.withLayoutChange(z.layout!.withArea(LayoutArea.side).toRaw(), newRev: 'mv')
          .withBounds(Bounds(784, 104, 368, 80));
      final grown = managedPage([a, _at(z, const Bounds(0, 104, 760, 200))]);
      final r = _merge(base, grown, managedPage([a, moved])).page;
      final m = _box(r, 'z');
      expect(m.layout!.area, LayoutArea.side);
      expect(m.bounds.x, 784);
      expect(m.bounds.width, 368);
      expect(m.bounds.height, 200); // the growth
      expect(layoutMismatch(m, m.layout!), isFalse);
    });

    test('a pin against a reflow keeps the pin and its position', () {
      final pinned = _pin(_at(z, const Bounds(0, 104, 760, 80)));
      final reflowed = managedPage([a, _at(z, const Bounds(0, 300, 760, 80))]);
      final r = _merge(base, reflowed, managedPage([a, pinned])).page;
      final m = _box(r, 'z');
      expect(m.layout!.pinned, isTrue);
      expect(m.bounds.y, 104);
      // the other way round: mine pinned, theirs reflowed
      final r2 = _merge(base, managedPage([a, pinned]), reflowed).page;
      expect(_box(r2, 'z').layout!.pinned, isTrue);
      expect(_box(r2, 'z').bounds.y, 104);
    });

    test('both changed: a hold beats a pin beats mine', () {
      final pinned = _pin(z);
      final held = _hold(z, const Bounds(10, 10, 100, 50), rev: 'h');
      final other = z.withLayoutChange(z.layout!.withOrder('q').toRaw(), newRev: 'o');
      expect(_box(_merge(base, managedPage([a, pinned]), managedPage([a, held])).page, 'z').rawLayout, isNull);
      expect(_box(_merge(base, managedPage([a, held]), managedPage([a, pinned])).page, 'z').rawLayout, isNull);
      for (final (m, t) in [(pinned, held), (held, pinned), (other, pinned)]) {
        expect(_merge(base, managedPage([a, m]), managedPage([a, t])).conflictedIds, isEmpty, reason: 'layout-only changes conflict on nothing');
      }
      expect(_box(_merge(base, managedPage([a, other]), managedPage([a, pinned])).page, 'z').layout!.pinned, isTrue);
      expect(_box(_merge(base, managedPage([a, other]), managedPage([a, _at(z.withLayoutChange(z.layout!.withOrder('r').toRaw(), newRev: 'p'), z.bounds)])).page, 'z').layout!.order, 'q');
    });

    test('an old build\'s horizontal drag against a reflow trips the mismatch rule', () {
      // The old build moves x only and keeps layout and rev.
      final old = _at(z, const Bounds(50, 104, 760, 80));
      final reflowed = managedPage([a, _at(z, const Bounds(0, 200, 760, 80))]);
      final r = _merge(base, reflowed, managedPage([a, old])).page;
      final m = _box(r, 'z');
      expect(m.bounds.x, 50);
      expect(m.bounds.y, 200);
      expect(layoutMismatch(m, m.layout!), isTrue);
      final settled = reflowManaged(r);
      expect(_box(settled, 'z').rawLayout, isNull);
      expect(_box(settled, 'z').bounds.x, 50);
    });

    test('a y-only reflow on one side against a delete on the other stays deleted', () {
      final reflowed = managedPage([a, _at(z, const Bounds(0, 400, 760, 80))]);
      final deleted = managedPage([a]);
      final r = _merge(base, reflowed, deleted);
      expect(r.page.node('z'), isNull);
      expect(r.conflictedIds, isEmpty);
      final r2 = _merge(base, deleted, reflowed);
      expect(r2.page.node('z'), isNull);
      // a real edit still wins over a delete
      final edited = managedPage([a, z.withBounds(const Bounds(0, 104, 760, 90))]);
      expect(_merge(base, edited, deleted).page.node('z'), isNotNull);
    });

    test('layout equal on both sides: x/width and y merge apart', () {
      final mineY = managedPage([a, _at(z, const Bounds(0, 200, 760, 80))]);
      final theirsX = managedPage([a, _at(z, const Bounds(30, 104, 700, 80))]);
      final m = _box(_merge(base, mineY, theirsX).page, 'z');
      expect(m.bounds, const Bounds(30, 200, 700, 80));
    });
  });

  group('two new builds', () {
    test('a layout-only rev on both sides is no content conflict, even without a merging codec', () {
      final pinned = _pin(z, rev: 'rev-mine');
      final moved = z.withLayoutChange(z.layout!.withArea(LayoutArea.side).toRaw(), newRev: 'rev-theirs');
      for (final (mine, theirs) in [(pinned, moved), (moved, pinned)]) {
        final r = _merge(base, managedPage([a, mine]), managedPage([a, theirs]));
        expect(r.conflictedIds, isEmpty);
        final m = _box(r.page, 'z');
        expect(m.conflicts, isEmpty);
        expect(m.layout!.pinned, isTrue);
      }
    });
  });

  group('layout-only rev against a content edit', () {
    test('takes the edit with no conflict, whichever side it is on, without a merging codec', () {
      final pinned = _pin(z, rev: 'rev-mine');
      final edited = z.withContent(
        data: RawJson.encode('edited'),
        dataVersion: 1,
        snapshotText: 'edited',
        newRev: 'rev-edit',
      );
      for (final (mine, theirs) in [(pinned, edited), (edited, pinned)]) {
        final r = _merge(base, managedPage([a, mine]), managedPage([a, theirs]));
        expect(r.conflictedIds, isEmpty);
        final m = _box(r.page, 'z');
        expect(m.conflicts, isEmpty);
        expect(m.data, edited.data, reason: 'the edit is kept');
        expect(m.layout!.pinned, isTrue, reason: 'and so is the pin');
        expect(m.rev, isNot(anyOf(pinned.rev, edited.rev)), reason: 'a fresh rev carries the pin');
        expect(m.baseRev, edited.rev);
        // An older build takes a record only when the rev or the content changed.
        for (final side in [pinned, edited]) {
          expect(m.rev != side.rev || !sameBoxContent(m, side), isTrue, reason: 'it sees a change from either side');
        }
      }
    });
  });

  group('sealed layout box', () {
    test('theirs changes the area or pin, mine untouched: theirs\' layout is taken, the rev stays the seal\'s, not conflicted', () {
      final sealed = z.withSeal(BoxSeal(rev: z.rev, at: 5, by: 'steward'));
      final area = sealed
          .withLayoutChange(sealed.layout!.withArea(LayoutArea.side).toRaw(), newRev: 'x1')
          .withBounds(const Bounds(784, 0, 368, 80));
      final pin = sealed.withLayoutChange(sealed.layout!.withPinned(true).toRaw(), newRev: 'x2');
      for (final (theirs, check) in [
        (area, (BoxRecord b) => b.layout!.area == LayoutArea.side),
        (pin, (BoxRecord b) => b.layout!.pinned),
      ]) {
        for (final flip in [false, true]) {
          final (m, t) = flip ? (theirs, sealed) : (sealed, theirs);
          final r = _merge(managedPage([a, sealed]), managedPage([a, m]), managedPage([a, t]));
          final out = _box(r.page, 'z');
          expect(r.conflictedIds, isEmpty);
          expect(out.rev, sealed.seal!.rev);
          expect(out.isCertifiedSeal, isTrue);
          expect(check(out), isTrue, reason: 'the changed layout is taken (flip: $flip)');
        }
      }
    });
  });

  group('estimated marker', () {
    test('survives a merge against a reflow (y only) and against an older build\'s untouched copy', () {
      final marked = z.withRawLayout(BoxLayout(area: LayoutArea.main, order: z.layout!.order).withEstimated(true).toRaw());
      final moved = marked.withBounds(Bounds(marked.bounds.x, marked.bounds.y + 80, marked.bounds.width, marked.bounds.height));
      for (final (m, t) in [(marked, moved), (moved, marked)]) {
        final r = _merge(managedPage([a, marked]), managedPage([a, m]), managedPage([a, t]));
        expect(_box(r.page, 'z').layout!.estimated, isTrue);
        expect(r.conflictedIds, isEmpty);
      }
    });

    test('a marker removal on one side against an area change on the other keeps the area change and no marker', () {
      final marked = z.withRawLayout(BoxLayout(area: LayoutArea.main, order: z.layout!.order).withEstimated(true).toRaw());
      final measured = marked.withLayoutChange(marked.layout!.withEstimated(false).toRaw(), newRev: 'measured');
      final moved = marked
          .withLayoutChange(marked.layout!.withArea(LayoutArea.side).toRaw(), newRev: 'moved')
          .withBounds(const Bounds(784, 0, 368, 80));
      for (final (m, t) in [(measured, moved), (moved, measured)]) {
        final r = _merge(managedPage([a, marked]), managedPage([a, m]), managedPage([a, t]));
        final out = _box(r.page, 'z');
        expect(out.layout!.area, LayoutArea.side, reason: 'the area change wins');
        expect(out.layout!.estimated, isFalse, reason: 'the marker stays removed');
        expect(out.bounds.x, 784);
        expect(out.rev, isNot(anyOf('measured', 'moved')), reason: 'a layout neither side had gets a fresh rev (B1)');
      }
    });

    test('a measurement that removed the marker (fresh rev) beats an untouched side', () {
      final marked = z.withRawLayout(BoxLayout(area: LayoutArea.main, order: z.layout!.order).withEstimated(true).toRaw());
      final measured = marked.withLayoutChange(marked.layout!.withEstimated(false).toRaw(), newRev: 'measured');
      final r = _merge(managedPage([a, marked]), managedPage([a, marked]), managedPage([a, measured]));
      expect(_box(r.page, 'z').layout!.estimated, isFalse);
      expect(_box(r.page, 'z').rev, 'measured');
    });
  });

  group('older build (B1)', () {
    test('a pin made on the new side keeps against an untouched old side', () {
      final pinned = _pin(z);
      final r = _merge(base, base, managedPage([a, pinned])).page;
      expect(_box(r, 'z').layout!.pinned, isTrue);
      expect(_box(r, 'z').rev, 'pin-rev');
    });

    test('a hold by drag made on the new side keeps against an untouched old side', () {
      final held = _hold(z, const Bounds(5, 500, 200, 80));
      final r = _merge(base, base, managedPage([a, held])).page;
      expect(_box(r, 'z').rawLayout, isNull);
      expect(_box(r, 'z').bounds, const Bounds(5, 500, 200, 80));
    });

    test('an old-side content edit against a new layout change keeps both, never a loss', () {
      final pinned = _pin(z);
      final edited = commitBox(z, const PlainCodec(), 'edited');
      final r = _merge(base, managedPage([a, edited]), managedPage([a, pinned]));
      final m = _box(r.page, 'z');
      expect(r.conflictedIds, isEmpty, reason: 'the pin changed no content, so the edit is not in conflict');
      expect(m.data!.decode(), 'edited');
      expect(m.layout!.pinned, isTrue); // the layout change is kept too
    });
  });

  group('conflict copy (no base)', () {
    final top = managedPage([a, z]);

    PageMerge mergeCopy(NotedPage original, NotedPage copy) =>
        mergeConflictCopy(original, copy, _codecs(), copyTime: 5, topOfChain: true);

    test('a copy carrying only a hold at the same rev: the hold is in the result', () {
      final heldCopy = managedPage([a, z.withRawLayout(null).withBounds(const Bounds(10, 500, 200, 80))]);
      final r = mergeCopy(top, heldCopy);
      expect(_box(r.page, 'z').rawLayout, isNull);
      expect(_box(r.page, 'z').bounds, const Bounds(10, 500, 200, 80));
      expect(r.conflictedIds, isEmpty);
      expect(verifyConflictCopyMerge(r.page, top, heldCopy, topOfChain: true), isNull);
      expect(reflowManaged(r.page).node('z')!.toRaw(), r.page.node('z')!.toRaw());
    });

    test('a copy carrying only a pin keeps the pin', () {
      final pinCopy = managedPage([a, z.withRawLayout(z.layout!.withPinned(true).toRaw()).withBounds(const Bounds(0, 500, 760, 80))]);
      final r = mergeCopy(top, pinCopy);
      expect(_box(r.page, 'z').layout!.pinned, isTrue);
      expect(_box(r.page, 'z').bounds.y, 500);
      expect(verifyConflictCopyMerge(r.page, top, pinCopy, topOfChain: true), isNull);
    });

    test('the original\'s hold beats a copy\'s layout; else the original', () {
      final heldOrig = managedPage([a, z.withRawLayout(null).withBounds(const Bounds(10, 500, 200, 80))]);
      final r = mergeCopy(heldOrig, top);
      expect(_box(r.page, 'z').rawLayout, isNull);
      final o2 = managedPage([a, z.withRawLayout(z.layout!.withOrder('q').toRaw())]);
      expect(_box(mergeCopy(o2, top).page, 'z').layout!.order, 'q');
    });

    test('a malformed layout reads as held in the merge and in the check', () {
      final malformed = RawJson.trusted('{"col":9,"span":9,"order":"a"}');
      final badCopy = managedPage([a, z.withRawLayout(malformed)]);
      final r = mergeCopy(top, badCopy);
      expect(_box(r.page, 'z').rawLayout, malformed, reason: 'kept as written');
      expect(verifyConflictCopyMerge(r.page, top, badCopy, topOfChain: true), isNull);
    });

    test('a result that would lose the hold keeps the copy (N5)', () {
      final heldCopy = managedPage([a, z.withRawLayout(null).withBounds(const Bounds(10, 500, 200, 80))]);
      // The disk page lost the hold: the layout is back on z.
      expect(verifyConflictCopyMerge(top, top, heldCopy, topOfChain: true), isNotNull);
    });
  });

  group('recovery replay', () {
    test('recordLostEdits takes mine\'s layout with its bounds (N2)', () {
      final mineHeld = managedPage([a, _hold(z, const Bounds(10, 500, 200, 80))]);
      // The file replaced right after landing: it holds z as in the base.
      final r = recordLostEdits(base, mineHeld, mineHeld, base, at: 9);
      final m = _box(r.page, 'z');
      expect(m.rawLayout, isNull);
      expect(m.bounds, const Bounds(10, 500, 200, 80));
    });

    test('a y-only reflow of mine is no lost edit (N1)', () {
      final reflowed = managedPage([a, _at(z, const Bounds(0, 300, 760, 80))]);
      final gone = managedPage([a]);
      final r = recordLostEdits(base, reflowed, reflowed, gone, at: 9);
      expect(r.page.node('z'), isNull);
    });

    test('settledInFile takes mine\'s layout with its bounds (N2)', () {
      final held = _hold(z, const Bounds(10, 500, 200, 80));
      final mine = managedPage([a, held]);
      // theirs records mine's version as a conflict on z
      final theirs = managedPage([
        a,
        _box(base, 'z').withConflict(BoxConflict.other(node: held.toRaw(), at: 3)),
      ]);
      final r = settledInFile(base, mine, theirs);
      final m = _box(r, 'z');
      expect(m.rawLayout, isNull);
      expect(m.bounds, const Bounds(10, 500, 200, 80));
    });
  });

  group('undo', () {
    PageChange layoutStep(BoxRecord b) =>
        PageChange.layout('z', layoutBefore: b.rawLayout, revBefore: b.rev, baseRevBefore: b.baseRev);

    test('a pin\'s undo after a reflow restores the layout, mints a rev and doesn\'t fail (N4, 4.2)', () {
      final history = PageHistory();
      history.record(layoutStep(z));
      var p = managedPage([a, _pin(z)]);
      p = reflowManaged(p.replaceNode(_at(_box(p, 'z'), const Bounds(0, 640, 760, 80))));
      final step = history.undo(p, _codecs());
      expect(step.page, isNotNull);
      final m = _box(step.page!, 'z');
      expect(m.rawLayout, z.rawLayout);
      expect(m.rev, isNot(z.rev), reason: 'undo never restores a recorded rev');
      expect(m.rev, isNot(_pin(z).rev));
      expect(m.baseRev, _pin(z).rev);
      expect(history.canRedo, isTrue);
      final redone = history.redo(step.page!, _codecs());
      expect(_box(redone.page!, 'z').layout!.pinned, isTrue);
    });

    test('undo of a layout step leaves a box sealed since as it is, and drops the step', () {
      final history = PageHistory();
      history.record(layoutStep(z));
      final sealed = _pin(z).withSeal(BoxSeal(rev: _pin(z).rev!, at: 5, by: 'steward'));
      final p = managedPage([a, sealed]);
      final step = history.undo(p, _codecs());
      expect(step.page, isNull);
      expect(history.canUndo, isFalse);
      expect(history.canRedo, isFalse);
    });

    test('delete, undo, redo give the same nodes after each reflow and reload', () {
      final history = PageHistory();
      NotedPage reload(NotedPage p) => readPage(writePage(p));
      var p = reflowManaged(managedPage([layoutBox('a', 'a', height: 80), layoutBox('z', 'b', height: 80)]));
      p = reload(p);
      history.record(PageChange.removed(p.node('z')!, 1));
      final after = reflowManaged(p.removeNode('z'));
      expect(reload(after).nodes.map((n) => n.toRaw().text), after.nodes.map((n) => n.toRaw().text));
      final undone = reflowManaged(history.undo(after, _codecs()).page!);
      expect(reload(undone).nodes.map((n) => n.toRaw().text), undone.nodes.map((n) => n.toRaw().text));
      expect(boundsOf(undone, 'z').y, 104);
      final redone = reflowManaged(history.redo(undone, _codecs()).page!);
      expect(redone.node('z'), isNull);
      expect(reload(redone).nodes.map((n) => n.toRaw().text), redone.nodes.map((n) => n.toRaw().text));
    });

    test('the page layout setting is one undo step', () {
      final history = PageHistory();
      final free = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
      history.record(PageChange.pageLayout(free.meta.rawLayoutMode));
      final on = free.withMeta(free.meta.withManaged(true));
      final back = history.undo(on, _codecs()).page!;
      expect(back.meta.isManaged, isFalse);
      expect(back.meta.rawLayoutMode, isNull);
    });
  });
  group('copies', () {
    test('Place both gives the other version no layout: it starts held', () {
      final other = z.withLayoutChange(z.layout!.withOrder('q').toRaw(), newRev: 'other');
      final conflicted = _box(base, 'z').withConflict(BoxConflict.other(node: other.toRaw(), at: 1));
      final page = managedPage([a, conflicted]);
      final r = placeBoth(page, 'z');
      final added = r.nodes.whereType<BoxRecord>().singleWhere((b) => b.id != 'a' && b.id != 'z');
      expect(added.rawLayout, isNull);
      expect(_box(r, 'z').rawLayout, isNotNull);
    });

    test('a template copies the header setting and each box\'s layout', () {
      final t = NotedTemplate.forPage(name: 'n', page: base);
      final p = t.instantiatePage(order: 0);
      expect(p.meta.isManaged, isTrue);
      final copied = p.nodes.whereType<BoxRecord>().map((b) => b.rawLayout).toList();
      expect(copied, [a.rawLayout, z.rawLayout]);
    });
  });
}
