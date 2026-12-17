// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

class _Codec extends BoxCodec<String> {
  const _Codec(this.typeId, {this.merges = false});

  @override
  final String typeId;
  final bool merges;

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
      merges ? Merged('$mine+$theirs') : const Conflicted();
}

const _merging = _Codec('test.merge', merges: true);
const _plain = _Codec('test.plain');

CodecRegistry registry() => CodecRegistry()
  ..register(_merging)
  ..register(_plain);

BoxRecord box(String id, String type, String data, {Bounds? at, String? rev}) =>
    BoxRecord.create(
      id: id,
      typeId: type,
      dataVersion: 1,
      bounds: at ?? const Bounds(0, 0, 100, 50),
      data: RawJson.encode(data),
      snapshotText: 'snap:$data',
      rev: rev ?? 'r-$id',
    );

BoxRecord edit(BoxRecord b, String data) => commitBox(
  b,
  b.typeId == 'test.merge' ? _merging : _plain,
  data,
);

NotedPage pageOf(List<CanvasNode> nodes, {String title = 'T', int order = 0}) {
  var p = NotedPage.create(
    PageMeta.create(id: 'p', title: title, order: order),
  );
  for (final n in nodes) {
    p = p.insertNode(n);
  }
  return p;
}

String dataOf(CanvasNode? n) => (n as BoxRecord).data!.decode()! as String;

PageMerge merge(NotedPage base, NotedPage mine, NotedPage theirs, {int time = 1000}) =>
    mergePage(base, mine, theirs, registry(), theirsTime: time);

