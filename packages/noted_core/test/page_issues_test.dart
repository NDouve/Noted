// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

class _Codec extends BoxCodec<String> {
  const _Codec();

  @override
  String get typeId => 'test.plain';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => 'snap:$data';
  @override
  AiExposure aiExposure(String data) => AiText(data);
  @override
  MergeResult<String> merge(String base, String mine, String theirs) =>
      const Conflicted();
}

const _plain = _Codec();

CodecRegistry registry() => CodecRegistry()..register(_plain);

BoxRecord box(
  String id,
  String data, {
  Bounds at = const Bounds(0, 0, 100, 50),
  String type = 'test.plain',
  String? device,
  int? time,
}) => BoxRecord.create(
  id: id,
  typeId: type,
  dataVersion: 1,
  bounds: at,
  data: RawJson.encode(data),
  snapshotText: 'snap:$data',
  rev: 'r-$id',
  device: device,
  at: time,
);

NotedPage pageOf(List<CanvasNode> nodes) {
  var p = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
  for (final n in nodes) {
    p = p.insertNode(n);
  }
  return p;
}

NotedPage threeWay(NotedPage base, NotedPage mine, NotedPage theirs) =>
    mergePage(base, mine, theirs, registry(), theirsTime: 5000).page;

NotedPage viaFile(NotedPage p) => readPage(writePage(p));

BoxRecord boxOf(NotedPage p, String id) => p.node(id)! as BoxRecord;

