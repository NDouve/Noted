// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/layout_support.dart';
import 'support/page_gen.dart';

// `adoptIntoManaged` and `placeManagedHeld` (run 2026-12-14-02, task 2): the
// pure placement a steward's `set_page_layout` and `move_box` with an area
// share, for writers that never reflow.

NotedPage freePage(List<CanvasNode> nodes) {
  var p = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
  for (final n in nodes) {
    p = p.insertNode(n);
  }
  return p;
}

AdoptVerdict Function(BoxRecord) all([Set<String> refused = const {}, Set<String> unconfirmed = const {}]) => (b) =>
    refused.contains(b.id)
    ? AdoptVerdict.refused
    : unconfirmed.contains(b.id)
    ? AdoptVerdict.unconfirmed
    : AdoptVerdict.adoptable;

// The page [p] with [a]'s changes and header applied, as the writers apply them.
NotedPage applied(NotedPage p, ManagedAdoption a) {
  var out = p.withMeta(p.meta.withManaged(true));
  for (final r in a.changed) {
    out = out.replaceNode(r);
  }
  return out;
}

BoxRecord box(NotedPage p, String id) => p.node(id)! as BoxRecord;

bool intersects(Bounds a, Bounds b) => a.x < b.right && b.x < a.right && a.y < b.bottom && b.y < a.bottom;

