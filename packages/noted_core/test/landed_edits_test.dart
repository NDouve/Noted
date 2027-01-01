// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// recordLostEdits and settledInFile: a landed recovery page that another
// writer overwrote right after landing becomes a version conflict (0130).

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
  MergeResult<String> merge(String base, String mine, String theirs) => const Conflicted();
}

const _plain = _Codec();

BoxRecord box(String id, String data, {Bounds? at, String type = 'test.plain'}) => BoxRecord.create(
  id: id,
  typeId: type,
  dataVersion: 1,
  bounds: at ?? const Bounds(0, 0, 100, 50),
  data: RawJson.encode(data),
  snapshotText: 'snap:$data',
  rev: 'r-$id',
);

BoxRecord edit(BoxRecord b, String data) => commitBox(b, _plain, data);

NotedPage pageOf(List<CanvasNode> nodes, {String title = 'T'}) {
  var p = NotedPage.create(PageMeta.create(id: 'p', title: title, order: 0));
  for (final n in nodes) {
    p = p.insertNode(n);
  }
  return p;
}

BoxRecord boxOf(NotedPage p, String id) => p.node(id)! as BoxRecord;
List<String> ids(NotedPage p) => [for (final n in p.nodes) n.id];
String text(NotedPage p) => writePage(p);

NotedPage fix(NotedPage base, NotedPage mine, NotedPage landed, NotedPage now, {bool structure = true}) =>
    recordLostEdits(base, mine, landed, now, at: 500, structure: structure).page;