void main() {
  _sameRevTests();
  final a = box('a', 'test.merge', 'one');
  final b = box('b', 'test.plain', 'two');
  final base = pageOf([a, b]);

  test('nothing changed: the same nodes, written back verbatim', () {
    final r = merge(base, base, base);
    expect(r.conflictedIds, isEmpty);
    expect(writePage(r.page), writePage(base));
  });

  test('theirs-only content change is taken', () {
    final theirs = base.replaceNode(edit(a, 'their'));
    final r = merge(base, base, theirs);
    expect(dataOf(r.page.node('a')), 'their');
    expect(r.page.node('a')!.toRaw(), theirs.node('a')!.toRaw());
    expect(r.page.node('b')!.toRaw(), b.toRaw());
    expect(r.conflictedIds, isEmpty);
  });

  test('mine-only content change is kept', () {
    final mine = base.replaceNode(edit(b, 'mine'));
    final r = merge(base, mine, base);
    expect(dataOf(r.page.node('b')), 'mine');
    expect(r.conflictedIds, isEmpty);
  });

  test('both changed with a merging codec: merged through the codec', () {
    final mine = base.replaceNode(edit(a, 'mine'));
    final theirs = base.replaceNode(edit(a, 'their'));
    final r = merge(base, mine, theirs);
    final m = r.page.node('a')! as BoxRecord;
    expect(dataOf(m), 'mine+their');
    expect(m.snapshotText, 'snap:mine+their');
    expect(m.rev, isNot((mine.node('a')! as BoxRecord).rev));
    expect(m.isConflicted, isFalse);
    expect(r.conflictedIds, isEmpty);
  });

  test('both changed with the default codec: conflicted, theirs stored verbatim', () {
    final mine = base.replaceNode(edit(b, 'mine'));
    final theirs = base.replaceNode(edit(b, 'their'));
    final r = merge(base, mine, theirs, time: 4242);
    final m = r.page.node('b')! as BoxRecord;
    expect(dataOf(m), 'mine');
    expect(r.conflictedIds, {'b'});
    expect(m.conflicts, hasLength(1));
    expect(m.conflicts.single.at, 4242);
    expect(m.conflicts.single.deleted, isFalse);
    expect(m.conflicts.single.node, theirs.node('b')!.toRaw());
    // It survives a write and read.
    final back = readPage(writePage(r.page)).node('b')! as BoxRecord;
    expect(back.conflicts.single.node, theirs.node('b')!.toRaw());
    expect(back.toRaw(), m.toRaw());
  });

  test('merging the same theirs again does not duplicate the conflict', () {
    final mine = base.replaceNode(edit(b, 'mine'));
    final theirs = base.replaceNode(edit(b, 'their'));
    final once = merge(base, mine, theirs).page;
    final twice = merge(base, once, theirs).page;
    expect((twice.node('b')! as BoxRecord).conflicts, hasLength(1));
  });

  test('a box this device cannot run, changed on both sides: conflicted', () {
    final u = box('u', 'x.unknown', 'zzz');
    final b0 = pageOf([u]);
    final mine = b0.replaceNode(u.withContent(
      data: RawJson.encode('m'),
      dataVersion: 1,
      snapshotText: 'm',
      newRev: 'm1',
    ));
    final theirs = b0.replaceNode(u.withContent(
      data: RawJson.encode('t'),
      dataVersion: 1,
      snapshotText: 't',
      newRev: 't1',
    ));
    final r = merge(b0, mine, theirs);
    expect(r.conflictedIds, {'u'});
    expect(r.page.node('u')!.toRaw().text, contains('"m1"'));
    // One side only: taken without decoding.
    final r2 = merge(b0, b0, theirs);
    expect(r2.conflictedIds, isEmpty);
    expect(r2.page.node('u')!.toRaw(), theirs.node('u')!.toRaw());
  });

  group('geometry', () {
    const moved = Bounds(10, 20, 100, 50);
    const other = Bounds(300, 5, 120, 60);

    test('theirs moved, mine did not: theirs', () {
      final r = merge(base, base, base.replaceNode(a.withBounds(moved)));
      expect((r.page.node('a')! as BoxRecord).bounds, moved);
    });

    test('mine moved, theirs did not: mine', () {
      final r = merge(base, base.replaceNode(a.withBounds(moved)), base);
      expect((r.page.node('a')! as BoxRecord).bounds, moved);
    });

    test('both moved: mine', () {
      final r = merge(
        base,
        base.replaceNode(a.withBounds(moved)),
        base.replaceNode(a.withBounds(other)),
      );
      expect((r.page.node('a')! as BoxRecord).bounds, moved);
      expect(r.conflictedIds, isEmpty);
    });

    test('content from theirs, geometry from mine', () {
      final r = merge(
        base,
        base.replaceNode(a.withBounds(moved)),
        base.replaceNode(edit(a, 'their')),
      );
      final n = r.page.node('a')! as BoxRecord;
      expect(n.bounds, moved);
      expect(dataOf(n), 'their');
    });

    test('fixedHeight follows the same rule', () {
      final r = merge(base, base, base.replaceNode(a.withFixedHeight(true)));
      expect((r.page.node('a')! as BoxRecord).fixedHeight, isTrue);
      final r2 = merge(
        base,
        base.replaceNode(a.withFixedHeight(true)),
        base.replaceNode(a.withBounds(moved)),
      );
      final n = r2.page.node('a')! as BoxRecord;
      expect(n.fixedHeight, isTrue);
      expect(n.bounds, moved);
    });
  });

  group('added and removed', () {
    final c = box('c', 'test.plain', 'new');

    test('added in theirs: added after the node that precedes it', () {
      final theirs = base.insertNode(c, 1); // a, c, b
      final r = merge(base, base, theirs);
      expect(r.page.nodes.map((n) => n.id), ['a', 'c', 'b']);
    });

    test('added in mine: kept', () {
      final r = merge(base, base.insertNode(c), base);
      expect(r.page.nodes.map((n) => n.id), ['a', 'b', 'c']);
    });

    test('removed in theirs, unchanged in mine: removed', () {
      final r = merge(base, base, base.removeNode('a'));
      expect(r.page.nodes.map((n) => n.id), ['b']);
    });

    test('removed in mine, unchanged in theirs: stays removed', () {
      final r = merge(base, base.removeNode('a'), base);
      expect(r.page.nodes.map((n) => n.id), ['b']);
    });

    test('removed in theirs, edited in mine: kept and flagged deleted', () {
      final mine = base.replaceNode(edit(a, 'mine'));
      final r = merge(base, mine, base.removeNode('a'), time: 77);
      final n = r.page.node('a')! as BoxRecord;
      expect(dataOf(n), 'mine');
      expect(n.conflicts.single.deleted, isTrue);
      expect(n.conflicts.single.at, 77);
      expect(r.conflictedIds, {'a'});
    });

    test('removed in mine, edited in theirs: brought back flagged', () {
      final theirs = base.replaceNode(edit(a, 'their'));
      final r = merge(base, base.removeNode('a'), theirs);
      final n = r.page.node('a')! as BoxRecord;
      expect(dataOf(n), 'their');
      expect(n.conflicts.single.deleted, isTrue);
      expect(r.page.nodes.first.id, 'a');
      expect(r.conflictedIds, {'a'});
    });

    test('removed on both sides: gone', () {
      final r = merge(base, base.removeNode('a'), base.removeNode('a'));
      expect(r.page.nodes.map((n) => n.id), ['b']);
    });
  });

  group('order when only theirs reordered', () {
    // A page of boxes with these ids (0132).
    NotedPage ids(List<String> l) => pageOf([for (final id in l) box(id, 'test.plain', id)]);
    List<String> order(NotedPage p) => [for (final n in p.nodes) n.id];
    List<String> merged(List<String> b, List<String> m, List<String> t) =>
        order(merge(ids(b), ids(m), ids(t)).page);

    test('an addition follows its predecessor when that moves', () {
      expect(merged(['a', 'b'], ['a', 'x', 'b'], ['b', 'a']), ['b', 'a', 'x']);
    });

    test('a chain of additions moves together, in order', () {
      expect(merged(['a', 'b'], ['a', 'x', 'z', 'b'], ['b', 'a']), ['b', 'a', 'x', 'z']);
    });

    // Guards: the next test and the first expectation of the stacking test
    // (`[a, b, c, x]`) pass on main too.
    test('an addition before the first common node stays first', () {
      expect(merged(['a', 'b'], ['x', 'a', 'b'], ['b', 'a']), ['x', 'b', 'a']);
    });

    test('an addition after the last common node stays last, on top', () {
      expect(merged(['a', 'b', 'c'], ['a', 'b', 'c', 'x'], ['c', 'a', 'b']), ['c', 'a', 'b', 'x']);
      expect(merged(['a', 'b', 'c'], ['a', 'x', 'b', 'c'], ['c', 'a', 'b']), ['c', 'a', 'x', 'b']);
    });

    test('a conflict copy stays right after its original', () {
      final f = ForeignNode.read(
        const RawJson.trusted('{"id":"f","type":"text","x":0,"y":0,"width":9,"height":9,"text":"a"}'),
        fallbackId: '#0',
      );
      ForeignNode changed(String t) => ForeignNode.read(
        RawJson.trusted('{"id":"f","type":"text","x":0,"y":0,"width":9,"height":9,"text":"$t"}'),
        fallbackId: '#0',
      );
      final bb = box('b', 'test.plain', 'b');
      final r = merge(
        pageOf([f, bb]),
        pageOf([changed('m'), bb]),
        pageOf([bb, changed('t')]),
      );
      final got = r.page.nodes;
      expect(got, hasLength(3));
      expect([got[0].id, got[1].id], ['b', 'f']);
      expect(got[2].toRaw().text, contains('"t"')); // the copy of theirs
    });

    test('a node mine kept that theirs deleted moves with its predecessor', () {
      final mine = ids(['a', 'b', 'c']).replaceNode(edit(box('b', 'test.plain', 'b'), 'mine'));
      final r = merge(ids(['a', 'b', 'c']), mine, ids(['c', 'a']));
      expect(order(r.page), ['c', 'a', 'b']);
    });
  });

  group('page header', () {
    test('per field: theirs when mine is unchanged, else mine', () {
      final mine = base.withMeta(base.meta.withTitle('Mine'));
      final theirs = base.withMeta(base.meta.withTitle('Theirs').withOrder(5));
      final r = merge(base, mine, theirs);
      expect(r.page.meta.title, 'Mine');
      expect(r.page.meta.order, 5);
    });

    test('a parent change from theirs is taken', () {
      final theirs = base.withMeta(base.meta.withParent('q'));
      final r = merge(base, base, theirs);
      expect(r.page.meta.parentId, 'q');
    });
  });

  group('foreign nodes', () {
    final f = ForeignNode.read(
      const RawJson.trusted('{"id":"f","type":"text","x":0,"y":0,"width":9,"height":9,"text":"a"}'),
      fallbackId: '#0',
    );
    final f2 = ForeignNode.read(
      const RawJson.trusted('{"id":"f","type":"text","x":0,"y":0,"width":9,"height":9,"text":"b"}'),
      fallbackId: '#0',
    );
    final f3 = ForeignNode.read(
      const RawJson.trusted('{"id":"f","type":"text","x":0,"y":0,"width":9,"height":9,"text":"c"}'),
      fallbackId: '#0',
    );

    test('one side changed: that side wins', () {
      final b0 = pageOf([f]);
      expect(merge(b0, b0, pageOf([f2])).page.node('f')!.toRaw(), f2.toRaw());
      expect(merge(b0, pageOf([f2]), b0).page.node('f')!.toRaw(), f2.toRaw());
    });

    test('both changed: mine kept, theirs kept as a copy', () {
      final b0 = pageOf([f]);
      final r = merge(b0, pageOf([f2]), pageOf([f3]));
      expect(r.page.nodes, hasLength(2));
      expect(r.page.node('f')!.toRaw(), f2.toRaw());
      expect(r.page.nodes.last.toRaw().text, contains('"c"'));
      expect(r.page.nodes.last.id, isNot('f'));
    });

    test('mine foreign, theirs a box: theirs kept as a box under a new id', () {
      final x = box('f', 'test.plain', 'x');
      final y = box('f', 'test.plain', 'y');
      final b0 = pageOf([x]);
      final r = merge(b0, pageOf([f2]), pageOf([y]));
      expect(r.page.nodes, hasLength(2));
      expect(r.page.node('f')!.toRaw(), f2.toRaw());
      final extra = r.page.nodes.last;
      expect(extra, isA<BoxRecord>());
      expect(extra.id, isNot('f'));
      expect(dataOf(extra), 'y');
      // Theirs is unchanged except the id and the landed marker (it overlaps).
      expect((extra as BoxRecord).landed, isNotNull);
      expect(extra.withoutLanded().withId('f').toRaw(), y.toRaw());
    });

    test('mine foreign, theirs a box elsewhere: the kept copy is not marked landed', () {
      final x = box('f', 'test.plain', 'x');
      final y = box('f', 'test.plain', 'y', at: const Bounds(500, 500, 100, 50));
      final r = merge(pageOf([x]), pageOf([f2]), pageOf([y]));
      final extra = r.page.nodes.last as BoxRecord;
      expect(extra.landed, isNull);
      expect(extra.withId('f').toRaw(), y.toRaw());
    });

    test('non-object nodes changed on both sides: both raws are kept verbatim', () {
      ForeignNode n(String json) => ForeignNode.read(RawJson.trusted(json), fallbackId: '#0');
      final fb = n('"base"');
      final fm = n('{"type":"x","v":1}');
      final ft = n('[1,2]');
      final r = merge(pageOf([fb]), pageOf([fm]), pageOf([ft]));
      final raws = [for (final x in r.page.nodes) x.toRaw().text];
      expect(raws, contains('{"type":"x","v":1}'));
      expect(raws, contains('[1,2]'));
    });

    test('mine a box, theirs foreign: both kept, foreign bytes unchanged', () {
      final y = box('f', 'test.plain', 'y');
      final b0 = pageOf([f]);
      final r = merge(b0, pageOf([y]), pageOf([f3]));
      final kept = r.page.node('f')! as BoxRecord;
      expect(dataOf(kept), 'y');
      expect(r.conflictedIds, {'f'});
      expect(kept.conflicts.single.node, f3.toRaw());
    });
  });

  group('conflict field', () {
    test('adding and removing it leaves other fields byte-identical', () {
      final orig = box('z', 'test.plain', 'x');
      final withC = orig.withConflict(
        BoxConflict.other(node: const RawJson.trusted('{"id":"z"}'), at: 5),
      );
      expect(withC.isConflicted, isTrue);
      expect(withC.conflicts.single.at, 5);
      expect(withC.withoutConflicts().toRaw(), orig.toRaw());
      expect(withC.data, orig.data);
      expect(withC.rev, orig.rev);
      final read = readPage(writePage(pageOf([withC]))).node('z')! as BoxRecord;
      expect(read.conflicts, withC.conflicts);
      expect(read.toRaw(), withC.toRaw());
    });

    test('an unknown noted field and odd spacing pass through untouched', () {
      const raw =
          '{"id":"k","type":"text","x":1,"y":2,"width":3,"height":4,"text":"s",'
          '"noted":{"type":"x.new","v":9,"rev":"r","conflicts": [ {"deleted":true,"at":3} ],"future":{"a": 1}}}';
      final page = readPage(
        '{"nodes":[$raw],"edges":[],"noted":{"format":1,"pageId":"p","parentId":null,"title":"T","order":0}}',
      );
      final k = page.node('k')! as BoxRecord;
      expect(k.conflicts.single.deleted, isTrue);
      expect(writePage(page), contains(raw));
      final r = merge(page, page, page);
      expect(writePage(r.page), writePage(page));
    });

    test('a conflict recorded by theirs is taken when mine is unchanged', () {
      final flagged = a.withConflict(BoxConflict.deleted(at: 9));
      final r = merge(base, base, base.replaceNode(flagged));
      expect((r.page.node('a')! as BoxRecord).conflicts.single.at, 9);
    });

    // A conflict settled here against the box as it was, while the other side
    // changed the box's content (an encrypted box keeps the bytes it unlocked,
    // task 2b, R-4): the settling isn't made against these bytes, so the
    // record stays and the user chooses again. Boxes of every type.
    group('settled here, the box changed meanwhile', () {
      final plain = box('b', 'test.plain', 'two');
      final recorded = box('b', 'test.plain', 'recorded', rev: 'r-rec');
      final c = BoxConflict.other(node: recorded.toRaw(), at: 5);
      final withC = pageOf([plain.withConflict(c)]);
      final settled = pageOf([plain]);
      final replaced = edit(plain, 'replaced');

      List<BoxConflict> conflictsOf(NotedPage p) => (p.node('b')! as BoxRecord).conflicts;

      test('theirs changed the box and still records it: the record is kept, once', () {
        final theirs = pageOf([replaced.withConflict(c)]);
        final r = merge(withC, settled, theirs);
        expect(dataOf(r.page.node('b')), 'replaced');
        expect(conflictsOf(r.page), [c]);
        final back = readPage(writePage(r.page));
        expect(conflictsOf(back), [c]);
        expect(conflictsOf(merge(withC, back, theirs).page), [c], reason: 'merged again');
      });

      test('theirs changed the box and records nothing: the removed record is kept', () {
        final r = merge(withC, settled, pageOf([replaced]));
        expect(dataOf(r.page.node('b')), 'replaced');
        expect(conflictsOf(r.page), [c]);
      });

      test('the union is ordered and has no repeats: mine, then the base, then theirs', () {
        final x = BoxConflict.other(node: box('b', 'test.plain', 'x', rev: 'r-x').toRaw(), at: 6);
        final y = BoxConflict.other(node: box('b', 'test.plain', 'y', rev: 'r-y').toRaw(), at: 7);
        final base3 = pageOf([plain.withConflicts([x, c])]);
        final mine = pageOf([plain.withConflicts([x])]);
        final theirs = pageOf([replaced.withConflicts([c, y])]);
        expect(conflictsOf(merge(base3, mine, theirs).page), [x, c, y]);
      });

      test('theirs kept the recorded version itself: that version, no conflict against itself', () {
        for (final tc in [<BoxConflict>[], [c]]) {
          final r = merge(withC, settled, pageOf([recorded.withConflicts(tc)]));
          expect(dataOf(r.page.node('b')), 'recorded');
          expect(conflictsOf(r.page), isEmpty);
        }
      });

      test('theirs is the recorded version without its seal: it is not that version, the record stays', () {
        final sealedRecord = recorded.withSeal(BoxSeal(rev: recorded.rev, at: 1, by: 'steward'));
        final cs = BoxConflict.other(node: sealedRecord.toRaw(), at: 5);
        final r = merge(pageOf([plain.withConflict(cs)]), settled, pageOf([recorded]));
        expect(dataOf(r.page.node('b')), 'recorded');
        expect(conflictsOf(r.page), [cs]);
      });

      // Codex run-diff round 1, R-1: the record equal to the displayed version
      // records another version itself; dropping it would lose that one.
      test('theirs is the recorded version, which records another one: that record stays', () {
        final nested = box('b', 'test.plain', 'nested', rev: 'r-nested');
        final bWithC = recorded.withConflict(BoxConflict.other(node: nested.toRaw(), at: 4));
        final cb = BoxConflict.other(node: bWithC.toRaw(), at: 5);
        final d = BoxConflict.other(node: box('b', 'test.plain', 'd', rev: 'r-d').toRaw(), at: 6);
        final r = merge(pageOf([plain.withConflicts([d, cb])]), pageOf([plain.withConflicts([cb])]), pageOf([recorded]));
        expect(dataOf(r.page.node('b')), 'recorded');
        expect(conflictsOf(r.page), [cb, d], reason: 'the nested version is still recorded');
      });

      // R-3: Place both put the version into a box of its own.
      test('the record was placed as a box of its own here: it is not restored', () {
        final placed = recorded.withId('p');
        final r = merge(withC, pageOf([plain, placed]), pageOf([replaced.withConflict(c)]));
        expect(dataOf(r.page.node('b')), 'replaced');
        expect(conflictsOf(r.page), isEmpty);
        expect(r.page.node('p'), isNotNull);
      });

      // Only a record this side removed is skipped, and only a flat one: what
      // theirs added can record another version or be the sealed record.
      test('a record only theirs added, equal to the placed version but recording another one: kept', () {
        final placed = recorded.withId('p');
        final nested = box('b', 'test.plain', 'nested', rev: 'r-nested');
        final c2 = BoxConflict.other(
          node: recorded.withConflict(BoxConflict.other(node: nested.toRaw(), at: 4)).toRaw(),
          at: 6,
        );
        final r = merge(withC, pageOf([plain, placed]), pageOf([replaced.withConflict(c).withConflict(c2)]));
        expect(conflictsOf(r.page), [c2]);
      });

      test('a record only theirs added, equal to the placed version but sealed: kept', () {
        final placed = recorded.withId('p');
        final sealed = recorded.withSeal(BoxSeal(rev: recorded.rev, at: 1, by: 'steward'));
        final c3 = BoxConflict.other(node: sealed.toRaw(), at: 6);
        final r = merge(withC, pageOf([plain, placed]), pageOf([replaced.withConflict(c).withConflict(c3)]));
        expect(conflictsOf(r.page), [c3]);
      });

      test('theirs unchanged: the removed record stays removed', () {
        final r = merge(withC, settled, withC);
        expect(dataOf(r.page.node('b')), 'two');
        expect(conflictsOf(r.page), isEmpty);
      });
    });
  });
  group('a local restack against the other side (0132, 0134)', () {
    NotedPage ids(List<String> l, {Map<String, String> edited = const {}}) =>
        pageOf([
          for (final id in l)
            edited.containsKey(id) ? edit(box(id, 'test.plain', id), edited[id]!) : box(id, 'test.plain', id),
        ]);
    List<String> order(NotedPage p) => [for (final n in p.nodes) n.id];
    final b0 = ids(['a', 'b', 'c']);
    final mineRestacked = ids(['b', 'c', 'a']);

    test('mine brought a to front, theirs edited b: mine order, theirs edit', () {
      final r = merge(b0, mineRestacked, ids(['a', 'b', 'c'], edited: {'b': 'b2'}));
      expect(order(r.page), ['b', 'c', 'a']);
      expect(dataOf(r.page.node('b')), 'b2');
    });

    test('theirs reordered, mine edited a: theirs order with a edited', () {
      final r = merge(b0, ids(['a', 'b', 'c'], edited: {'a': 'a2'}), ids(['c', 'a', 'b']));
      expect(order(r.page), ['c', 'a', 'b']);
      expect(dataOf(r.page.node('a')), 'a2');
    });

    test('both reordered: mine order', () {
      final r = merge(b0, mineRestacked, ids(['c', 'a', 'b']));
      expect(order(r.page), ['b', 'c', 'a']);
    });

    test('theirs added x after b: it stays after b', () {
      final r = merge(b0, mineRestacked, ids(['a', 'b', 'x', 'c']));
      expect(order(r.page), ['b', 'x', 'c', 'a']);
    });

    // Pins today's limit, which goes to the maintainer: a box another device
    // added on top ends under the box brought to front here.
    test('theirs added x on top: x ends under a (known limit)', () {
      final r = merge(b0, mineRestacked, ids(['a', 'b', 'c', 'x']));
      expect(order(r.page), ['b', 'c', 'x', 'a']);
    });

    test('an unsupported box is restacked without decoding it', () {
      final u = BoxRecord.create(
        id: 'u',
        typeId: 'vendor.unknown',
        dataVersion: 99,
        bounds: const Bounds(0, 0, 10, 10),
        data: RawJson.trusted('{ "k":[1,  2.0] }'),
        snapshotText: 's',
        rev: 'r',
      );
      final p0 = pageOf([u, box('b', 'test.plain', 'b'), box('c', 'test.plain', 'c')]);
      final mine = p0.moveNode('u', 2);
      final r = merge(p0, mine, p0.replaceNode(edit(p0.node('b')! as BoxRecord, 'b2')));
      expect(order(r.page), ['b', 'c', 'u']);
      expect(identical(r.page.node('u'), u), isTrue);
      expect(r.page.node('u')!.toRaw().text, u.toRaw().text);
    });

    test('two id-less foreign nodes: each comes out once, byte for byte', () {
      const f1 = '{"type":"group","label":"one",  "x":0,"y":0,"width":9,"height":9}';
      const f2 = '{"type":"group","label":"two","x":1,"y":1,"width":9,"height":9}';
      String file(List<String> nodes, {String bData = 'b'}) =>
          '{"nodes":[${nodes.join(',\n')}],"edges":[],'
          '"noted":{"format":1,"pageId":"p","parentId":null,"title":"T","order":0}}';
      final bx = writePage(pageOf([box('a', 'test.plain', 'a')]));
      final aJson = (readPage(bx).nodes.single as BoxRecord).toRaw().text;
      final aEdited = (pageOf([edit(box('a', 'test.plain', 'a'), 'a2')]).nodes.single as BoxRecord).toRaw().text;
      final base = readPage(file([aJson, f1, f2]));
      // Mine brought a to front and was saved; the file is read again.
      final mineLive = base.moveNode('a', 2);
      final mine = readPage(writePage(mineLive));
      final theirs = readPage(file([aEdited, f1, f2]));
      final r = merge(base, mine, theirs).page;
      final out = [for (final n in r.nodes) n.toRaw().text];
      expect(out.where((t) => t == f1), hasLength(1));
      expect(out.where((t) => t == f2), hasLength(1));
      expect(r.nodes, hasLength(3));
    });
  });

}

