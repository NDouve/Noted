// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/layout_support.dart';

void main() {
  group('grid', () {
    test('areas match the grid', () {
      expect(LayoutArea.full.width, 1152);
      expect(LayoutArea.main.width, 760);
      expect(LayoutArea.side.width, 368);
      expect(LayoutArea.side.x, 784);
      expect(LayoutArea.fromX(783), LayoutArea.main);
      expect(LayoutArea.fromX(784), LayoutArea.side);
    });
  });

  group('reflow', () {
    test('a freeform page is untouched', () {
      final p = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0))
          .insertNode(layoutBox('a', 'h', y: 500));
      expect(identical(reflowManaged(p), p), isTrue);
    });

    test('growth pushes later rows down; shrink and delete let them rise', () {
      var p = managedPage([
        layoutBox('a', 'a', height: 80),
        layoutBox('b', 'b', height: 80, y: 999),
        layoutBox('c', 'c', height: 40, y: 999),
      ]);
      p = reflowManaged(p);
      expect(boundsOf(p, 'a').y, 0);
      expect(boundsOf(p, 'b').y, 104);
      expect(boundsOf(p, 'c').y, 208);
      // a grows
      final a = p.node('a')! as BoxRecord;
      p = reflowManaged(p.replaceNode(a.withBounds(Bounds(0, 0, 760, 160))));
      expect(boundsOf(p, 'b').y, 184);
      expect(boundsOf(p, 'c').y, 288);
      // a shrinks
      p = reflowManaged(p.replaceNode((p.node('a')! as BoxRecord).withBounds(Bounds(0, 0, 760, 40))));
      expect(boundsOf(p, 'b').y, 64);
      // b deleted
      p = reflowManaged(p.removeNode('b'));
      expect(boundsOf(p, 'c').y, 64);
    });

    test('columns that do not overlap flow independently', () {
      final p = reflowManaged(
        managedPage([
          layoutBox('m', 'a', area: LayoutArea.main, height: 200),
          layoutBox('s', 'b', area: LayoutArea.side, height: 50),
          layoutBox('f', 'c', area: LayoutArea.full, height: 50),
        ]),
      );
      expect(boundsOf(p, 's').y, 0);
      expect(boundsOf(p, 'f').y, 224);
    });

    test('pinned and held boxes never move, even when they overlap', () {
      final pinned = layoutBox('p1', 'a', y: 300, pinned: true);
      final held = heldBox('h1', const Bounds(10, 310, 200, 50));
      final p0 = managedPage([pinned, held, layoutBox('m', 'b', height: 100)]);
      final p = reflowManaged(p0);
      expect(p.node('p1')!.toRaw(), pinned.toRaw());
      expect(p.node('h1')!.toRaw(), held.toRaw());
      expect(boundsOf(p, 'm').y, 0);
      final q = reflowManaged(managedPage([pinned, layoutBox('m', 'b', height: 100, y: 999)]));
      // m fits above the pinned box with its gap: 100 + 24 <= 300
      expect(boundsOf(q, 'm').y, 0);
    });

    test('a box that would hit an obstacle goes below it', () {
      final held = heldBox('h', const Bounds(0, 0, 400, 100));
      final p = reflowManaged(managedPage([held, layoutBox('m', 'a', height: 80)]));
      expect(boundsOf(p, 'm').y, 128);
    });

    test('ties in order fall back to the id', () {
      final p = reflowManaged(
        managedPage([layoutBox('b', 'k', height: 40), layoutBox('a', 'k', height: 40)]),
      );
      expect(boundsOf(p, 'a').y, 0);
      expect(boundsOf(p, 'b').y, 64);
    });

    test('x and width follow the columns', () {
      final b = plainBox('a', at: const Bounds(5, 5, 100, 40))
          .withRawLayout(BoxLayout(area: LayoutArea.side, order: 'a').toRaw());
      // 5 px off: mismatch drops the layout (held), see below
      final p = reflowManaged(managedPage([b]));
      expect((p.node('a')! as BoxRecord).layout, isNull);
    });

    test('mismatch drops the whole layout, unknown keys included, under a new rev', () {
      const raw = RawJson.trusted('{"col":0,"span":8,"order":"a","future":1}');
      final b = plainBox('a', at: const Bounds(40, 0, 760, 40), rev: 'r1').withRawLayout(raw);
      final p = reflowManaged(managedPage([b]));
      final r = p.node('a')! as BoxRecord;
      expect(r.rawLayout, isNull);
      expect(r.rev, isNot('r1'));
      expect(r.baseRev, 'r1');
      expect(r.bounds, const Bounds(40, 0, 760, 40));
      // within 1 px is no mismatch
      final ok = plainBox('a', at: const Bounds(1, 0, 761, 40)).withRawLayout(raw);
      final q = reflowManaged(managedPage([ok]));
      expect((q.node('a')! as BoxRecord).rawLayout, isNotNull);
      expect(boundsOf(q, 'a').x, 0);
    });

    test('reflow mints no revision', () {
      final p = managedPage([layoutBox('a', 'a'), layoutBox('b', 'b', y: 500)]);
      final r = reflowManaged(p);
      expect((r.node('b')! as BoxRecord).rev, 'r-b');
      expect((r.node('b')! as BoxRecord).baseRev, isNull);
    });
  });

  group('who moves (B5)', () {
    test('malformed layout reads as held and is kept byte for byte', () {
      for (final bad in [
        '"x"',
        '{"col":9,"span":4,"order":"a"}',
        '{"col":0,"span":13,"order":"a"}',
        '{"col":0,"span":2,"order":"A!"}',
        '{"col":0,"span":2}',
      ]) {
        final b = plainBox('m', at: const Bounds(0, 200, 100, 40)).withRawLayout(RawJson.trusted(bad));
        expect(b.layout, isNull, reason: bad);
        final p = managedPage([layoutBox('a', 'a', height: 400), b]);
        final r = reflowManaged(p);
        expect(r.node('m')!.toRaw(), b.toRaw(), reason: bad);
        expect((r.node('m')! as BoxRecord).rawLayout!.text, bad);
      }
    });

    test('a malformed layout survives a reflow, a save and a reload byte for byte', () {
      const bad = '{"col":9,"span":9,"order":"a","future":true}';
      final b = plainBox('m', at: const Bounds(3, 200, 100, 40)).withRawLayout(const RawJson.trusted(bad));
      final p = reflowManaged(managedPage([layoutBox('a', 'a', height: 400), b]));
      final back = readPage(writePage(p));
      expect(back.node('m')!.toRaw(), b.toRaw());
      expect((back.node('m')! as BoxRecord).rawLayout!.text, bad);
      expect(identical(reflowManaged(back), back), isTrue);
    });

    test('a box whose module is off (not file-disallowed) is moved only in y; its data is unchanged', () {
      // The core knows no modules: any type reflows by its bytes alone.
      final a = layoutBox('a', 'a', height: 200, data: 'one');
      final z = layoutBox('z', 'z', y: 0, height: 50, data: 'two');
      final r = reflowManaged(managedPage([a, z]));
      final moved = r.node('z')! as BoxRecord;
      expect(moved.bounds.y, 224);
      expect(moved.data, z.data);
      expect(moved.rev, z.rev);
      expect(moved.snapshotText, z.snapshotText);
      expect(moved.fields.remove('y').toRaw(), z.fields.remove('y').toRaw());
    });
  });

  group('who moves (B5)', () {
    NotedPage withTypes(NotedPage p, String type, bool allowed) =>
        p.withMeta(p.meta.withBoxType(type, allowed));
    Set<String> off(NotedPage p, {Binder? binder, List<PageMeta> parents = const []}) =>
        fileDisallowedBoxTypes([p.meta, ...parents], binder: binder);

    test('a box of a type the page disallows is never moved; later boxes flow below it', () {
      final a = layoutBox('a', 'a', height: 80);
      final z = layoutBox('z', 'm', y: 200, height: 50, data: 'keep', typeId: 'test.off');
      final c = layoutBox('c', 'z', height: 40);
      final p = withTypes(managedPage([a, z, c]), 'test.off', false);
      final r = reflowManaged(p, fileDisallowed: off(p));
      expect(r.node('z')!.toRaw(), z.toRaw(), reason: 'bytes unchanged');
      expect(boundsOf(r, 'z').y, 200);
      expect(boundsOf(r, 'c').y, 280, reason: 'its turn: below z (200 + 50 + 24)');
      // Without the set it moves (the old behaviour this fails against).
      expect(boundsOf(reflowManaged(p), 'z').y, isNot(200));
    });

    test('a type disallowed only by a parent page or the binder is held too', () {
      final z = layoutBox('z', 'm', y: 200, height: 50, typeId: 'test.off');
      final base = managedPage([layoutBox('a', 'a'), z]);
      final parent = PageMeta.create(id: 'par', title: 'P', order: 0).withBoxType('test.off', false);
      expect(boundsOf(reflowManaged(base, fileDisallowed: off(base, parents: [parent])), 'z').y, 200);
      final binder = Binder.create(title: 'B', color: '#fff').withBoxType('test.off', false);
      expect(boundsOf(reflowManaged(base, fileDisallowed: off(base, binder: binder)), 'z').y, 200);
    });

    test('the note type is never in the set, and a choice of true is not', () {
      final p = withTypes(withTypes(managedPage([]), 'noted.note', false), 'x.y', true);
      expect(off(p), isEmpty);
    });

    test('a disallowed box with a mismatched x keeps its bytes (no mismatch drop)', () {
      final z = layoutBox('z', 'a', y: 100, typeId: 'test.off').withBounds(const Bounds(300, 100, 760, 80));
      final p = withTypes(managedPage([z]), 'test.off', false);
      final r = reflowManaged(p, fileDisallowed: off(p));
      expect(r.node('z')!.toRaw(), z.toRaw());
    });

    test('a pinned or held disallowed box is an obstacle as before', () {
      final z = layoutBox('z', 'a', y: 0, height: 60, pinned: true, typeId: 'test.off');
      final b = layoutBox('b', 'b');
      final p = withTypes(managedPage([z, b]), 'test.off', false);
      expect(boundsOf(reflowManaged(p, fileDisallowed: {'test.off'}), 'z').y, 0);
    });

    test('two devices whose sets disagree converge in one or two writes, from either start', () {
      // z is stale at y 104 while a is 200 tall: the two views disagree on
      // who has to move.
      final start = managedPage([
        layoutBox('a', 'a', height: 200),
        layoutBox('z', 'm', y: 104, height: 50, typeId: 'test.off'),
        layoutBox('c', 'z', y: 300, height: 40),
      ]);
      const held = {'test.off'};
      NotedPage view(NotedPage p, bool device2) => reflowManaged(p, fileDisallowed: device2 ? held : const {});
      for (final first in [true, false]) {
        var cur = start;
        var writes = 0;
        // Devices alternate on the latest page until neither writes.
        var d2 = first;
        var quiet = 0;
        for (var i = 0; i < 12 && quiet < 2; i++, d2 = !d2) {
          final next = view(cur, d2);
          if (writePage(next) != writePage(cur)) {
            cur = next;
            writes++;
            quiet = 0;
          } else {
            quiet++;
          }
        }
        expect(writes, inInclusiveRange(1, 2), reason: 'first: ${first ? 'device 2' : 'device 1'}');
        expect(writePage(view(cur, true)), writePage(cur), reason: 'fixed under the disallowing set');
        expect(writePage(view(cur, false)), writePage(cur), reason: 'fixed under the allowing set');
      }
    });
  });

  group('estimated height marker (4.2)', () {
    test('placeManagedNew marks an estimate, and the marker is kept by every layout edit and a reload', () {
      final p = managedPage([layoutBox('a', 'a')]);
      final placed = placeManagedNew(p, area: LayoutArea.main, height: 300, estimated: true);
      expect(placed.layout.estimated, isTrue);
      expect(placed.layout.toRaw().text, contains('"estimated":true'));
      expect(placeManagedNew(p, area: LayoutArea.main, height: 300).layout.estimated, isFalse);
      final box = plainBox('n', at: placed.bounds).withRawLayout(placed.layout.toRaw());
      final back = readPage(writePage(p.insertNode(box))).node('n')! as BoxRecord;
      expect(back.toRaw(), box.toRaw());
      expect(back.layout!.estimated, isTrue);
      expect(back.layout!.withArea(LayoutArea.side).withPinned(true).withOrder('zz').estimated, isTrue);
      expect(back.layout!.withEstimated(false).toRaw().text, isNot(contains('estimated')));
    });

    test('the reflow keeps a marked box\'s layout bytes', () {
      final marked = layoutBox('m', 'm', height: 300)
          .withRawLayout(BoxLayout(area: LayoutArea.main, order: 'm').withEstimated(true).toRaw());
      final r = reflowManaged(managedPage([layoutBox('a', 'a', height: 80), marked]));
      expect((r.node('m')! as BoxRecord).rawLayout, marked.rawLayout);
    });
  });

  group('sealed boxes', () {
    test('a layout change on a sealed box keeps its rev, so it stays the certified record', () {
      final b = layoutBox('a', 'a');
      final sealed = b.withSeal(BoxSeal(rev: b.rev, at: 5, by: 'steward'));
      expect(sealed.isCertifiedSeal, isTrue);
      final pinned = sealed.withLayoutChange(sealed.layout!.withPinned(true).toRaw(), newRev: 'fresh');
      expect(pinned.layout!.pinned, isTrue);
      expect(pinned.rev, sealed.rev);
      expect(pinned.isCertifiedSeal, isTrue);
      expect(pinned.changedAfterSealing, isFalse);
      // The same change on an unsealed box mints a rev as ever.
      expect(b.withLayoutChange(b.layout!.withPinned(true).toRaw(), newRev: 'fresh').rev, 'fresh');
    });

    test('the reflow moves a sealed box only in geometry, keeping every other byte', () {
      final b = layoutBox('s', 'm', y: 500, height: 40);
      final sealed = b.withSeal(BoxSeal(rev: b.rev, at: 5, by: 'steward'));
      final r = reflowManaged(managedPage([layoutBox('a', 'a', height: 80), sealed]));
      final out = r.node('s')! as BoxRecord;
      expect(out.bounds.y, 104);
      expect(out.rev, sealed.rev);
      expect(out.noted['seal'], sealed.noted['seal']);
      expect(out.data, sealed.data);
      expect(out.isCertifiedSeal, isTrue);
    });
  });

  group('order keys', () {
    test('a key ending in 0 still lets a key go between it and its neighbour', () {
      final rnd = Random(3);
      for (final (a, b) in [('a', 'a01'), ('a0', 'a01'), ('b0', 'c'), ('a', 'a001'), ('0', '01')]) {
        for (var i = 0; i < 20; i++) {
          final k = orderKeyBetween(a, b, nextInt: rnd.nextInt);
          expect(compareOrderKeys(a, k), lessThan(0), reason: '$a < $k');
          expect(compareOrderKeys(k, b), lessThan(0), reason: '$k < $b');
        }
      }
    });

    test('keys minted in the same gap differ and sort deterministically', () {
      final r1 = Random(1), r2 = Random(2);
      final a = orderKeyBetween('a', 'b', nextInt: r1.nextInt);
      final b = orderKeyBetween('a', 'b', nextInt: r2.nextInt);
      expect(a, isNot(b));
      for (final k in [a, b]) {
        expect(compareOrderKeys('a', k), lessThan(0));
        expect(compareOrderKeys(k, 'b'), lessThan(0));
        expect(isValidOrderKey(k), isTrue);
      }
      final sorted = [b, a]..sort(compareOrderKeys);
      expect(sorted, [a, b]..sort(compareOrderKeys));
    });

    test('keys stay between their neighbours over many insertions', () {
      final rnd = Random(7);
      final keys = <String>[orderKeyBetween(null, null, nextInt: rnd.nextInt)];
      for (var i = 0; i < 400; i++) {
        final at = rnd.nextInt(keys.length + 1);
        final k = orderKeyBetween(at == 0 ? null : keys[at - 1], at == keys.length ? null : keys[at], nextInt: rnd.nextInt);
        keys.insert(at, k);
      }
      for (var i = 1; i < keys.length; i++) {
        expect(compareOrderKeys(keys[i - 1], keys[i]), lessThan(0), reason: '${keys[i - 1]} ${keys[i]}');
      }
    });
  });

  test('property: no layout box intersects any node; held bytes stay; y on grid; idempotent', () {
    for (var seed = 0; seed < 100; seed++) {
      final rnd = Random(seed);
      final nodes = <CanvasNode>[];
      final n = 3 + rnd.nextInt(12);
      for (var i = 0; i < n; i++) {
        final kind = rnd.nextInt(5);
        final h = 24.0 + 8 * rnd.nextInt(20);
        final area = LayoutArea.values[rnd.nextInt(3)];
        final order = orderKeyBetween(null, null, nextInt: rnd.nextInt);
        if (kind == 0) {
          nodes.add(heldBox('h$i', Bounds(rnd.nextInt(1200).toDouble(), rnd.nextInt(800).toDouble(), 100.0 + rnd.nextInt(300), h)));
        } else if (kind == 1) {
          nodes.add(layoutBox('p$i', order, area: area, y: rnd.nextInt(800).toDouble(), height: h, pinned: true));
        } else {
          nodes.add(layoutBox('m$i', order, area: area, y: rnd.nextInt(2000).toDouble(), height: h));
        }
      }
      final p = managedPage(nodes);
      final r = reflowManaged(p);
      for (final node in r.nodes) {
        final b = node as BoxRecord;
        if (b.layout != null && !b.layout!.pinned) {
          expect(b.bounds.y % 8, 0, reason: 'seed $seed');
          for (final o in r.nodes) {
            if (identical(o, node)) continue;
            final ob = (o as BoxRecord);
            if (ob.layout != null && !ob.layout!.pinned) {
              // movable boxes sharing a column keep their gap
              if (ob.layout!.sharesColumn(b.layout!)) {
                expect(nearBounds(b.bounds, ob.bounds), isFalse, reason: 'seed $seed ${b.id} ${ob.id}');
              }
            } else {
              expect(nearBounds(b.bounds, ob.bounds), isFalse, reason: 'seed $seed ${b.id} ${ob.id}');
            }
          }
        } else {
          expect(node.toRaw(), p.node(node.id)!.toRaw(), reason: 'seed $seed held ${node.id}');
        }
      }
      final again = reflowManaged(r);
      expect(identical(again, r), isTrue, reason: 'seed $seed idempotent');
    }
  });

  group('placement for writers that do not reflow', () {
    test('placeManagedNew goes below every box in its columns and moves nothing', () {
      final p = managedPage([
        layoutBox('a', 'a', y: 0, height: 100),
        layoutBox('s', 'b', area: LayoutArea.side, y: 0, height: 400),
      ]);
      final main = placeManagedNew(p, area: LayoutArea.main, height: 40);
      expect(main.bounds, const Bounds(0, 128, 760, 40));
      expect(compareOrderKeys('a', main.layout.order), lessThan(0));
      final full = placeManagedNew(p, area: LayoutArea.full, height: 40);
      expect(full.bounds.y, 424);
      final empty = placeManagedNew(managedPage([]), area: LayoutArea.side, height: 40);
      expect(empty.bounds, const Bounds(784, 0, 368, 40));
    });

    test('a hint puts the order before the first box at or below it', () {
      final p = managedPage([
        layoutBox('a', 'a', y: 0, height: 100),
        layoutBox('b', 'b', y: 124, height: 100),
      ]);
      final k = placeManagedNew(p, area: LayoutArea.main, height: 40, hintY: 100).layout.order;
      expect(compareOrderKeys('a', k), lessThan(0));
      expect(compareOrderKeys(k, 'b'), lessThan(0));
    });

    test('placeManagedMove sets area and order, keeps pinned and unknown keys, mints a rev', () {
      const raw = RawJson.trusted('{"col":0,"span":8,"order":"m","pinned":true,"future":[1]}');
      final b = plainBox('b', at: const Bounds(0, 200, 760, 40), rev: 'r1').withRawLayout(raw);
      final other = layoutBox('o', 'a', area: LayoutArea.side, y: 0, height: 500);
      final p = managedPage([other, b]);
      final moved = placeManagedMove(p, b, area: LayoutArea.side, hintY: 0)!;
      expect(moved.layout!.area, LayoutArea.side);
      expect(moved.layout!.pinned, isTrue);
      expect(moved.rawLayout!.text, contains('"future":[1]'));
      expect(moved.rev, isNot('r1'));
      expect(moved.baseRev, 'r1');
      expect(moved.bounds.x, 784);
      expect(moved.bounds.y, 528); // first free y at or after the hint
      expect(placeManagedMove(p, plainBox('q'), area: LayoutArea.main), isNull);
    });

    test('an area-only placeManagedMove keeps the order', () {
      final b = layoutBox('b', 'mm', y: 200);
      final p = managedPage([layoutBox('a', 'a'), b]);
      final moved = placeManagedMove(p, b, area: LayoutArea.side)!;
      expect(moved.layout!.order, 'mm');
      expect(moved.layout!.area, LayoutArea.side);
    });

    test('estimateNoteHeight is on the 8 px unit and grows with the text', () {
      final one = estimateNoteHeight('hi', 360);
      final many = estimateNoteHeight('a\nb\nc\nd', 360);
      expect(one % 8, 0);
      expect(many, greaterThan(one));
      expect(estimateNoteHeight('x' * 2000, 360), greaterThan(many));
    });
  });
}