void main() {
  final a = box('a', 'one');
  final far = const Bounds(500, 500, 100, 50);

  group('landed marking', () {
    // Mine has `a`; the base and theirs don't, so theirs never saw it.
    final mineA = pageOf([a]);

    test('three-way: an arriving box that overlaps is marked, with its device and time', () {
      final base = pageOf([]);
      final arriving = box(
        'n',
        'new',
        at: const Bounds(50, 20, 100, 50),
        device: 'LAPTOP',
        time: 123,
      );
      final merged = threeWay(base, mineA, base.insertNode(arriving));
      expect(boxOf(merged, 'n').landed, BoxLanded(at: 123, device: 'LAPTOP'));
      expect(boxOf(merged, 'a').landed, isNull);
    });

    test(
      'three-way: no device or time on the box: the merge time, no device',
      () {
        final base = pageOf([]);
        final theirs = base.insertNode(
          box('n', 'new', at: const Bounds(10, 10, 20, 20)),
        );
        final l = boxOf(threeWay(base, mineA, theirs), 'n').landed!;
        expect(l.at, 5000);
        expect(l.device, isNull);
      },
    );

    test('three-way: not marked when it does not overlap or only touches', () {
      final base = pageOf([]);
      final theirs = base
          .insertNode(box('n', 'x', at: far))
          .insertNode(box('t', 'y', at: const Bounds(100, 0, 50, 50)));
      final merged = threeWay(base, mineA, theirs);
      expect(boxOf(merged, 'n').landed, isNull);
      expect(boxOf(merged, 't').landed, isNull);
      expect(writePage(merged), contains('"n"'));
      expect(writePage(merged), isNot(contains('landed')));
    });

    test('three-way: overlap with a box added here counts; boxes only mine removed do not', () {
      final base = pageOf([]);
      final mine = base.insertNode(box('m', 'mine', at: far));
      final theirs = base.insertNode(
        box('n', 'new', at: const Bounds(520, 510, 10, 10)),
      );
      expect(boxOf(threeWay(base, mine, theirs), 'n').landed, isNotNull);
    });

    test('three-way: a box without bounds never counts', () {
      final foreign = ForeignNode.read(
        const RawJson.trusted('{"id":"f","type":"text","text":"hi"}'),
        fallbackId: 'f',
      );
      final base = pageOf([foreign]);
      final theirs = base.insertNode(box('n', 'new'));
      expect(boxOf(threeWay(base, base, theirs), 'n').landed, isNull);
    });

    test('three-way: an existing marker passes through', () {
      final base = pageOf([]);
      final marked = box(
        'n',
        'new',
        at: far,
      ).withLanded(BoxLanded(at: 9, device: 'OLD'));
      final merged = threeWay(base, base, base.insertNode(marked));
      expect(boxOf(merged, 'n').landed, BoxLanded(at: 9, device: 'OLD'));
    });

    test('three-way: clearing the marker on the other side clears it here', () {
      final marked = box('n', 'new').withLanded(BoxLanded(at: 9));
      final base = pageOf([a, marked]);
      final theirs = base.replaceNode(marked.withoutLanded());
      expect(boxOf(threeWay(base, base, theirs), 'n').landed, isNull);
    });

    test('three-way: a box mine removed is not overlapped', () {
      final gone = box('g', 'gone', at: far);
      final base = pageOf([a, gone]);
      final mine = base.removeNode('g');
      final theirs = base.insertNode(
        box('n', 'new', at: const Bounds(520, 510, 10, 10)),
      );
      expect(boxOf(threeWay(base, mine, theirs), 'n').landed, isNull);
    });

    test('three-way: two arrivals overlapping each other are not marked', () {
      final base = pageOf([a]);
      final theirs = base
          .insertNode(box('n', 'x', at: far))
          .insertNode(box('o', 'y', at: const Bounds(520, 510, 10, 10)));
      final merged = threeWay(base, base, theirs);
      expect(boxOf(merged, 'n').landed, isNull);
      expect(boxOf(merged, 'o').landed, isNull);
    });

    test('three-way: an overlap the other device made itself is not an issue', () {
      final base = pageOf([a]);
      final over = box('n', 'x', at: const Bounds(10, 10, 20, 20));
      // Both have a in the same place: n over it was the other device's doing.
      expect(
        boxOf(threeWay(base, base, base.insertNode(over)), 'n').landed,
        isNull,
      );
      // Mine moved a to a place theirs never saw it, under n: marked.
      final mineMoved = base.replaceNode(
        a.withBounds(const Bounds(5, 5, 100, 50)),
      );
      expect(
        boxOf(threeWay(base, mineMoved, base.insertNode(over)), 'n').landed,
        isNotNull,
      );
      // Mine added w over where theirs' n lands; theirs doesn't have w: marked.
      final mineW = base.insertNode(box('w', 'w', at: far));
      final theirsN = base.insertNode(
        box('n', 'x', at: const Bounds(510, 510, 10, 10)),
      );
      expect(boxOf(threeWay(base, mineW, theirsN), 'n').landed, isNotNull);
      // Both sides share w and n overlaps it there: theirs placed it on purpose.
      final w = box('w', 'w', at: far);
      final shared = pageOf([a, w]);
      final theirsShared = shared.insertNode(
        box('n', 'x', at: const Bounds(510, 510, 10, 10)),
      );
      expect(boxOf(threeWay(shared, shared, theirsShared), 'n').landed, isNull);
    });

    test(
      'three-way: mine clears the marker while content comes from theirs',
      () {
        final marked = box('n', 'v1').withLanded(BoxLanded(at: 9));
        final base = pageOf([marked]);
        final mine = base.replaceNode(marked.withoutLanded());
        final theirs = base.replaceNode(commitBox(marked, _plain, 'v2'));
        final r = boxOf(threeWay(base, mine, theirs), 'n');
        expect(r.data!.decode(), 'v2');
        expect(r.landed, isNull);
      },
    );

    test('three-way: mine marks while content comes from theirs', () {
      final plain = box('n', 'v1');
      final base = pageOf([plain]);
      final mine = base.replaceNode(plain.withLanded(BoxLanded(at: 9)));
      final theirs = base.replaceNode(commitBox(plain, _plain, 'v2'));
      final r = boxOf(threeWay(base, mine, theirs), 'n');
      expect(r.data!.decode(), 'v2');
      expect(r.landed, BoxLanded(at: 9));
    });

    test('three-way: different markers on both sides: mine is kept', () {
      final plain = box('n', 'v1');
      final base = pageOf([plain]);
      final mine = base.replaceNode(plain.withLanded(BoxLanded(at: 1)));
      final theirs = base.replaceNode(plain.withLanded(BoxLanded(at: 2)));
      expect(boxOf(threeWay(base, mine, theirs), 'n').landed, BoxLanded(at: 1));
    });

    test('three-way: markLanded false marks nothing', () {
      final base = pageOf([a]);
      final theirs = base.insertNode(
        box('n', 'x', at: const Bounds(10, 10, 20, 20)),
      );
      final r = mergePage(
        base,
        base,
        theirs,
        registry(),
        theirsTime: 1,
        markLanded: false,
      );
      expect(boxOf(r.page, 'n').landed, isNull);
    });

    test('three-way: mixed node (mine foreign, theirs a box) honours markLanded', () {
      ForeignNode foreign(String text) => ForeignNode.read(
        RawJson.trusted(
          '{"id":"f","type":"text","text":"$text","x":0,"y":0,"width":100,"height":100}',
        ),
        fallbackId: 'f',
      );
      final base = pageOf([foreign('b')]);
      final mine = pageOf([foreign('m')]);
      final theirs = pageOf([box('f', 'x', at: const Bounds(10, 10, 20, 20))]);
      Iterable<BoxRecord> copies(bool markLanded) => mergePage(
        base,
        mine,
        theirs,
        registry(),
        theirsTime: 1,
        markLanded: markLanded,
      ).page.nodes.whereType<BoxRecord>();
      expect(copies(true).single.landed, isNotNull);
      expect(copies(false).single.landed, isNull);
    });

    test('conflict copy: a marker on either side is kept', () {
      final plain = box('n', 'v');
      final marked = plain.withLanded(BoxLanded(at: 5, device: 'PC'));
      final withMarker = pageOf([marked]);
      final without = pageOf([plain]);
      expect(
        boxOf(
          mergeConflictCopy(withMarker, without, registry(), copyTime: 1, topOfChain: false).page,
          'n',
        ).landed,
        BoxLanded(at: 5, device: 'PC'),
      );
      expect(
        boxOf(
          mergeConflictCopy(without, withMarker, registry(), copyTime: 1, topOfChain: false).page,
          'n',
        ).landed,
        BoxLanded(at: 5, device: 'PC'),
      );
    });

    test('conflict copy: a marker survives when conflict records combine', () {
      final plain = box('n', 'v');
      final extra = BoxConflict.other(node: box('z', 'q').toRaw(), at: 3);
      final marked = plain
          .withLanded(BoxLanded(at: 5, device: 'PC'))
          .withConflicts([extra]);
      final withRecord = plain.withConflicts([extra]);
      for (final (o, c) in [
        // Copy has marker and the extra record; original wins.
        (pageOf([plain]), pageOf([marked])),
        // Mirror: original has both, copy has neither.
        (pageOf([marked]), pageOf([plain])),
        // Original has only the record, copy only the marker.
        (
          pageOf([withRecord]),
          pageOf([plain.withLanded(BoxLanded(at: 5, device: 'PC'))]),
        ),
      ]) {
        final r = boxOf(
          mergeConflictCopy(o, c, registry(), copyTime: 1, topOfChain: false).page,
          'n',
        );
        expect(r.landed, BoxLanded(at: 5, device: 'PC'));
        expect(r.conflicts, [extra]);
      }
    });

    test('conflict copy: a marker survives a real conflict and a newer copy', () {
      final mark = BoxLanded(at: 5, device: 'PC');
      final plain = box('n', 'v');
      // Different revisions with no base between them: a conflict.
      final other = BoxRecord.create(
        id: 'n',
        typeId: 'test.plain',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 50),
        data: RawJson.encode('w'),
        snapshotText: 'snap:w',
        rev: 'r2',
      ).withLanded(mark);
      final r1 = boxOf(
        mergeConflictCopy(
          pageOf([plain]),
          pageOf([other]),
          registry(),
          copyTime: 1, topOfChain: false,
        ).page,
        'n',
      );
      expect(r1.landed, mark);
      expect(r1.conflicts, hasLength(1));

      // The copy is newer (its base is the original's revision).
      final extra = BoxConflict.other(node: box('z', 'q').toRaw(), at: 3);
      final original = plain.withLanded(mark).withConflicts([extra]);
      final newer = plain.withContent(
        data: RawJson.encode('w'),
        dataVersion: 1,
        snapshotText: 'snap:w',
        newRev: 'r2',
      );
      final r2 = boxOf(
        mergeConflictCopy(
          pageOf([original]),
          pageOf([newer]),
          registry(),
          copyTime: 1, topOfChain: false,
        ).page,
        'n',
      );
      expect(r2.rev, 'r2');
      expect(r2.landed, mark);
      expect(r2.conflicts, [extra]);
    });

    test('conflict copy: overlap only counts against boxes the copy could not see there', () {
      final original = pageOf([a, box('w', 'w', at: far)]);
      final copy = pageOf([
        a,
        box('w', 'w', at: far),
        box('n', 'x', at: const Bounds(510, 510, 10, 10)),
        box('m', 'y', at: const Bounds(10, 10, 20, 20)),
      ]);
      final merged = mergeConflictCopy(
        original,
        copy,
        registry(),
        copyTime: 1, topOfChain: false,
      ).page;
      expect(boxOf(merged, 'n').landed, isNull);
      expect(boxOf(merged, 'm').landed, isNull);
      // An original-only box under the arrival does count.
      final orig2 = pageOf([a, box('o', 'o', at: far)]);
      final copy2 = pageOf([
        a,
        box('n', 'x', at: const Bounds(510, 510, 10, 10)),
      ]);
      expect(
        boxOf(
          mergeConflictCopy(orig2, copy2, registry(), copyTime: 1, topOfChain: false).page,
          'n',
        ).landed,
        isNotNull,
      );
    });

    test('conflict copy: marked only on overlap', () {
      final original = pageOf([a]);
      final copy = pageOf([])
          .insertNode(
            box(
              'n',
              'new',
              at: const Bounds(10, 10, 20, 20),
              device: 'PC',
              time: 77,
            ),
          )
          .insertNode(box('q', 'quiet', at: far));
      final merged = mergeConflictCopy(
        original,
        copy,
        registry(),
        copyTime: 999, topOfChain: false,
      ).page;
      expect(boxOf(merged, 'n').landed, BoxLanded(at: 77, device: 'PC'));
      expect(boxOf(merged, 'q').landed, isNull);
      expect(boxOf(merged, 'a').landed, isNull);
    });

    test('conflict copy: the copy time when the box has no time', () {
      final original = pageOf([a]);
      final copy = pageOf([]).insertNode(
        box('n', 'new', at: const Bounds(10, 10, 20, 20)),
      );
      final merged = mergeConflictCopy(
        original,
        copy,
        registry(),
        copyTime: 999, topOfChain: false,
      ).page;
      expect(boxOf(merged, 'n').landed, BoxLanded(at: 999));
    });

    test('the marker survives save and load verbatim', () {
      final base = pageOf([]);
      final theirs = base.insertNode(
        box(
          'n',
          'new',
          at: const Bounds(10, 10, 20, 20),
          device: 'PC',
          time: 1,
        ),
      );
      final merged = threeWay(base, mineA, theirs);
      final text = writePage(merged);
      expect(text, contains('"landed":{"at":1,"device":"PC"}'));
      final again = viaFile(merged);
      expect(boxOf(again, 'n').landed, BoxLanded(at: 1, device: 'PC'));
      expect(writePage(again), text);
    });

    test('withoutLanded removes only that field', () {
      final marked = box('n', 'new').withLanded(BoxLanded(at: 4, device: 'PC'));
      final cleared = marked.withoutLanded();
      expect(cleared.landed, isNull);
      expect(cleared.toRaw().text, box('n', 'new').toRaw().text);
      // A box with other fields around the marker keeps them in order.
      final withFlags = marked
          .withFixedHeight(true)
          .withConflict(BoxConflict.deleted(at: 3));
      final expected = box(
        'n',
        'new',
      ).withFixedHeight(true).withConflict(BoxConflict.deleted(at: 3));
      expect(withFlags.withoutLanded().toRaw().text, expected.toRaw().text);
      expect(identical(cleared.withoutLanded(), cleared), isTrue);
    });
  });

  group('pageIssues', () {
    bool all(BoxRecord _) => true;

    test('reading order, kinds, and unreadable', () {
      final conflicted = box(
        'c',
        'x',
        at: const Bounds(300, 0, 10, 10),
      ).withConflict(BoxConflict.other(node: box('c', 'y').toRaw(), at: 1));
      final deleted = box(
        'd',
        'x',
        at: const Bounds(0, 100, 10, 10),
      ).withConflict(BoxConflict.deleted(at: 2));
      final unreadable =
          box(
            'u',
            'x',
            type: 'x.unknown',
            at: const Bounds(0, 0, 10, 10),
          ).withConflict(
            BoxConflict.other(
              node: box('u', 'y', type: 'x.unknown').toRaw(),
              at: 1,
            ),
          );
      final landed = box(
        'l',
        'x',
        at: const Bounds(150, 0, 10, 10),
      ).withLanded(BoxLanded(at: 3));
      final tie = box(
        'a2',
        'x',
        at: const Bounds(150, 0, 10, 10),
      ).withLanded(BoxLanded(at: 3));
      final page = pageOf([deleted, conflicted, landed, unreadable, tie, a]);
      final issues = pageIssues(page, canOpen: (b) => b.typeId == 'test.plain');
      expect(
        [for (final i in issues) (i.boxId, i.kind)],
        [
          ('u', PageIssueKind.unreadableConflict),
          ('a2', PageIssueKind.landed),
          ('l', PageIssueKind.landed),
          ('c', PageIssueKind.conflict),
          ('d', PageIssueKind.deleteConflict),
        ],
      );
      expect(issues[0].conflict, isNotNull);
      expect(issues[1].landed, BoxLanded(at: 3));
    });

    test('a box with both: the conflict first, then landed', () {
      final both = box(
        'b',
        'x',
      ).withLanded(BoxLanded(at: 3)).withConflict(BoxConflict.deleted(at: 2));
      final issues = pageIssues(pageOf([both]), canOpen: all);
      expect(
        [for (final i in issues) i.kind],
        [PageIssueKind.deleteConflict, PageIssueKind.landed],
      );
    });

    test('no issues on a clean page', () {
      expect(pageIssues(pageOf([a]), canOpen: all), isEmpty);
    });
  });

  group('resolutions', () {
    // [kept] as settling its conflict with [dropped] writes it: with [got]'s
    // revision, made from [dropped]'s, as late as the later of the two, and
    // nothing else changed.
    BoxRecord settledFrom(BoxRecord kept, BoxRecord dropped, BoxRecord got) {
      expect(got.rev, isNot(anyOf(kept.rev, dropped.rev)));
      final r = kept.withLayoutRestored(kept.rawLayout, rev: got.rev, baseRev: dropped.rev);
      final at = [?kept.editedAt, ?dropped.editedAt].fold<int?>(null, (a, b) => a == null || b > a ? b : a);
      if (at == null) return r;
      final fields = r.fields.set('noted', r.noted.set('at', RawJson.encode(at)).toRaw());
      return BoxRecord.tryRead(fields, fields.toRaw())!;
    }

    final other = box(
      'a',
      'theirs',
      at: const Bounds(0, 0, 80, 40),
      device: 'PC',
      time: 8,
    );
    final conflict = BoxConflict.other(
      node: other.toRaw(),
      at: 8,
      device: 'PC',
    );
    final conflicted = a.withConflict(conflict);
    final page = pageOf([
      box('z', 'under'),
      conflicted,
      box('y', 'over', at: far),
    ]);

    test('keepMine drops the conflict and keeps the content', () {
      final r = keepMine(page, 'a');
      final m = boxOf(r, 'a');
      expect(m.isConflicted, isFalse);
      expect(m.toRaw().text, settledFrom(a, other, m).toRaw().text);
      expect(pageIssues(r, canOpen: (_) => true), isEmpty);
    });

    test('keepOther takes the other content, in place, keeping bounds and fixed height', () {
      final p = pageOf([
        box('z', 'under'),
        conflicted.withFixedHeight(true),
        box('y', 'over', at: far),
      ]);
      final r = keepOther(p, 'a');
      final k = boxOf(r, 'a');
      expect(k.data!.text, other.data!.text);
      expect(k.rev, isNot(anyOf(other.rev, a.rev)));
      expect(k.baseRev, a.rev);
      expect(k.device, 'PC');
      expect(k.bounds, a.bounds);
      expect(k.fixedHeight, isTrue);
      expect(k.isConflicted, isFalse);
      expect([for (final n in r.nodes) n.id], ['z', 'a', 'y']);
      // With the same bounds and no fixed height the node is the other's, byte for
      // byte but for the revision.
      final same = box('a', 'theirs', device: 'PC', time: 8);
      final q = pageOf([
        a.withConflict(BoxConflict.other(node: same.toRaw(), at: 8)),
      ]);
      final taken = boxOf(keepOther(q, 'a'), 'a');
      expect(taken.toRaw().text, settledFrom(same, a, taken).toRaw().text);
    });

    test('otherPlaceable: true for a recorded box, false for a deletion or a foreign node', () {
      final foreign = BoxConflict.other(
        node: const RawJson.trusted('{"id":"a","type":"text"}'),
        at: 1,
      );
      final p = pageOf([
        a.withConflict(conflict),
        box(
          'b',
          'x',
          at: const Bounds(0, 100, 10, 10),
        ).withConflict(BoxConflict.deleted(at: 1)),
        box('c', 'x', at: const Bounds(0, 200, 10, 10)).withConflict(foreign),
      ]);
      final issues = pageIssues(p, canOpen: (_) => true);
      expect([for (final i in issues) i.otherPlaceable], [true, false, false]);
      expect(keepOther(p, 'c'), same(p));
    });

    test('placeBoth adds the other version beside, with a fresh id', () {
      final r = placeBoth(page, 'a');
      expect(r.nodes.length, 4);
      expect(boxOf(r, 'a').isConflicted, isFalse);
      expect(boxOf(r, 'a').toRaw().text, settledFrom(a, other, boxOf(r, 'a')).toRaw().text);
      final added = r.nodes[2] as BoxRecord;
      expect(added.id, isNot('a'));
      expect(added.data!.text, other.data!.text);
      expect(added.rev, other.rev);
      expect(added.bounds, const Bounds(124, 0, 80, 40));
      expect(added.isConflicted, isFalse);
      expect(added.landed, isNull);
    });

    test('placeBoth goes below when beside would be too wide', () {
      final r = placeBoth(page, 'a', maxRight: 150);
      expect((r.nodes[2] as BoxRecord).bounds, const Bounds(0, 74, 80, 40));
    });

    group('placeBoth steps clear', () {
      BoxConflict version(String data, int at) => BoxConflict.other(
        node: BoxRecord.create(
          id: 'a',
          typeId: 'test.plain',
          dataVersion: 1,
          bounds: const Bounds(0, 0, 100, 50),
          data: RawJson.encode(data),
          snapshotText: 'snap:$data',
          rev: 'r-$data',
        ).toRaw(),
        at: at,
      );
      Bounds placed(NotedPage before, NotedPage after) =>
          (after.nodes.singleWhere((n) => before.node(n.id) == null) as BoxRecord).bounds;

      test('of the versions placed before it, beside and below', () {
        for (final (maxRight, x, y) in [(placeBothMaxRight, 124.0, 0.0), (150.0, 0.0, 74.0)]) {
          var p = pageOf([
            a.withConflicts([version('one', 1), version('two', 2), version('three', 3)]),
          ]);
          for (var i = 0; i < 3; i++) {
            final before = p;
            p = placeBoth(p, 'a', maxRight: maxRight);
            expect(placed(before, p), Bounds(x, y + i * 74, 100, 50));
          }
        }
      });

      test('of any box in the way, the same whatever their order', () {
        final boxes = [
          box('p', 'x', at: const Bounds(200, 30, 100, 50)),
          box('q', 'x', at: const Bounds(130, 90, 10, 300)),
          box('r', 'x', at: const Bounds(125, 420, 0, 0)),
          box('s', 'x', at: const Bounds(225, 0, 100, 2000)), // beside the place
          a.withConflict(version('one', 1)),
        ];
        for (final nodes in [boxes, boxes.reversed.toList()]) {
          final p = pageOf(nodes);
          expect(placed(p, placeBoth(p, 'a')), const Bounds(124, 445, 100, 50));
        }
      });

      test('not of a drawing over the whole page, but of a box on it', () {
        final drawing = box('d', 'ink', at: const Bounds(-20, -20, 3000, 9000));
        final p = pageOf([a.withConflicts([version('one', 1), version('two', 2)]), drawing]);
        final once = placeBoth(p, 'a');
        expect(placed(p, once), const Bounds(124, 0, 100, 50));
        expect(placed(once, placeBoth(once, 'a')), const Bounds(124, 74, 100, 50));
      });

      test('not of a group around the boxes (guard)', () {
        final p = pageOf([
          readNode(
            const RawJson.trusted('{"id":"g","type":"group","x":-50,"y":-50,"width":900,"height":900}'),
            fallbackId: 'g',
          ),
          a.withConflict(version('one', 1)),
        ]);
        expect(placed(p, placeBoth(p, 'a')), const Bounds(124, 0, 100, 50));
      });

      // Two devices place both versions of one conflict at once, each with
      // another box in the way that the other hasn't seen.
      test('two devices end with the same page, nothing lost and nothing to save', () {
        NotedPage read(NotedPage p) => readPage(writePage(p));
        final base = read(
          pageOf([
            a.withConflicts([version('first', 1), version('second', 2)]),
          ]),
        );
        NotedPage settle(NotedPage p) => read(placeBoth(placeBoth(p, 'a'), 'a'));
        for (final (here, there) in <(List<BoxRecord>, List<BoxRecord>)>[
          ([], []),
          ([box('h', 'here', at: const Bounds(130, 10, 50, 100))], []),
          (
            [box('h', 'here', at: const Bounds(130, 10, 50, 100))],
            [box('t', 'there', at: const Bounds(150, 60, 50, 200))],
          ),
          (
            [box('h', 'ink', at: const Bounds(-20, -20, 3000, 9000))],
            [box('t', 'there', at: const Bounds(150, 60, 50, 200))],
          ),
        ]) {
          NotedPage add(NotedPage p, List<BoxRecord> boxes) => boxes.fold(p, (p, b) => p.insertNode(b));
          final pages = [settle(add(base, here)), settle(add(base, there))];
          expect(placed(base, placeBoth(base, 'a')), placed(base, placeBoth(read(base), 'a')));
          final bases = [base, pages[1]];
          var file = pages[1];
          var saves = 0;
          for (var turn = 0; turn < 10; turn++) {
            final d = turn % 2;
            pages[d] = mergePage(bases[d], pages[d], file, registry(), theirsTime: 9).page;
            bases[d] = file;
            if (writePage(pages[d]) == writePage(file)) continue;
            saves++;
            file = bases[d] = pages[d] = read(pages[d]);
          }
          expect(saves, lessThanOrEqualTo(2));
          expect(writePage(pages[0]), writePage(pages[1]));
          expect(boxOf(file, 'a').isConflicted, isFalse);
          List<Bounds> at(String text) => [
            for (final n in file.nodes.cast<BoxRecord>())
              if (n.snapshotText == text) n.bounds,
          ];
          expect(at(a.snapshotText), [a.bounds]);
          expect(at('snap:first'), isNotEmpty);
          expect(at('snap:second'), isNotEmpty);
          for (final f in at('snap:first')) {
            expect(at('snap:second').any((s) => boundsOverlap(f, s)), isFalse, reason: 'one version covers another');
          }
          for (final b in [...here, ...there]) {
            expect(boxOf(file, b.id).bounds, b.bounds);
          }
          for (final b in [...at('snap:first'), ...at('snap:second')]) {
            expect(b.y, lessThan(1000), reason: 'far out of sight');
          }
        }
      });
    });

    test(
      'placeBoth clears the other version\'s own conflicts and landed marker',
      () {
        final messy = other
            .withLanded(BoxLanded(at: 1))
            .withConflict(BoxConflict.deleted(at: 1));
        final p = pageOf([
          a.withConflict(BoxConflict.other(node: messy.toRaw(), at: 8)),
        ]);
        final added = placeBoth(p, 'a').nodes[1] as BoxRecord;
        expect(added.isConflicted, isFalse);
        expect(added.landed, isNull);
      },
    );

    test('placeBoth on a disallowed flow (no codec): the copy loses owner and levels', () {
      const settings =
          '{"v":1,"owner":{"kind":"steward","code":"C1"},'
          '"steward":{"access":{"C1":"organize"}},"access":{"revoked":["OLD"]}}';
      const rest = '{ "items" : [ 1.0,  2e0 ] , "settings" : ';
      BoxRecord flow(String id, String data) => BoxRecord.create(
        id: id,
        typeId: flowTypeId,
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 50),
        data: RawJson.trusted(data),
        snapshotText: 'flow',
        rev: 'r-$id',
      );
      final theirs = flow('f', '$rest$settings }');
      final p = pageOf([
        flow('f', '{"items":[]}').withConflict(BoxConflict.other(node: theirs.toRaw(), at: 8)),
      ]);
      final added = placeBoth(p, 'f').nodes[1] as BoxRecord;
      final text = added.data!.text;
      expect(text, startsWith(rest));
      final s = BoxSettings.read((jsonDecode(text) as Map)['settings'])!;
      expect(s.ownerCode, isNull);
      expect(s.stewardAccess, isEmpty);
      expect(stewardLevelFor(flowTypeId, s.json, 'C1'), StewardLevel.read, reason: 'enabling flow gives no Organize');
      expect(s.access?.revoked, ['OLD']);
      expect(text, isNot(contains('C1')));
      expect(added.snapshotText, 'flow');
      // The kept box is as it was.
      expect(boxOf(placeBoth(p, 'f'), 'f').data!.text, '{"items":[]}');
    });

    test('placeBoth on a box of another type or data version keeps its data byte for byte', () {
      const data = '{"settings":{"v":1,"owner":{"kind":"steward","code":"C1"}}}';
      for (final (type, v) in [('vendor.chart', 1), (flowTypeId, 2)]) {
        BoxRecord b(String id) => BoxRecord.create(
          id: id,
          typeId: type,
          dataVersion: v,
          bounds: const Bounds(0, 0, 100, 50),
          data: const RawJson.trusted(data),
          snapshotText: 's',
          rev: 'r-$id',
        );
        final p = pageOf([b('x').withConflict(BoxConflict.other(node: b('x').toRaw(), at: 8))]);
        expect((placeBoth(p, 'x').nodes[1] as BoxRecord).data!.text, data, reason: '$type v$v');
      }
    });

    test('unreadable boxes: raw bytes kept, nothing decoded', () {
      final theirsU = box('u', 'theirs', type: 'x.unknown');
      final mineU = box(
        'u',
        'mine',
        type: 'x.unknown',
      ).withConflict(BoxConflict.other(node: theirsU.toRaw(), at: 2));
      final p = pageOf([mineU]);
      final mineKept = boxOf(keepMine(p, 'u'), 'u'), otherKept = boxOf(keepOther(p, 'u'), 'u');
      final bare = box('u', 'mine', type: 'x.unknown');
      expect(mineKept.toRaw().text, settledFrom(bare, theirsU, mineKept).toRaw().text);
      expect(otherKept.toRaw().text, settledFrom(theirsU, bare, otherKept).toRaw().text);
      final both = placeBoth(p, 'u');
      expect(both.nodes.length, 2);
      final added = both.nodes[1] as BoxRecord;
      expect(added.data!.text, theirsU.data!.text);
      expect(added.snapshotText, theirsU.snapshotText);
      expect(boxOf(both, 'u').data!.text, mineU.data!.text);
    });

    test('keeping a box after a delete conflict, and deleting it', () {
      final d = a.withConflict(BoxConflict.deleted(at: 2));
      final p = pageOf([d]);
      expect(boxOf(keepBox(p, 'a'), 'a').toRaw().text, a.toRaw().text);
      expect(deleteBox(p, 'a').nodes, isEmpty);
      expect(keepOther(p, 'a'), same(p));
      expect(placeBoth(p, 'a'), same(p));
    });

    test('a deletion recorded before another version: the version shows first, Delete it waits for it (storage R-2)', () {
      // A delete-versus-edit conflict, then a conflict copy with another edit.
      BoxRecord edit(String text) => a.withContent(data: RawJson.encode(text), dataVersion: 1, snapshotText: 'snap:$text', newRev: 'r-$text');
      final mine = edit('mine').withConflict(BoxConflict.deleted(at: 2));
      final copyEdit = edit('copy');
      final merged = mergeConflictCopy(pageOf([mine]), pageOf([copyEdit]), registry(), copyTime: 7, topOfChain: false).page;
      final flagged = boxOf(merged, 'a');
      final deletion = flagged.conflicts.first;
      expect(deletion.deleted, isTrue, reason: 'the merge keeps the deletion first');
      expect(flagged.conflicts, hasLength(2));
      final version = flagged.conflicts[1];
      expect(nextBoxConflict(flagged), version);
      final issue = pageIssues(merged, canOpen: (_) => true).single;
      expect(issue.kind, PageIssueKind.conflict);
      expect(issue.conflict, version);
      expect(issue.otherPlaceable, isTrue);
      // Delete it is refused while the other version is unresolved, chosen or not.
      expect(deleteBoxAllowed(flagged), isFalse);
      expect(deleteBox(merged, 'a'), same(merged));
      expect(deleteBox(merged, 'a', conflict: deletion), same(merged));
      expect(deleteBox(merged, 'a', conflict: version), same(merged));
      // The defaults settle the shown version first.
      expect(boxOf(keepMine(merged, 'a'), 'a').conflicts, [deletion]);
      final theirs = keepOther(merged, 'a');
      expect(boxOf(theirs, 'a').data!.decode(), 'copy');
      expect(boxOf(theirs, 'a').conflicts, [deletion]);
      // The deletion then shows, and Delete it applies.
      final next = pageIssues(theirs, canOpen: (_) => true).single;
      expect(next.kind, PageIssueKind.deleteConflict);
      expect(deleteBoxAllowed(boxOf(theirs, 'a'), conflict: next.conflict), isTrue);
      expect(deleteBox(theirs, 'a', conflict: next.conflict).nodes, isEmpty);
      // Keep the box instead keeps the chosen version, through the file too.
      final kept = viaFile(keepBox(theirs, 'a'));
      expect(boxOf(kept, 'a').isConflicted, isFalse);
      expect(boxOf(kept, 'a').data!.decode(), 'copy');
      // The other version survives the file while it is pending.
      expect(boxOf(viaFile(merged), 'a').conflicts, flagged.conflicts);
    });

    test('Delete it needs the deletion to be the only distinct record, and every entry readable (storage R-2)', () {
      final d1 = BoxConflict.deleted(at: 2);
      final d2 = BoxConflict.deleted(at: 3);
      // A repeated record counts once.
      final twice = pageOf([a.withConflicts([d1, d1])]);
      expect(deleteBox(twice, 'a').nodes, isEmpty);
      // Two distinct deletions: Keep the box settles the first, then Delete it.
      final both = pageOf([a.withConflicts([d1, d2])]);
      expect(deleteBox(both, 'a'), same(both));
      expect(deleteBox(both, 'a', conflict: d1), same(both));
      final one = keepBox(both, 'a', conflict: d1);
      expect(boxOf(one, 'a').conflicts, [d2]);
      expect(deleteBox(one, 'a').nodes, isEmpty);
      // A record that isn't on the box, or no record at all, deletes nothing.
      final single = pageOf([a.withConflict(d1)]);
      expect(deleteBox(single, 'a', conflict: d2), same(single));
      final plain = pageOf([a]);
      expect(deleteBox(plain, 'a'), same(plain));
      // A deletion record that also carries a node is not a plain deletion.
      final odd = BoxConflict.tryRead(RawJson.trusted('{"deleted":true,"node":${box('a', 'x').toRaw().text},"at":4}'))!;
      final withNode = pageOf([a.withConflict(odd)]);
      expect(deleteBox(withNode, 'a'), same(withNode));
      // An entry this build can't read: nothing is settled, nothing dropped.
      for (final array in ['[{"deleted":true,"at":2},{"future":1}]', '[{"deleted":true,"at":2},7]']) {
        final raw = readPage(writePage(single).replaceFirst('[{"deleted":true,"at":2}]', array));
        expect(boxOf(raw, 'a').conflicts, [d1], reason: array);
        expect(deleteBoxAllowed(boxOf(raw, 'a')), isFalse, reason: array);
        expect(deleteBox(raw, 'a'), same(raw), reason: array);
        expect(writePage(deleteBox(raw, 'a', conflict: d1)), contains(array), reason: array);
      }
    });

    test('an entry this build can’t read: no choice settles anything (storage R-2, invariant 2)', () {
      final d1 = BoxConflict.deleted(at: 2);
      for (final first in [d1, conflict]) {
        final known = writePage(pageOf([a.withConflict(first)]));
        final recorded = '[${first.raw.text}]';
        expect(known, contains(recorded));
        for (final unknown in ['{"future":1}', '7']) {
          final array = '[${first.raw.text},$unknown]';
          final text = known.replaceFirst(recorded, array);
          final p = readPage(text);
          final choices = <String, NotedPage Function()>{
            'keepMine': () => keepMine(p, 'a', codec: _plain, device: 'ME', at: 50),
            'keepMine with the record': () => keepMine(p, 'a', conflict: first),
            'keepBox': () => keepBox(p, 'a'),
            'keepOther': () => keepOther(p, 'a', codec: _plain),
            'placeBoth': () => placeBoth(p, 'a', codec: _plain),
            'deleteBox': () => deleteBox(p, 'a'),
            'acceptMerged': () => acceptMerged(p, 'a', _plain, 'merged'),
          };
          for (final MapEntry(key: name, value: choose) in choices.entries) {
            final r = choose();
            final why = '$name, ${first.deleted ? 'deletion' : 'version'}, $unknown';
            expect(r, same(p), reason: why);
            expect(writePage(r), contains(array), reason: why);
          }
        }
      }
    });

    test('an ambiguous entry: no choice settles anything (storage R-2, discovery D-1)', () {
      final node = box('a', 'unseen').toRaw().text;
      for (final entry in [
        '{"deleted":true,"node":$node,"at":4}',
        '{"deleted":true,"node":null,"at":4}',
        '{"node":7,"at":4}',
      ]) {
        final first = BoxConflict.tryRead(RawJson.trusted(entry));
        expect(first, isNotNull, reason: entry);
        final p = readPage(writePage(pageOf([a.withConflict(first!)])));
        expect(writePage(p), contains('[$entry]'), reason: entry);
        expect(conflictsAllReadable(boxOf(p, 'a')), isFalse, reason: entry);
        final choices = <String, NotedPage Function()>{
          'keepBox': () => keepBox(p, 'a'),
          'keepBox with the record': () => keepBox(p, 'a', conflict: first),
          'keepMine': () => keepMine(p, 'a', codec: _plain, device: 'ME', at: 50),
          'keepOther': () => keepOther(p, 'a', codec: _plain),
          'placeBoth': () => placeBoth(p, 'a', codec: _plain),
          'deleteBox': () => deleteBox(p, 'a'),
          'acceptMerged': () => acceptMerged(p, 'a', _plain, 'merged'),
        };
        for (final MapEntry(key: name, value: choose) in choices.entries) {
          final r = choose();
          expect(r, same(p), reason: '$name, $entry');
          expect(writePage(r), contains('[$entry]'), reason: '$name, $entry');
        }
      }
    });

    test('blocksAiWrite: a conflict, an unreadable recorded version or one with a field twice; not a landed mark or none (area 2 R-6)', () {
      BoxRecord recorded(String field) {
        final fields = a.fields.set('noted', a.noted.set('conflicts', RawJson.trusted(field)).toRaw());
        return BoxRecord.tryRead(fields, fields.toRaw())!;
      }

      final other = commitBox(a, _plain, 'other').toRaw().text;
      expect(blocksAiWrite(a), isFalse);
      expect(blocksAiWrite(recorded('[]')), isFalse);
      expect(blocksArchiveCopy(pageOf([a])), isFalse);
      for (final field in [
        '[{"node":$other,"at":4}]',
        '[{"at":5,"variant":{"text":"only here"}}]',
        '[{"node":$other,"at":4},{"at":5,"variant":{}}]',
        '[{"node":$other,"at":4,"at":4}]',
        '[7]',
        '{}',
        'null',
      ]) {
        final box = recorded(field);
        expect(blocksAiWrite(box), isTrue, reason: field);
        expect(blocksArchiveCopy(pageOf([box])), isTrue, reason: field);
      }
    });

    test('a field twice in an entry or its recorded node: kept as written, never settled or promoted', () {
      final other = commitBox(a, _plain, 'unseen').toRaw().text;
      final twice = '{"text":"only here",${other.substring(1)}';
      final deep = other.replaceFirst('"noted":{', '"noted":{"rev":"r-only",');
      for (final entry in [
        '{"node":$other,"node":$twice,"at":4}',
        r'{"node":' + other + r',"n\u006fde":null,"at":4}',
        '{"deleted":true,"deleted":false,"at":4}',
        '{"node":$twice,"at":4}',
        '{"node":$deep,"at":4}',
      ]) {
        expect(BoxConflict.tryRead(RawJson.trusted(entry)), isNull, reason: entry);
        final fields = a.fields.set('noted', a.noted.set('conflicts', RawJson.trusted('[$entry]')).toRaw());
        final p = readPage(writePage(pageOf([BoxRecord.tryRead(fields, fields.toRaw())!])));
        expect(writePage(p), contains('[$entry]'), reason: entry);
        expect(conflictsAllReadable(boxOf(p, 'a')), isFalse, reason: entry);
        final choices = <String, NotedPage Function()>{
          'keepBox': () => keepBox(p, 'a'),
          'keepMine': () => keepMine(p, 'a', codec: _plain, device: 'ME', at: 50),
          'keepOther': () => keepOther(p, 'a', codec: _plain),
          'placeBoth': () => placeBoth(p, 'a', codec: _plain),
          'deleteBox': () => deleteBox(p, 'a'),
          'acceptMerged': () => acceptMerged(p, 'a', _plain, 'merged'),
        };
        for (final MapEntry(key: name, value: choose) in choices.entries) {
          expect(choose(), same(p), reason: '$name, $entry');
        }
      }
    });

    test('acceptMerged commits through the codec as one new revision', () {
      final r = acceptMerged(page, 'a', _plain, 'merged', device: 'ME', at: 50);
      final m = boxOf(r, 'a');
      expect(m.data!.decode(), 'merged');
      expect(m.snapshotText, 'snap:merged');
      expect(m.rev, isNot(a.rev));
      expect(m.baseRev, a.rev);
      expect(m.isConflicted, isFalse);
    });

    test('acceptMerged refuses a box whose data version the codec does not read', () {
      final newer = BoxRecord.create(
        id: 'a',
        typeId: 'test.plain',
        dataVersion: 2,
        bounds: const Bounds(0, 0, 100, 50),
        data: RawJson.encode('from v2'),
        snapshotText: 'snap:from v2',
        rev: 'r-a2',
      ).withConflict(BoxConflict.other(node: box('a', 'theirs').toRaw(), at: 5));
      final p = pageOf([newer]);
      expect(acceptMerged(p, 'a', _plain, 'merged'), same(p));
    });

    test('only the resolved conflict goes; the next one shows', () {
      final second = BoxConflict.other(node: box('a', 'third').toRaw(), at: 9);
      final p = pageOf([conflicted.withConflict(second)]);
      final r = keepMine(p, 'a');
      expect(boxOf(r, 'a').conflicts, [second]);
      expect(boxOf(keepOther(p, 'a'), 'a').conflicts, [second]);
    });

    test('keepOther keeps a landed marker that was on this box', () {
      final p = pageOf([conflicted.withLanded(BoxLanded(at: 4))]);
      expect(boxOf(keepOther(p, 'a'), 'a').landed, BoxLanded(at: 4));
    });

    test('keepOther doesn\'t bring back a marker the recorded version carried', () {
      final marked = other.withLanded(BoxLanded(at: 3));
      final p = pageOf([a.withConflict(BoxConflict.other(node: marked.toRaw(), at: 8))]);
      expect(boxOf(keepOther(p, 'a'), 'a').landed, isNull);
    });

    test('clearLanded', () {
      final p = pageOf([a.withLanded(BoxLanded(at: 4))]);
      expect(boxOf(clearLanded(p, 'a'), 'a').toRaw().text, a.toRaw().text);
    });
  });
}