// The ids of the layout boxes of [p] in reading order: `(order, id)`.
List<String> flowOf(NotedPage p) {
  final l = [
    for (final n in p.nodes)
      if (n is BoxRecord && n.layout != null && !n.layout!.pinned) n,
  ]..sort((a, b) {
      final c = compareOrderKeys(a.layout!.order, b.layout!.order);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
  return [for (final b in l) b.id];
}

void main() {
  group('adoptIntoManaged', () {
    test('overlapping held boxes get a layout and no two intersect, in (y, x, id) order', () {
      // Three that share a y, and one lower; all stacked at the same place.
      final p = freePage([
        heldBox('c', const Bounds(300, 100, 200, 60)),
        heldBox('b', const Bounds(100, 100, 200, 60)),
        heldBox('a', const Bounds(100, 100, 200, 60)),
        heldBox('z', const Bounds(10, 400, 200, 60)),
      ]);
      final a = adoptIntoManaged(p, all());
      final q = applied(p, a);
      expect(a.adopted, 4);
      expect(a.held, 0);
      expect(flowOf(q), ['a', 'b', 'c', 'z']);
      final boxes = q.nodes.whereType<BoxRecord>().toList();
      for (final x in boxes) {
        expect(x.layout, isNotNull);
        expect(layoutMismatch(x, x.layout!), isFalse);
        for (final y in boxes) {
          if (x.id != y.id) expect(intersects(x.bounds, y.bounds), isFalse, reason: '${x.id} and ${y.id}');
        }
      }
      // The reflow, run later, changes nothing.
      expect(identical(reflowManaged(q), q), isTrue);
    });

    test('two new boxes between two existing layout boxes take their place between them, in order', () {
      final e1 = layoutBox('e1', 'b', y: 0, height: 80);
      final e2 = layoutBox('e2', 'c', y: 500, height: 80);
      final p = freePage([
        e1,
        e2,
        heldBox('n2', const Bounds(10, 300, 300, 60)),
        heldBox('n1', const Bounds(10, 200, 300, 60)),
      ]);
      final a = adoptIntoManaged(p, all());
      final q = applied(p, a);
      expect(flowOf(q), ['e1', 'n1', 'n2', 'e2']);
      // The existing ones keep col, span and order, and mint no revision.
      expect(box(q, 'e1').layout!.order, 'b');
      expect(box(q, 'e2').layout!.order, 'c');
      expect(box(q, 'e1').rev, e1.rev);
      // The new ones got a fresh one.
      expect(box(q, 'n1').rev, isNot(heldBox('n1', Bounds.zero).rev));
      expect(box(q, 'n1').baseRev, isNotNull);
      expect(a.adopted, 2);
    });

    test('new keys in one gap are minted one after another, so the reading order holds for any random suffix', () {
      final e1 = layoutBox('e1', 'b', y: 0);
      final e2 = layoutBox('e2', 'c', y: 900);
      for (var seed = 0; seed < 40; seed++) {
        final rnd = Random(seed);
        final p = freePage([
          e1,
          e2,
          for (var i = 0; i < 5; i++) heldBox('n$i', Bounds(10, 100.0 + i * 20, 300, 10)),
        ]);
        final q = applied(p, adoptIntoManaged(p, all(), nextInt: rnd.nextInt));
        expect(flowOf(q), ['e1', 'n0', 'n1', 'n2', 'n3', 'n4', 'e2'], reason: 'seed $seed');
      }
    });

    test('a box at or below no existing box goes at the end', () {
      final e1 = layoutBox('e1', 'm', y: 0);
      final p = freePage([e1, heldBox('n', const Bounds(10, 300, 300, 60))]);
      expect(flowOf(applied(p, adoptIntoManaged(p, all()))), ['e1', 'n']);
    });

    test('the area follows where the box is, and its width follows the area', () {
      final p = freePage([
        heldBox('side', const Bounds(784, 0, 200, 40)),
        heldBox('far', const Bounds(1000, 100, 100, 40)),
        heldBox('wide', const Bounds(0, 200, 800, 40)),
        heldBox('main', const Bounds(783, 300, 761, 40)),
        heldBox('narrow', const Bounds(30, 400, 760, 40)),
      ]);
      final q = applied(p, adoptIntoManaged(p, all()));
      expect(box(q, 'side').layout!.area, LayoutArea.side);
      expect(box(q, 'far').layout!.area, LayoutArea.side);
      expect(box(q, 'wide').layout!.area, LayoutArea.full);
      // x < 784 and width > 760: full.
      expect(box(q, 'main').layout!.area, LayoutArea.full);
      expect(box(q, 'narrow').layout!.area, LayoutArea.main);
      for (final b in q.nodes.whereType<BoxRecord>()) {
        expect(b.bounds.x, b.layout!.x);
        expect(b.bounds.width, b.layout!.width);
      }
    });

    test('estimated: a box that grows with its content and whose width changed; never a fixedHeight one', () {
      final p = freePage([
        plainBox('note', at: const Bounds(0, 0, 300, 40), typeId: 'noted.note'),
        plainBox('ai', at: const Bounds(0, 100, 300, 40), typeId: 'noted.ai'),
        plainBox('fixed', at: const Bounds(0, 200, 300, 40), typeId: 'noted.note').withFixedHeight(true),
        plainBox('other', at: const Bounds(0, 300, 300, 40)),
        plainBox('same', at: const Bounds(0, 400, 760, 40), typeId: 'noted.note'),
      ]);
      final q = applied(p, adoptIntoManaged(p, all()));
      expect(box(q, 'note').layout!.estimated, isTrue);
      expect(box(q, 'ai').layout!.estimated, isTrue);
      expect(box(q, 'fixed').layout!.estimated, isFalse);
      expect(box(q, 'fixed').fixedHeight, isTrue);
      expect(box(q, 'other').layout!.estimated, isFalse);
      expect(box(q, 'same').layout!.estimated, isFalse, reason: 'its width did not change');
      expect(layoutGrowingTypeIds, {'noted.note', 'noted.ai'});
    });

    test('a layout box of the user keeps col, span and order; a mismatched one gets a new layout', () {
      final user = layoutBox('u', 'k', area: LayoutArea.side, y: 0, height: 80);
      final moved = layoutBox('m', 'j', y: 200).withBounds(const Bounds(50, 200, 700, 80));
      final p = freePage([user, moved]);
      final a = adoptIntoManaged(p, all());
      final q = applied(p, a);
      expect(box(q, 'u').layout!.toRaw(), user.layout!.toRaw());
      expect(box(q, 'm').layout!.order, isNot('j'));
      expect(box(q, 'm').rev, isNot(moved.rev));
      expect(a.adopted, 1);
    });

    test('rows that keep their bytes: pinned, malformed, refused, unconfirmed, other nodes', () {
      final pinned = layoutBox('pin', 'a', y: 0, pinned: true);
      final malformed = heldBox('bad', const Bounds(0, 100, 200, 40)).withRawLayout(RawJson.encode({'col': 99, 'span': 1, 'order': 'a'}));
      final refused = heldBox('no', const Bounds(0, 200, 200, 40));
      final unconfirmed = heldBox('un', const Bounds(0, 300, 200, 40));
      final text = ForeignNode.read(RawJson.encode({'id': 't', 'type': 'text', 'x': 0, 'y': 400, 'width': 200, 'height': 40, 'text': 'hi'}), fallbackId: 't');
      final adoptable = heldBox('ok', const Bounds(0, 0, 200, 40));
      final p = freePage([pinned, malformed, refused, unconfirmed, text, adoptable]);
      final a = adoptIntoManaged(p, all({'no'}, {'un'}));
      final q = applied(p, a);
      for (final id in ['pin', 'bad', 'no', 'un', 't']) {
        expect(q.node(id)!.toRaw(), p.node(id)!.toRaw(), reason: '$id keeps its bytes');
      }
      expect(a.changed.map((b) => b.id), ['ok']);
      expect(a.unconfirmed, 1);
      // Held: malformed, refused, unconfirmed. Only the first can be brought in now.
      expect(a.held, 3);
      expect(a.heldBoxes, ['bad']);
      // The adopted box is placed clear of every obstacle at its file bounds.
      for (final id in ['pin', 'bad', 'no', 'un', 't']) {
        expect(intersects(box(q, 'ok').bounds, p.node(id)!.bounds!), isFalse, reason: id);
      }
    });

    test('a pinned box that no longer matches its columns is still an obstacle with its bytes', () {
      final pinned = layoutBox('pin', 'a', y: 0, pinned: true).withBounds(const Bounds(40, 0, 500, 80));
      final p = freePage([pinned, heldBox('h', const Bounds(0, 0, 300, 40))]);
      final q = applied(p, adoptIntoManaged(p, all()));
      expect(q.node('pin')!.toRaw(), pinned.toRaw());
      expect(intersects(box(q, 'h').bounds, pinned.bounds), isFalse);
    });

    test('an already managed page changes nothing and answers the same way', () {
      final p = managedPage([layoutBox('a', 'a'), heldBox('h', const Bounds(0, 500, 100, 40))]);
      final a = adoptIntoManaged(p, all());
      expect(a.changed, isEmpty);
      expect(a.adopted, 0);
      expect(a.held, 1);
      expect(a.heldBoxes, ['h']);
      expect(a.answer('p'), {'page': 'p', 'adopted': 0, 'held': 1, 'unconfirmed': 0, 'held_boxes': ['h']});
    });

    test('random pages: no two boxes intersect afterwards, and a reflow moves nothing', () {
      for (var seed = 0; seed < 60; seed++) {
        final rnd = Random(seed);
        final nodes = <CanvasNode>[
          for (var i = 0; i < 12; i++)
            plainBox(
              'b${i.toString().padLeft(2, '0')}',
              at: Bounds(rnd.nextInt(900).toDouble(), rnd.nextInt(600).toDouble(), 100.0 + rnd.nextInt(700), 20.0 + rnd.nextInt(200)),
              typeId: rnd.nextBool() ? 'noted.note' : 'test.plain',
            ),
        ];
        final refused = {for (final n in nodes) if (rnd.nextInt(6) == 0) n.id};
        final p = freePage(nodes);
        final q = applied(p, adoptIntoManaged(p, all(refused), nextInt: rnd.nextInt));
        for (final x in q.nodes.whereType<BoxRecord>().where((b) => b.layout != null)) {
          for (final y in q.nodes.whereType<BoxRecord>()) {
            if (x.id == y.id) continue;
            // Two boxes that were never placed (refused) may overlap each other.
            expect(intersects(x.bounds, y.bounds), isFalse, reason: 'seed $seed: ${x.id} and ${y.id}');
          }
        }
        final r = reflowManaged(q);
        expect(identical(r, q), isTrue, reason: 'seed $seed: the reflow moves nothing');
      }
    });
  });

  group('placeManagedHeld', () {
    test('brings a held box into the area as asked, at the first free y at or after the hint', () {
      final a = layoutBox('a', 'a', y: 0, height: 80);
      final held = heldBox('h', const Bounds(30, 600, 200, 40));
      final p = managedPage([a, held]);
      final out = placeManagedHeld(p, held, area: LayoutArea.side, hintY: 0);
      expect(out.layout!.area, LayoutArea.side);
      expect(out.bounds, const Bounds(784, 0, 368, 40));
      expect(out.rev, isNot(held.rev));
      expect(out.baseRev, held.rev);
      // Main, hinted at a: its order is before a, and it clears a's row.
      final main = placeManagedHeld(p, held, area: LayoutArea.main, hintY: 0);
      expect(main.bounds.y, 104);
      expect(compareOrderKeys(main.layout!.order, 'a'), lessThan(0), reason: 'a sits at the hint, so it goes before a');
      expect(p.node('a')!.toRaw(), a.toRaw(), reason: 'no other box moves');
    });

    test('the order comes from the hint, else the box\'s own y; a malformed layout is replaced', () {
      final a = layoutBox('a', 'a', y: 0);
      final b = layoutBox('b', 'b', y: 200);
      final held = heldBox('h', const Bounds(30, 150, 200, 40)).withRawLayout(RawJson.encode('garbage'));
      final p = managedPage([a, b, held]);
      final own = placeManagedHeld(p, held, area: LayoutArea.main);
      expect(flowOf(p.replaceNode(own)), ['a', 'h', 'b']);
      final hinted = placeManagedHeld(p, held, area: LayoutArea.main, hintY: 1000);
      expect(flowOf(p.replaceNode(hinted)), ['a', 'b', 'h']);
      expect(own.layout, isNotNull);
    });

    test('estimated follows the switch\'s rule', () {
      final note = plainBox('n', at: const Bounds(0, 0, 300, 40), typeId: 'noted.note');
      final p = managedPage([note]);
      expect(placeManagedHeld(p, note, area: LayoutArea.main).layout!.estimated, isTrue);
      expect(placeManagedHeld(p, note.withFixedHeight(true), area: LayoutArea.main).layout!.estimated, isFalse);
      final same = plainBox('s', at: const Bounds(0, 0, 760, 40), typeId: 'noted.note');
      expect(placeManagedHeld(managedPage([same]), same, area: LayoutArea.main).layout!.estimated, isFalse);
    });
  });

  group('merge', () {
    test('a delete on another device against an adoption here is a conflict: the box is not lost', () {
      final h = heldBox('h', const Bounds(0, 0, 300, 40));
      final base = freePage([h]);
      final mine = applied(base, adoptIntoManaged(base, all()));
      final theirs = freePage([]);
      final codecs = CodecRegistry()..register(const PlainCodec());
      final r = mergePage(base, mine, theirs, codecs, theirsTime: 1000);
      expect(r.page.node('h'), isNotNull, reason: 'brought back, not lost');
      expect(r.conflictedIds, contains('h'));
    });

    test('a delete against a y-only change is still a delete, as before', () {
      final a = layoutBox('a', 'a', y: 0);
      final base = managedPage([a]);
      final codecs = CodecRegistry()..register(const PlainCodec());
      final r = mergePage(base, base.replaceNode(a.withBounds(const Bounds(0, 300, 760, 80))), managedPage([]), codecs, theirsTime: 1000);
      expect(r.page.node('a'), isNull);
    });
  });
}