/// A box with the given [rev] and any content, as another editor may leave it.
BoxRecord _foreign(
  String id,
  String type,
  String rev, {
  required RawJson data,
  required String text,
  Bounds? at,
}) => BoxRecord.create(
  id: id,
  typeId: type,
  dataVersion: 1,
  bounds: at ?? const Bounds(0, 0, 100, 50),
  data: data,
  snapshotText: text,
  rev: rev,
);

void _sameRevTests() {
  group('an equal rev with other content is a change (0199)', () {
    final a = box('a', 'test.merge', 'one');
    final b = box('b', 'test.plain', 'two');
    final base = pageOf([a, b]);
    BoxRecord theirsB(String data, {String? text}) => _foreign(
      'b',
      'test.plain',
      b.rev!,
      data: RawJson.encode(data),
      text: text ?? 'snap:$data',
    );
    BoxRecord theirsA(RawJson data, String text) => _foreign('a', 'test.merge', a.rev!, data: data, text: text);

    test('mine edited, theirs same rev other data: conflicted, mine kept', () {
      final mine = base.replaceNode(edit(b, 'mine'));
      final theirs = base.replaceNode(theirsB('foreign'));
      final r = merge(base, mine, theirs, time: 9);
      final n = r.page.node('b')! as BoxRecord;
      expect(dataOf(n), 'mine');
      expect(r.conflictedIds, {'b'});
      expect(n.conflicts.single.node, theirs.node('b')!.toRaw());
    });

    test('S1: a mergeable codec does not merge a same-rev data change away', () {
      final mine = base.replaceNode(edit(a, 'mine'));
      final theirs = base.replaceNode(theirsA(RawJson.encode('foreign'), 'snap:foreign'));
      final r = merge(base, mine, theirs);
      expect(dataOf(r.page.node('a')), 'mine');
      expect(r.conflictedIds, {'a'});
      expect((r.page.node('a')! as BoxRecord).conflicts.single.node, theirs.node('a')!.toRaw());
    });

    test('S1 guard: theirs at a new rev is merged by the codec', () {
      final mine = base.replaceNode(edit(a, 'mine'));
      final theirs = base.replaceNode(edit(a, 'their'));
      final r = merge(base, mine, theirs);
      expect(dataOf(r.page.node('a')), 'mine+their');
      expect(r.conflictedIds, isEmpty);
    });

    test('S1: a snapshot-only same-rev change is conflicted, not merged away', () {
      final mine = base.replaceNode(edit(a, 'mine'));
      final theirs = base.replaceNode(theirsA(RawJson.encode('one'), 'other text'));
      final r = merge(base, mine, theirs);
      expect(r.conflictedIds, {'a'});
      expect(dataOf(r.page.node('a')), 'mine');
    });

    test('S1: reformatted data with other text at the same rev is conflicted', () {
      final mine = base.replaceNode(edit(a, 'mine'));
      final theirs = base.replaceNode(theirsA(const RawJson.trusted(' "one" '), 'other text'));
      final r = merge(base, mine, theirs);
      expect(r.conflictedIds, {'a'});
      expect(dataOf(r.page.node('a')), 'mine');
    });

    test('mine unchanged, theirs same rev other content: theirs is taken', () {
      final theirs = base.replaceNode(theirsB('foreign'));
      final r = merge(base, base, theirs);
      expect(r.page.node('b')!.toRaw(), theirs.node('b')!.toRaw());
      expect(r.conflictedIds, isEmpty);
    });

    test('mine unchanged, only the snapshot text differs: theirs is taken', () {
      final theirs = base.replaceNode(theirsB('two', text: 'other text'));
      final r = merge(base, base, theirs);
      expect((r.page.node('b')! as BoxRecord).snapshotText, 'other text');
      expect(r.conflictedIds, isEmpty);
    });

    test('added on both sides, same id and rev, other content: conflicted', () {
      final c = box('c', 'test.plain', 'mine');
      final tc = _foreign('c', 'test.plain', c.rev!, data: RawJson.encode('foreign'), text: 'snap:foreign');
      final r = merge(base, base.insertNode(c), base.insertNode(tc));
      final n = r.page.node('c')! as BoxRecord;
      expect(dataOf(n), 'mine');
      expect(r.conflictedIds, {'c'});
      expect(n.conflicts.single.node, tc.toRaw());
    });

    test('guard: mine edited, theirs only moved at the same rev', () {
      final mine = base.replaceNode(edit(b, 'mine'));
      final moved = b.withBounds(const Bounds(40, 40, 100, 50));
      final r = merge(base, mine, base.replaceNode(moved));
      final n = r.page.node('b')! as BoxRecord;
      expect(dataOf(n), 'mine');
      expect(n.bounds, const Bounds(40, 40, 100, 50));
      expect(r.conflictedIds, isEmpty);
    });

    test('guard: both sides equal give the identical node', () {
      final same = base.replaceNode(edit(b, 'same'));
      final r = merge(base, same, same);
      expect(r.page.node('b')!.toRaw(), same.node('b')!.toRaw());
      expect(r.conflictedIds, isEmpty);
    });
  });
}