void main() {
  final a = box('a', 'one');
  final b = box('b', 'two');
  final c = box('c', 'three');
  final base = pageOf([a, b, c]);
  final a1 = edit(a, 'mine');
  final mineA = pageOf([a1, b, c]);

  group('recordLostEdits: a recorded version this build can not read', () {
    const newer = '{"at":5,"variant":{"text":"only here"}}';
    BoxRecord records(BoxRecord x) {
      final fields = x.fields.set('noted', x.noted.set('conflicts', RawJson.trusted('[$newer]')).toRaw());
      return BoxRecord.tryRead(fields, fields.toRaw())!;
    }

    bool lost(NotedPage base, NotedPage mine, NotedPage landed, NotedPage now) =>
        recordLostEdits(base, mine, landed, now, at: 500).recordsLost;

    test('one of mine that the file read back lost is reported; one it holds is not', () {
      final mine = pageOf([records(a1), b, c]);
      expect(lost(base, mine, mine, base), isTrue);
      expect(lost(base, mine, mine, pageOf([a1, b, c])), isTrue);
      expect(lost(base, mine, mine, mine), isFalse);
      // The base had it: another writer settled it.
      expect(lost(pageOf([records(a), b, c]), mine, mine, pageOf([a1, b, c])), isFalse);
    });

    test('one of the file is never dropped by recording the landed version unnoticed', () {
      final now = pageOf([records(edit(a, 'theirs')), b, c]);
      expect(lost(base, mineA, mineA, now), isTrue);
    });

    test('a deletion that carries a node is not held by a plain deletion', () {
      BoxRecord field(BoxRecord x, String f) {
        final fields = x.fields.set('noted', x.noted.set('conflicts', RawJson.trusted(f)).toRaw());
        return BoxRecord.tryRead(fields, fields.toRaw())!;
      }

      final mine = pageOf([field(a1, '[{"deleted":true,"node":${edit(a, 'B').toRaw().text},"at":5}]'), b, c]);
      final now = pageOf([field(a1, '[{"deleted":true,"at":5}]'), b, c]);
      // It is recorded beside the plain one, as written.
      expect(lost(base, mine, mine, now), isFalse);
      expect(
        boxOf(fix(base, mine, mine, now), 'a').conflicts.map((k) => k.raw.text),
        unorderedEquals([
          boxOf(mine, 'a').conflicts.single.raw.text,
          boxOf(now, 'a').conflicts.single.raw.text,
        ]),
      );
      expect(lost(base, mine, mine, mine), isFalse);
    });

    test('nothing unreadable: nothing is reported', () {
      expect(lost(base, mineA, mineA, base), isFalse);
      expect(lost(base, mineA, mineA, mineA), isFalse);
    });
  });

  group('recordLostEdits: boxes', () {
    test('content put back as it was is recorded, the other version displayed', () {
      final r = fix(base, mineA, mineA, base);
      final x = boxOf(r, 'a');
      expect(x.rev, a.rev);
      expect(x.conflicts, hasLength(1));
      expect(x.conflicts.single.node!.text, a1.toRaw().text);
      expect(x.conflicts.single.at, 500);
    });

    test('a version not derived from it is recorded', () {
      final a2 = edit(a, 'theirs');
      final r = fix(base, mineA, mineA, pageOf([a2, b, c]));
      expect(boxOf(r, 'a').rev, a2.rev);
      expect(boxOf(r, 'a').conflicts.single.node!.text, a1.toRaw().text);
    });

    test('the same version or one derived from it records nothing', () {
      expect(identical(fix(base, mineA, mineA, mineA), mineA), isTrue);
      final more = pageOf([edit(a1, 'more'), b, c]);
      expect(identical(fix(base, mineA, mineA, more), more), isTrue);
    });

    test('a box at the same rev with other content is recorded, not "the same version"', () {
      BoxRecord sameRev(String data) => BoxRecord.create(
        id: 'a',
        typeId: 'test.plain',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 50),
        data: RawJson.encode(data),
        snapshotText: 'snap:$data',
        rev: a.rev!,
      );
      final mine = pageOf([sameRev('mine'), b, c]);
      final now = pageOf([sameRev('theirs'), b, c]);
      final r = fix(base, mine, mine, now);
      expect(identical(r, now), isFalse);
      final x = boxOf(r, 'a');
      expect(x.data!.decode(), 'theirs');
      expect(x.conflicts.single.node!.text, mine.node('a')!.toRaw().text);
    });

    // Run-diff-2 R-6 and area-3 R-1: neither a box based on its own revision
    // nor two boxes based on each other is an ancestry.
    BoxRecord based(String rev, String baseRev, String data) =>
        BoxRecord.create(
          id: 'a',
          typeId: 'test.plain',
          dataVersion: 1,
          bounds: const Bounds(0, 0, 100, 50),
          data: RawJson.encode(data),
          snapshotText: 'snap:$data',
          rev: baseRev,
        ).withContent(data: RawJson.encode(data), dataVersion: 1, snapshotText: 'snap:$data', newRev: rev);

    test('a box whose base revision is its own is not derived from the landed one: it is recorded', () {
      final mine = pageOf([based('r1', 'r0', 'mine'), b, c]);
      final now = pageOf([based('r1', 'r1', 'theirs'), b, c]);
      final x = boxOf(fix(base, mine, mine, now), 'a');
      expect(x.data!.decode(), 'theirs');
      expect(x.conflicts.single.node!.text, mine.node('a')!.toRaw().text);
    });

    test('a box and the landed one that name each other as base: the landed one is recorded', () {
      final mine = pageOf([based('r1', 'r2', 'mine'), b, c]);
      final now = pageOf([based('r2', 'r1', 'theirs'), b, c]);
      final x = boxOf(fix(base, mine, mine, now), 'a');
      expect(x.data!.decode(), 'theirs');
      expect(x.conflicts.single.node!.text, mine.node('a')!.toRaw().text);
    });

    test('an edit of another box, or of the box already conflicted, changes nothing', () {
      final other = pageOf([a1, edit(b, 'x'), c]);
      expect(identical(fix(base, mineA, mineA, other), other), isTrue);
    });

    test('a box only the other writer changed (content put back is not mine) is left', () {
      // Mine changed only a's position; the other writer's content stays, no record.
      final moved = pageOf([a.withBounds(const Bounds(5, 5, 100, 50)), b, c]);
      final a2 = edit(a, 'theirs');
      final r = fix(base, moved, moved, pageOf([a2, b, c]));
      expect(boxOf(r, 'a').conflicts, isEmpty);
      expect(boxOf(r, 'a').rev, a2.rev);
      expect(boxOf(r, 'a').bounds, const Bounds(5, 5, 100, 50));
    });

    test('a box the other writer deleted comes back flagged deleted after its predecessor', () {
      final r = fix(base, mineA, mineA, pageOf([b, c]));
      expect(ids(r), ['a', 'b', 'c']);
      final x = boxOf(r, 'a');
      expect(x.rev, a1.rev);
      expect(x.conflicts.single.deleted, isTrue);
      expect(x.conflicts.single.at, 500);

      final r2 = fix(base, mineA, mineA, pageOf([a1, c]));
      expect(ids(r2), ['a', 'c']);
      final mineB = pageOf([a, edit(b, 'x'), c]);
      final r3 = fix(base, mineB, mineB, pageOf([a, c]));
      expect(ids(r3), ['a', 'b', 'c']);
    });

    test('a flag it already carries is not added twice', () {
      final flagged = a1.withConflict(BoxConflict.deleted(at: 9));
      final landed = pageOf([flagged, b, c]);
      final mine = pageOf([flagged, b, c]);
      final r = fix(base, mine, landed, pageOf([b, c]));
      expect(boxOf(r, 'a').conflicts, hasLength(1));
      expect(boxOf(r, 'a').conflicts.single.at, 9);
    });

    test('a box mine deleted that is back is flagged deleted, once', () {
      final mine = pageOf([a, c]);
      final r = fix(base, mine, mine, base);
      expect(boxOf(r, 'b').conflicts.single.deleted, isTrue);
      expect(identical(fix(base, mine, mine, r), r), isTrue);
      // Gone in both: nothing to do.
      expect(identical(fix(base, mine, mine, mine), mine), isTrue);
    });

    test('idempotent on its own output', () {
      final a2 = edit(a, 'theirs');
      for (final now in [
        base,
        pageOf([a2, b, c]),
        pageOf([b, c]),
      ]) {
        final r1 = fix(base, mineA, mineA, now);
        final r2 = fix(base, mineA, mineA, r1);
        expect(text(r2), text(r1));
        expect(identical(r2, r1), isTrue);
      }
    });

    test('recorded versions are combined without nesting, and x never records itself', () {
      final other = edit(a, 'other');
      final cIn = BoxConflict.other(node: other.toRaw(), at: 3);
      final m = a1.withConflict(cIn);
      final mine = pageOf([m, b, c]);
      final x = edit(a, 'theirs');
      final r = fix(base, mine, mine, pageOf([x, b, c]));
      final got = boxOf(r, 'a').conflicts;
      expect(got, hasLength(2));
      expect(got[0].node!.text, a1.toRaw().text); // the version, no conflicts of its own
      expect(got[1].node!.text, other.toRaw().text);
      expect(got[0].node!.text.contains('"conflicts"'), isFalse);
      // x is a version recorded in what landed: it stays displayed, not recorded again.
      final xr = pageOf([other, b, c]);
      final r2 = fix(base, mine, mine, xr);
      expect(boxOf(r2, 'a').conflicts.map((k) => k.node!.text), [a1.toRaw().text]);
    });

    test('a version recorded in what landed is combined even when x is derived from it', () {
      final other = edit(a, 'other');
      final m = a1.withConflict(BoxConflict.other(node: other.toRaw(), at: 3));
      final mine = pageOf([m, b, c]);
      final x = edit(a1, 'further');
      final r = fix(base, mine, mine, pageOf([x, b, c]));
      expect(boxOf(r, 'a').conflicts.single.node!.text, other.toRaw().text);
    });

    test('version records go before a deleted record', () {
      final m = a1.withConflict(BoxConflict.deleted(at: 4));
      final mine = pageOf([m, b, c]);
      final r = fix(base, mine, mine, pageOf([edit(a, 'theirs'), b, c]));
      final got = boxOf(r, 'a').conflicts;
      expect(got, hasLength(2));
      expect(got.first.deleted, isFalse);
      expect(got.last.deleted, isTrue);
    });

    test('a version recorded after an existing deleted record still goes before it', () {
      final x = edit(a, 'theirs').withConflict(BoxConflict.deleted(at: 4));
      final r = fix(base, mineA, mineA, pageOf([x, b, c]));
      final got = boxOf(r, 'a').conflicts;
      expect(got, hasLength(2));
      expect(got.first.deleted, isFalse);
      expect(got.last.deleted, isTrue);
    });

    test('revision guards: a box without revs is compared by content', () {
      BoxRecord strip(BoxRecord x) {
        final t = x.toRaw().text.replaceAll(RegExp(r'"rev":"[^"]*",?'), '');
        return BoxRecord.tryRead(RawObject.parse(t), RawJson.trusted(t))!;
      }

      final plain = pageOf([strip(a), b, c]);
      final mine = pageOf([strip(a1), b, c]);
      expect(boxOf(mine, 'a').rev, isNull);
      // The same content: nothing recorded. Different content: recorded.
      expect(identical(fix(plain, mine, mine, mine), mine), isTrue);
      final r = fix(plain, mine, mine, plain);
      expect(boxOf(r, 'a').conflicts, hasLength(1));
    });

    test('unknown box types pass byte for byte, undecoded', () {
      final u = box('u', 'raw', type: 'future.thing');
      final u1 = u.withContent(data: RawJson.encode('mine'), dataVersion: 1, snapshotText: 's', newRev: 'r2');
      final b0 = pageOf([u, b]);
      final mine = pageOf([u1, b]);
      final r = fix(b0, mine, mine, b0);
      final x = boxOf(r, 'u');
      expect(x.toRaw().text.contains('"conflicts"'), isTrue);
      expect(x.conflicts.single.node!.text, u1.toRaw().text);
      expect(boxOf(r, 'b').toRaw().text, b.toRaw().text);
      expect(x.data!.text, u.data!.text);
    });
  });

  group('recordLostEdits: settled by hand, and re-identified nodes', () {
    final flagged = a.withConflict(BoxConflict.deleted(at: 5));
    final baseFlag = pageOf([flagged, b, c]);

    test('Keep the box: the flag back on the restored base is removed again', () {
      final mine = pageOf([a, b, c]);
      final r = fix(baseFlag, mine, mine, baseFlag);
      expect(boxOf(r, 'a').conflicts, isEmpty);
      expect(boxOf(r, 'a').toRaw().text, a.toRaw().text);
      expect(identical(fix(baseFlag, mine, mine, r), r), isTrue);
    });

    test('Keep the other version: the box restored as in the base takes mine\'s version', () {
      final other = edit(a, 'other');
      final shown = a.withConflict(BoxConflict.other(node: other.toRaw(), at: 5));
      final b0 = pageOf([shown, b, c]);
      final mine = pageOf([other, b, c]);
      final r = fix(b0, mine, mine, b0);
      expect(boxOf(r, 'a').rev, other.rev);
      expect(boxOf(r, 'a').conflicts, isEmpty);
    });

    test('Delete it: the box restored as in the base is deleted again', () {
      final mine = pageOf([b, c]);
      final r = fix(baseFlag, mine, mine, baseFlag);
      expect(ids(r), ['b', 'c']);
      expect(identical(fix(baseFlag, mine, mine, r), r), isTrue);
    });

    test('Delete it: a box the other writer changed since is flagged, not deleted', () {
      final mine = pageOf([b, c]);
      final now = pageOf([edit(a, 'theirs').withConflict(BoxConflict.deleted(at: 6)), b, c]);
      expect(ids(fix(baseFlag, mine, mine, now)), ['a', 'b', 'c']);
    });

    test('a flag settled by hand is removed from a box the other writer changed, a recorded version stays', () {
      final mine = pageOf([a, b, c]);
      final other = edit(a, 'other');
      final settledFlag = boxOf(baseFlag, 'a').conflicts.firstWhere((k) => k.deleted);
      final now = pageOf([
        edit(a, 'theirs').withConflict(BoxConflict.other(node: other.toRaw(), at: 7)).withConflict(settledFlag),
        b,
        c,
      ]);
      final r = fix(baseFlag, mine, mine, now);
      expect(boxOf(r, 'a').conflicts.any((k) => k.deleted), isFalse);
      expect(boxOf(r, 'a').conflicts, hasLength(1));
    });

    test('a newer deletion by another writer stands after a flag settled by hand', () {
      final mine = pageOf([a, b, c]);
      final settledFlag = boxOf(baseFlag, 'a').conflicts.firstWhere((k) => k.deleted);
      final newer = BoxConflict.deleted(at: settledFlag.at + 4);
      final now = pageOf([edit(a, 'theirs').withConflict(settledFlag).withConflict(newer), b, c]);
      final r = fix(baseFlag, mine, mine, now);
      expect(boxOf(r, 'a').conflicts.where((k) => k.deleted), [newer]);
    });

    test('x\'s own version is judged by revision, not raw text', () {
      final v = edit(a, 'other');
      final m = a1.withConflict(BoxConflict.other(node: v.toRaw(), at: 3));
      final mine = pageOf([m, b, c]);
      final now = pageOf([v.withBounds(const Bounds(9, 9, 100, 50)), b, c]);
      final r = fix(base, mine, mine, now);
      expect(boxOf(r, 'a').conflicts.map((k) => k.node!.text), [a1.toRaw().text]);
    });

    test('a node the merge kept under a new id is still mine\'s edit', () {
      ForeignNode foreign(String id) => ForeignNode.read(
        RawJson.trusted('{"id":"$id","type":"group","x":0,"y":0,"width":10,"height":10,"label":"f"}'),
        fallbackId: id,
      );
      final empty = NotedPage.create(base.meta);
      final mine = pageOf([a1]);
      final file = pageOf([foreign('a')]);
      final landed = mergeConflictCopy(file, mine, CodecRegistry()..register(_plain), copyTime: 1, topOfChain: false, forRecovery: true).page;
      expect(landed.nodes, hasLength(2));
      final r = recordLostEdits(empty, mine, landed, file, at: 9, structure: false).page;
      expect(r.nodes.whereType<BoxRecord>().map((x) => x.rev), contains(a1.rev), reason: 'the box is back');
      final again = recordLostEdits(empty, mine, landed, r, at: 9, structure: false).page;
      expect(identical(again, r), isTrue);
    });

    test('a sibling of the file does not stand for the box the merge moved to a new id', () {
      final f = ForeignNode.read(
        const RawJson.trusted('{"id":"a","type":"group","x":0,"y":0,"width":10,"height":10,"label":"f"}'),
        fallbackId: 'a',
      );
      final empty = NotedPage.create(base.meta);
      final kept = a1.withConflict(BoxConflict.other(node: edit(a, 'other').toRaw(), at: 3));
      final mine = pageOf([kept]);
      final file = pageOf([a1.withId('y'), f]);
      final landed = mergeConflictCopy(file, mine, CodecRegistry()..register(_plain), copyTime: 1, topOfChain: false, forRecovery: true).page;
      expect(landed.nodes, hasLength(3));
      final r = recordLostEdits(empty, mine, landed, file, at: 9, structure: false).page;
      expect(
        r.nodes.whereType<BoxRecord>().where((x) => x.conflicts.any((c) => c.node == kept.conflicts.single.node)),
        hasLength(1),
        reason: 'the box is back with its recorded version',
      );
    });

    test('a page that would be nested deeper than the reader goes is reported as lost', () {
      BoxRecord deep(int depth, String rev) => a.withContent(
        data: RawJson.trusted('${'[' * depth}1${']' * depth}'),
        dataVersion: 1,
        snapshotText: rev,
        newRev: rev,
      );
      final mine = pageOf([deep(506, 'm1'), b, c]);
      final now = pageOf([deep(1, 't1'), b, c]);
      final r = recordLostEdits(base, mine, mine, now, at: 9);
      expect(() => readPage(text(r.page)), throwsA(isA<PageFormatException>()));
      expect(r.recordsLost, isTrue);
    });
  });

  group('recordLostEdits: position, order and header', () {
    test('mine\'s bounds and fixed height are put back, with no conflict', () {
      final moved = b.withBounds(const Bounds(40, 40, 120, 80)).withFixedHeight(true);
      final mine = pageOf([a, moved, c]);
      final r = fix(base, mine, mine, base);
      expect(boxOf(r, 'b').bounds, const Bounds(40, 40, 120, 80));
      expect(boxOf(r, 'b').fixedHeight, isTrue);
      expect(boxOf(r, 'b').conflicts, isEmpty);
      expect(identical(fix(base, mine, mine, r), r), isTrue);
    });

    test('a geometry change mine did not make is the other writer\'s', () {
      final now = pageOf([a, b.withBounds(const Bounds(9, 9, 100, 50)), c]);
      expect(boxOf(fix(base, mineA, mineA, now), 'b').bounds, const Bounds(9, 9, 100, 50));
    });

    test('a geometry put back goes on a flagged or conflicted box too', () {
      final m = a1.withBounds(const Bounds(7, 7, 100, 50));
      final mine = pageOf([m, b, c]);
      final x = edit(a, 'theirs');
      final r = fix(base, mine, mine, pageOf([x, b, c]));
      expect(boxOf(r, 'a').bounds, const Bounds(7, 7, 100, 50));
      expect(boxOf(r, 'a').conflicts, hasLength(1));
    });

    test('an order mine changed is put back; not when only the other writer reordered', () {
      final mine = pageOf([c, a, b]);
      final r = fix(base, mine, mine, base);
      expect(ids(r), ['c', 'a', 'b']);
      expect(identical(fix(base, mine, mine, r), r), isTrue);
      // Mine didn't reorder: the order now is the other writer's.
      final now = pageOf([b, a1, c]);
      expect(identical(fix(base, mineA, mineA, now), now), isTrue);
    });

    test('a restack (a brought to front) overwritten after landing is put back (0156)', () {
      final mine = base.moveNode('a', stackTarget(base, 'a', StackMove.front)!);
      expect(ids(mine), ['b', 'c', 'a']);
      final r = fix(base, mine, mine, base);
      expect(ids(r), ['b', 'c', 'a']);
      expect(identical(fix(base, mine, mine, r), r), isTrue);
    });

    test('order is put back after a deleted box is put back', () {
      final mine = pageOf([c, a1, b]);
      final r = fix(base, mine, mine, pageOf([b, c]));
      expect(ids(r), ['c', 'a', 'b']);
    });

    test('a title and a top-level field mine changed are put back', () {
      final mine = pageOf([a, b, c], title: 'Mine');
      final r = fix(base, mine, mine, base);
      expect(r.meta.title, 'Mine');
      expect(identical(fix(base, mine, mine, r), r), isTrue);
      // The other writer's title is kept when mine didn't change it.
      final now = pageOf([a, b, c], title: 'Theirs');
      expect(fix(base, mineA, mineA, now).meta.title, 'Theirs');
    });

    test('structure: false leaves positions, order and header', () {
      final moved = b.withBounds(const Bounds(40, 40, 120, 80));
      final mine = pageOf([c, a, moved], title: 'Mine');
      final r = fix(NotedPage.create(base.meta), mine, mine, base, structure: false);
      expect(ids(r), ['a', 'b', 'c']);
      expect(boxOf(r, 'b').bounds, b.bounds);
      expect(r.meta.title, 'T');
    });
  });

  group('recordLostEdits: a version recorded inside another', () {
    // A version of box 'a' as stored.
    BoxRecord rec(String data, {required String rev}) =>
        readNode(
              RawJson.trusted(
                '{"id":"a","type":"text","x":0,"y":0,"width":100,"height":50,"text":"snap:$data",'
                '"noted":{"type":"test.plain","v":1,"rev":"$rev","data":"$data"}}',
              ),
              fallbackId: 'a',
            )
            as BoxRecord;

    // Codex 2026-12-17 design-review-3 R-2: A records B, which records others,
    // and the file shows B without them. What B records goes on the file's box
    // itself, as settling B would put it (0320); a second pass, over the saved
    // page, adds nothing.
    ({BoxRecord first, BoxRecord second}) shownBare(BoxRecord nested, BoxRecord shown) {
      final mine = pageOf([a1.withConflict(BoxConflict.other(node: nested.toRaw(), at: 3))]);
      final first = readPage(writePage(fix(base, mine, mine, pageOf([shown]))));
      return (first: boxOf(first, 'a'), second: boxOf(readPage(writePage(fix(base, mine, mine, first))), 'a'));
    }

    test('a recorded version that records another: shown bare in the file, the nested record survives', () {
      final c = rec('C', rev: 'rC');
      final b = rec('B', rev: 'rB');
      final r = shownBare(b.withConflict(BoxConflict.other(node: c.toRaw(), at: 2)), b);
      expect(r.first.conflicts.map((k) => k.node), [a1.toRaw(), c.toRaw()]);
      expect(r.second.toRaw(), r.first.toRaw());
    });

    test('two levels down, and the file shows the second version: the third is recorded once', () {
      final d = rec('D', rev: 'rD');
      final c = rec('C', rev: 'rC');
      final withD = c.withConflict(BoxConflict.other(node: d.toRaw(), at: 1));
      final b = rec('B', rev: 'rB').withConflicts([
        BoxConflict.other(node: withD.toRaw(), at: 2),
        BoxConflict.other(node: d.toRaw(), at: 1),
      ]);
      final r = shownBare(b, rec('B', rev: 'rB').withConflict(BoxConflict.other(node: c.toRaw(), at: 2)));
      expect(r.first.conflicts.map((k) => k.node).where((n) => n == d.toRaw()), hasLength(1));
      expect(r.first.noted['conflicts']!.text, contains(d.toRaw().text));
      expect(r.second.toRaw(), r.first.toRaw());
    });

    test('run-diff-7 R-3: an entry this build can\'t read inside the shown version is kept by its bytes', () {
      const future = '{"future":true}';
      final b = rec('B', rev: 'rB');
      final opaque = readNode(
        RawJson.trusted(b.toRaw().text.replaceFirst('"noted":{', '"noted":{"conflicts":[$future],')),
        fallbackId: 'a',
      ) as BoxRecord;
      final r = shownBare(opaque, b);
      expect(r.first.conflicts.map((k) => k.node), contains(opaque.toRaw()), reason: 'B is recorded whole');
      expect(r.second.toRaw(), r.first.toRaw());
    });

    test('a merge that shows the recorded version without what it records is a loss', () {
      final c = rec('C', rev: 'rC');
      final b = rec('B', rev: 'rB');
      final nested = b.withConflict(BoxConflict.other(node: c.toRaw(), at: 2));
      final mine = pageOf([a1.withConflict(BoxConflict.other(node: nested.toRaw(), at: 3))]);
      final theirs = pageOf([a]);
      String? lost(BoxRecord merged) => mergeLosesRecord(base: null, mine: mine, theirs: theirs, merged: pageOf([merged]));
      expect(lost(b), isNotNull);
      expect(lost(b.withConflict(BoxConflict.other(node: c.toRaw(), at: 2))), isNull);
      expect(lost(b.withConflict(BoxConflict.other(node: c.toRaw(), at: 9))), isNull, reason: 'an equal record');
    });

    // Codex 2026-12-29 discovery-2 R-5: settling B drops a plain deletion it
    // records (0320), so the check of the merge doesn't ask for it either.
    test('the shown version recorded a plain deletion: the merge that leaves it out loses nothing', () {
      final b = rec('B', rev: 'rB');
      final nested = b.withConflict(BoxConflict.deleted(at: 2));
      final mine = pageOf([a1.withConflict(BoxConflict.other(node: nested.toRaw(), at: 3))]);
      final theirs = pageOf([b.withConflict(BoxConflict.other(node: a1.toRaw(), at: 4))]);
      final settled = settledInFile(base, mine, theirs);
      expect(boxOf(settled, 'a').snapshotText, 'snap:B');
      expect(mergeLosesRecord(base: base, mine: mine, theirs: theirs, merged: settled), isNull);
    });

    test('a deletion recorded on the box itself, or what the shown version records unreadably, is still a loss', () {
      final b = rec('B', rev: 'rB');
      String? lost(BoxRecord mine, BoxRecord merged) =>
          mergeLosesRecord(base: null, mine: pageOf([mine]), theirs: pageOf([a]), merged: pageOf([merged]));
      expect(lost(a1.withConflict(BoxConflict.deleted(at: 2)), a1), isNotNull);
      final c = rec('C', rev: 'rC');
      final both = b.withConflicts([BoxConflict.deleted(at: 2), BoxConflict.other(node: c.toRaw(), at: 1)]);
      expect(lost(a1.withConflict(BoxConflict.other(node: both.toRaw(), at: 3)), b), isNotNull, reason: 'C is lost');
      final opaque = readNode(
        RawJson.trusted(b.toRaw().text.replaceFirst('"noted":{', '"noted":{"conflicts":[{"future":true}],')),
        fallbackId: 'a',
      ) as BoxRecord;
      expect(lost(a1.withConflict(BoxConflict.other(node: opaque.toRaw(), at: 3)), b), isNotNull, reason: 'unreadable');
    });
  });

  group('recordLostEdits: foreign nodes', () {
    ForeignNode foreign(String id, String extra) => ForeignNode.read(
      RawJson.trusted('{"id":"$id","type":"group","x":0,"y":0,"width":10,"height":10,"label":"$extra"}'),
      fallbackId: id,
    );
    final f = foreign('f', 'one');
    final f1 = foreign('f', 'mine');
    final fbase = pageOf([a, f]);
    final fmine = pageOf([a, f1]);

    test('gone: back, no flag', () {
      final r = fix(fbase, fmine, fmine, pageOf([a]));
      expect(r.node('f')!.toRaw().text, f1.toRaw().text);
      expect(ids(r), ['a', 'f']);
    });

    test('a foreign node that differs is kept beside it once', () {
      final f2 = foreign('f', 'theirs');
      final now = pageOf([a, f2]);
      final r = fix(fbase, fmine, fmine, now);
      expect(r.nodes, hasLength(3));
      expect(r.nodes[1].toRaw().text, f2.toRaw().text);
      expect(r.nodes[2].toRaw().text.contains('mine'), isTrue);
      expect(r.nodes[2].id, isNot('f'));
      final again = fix(fbase, fmine, fmine, r);
      expect(again.nodes, hasLength(3));
    });

    test('a box at its id records the foreign node once', () {
      final x = box('f', 'box');
      final r = fix(fbase, fmine, fmine, pageOf([a, x]));
      expect(boxOf(r, 'f').conflicts.single.node!.text, f1.toRaw().text);
      expect(identical(fix(fbase, fmine, fmine, r), r), isTrue);
    });

    test('mine\'s box where a foreign node now stands is kept beside it once', () {
      final fb = box('f', 'x');
      final base2 = pageOf([a, fb]);
      final mine2 = pageOf([a, edit(fb, 'y')]);
      final r = fix(base2, mine2, mine2, fbase);
      expect(r.nodes, hasLength(3));
      expect(fix(base2, mine2, mine2, r).nodes, hasLength(3));
    });

    test('a foreign node mine deleted that is back stays, and is reported', () {
      final mine = pageOf([a]);
      final res = recordLostEdits(fbase, mine, mine, fbase, at: 5);
      expect(res.foreignBack, isTrue);
      expect(identical(res.page, fbase), isTrue);
    });
  });

  group('settledInFile', () {
    test('an entry holding A with an alternative C over a file holding B with A recorded keeps C', () {
      final cAlt = edit(a, 'alt');
      final mineBox = a1.withConflict(BoxConflict.other(node: cAlt.toRaw(), at: 1));
      final mine = pageOf([mineBox, b, c]);
      final bx = edit(a, 'theirs').withConflict(BoxConflict.other(node: a1.toRaw(), at: 2));
      final theirs = pageOf([bx, b, c]);
      final out = settledInFile(base, mine, theirs);
      final x = boxOf(out, 'a');
      expect(x.rev, bx.rev);
      expect(x.conflicts.map((k) => k.node!.text), [a1.toRaw().text, cAlt.toRaw().text]);
      expect(x.conflicts.every((k) => !k.node!.text.contains('"conflicts"')), isTrue);
    });

    test('mine displayed with theirs recorded matches too', () {
      final t = edit(a, 'theirs');
      final shown = a1.withConflict(BoxConflict.other(node: t.toRaw(), at: 2));
      final theirs = pageOf([shown, b, c]);
      final out = settledInFile(base, mineA, theirs);
      expect(boxOf(out, 'a').toRaw().text, shown.toRaw().text);
    });

    test('a repeat replay over a conflicted file leaves it byte for byte', () {
      final t = edit(a, 'theirs');
      final shown = t.withConflict(BoxConflict.other(node: a1.toRaw(), at: 2));
      final theirs = pageOf([shown, b, c]);
      final merged = mergePage(
        base,
        settledInFile(base, mineA, theirs),
        theirs,
        CodecRegistry()..register(_plain),
        theirsTime: 9,
        markLanded: false,
      );
      expect(text(merged.page), text(theirs));
    });

    test('a record the base already held stays settled', () {
      final t = edit(a, 'theirs');
      final held = a.withConflict(BoxConflict.other(node: t.toRaw(), at: 2));
      final baseHeld = pageOf([held, b, c]);
      // The user settled offline: mine has the box with the record gone.
      final mine = pageOf([edit(a, 'settled'), b, c]);
      final theirs = pageOf([held, b, c]);
      expect(identical(settledInFile(baseHeld, mine, theirs), mine), isTrue);
    });

    test('a move in mine survives a match', () {
      final moved = a1.withBounds(const Bounds(30, 30, 100, 50));
      final mine = pageOf([moved, b, c]);
      final bx = edit(a, 'theirs').withConflict(BoxConflict.other(node: a1.toRaw(), at: 2));
      final out = settledInFile(base, mine, pageOf([bx, b, c]));
      expect(boxOf(out, 'a').bounds, const Bounds(30, 30, 100, 50));
    });

    test('a learned deleted flag on an unrelated version keeps A recorded', () {
      final bx = edit(a, 'theirs').withConflict(BoxConflict.deleted(at: 3));
      final theirs = pageOf([bx, b, c]);
      expect(identical(settledInFile(base, mineA, theirs), mineA), isTrue);
      final merged = mergePage(
        base,
        mineA,
        theirs,
        CodecRegistry()..register(_plain),
        theirsTime: 9,
        markLanded: false,
      );
      // The ordinary merge ran: mine's A is kept (displayed), theirs recorded.
      expect(boxOf(merged.page, 'a').rev, a1.rev);
      expect(boxOf(merged.page, 'a').conflicts.any((k) => !k.deleted), isTrue);
    });

    test('a learned deleted flag on mine\'s own version matches', () {
      final shown = a1.withConflict(BoxConflict.deleted(at: 3));
      final theirs = pageOf([shown, b, c]);
      expect(boxOf(settledInFile(base, mineA, theirs), 'a').toRaw().text, shown.toRaw().text);
    });

    test('a box mine removed that theirs holds flagged deleted is put back after its predecessor', () {
      final mine = pageOf([a, c]);
      final flagged = b.withConflict(BoxConflict.deleted(at: 3));
      final theirs = pageOf([a, flagged, c]);
      final out = settledInFile(base, mine, theirs);
      expect(ids(out), ['a', 'b', 'c']);
      // Not when the base already held the flag.
      final baseFlag = pageOf([a, flagged, c]);
      expect(identical(settledInFile(baseFlag, mine, theirs), mine), isTrue);
    });

    test('nothing learned: mine itself', () {
      expect(identical(settledInFile(base, mineA, base), mineA), isTrue);
    });

    test('a foreign node kept beside its place is not kept twice', () {
      ForeignNode foreign(String id, String extra) => ForeignNode.read(
        RawJson.trusted('{"id":"$id","type":"group","x":0,"y":0,"width":10,"height":10,"label":"$extra"}'),
        fallbackId: id,
      );
      final f = foreign('f', 'one');
      final f1 = foreign('f', 'mine');
      final f2 = foreign('f', 'theirs');
      final fbase = pageOf([a, f]);
      final fmine = pageOf([a, f1]);
      final landed = fix(fbase, fmine, fmine, pageOf([a, f2]));
      final out = settledInFile(fbase, fmine, landed);
      final merged = mergePage(
        fbase,
        out,
        landed,
        CodecRegistry()..register(_plain),
        theirsTime: 9,
        markLanded: false,
      );
      expect(merged.page.nodes, hasLength(3));
    });
  });
}
