// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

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

CodecRegistry registry() => CodecRegistry()..register(_plain);

BoxRecord box(String id, String data, {Bounds? at}) => BoxRecord.create(
  id: id,
  typeId: 'test.plain',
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

String dataOf(CanvasNode? n) => (n as BoxRecord).data!.decode()! as String;

PageMerge merge(NotedPage original, NotedPage copy) =>
    mergeConflictCopy(original, copy, registry(), copyTime: 777, topOfChain: false);

String? verifyMerge(NotedPage onDisk, NotedPage original, NotedPage copy, {bool forRecovery = false}) =>
    verifyConflictCopyMerge(onDisk, original, copy, topOfChain: false, forRecovery: forRecovery);

List<String> o2(String n) => conflictCopyOriginalNames(n);

void main() {
  final a = box('a', 'one');
  final b = box('b', 'two');
  final base = pageOf([a, b]);

  group('conflictCopyOriginalNames', () {
    test('OneDrive style names', () {
      expect(
        conflictCopyOriginalNames('3f2a9c0d1e4b5a67-DESKTOP-4QK2N8L.canvas'),
        ['3f2a9c0d1e4b5a67.canvas', '3f2a9c0d1e4b5a67-DESKTOP.canvas'],
      );
      expect(
        conflictCopyOriginalNames('abc-LAPTOP-ABC-1.canvas'),
        containsAllInOrder(['abc.canvas', 'abc-LAPTOP.canvas', 'abc-LAPTOP-ABC.canvas']),
      );
      expect(conflictCopyOriginalNames('abc-MyPC.canvas'), ['abc.canvas']);
      expect(conflictCopyOriginalNames('abc-12345.canvas'), ['abc.canvas']);
    });

    test('provider names', () {
      List<String> o(String n) => conflictCopyOriginalNames(n);
      expect(o('abc (1).canvas'), ['abc.canvas']); // Drive for desktop
      expect(o('abc 2.canvas'), ['abc.canvas']); // Finder-style
      expect(o('abc (conflicted copy 2018-04-10 093612).canvas'), ['abc.canvas']);
      expect(o('abc (conflicted copy user 2018-04-10 093612).canvas'), ['abc.canvas']);
      expect(o('abc_conflict-20180410-093612.canvas'), contains('abc.canvas'));
      expect(o('abc (conflicted copy 2018-04-10).canvas'), isEmpty);
      expect(o('abc (x).canvas'), isEmpty);
    });

    test('every combination of suffixes is a candidate, shortest first', () {
      expect(o2('abc-HOST (1).canvas'), ['abc.canvas', 'abc-HOST.canvas']);
      expect(o2('abc 2 (1).canvas'), ['abc.canvas', 'abc 2.canvas']);
      expect(o2('abc (1) (2).canvas'), ['abc.canvas', 'abc (1).canvas']);
      expect(o2('abc-PC (conflicted copy 2018-04-10 093612).canvas'), ['abc.canvas', 'abc-PC.canvas']);
    });

    test('the table is exported and a stem is not a candidate of itself', () {
      expect(conflictCopyOriginalStems('abc 2'), ['abc']);
      expect(conflictCopyOriginalStems('abc'), isEmpty);
      expect(conflictCopyOriginalStems(' 2'), isEmpty);
    });

    test('names without the shape', () {
      expect(conflictCopyOriginalNames('abc.canvas'), isEmpty);
      expect(conflictCopyOriginalNames('abc-.canvas'), isEmpty);
      expect(conflictCopyOriginalNames('-abc.canvas'), isEmpty);
      expect(conflictCopyOriginalNames('abc-PC.json'), isEmpty);
    });
  });

  test('identical pages: the original, verbatim', () {
    final r = merge(base, base);
    expect(r.conflictedIds, isEmpty);
    expect(writePage(r.page), writePage(base));
  });

  test('the copy edited a box further: the copy is taken', () {
    final copy = base.replaceNode(edit(a, 'newer'));
    final r = merge(base, copy);
    expect(dataOf(r.page.node('a')), 'newer');
    expect(r.page.node('a')!.toRaw(), copy.node('a')!.toRaw());
    expect(r.conflictedIds, isEmpty);
    expect(dataOf(r.page.node('b')), 'two');
  });

  test('the original is newer: it is kept', () {
    final original = base.replaceNode(edit(a, 'newer'));
    final r = merge(original, base);
    expect(dataOf(r.page.node('a')), 'newer');
    expect(r.conflictedIds, isEmpty);
    expect(writePage(r.page), writePage(original));
  });

  test('both edited the same box: original kept, the copy recorded', () {
    final original = base.replaceNode(edit(a, 'mine'));
    final copy = base.replaceNode(edit(a, 'theirs'));
    final r = merge(original, copy);
    expect(r.conflictedIds, {'a'});
    final m = r.page.node('a')! as BoxRecord;
    expect(dataOf(m), 'mine');
    expect(m.conflicts.single.node, copy.node('a')!.toRaw());
    expect(m.conflicts.single.at, 777);
    expect(dataOf(r.page.node('b')), 'two'); // untouched
  });

  test('boxes only one side has are kept', () {
    final original = base.insertNode(box('x', 'only here'));
    final copy = base.insertNode(box('y', 'only there'));
    final r = merge(original, copy);
    expect(r.page.nodes.map((n) => n.id).toSet(), {'a', 'b', 'x', 'y'});
    expect(r.conflictedIds, isEmpty);
  });

  test('a box only the copy has is placed after its predecessor', () {
    final copy = base.insertNode(box('y', 'new'));
    final order = copy.nodes.map((n) => n.id).toList();
    final r = merge(base, copy);
    expect(r.page.nodes.map((n) => n.id).toList(), order);
  });

  test('the header and top-level fields are the original', () {
    final original = pageOf([a], title: 'Original title');
    final copy = pageOf([a], title: 'Copy title');
    final r = merge(original, copy);
    expect(r.page.meta.title, 'Original title');
  });

  test('recorded conflicts on both sides are combined', () {
    final c1 = BoxConflict.deleted(at: 1);
    final c2 = BoxConflict.deleted(at: 2);
    final original = base.replaceNode(a.withConflict(c1));
    final copy = base.replaceNode(a.withConflict(c2));
    final r = merge(original, copy);
    expect((r.page.node('a')! as BoxRecord).conflicts, [c1, c2]);
  });

  test('a differing foreign node is kept with the copy beside it', () {
    final f1 = ForeignNode.read(
      const RawJson.trusted('{"id":"f","type":"text","x":0,"y":0,"width":5,"height":5,"text":"A"}'),
      fallbackId: 'f',
    );
    final f2 = ForeignNode.read(
      const RawJson.trusted('{"id":"f","type":"text","x":0,"y":0,"width":5,"height":5,"text":"B"}'),
      fallbackId: 'f',
    );
    final r = merge(pageOf([f1]), pageOf([f2]));
    expect(r.page.nodes, hasLength(2));
    expect(r.page.nodes.first.toRaw(), f1.toRaw());
    expect((r.page.nodes.last as ForeignNode).text, 'B');
  });

  ForeignNode raw(String text, String id) =>
      ForeignNode.read(RawJson.trusted(text), fallbackId: id);

  test('differing non-object nodes at the same position are both kept', () {
    final one = raw('1', '#node0');
    final two = raw('2', '#node0');
    final r = merge(pageOf([one]), pageOf([two]));
    expect(r.page.nodes.map((n) => n.toRaw().text), ['1', '2']);
  });

  group('verifyConflictCopyMerge foreign content', () {
    const a = '{"id":"f","type":"text","x":0,"y":0,"width":5,"height":5,"text":"A"}';
    const b = '{"id":"f","type":"text","x":0,"y":0,"width":5,"height":5,"text":"B"}';

    test('rejects a result that dropped a same-id foreign node with other content', () {
      final original = pageOf([raw(a, 'f')]);
      final copy = pageOf([raw(b, 'f')]);
      expect(verifyMerge(original, original, copy), isNotNull);
    });

    test('rejects a result that dropped a non-object node', () {
      final original = pageOf([raw('1', '#node0')]);
      final copy = pageOf([raw('2', '#node0')]);
      expect(verifyMerge(original, original, copy), isNotNull);
    });

    String obj(String id, String text) =>
        '{"id":"$id","type":"text","x":0,"y":0,"width":5,"height":5,"text":"$text"}';

    test('accepts a foreign copy node recorded in the conflicts of a box with its id', () {
      final original = pageOf([box('b', 'mine')]);
      final copy = pageOf([raw(a.replaceFirst('"f"', '"b"'), 'b')]);
      final m = merge(original, copy).page;
      expect((m.node('b')! as BoxRecord).conflicts, hasLength(1));
      expect(verifyMerge(readPage(writePage(m)), original, copy), isNull);
      // Without the record it is lost.
      expect(verifyMerge(original, original, copy), isNotNull);
    });

    test('matches nodes one to one', () {
      final x = raw(obj('x', 'one'), 'x');
      final g = raw(obj('g', 'one'), 'g');
      expect(verifyMerge(pageOf([x]), pageOf([x]), pageOf([g])), isNotNull);
      final one = raw('1', '#node0');
      final two = raw('1', '#node1');
      final both = pageOf([one, two]);
      expect(verifyMerge(pageOf([one]), both, both), isNotNull);
      expect(verifyMerge(both, both, both), isNull);
    });

    test('the original foreign node must be there with its own id', () {
      final original = pageOf([raw(a, 'f')]);
      final moved = pageOf([raw(obj('z', 'A'), 'z')]);
      expect(verifyMerge(moved, original, pageOf([])), isNotNull);
    });

    test('checks a box the copy has against a foreign node of the original', () {
      final original = pageOf([raw(obj('b', 'A'), 'b')]);
      final copy = pageOf([box('b', 'theirs')]);
      expect(verifyMerge(original, original, copy), isNotNull);
      final m = merge(original, copy).page;
      expect(verifyMerge(readPage(writePage(m)), original, copy), isNull);
    });

    String boxText(String data, String rev) =>
        '{"id":"b","x":0,"y":0,"width":50,"height":50,"text":"snap:$data",'
        '"noted":{"type":"test.plain","v":1,"rev":"$rev","data":"$data"}}';
    NotedPage fileOf(List<String> nodes) => readPage(
      '{"nodes":[${nodes.join(',')}],'
      '"noted":{"format":1,"pageId":"p","parentId":null,"title":"T","order":0}}',
    );

    test('a repeated box id: the merge is accepted and a retry adds nothing', () {
      final original = fileOf([boxText('one', 'r1'), boxText('two', 'r2')]);
      final copy = fileOf([boxText('one', 'r1'), boxText('three', 'r3')]);
      var cur = original;
      var count = -1;
      for (var i = 0; i < 3; i++) {
        final next = readPage(writePage(merge(cur, copy).page));
        expect(verifyMerge(next, cur, copy), isNull, reason: 'round $i');
        if (i > 0) expect(next.nodes.length, count, reason: 'round $i grew');
        count = next.nodes.length;
        cur = next;
      }
      expect(count, 3);
    });

    // Merges [copy] into [original] up to three times as a retry would; returns
    // the page after the first merge and checks the later ones add nothing.
    NotedPage mergeRetried(NotedPage original, NotedPage copy) {
      var cur = original;
      NotedPage? first;
      for (var i = 0; i < 3; i++) {
        final next = readPage(writePage(merge(cur, copy).page));
        expect(verifyMerge(next, cur, copy), isNull, reason: 'round $i');
        first ??= next;
        expect(next.nodes.length, first.nodes.length, reason: 'round $i changed the count');
        cur = next;
      }
      return first!;
    }

    test('equal content under another id does not account for a different node', () {
      final original = pageOf([raw(obj('x', 'A'), 'x'), raw(obj('y', 'B'), 'y')]);
      final copy = pageOf([raw(obj('x', 'B'), 'x'), raw(obj('y', 'B'), 'y')]);
      final m = mergeRetried(original, copy);
      expect(m.nodes, hasLength(3));
      expect(m.nodes.map((n) => n.toRaw().text).join(), contains('"text":"B"'));
      expect(m.nodes.where((n) => n.toRaw().text.contains('"text":"B"')), hasLength(2));
      // A page holding only the original's two nodes lost the copy's x.
      expect(verifyMerge(original, original, copy), isNotNull);
    });

    test('equal non-object nodes in the copy are all kept', () {
      final r1 = mergeRetried(pageOf([raw('1', '#node0')]), pageOf([raw('1', '#node0'), raw('1', '#node1')]));
      expect(r1.nodes.map((n) => n.toRaw().text), ['1', '1']);
      final a = raw(obj('a', 'A'), 'a');
      final r2 = mergeRetried(pageOf([a]), readPage(
        '{"nodes":[${obj('a', 'A')},${obj('a', 'A')},${obj('a', 'A')}],'
        '"noted":{"format":1,"pageId":"p","parentId":null,"title":"T","order":0}}',
      ));
      expect(r2.nodes, hasLength(3));
    });

    test('a copy-only node with a made-up id gets a real new id', () {
      final original = pageOf([raw(obj('g', 'A'), 'g')]);
      final copy = fileOf([obj('g', 'B'), obj('g', 'C')]);
      final m = merge(original, copy).page;
      final withG = m.nodes.where((n) => n.toRaw().text.contains('"id":"g"'));
      expect(withG, hasLength(1));
      expect(m.nodes, hasLength(3));
      final back = readPage(writePage(m));
      expect(back.node('g')!.toRaw(), original.node('g')!.toRaw());
    });

    test('boxes are matched by revision before content', () {
      String text(String id, String? rev) =>
          '{"id":"$id","x":0,"y":0,"width":50,"height":50,"text":"snap:k",'
          '"noted":{"type":"test.plain","v":1,${rev == null ? '' : '"rev":"$rev",'}"data":"k"}}';
      final copy = fileOf([text('b', null), text('a', 'ra')]);
      final disk = fileOf([text('a', 'ra'), text('b', null)]);
      expect(verifyMerge(disk, pageOf([]), copy), isNull);
    });

    test('accepts the merge, including a copy moved to a new id', () {
      final original = pageOf([raw(a, 'f'), raw('1', '#node1')]);
      final copy = pageOf([raw(b, 'f'), raw('2', '#node1')]);
      final m = merge(original, copy).page;
      expect(verifyMerge(readPage(writePage(m)), original, copy), isNull);
    });
  });

  group('verifyConflictCopyMerge', () {
    test('accepts what the merge wrote', () {
      final original = base.replaceNode(edit(a, 'mine')).insertNode(box('x', 'x'));
      final copy = base.replaceNode(edit(a, 'theirs')).insertNode(box('y', 'y'));
      final m = merge(original, copy).page;
      expect(verifyMerge(readPage(writePage(m)), original, copy), isNull);
    });

    test('accepts the newer side taken', () {
      final copy = base.replaceNode(edit(a, 'newer'));
      final m = merge(base, copy).page;
      expect(verifyMerge(m, base, copy), isNull);
    });

    test('rejects a missing node', () {
      final copy = base.insertNode(box('y', 'y'));
      expect(verifyMerge(base, base, copy), contains('y'));
    });

    test('rejects a lost version', () {
      final original = base.replaceNode(edit(a, 'mine'));
      final copy = base.replaceNode(edit(a, 'theirs'));
      // The original kept, but the copy's version not recorded.
      expect(verifyMerge(original, original, copy), isNotNull);
    });

    // Another writer replaced the file before it was read back.
    group('a box that is the same on both sides, or only on the original', () {
      final typed = base.replaceNode(edit(a, 'typed'));
      final x = typed.node('a')! as BoxRecord;
      for (final (name, copy) in [('the same on both sides', typed), ('only on the original', pageOf([b]))]) {
        test('$name: rejects a file with another version of it', () {
          expect(verifyMerge(base, typed, copy), contains('box a'), reason: 'the version before');
          final other = base.replaceNode(edit(a, 'theirs'));
          expect(verifyMerge(other, typed, copy), contains('box a'));
          expect(verifyMerge(other, typed, copy, forRecovery: true), contains('box a'));
        });

        test('$name: accepts a file that holds it, records it or was edited from it', () {
          final other = edit(a, 'theirs');
          final recorded = other.withConflict(BoxConflict.other(node: x.toRaw(), at: 1));
          for (final d in [
            x,
            x.withBounds(const Bounds(5, 5, 90, 50)),
            recorded,
            edit(x, 'typed on'),
            edit(edit(x, 'away'), 'typed'), // the same content under a later rev
          ]) {
            expect(verifyMerge(base.replaceNode(d), typed, copy), isNull);
          }
        });
      }
    });
  });

  group('recovery mode (forRecovery)', () {
    PageMerge recover(NotedPage original, NotedPage copy) =>
        mergeConflictCopy(original, copy, registry(), copyTime: 777, topOfChain: false, forRecovery: true);

    test('a box only the copy has, overlapping, gets no landed marker; the default does', () {
      final original = pageOf([box('a', 'one')]);
      final copy = pageOf([box('y', 'why')]); // same bounds as a
      expect((merge(original, copy).page.node('y')! as BoxRecord).landed, isNotNull);
      final r = recover(original, copy).page;
      expect((r.node('y')! as BoxRecord).landed, isNull);
      expect(verifyMerge(readPage(writePage(r)), original, copy, forRecovery: true), isNull);
    });

    test('a landed marker already on either side is kept', () {
      final marked = box('a', 'one').withLanded(BoxLanded(at: 5));
      final original = pageOf([box('a', 'one')]);
      final copy = pageOf([marked]);
      expect((recover(original, copy).page.node('a')! as BoxRecord).landed, isNotNull);
      expect((recover(copy, original).page.node('a')! as BoxRecord).landed, isNotNull);
    });

    test('a recorded version has no conflicts of its own, and a repeat does not nest', () {
      final x = base.replaceNode(edit(a, 'mine'));
      final y = base.replaceNode(edit(a, 'theirs'));
      final theirs = (y.node('a')! as BoxRecord).withConflict(BoxConflict.other(node: RawJson.encode('old'), at: 1));
      final copy = y.replaceNode(theirs);
      var cur = x;
      for (var i = 0; i < 3; i++) {
        final next = readPage(writePage(recover(cur, copy).page));
        expect(verifyMerge(next, cur, copy, forRecovery: true), isNull, reason: 'round $i');
        cur = next;
      }
      final m = cur.node('a')! as BoxRecord;
      expect(dataOf(m), 'mine');
      // The recorded version and the copy's own recorded one, once each.
      expect(m.conflicts, hasLength(2));
      expect(m.conflicts.where((k) => k.node == (y.node('a')! as BoxRecord).toRaw()), hasLength(1));
    });

    test('a file box without a rev and the same content is accepted', () {
      String text(String data, {String? rev}) =>
          '{"id":"b","x":0,"y":0,"width":50,"height":50,"text":"snap:$data",'
          '"noted":{"type":"test.plain","v":1,${rev == null ? '' : '"rev":"$rev",'}"data":"$data"}}';
      NotedPage file(String n) => readPage(
        '{"nodes":[$n],"noted":{"format":1,"pageId":"p","parentId":null,"title":"T","order":0}}',
      );
      final original = file(text('same'));
      final copy = file(text('same', rev: 'r9'));
      final m = readPage(writePage(merge(original, copy).page));
      expect(verifyMerge(m, original, copy), isNull);
      expect(verifyMerge(original, original, copy), isNull);
    });

    test('a foreign node recorded on a box is recorded once over repeats', () {
      const f = '{"id":"b","type":"text","x":0,"y":0,"width":5,"height":5,"text":"A"}';
      var cur = pageOf([box('b', 'mine')]);
      final copy = pageOf([raw(f, 'b')]);
      for (var i = 0; i < 3; i++) {
        cur = readPage(writePage(merge(cur, copy).page));
      }
      expect((cur.node('b')! as BoxRecord).conflicts, hasLength(1));
    });
  });

  group('PageStore.scan', () {
    late Directory dir;
    setUp(() async => dir = await Directory.systemTemp.createTemp('noted_copy'));
    tearDown(() async => dir.delete(recursive: true));

    Future<void> put(String name, NotedPage page) =>
        File('${dir.path}${Platform.pathSeparator}$name').writeAsString(writePage(page));

    NotedPage withId(String id) =>
        NotedPage.create(PageMeta.create(id: id, title: id, order: 0));

    test('a conflict copy is reported as such, not as a duplicate', () async {
      await put('3f2a.canvas', withId('3f2a'));
      await put('3f2a-DESKTOP-4QK2N8L.canvas', withId('3f2a'));
      await put('3f2a-LAPTOP-ABC-1.canvas', withId('3f2a'));
      final entries = await PageStore(dir).scan();
      expect(entries.whereType<ReadablePage>(), hasLength(1));
      expect(entries.whereType<UnreadablePage>(), isEmpty);
      final copies = entries.whereType<ConflictCopyPage>().toList();
      expect(copies, hasLength(2));
      for (final c in copies) {
        expect(c.originalPath, endsWith('3f2a.canvas'));
      }
    });

    test('a hyphenated file with another page id is not a copy', () async {
      await put('3f2a.canvas', withId('3f2a'));
      await put('3f2a-other.canvas', withId('zzzz'));
      await put('dup-PC.canvas', withId('3f2a')); // no dup.canvas
      final entries = await PageStore(dir).scan();
      expect(entries.whereType<ConflictCopyPage>(), isEmpty);
      expect(entries.whereType<ReadablePage>(), hasLength(2));
      expect(entries.whereType<UnreadablePage>().single.reason, contains('duplicate'));
    });

    test('findConflictOriginal', () async {
      await put('3f2a.canvas', withId('3f2a'));
      await put('3f2a-PC.canvas', withId('3f2a'));
      await put('3f2a-OTHER.canvas', withId('zzzz'));
      final sep = Platform.pathSeparator;
      expect(
        await PageStore.findConflictOriginal('${dir.path}${sep}3f2a-PC.canvas', withId('3f2a')),
        '${dir.path}${sep}3f2a.canvas',
      );
      expect(
        await PageStore.findConflictOriginal('${dir.path}${sep}3f2a-OTHER.canvas', withId('zzzz')),
        isNull,
      );
    });
  });

  group('same-id AI access: the stricter', () {
    // The own values of the matrix: null is absent, 'x' an unknown value.
    const values = <String?>[null, 'open', 'privileged', 'guarded', 'x'];
    // How strict each is, below the top of a chain (absent inherits) and at
    // the top (absent is the default, Guarded).
    int rank(String? v, bool top) => switch (v) {
      null => top ? 2 : -1,
      'open' => 0,
      'privileged' => 1,
      _ => 2,
    };
    NotedPage withAi(List<CanvasNode> nodes, String? v) {
      final p = pageOf(nodes);
      if (v == null) return p;
      return p.withMeta(PageMeta.tryRead(p.meta.fields.set(aiAccessKey, RawJson.encode(v)))!);
    }

    for (final top in [false, true]) {
      for (final o in values) {
        for (final c in values) {
          test('original $o, copy $c, top of chain $top', () {
            final original = withAi([a], o);
            final copy = withAi([a, b], c);
            final want = rank(c, top) > rank(o, top) ? c : o;
            final merged = mergeConflictCopy(original, copy, registry(), copyTime: 1, topOfChain: top).page;
            expect(merged.meta.rawAiAccess, want == null ? isNull : RawJson.encode(want));
            final back = readPage(writePage(merged));
            expect(verifyConflictCopyMerge(back, original, copy, topOfChain: top), isNull);
            final recovered = mergeConflictCopy(
              original,
              copy,
              registry(),
              copyTime: 1,
              topOfChain: top,
              forRecovery: true,
            ).page;
            expect(recovered.meta.rawAiAccess, merged.meta.rawAiAccess);
          });
        }
      }
    }

    test('a tie keeps the original raw value ("guarded" against an unknown one)', () {
      final merged = mergeConflictCopy(withAi([a], 'guarded'), withAi([a], 'x'), registry(), copyTime: 1, topOfChain: false);
      expect(merged.page.meta.rawAiAccess, RawJson.encode('guarded'));
    });

    test('the rest of the header stays the original\'s', () {
      final original = withAi([a], 'open');
      final copy = withAi([a], 'guarded').withMeta(
        PageMeta.tryRead(withAi([a], 'guarded').meta.fields.set('title', RawJson.encode('Other')))!,
      );
      final merged = mergeConflictCopy(original, copy, registry(), copyTime: 1, topOfChain: true).page;
      expect(merged.meta.title, original.meta.title);
      expect(merged.meta.aiAccess, AiAccess.guarded);
    });

    test('verifyConflictCopyMerge rejects a disk header looser than either side', () {
      final original = withAi([a], 'open');
      final copy = withAi([a], 'privileged');
      expect(verifyConflictCopyMerge(withAi([a], 'open'), original, copy, topOfChain: false), isNotNull);
      expect(verifyConflictCopyMerge(withAi([a], 'privileged'), original, copy, topOfChain: false), isNull);
      // At the top, absent is Guarded: a disk without the field is strict enough.
      expect(verifyConflictCopyMerge(withAi([a], null), original, copy, topOfChain: true), isNull);
      expect(verifyConflictCopyMerge(withAi([a], null), original, copy, topOfChain: false), isNotNull);
    });
  });

  group('consumedCopyHeld', () {
    final v1 = edit(a, 'v1');
    final conflicted = a.withConflict(BoxConflict.other(node: v1.toRaw(), at: 3));

    test('the merged file holds the copy', () {
      final copy = pageOf([a, b]);
      final disk = readPage(writePage(merge(pageOf([a]), copy).page));
      expect(consumedCopyHeld(disk, copy, topOfChain: false), isNull);
    });

    test('the pre-merge file put back does not', () {
      expect(consumedCopyHeld(pageOf([a]), pageOf([a, b]), topOfChain: false), contains('b'));
    });

    test('a box edited from the copy\'s version, or recording it, is held', () {
      final copy = pageOf([a]);
      expect(consumedCopyHeld(pageOf([edit(a, 'later')]), copy, topOfChain: false), isNull);
      // Another device's version, not edited from the copy's.
      final other = BoxRecord.create(
        id: 'a',
        typeId: 'test.plain',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 50),
        data: RawJson.encode('other'),
        snapshotText: 'snap:other',
        rev: 'r-other',
      );
      final recording = other.withConflict(BoxConflict.other(node: a.toRaw(), at: 1));
      expect(consumedCopyHeld(pageOf([recording]), copy, topOfChain: false), isNull);
      expect(consumedCopyHeld(pageOf([other]), copy, topOfChain: false), isNotNull);
    });

    test('a version recorded at another place is held, not a sealed one nor a deletion', () {
      // The box on disk shows another version and records a's, moved since.
      BoxRecord recording(String deleted) => BoxRecord.create(
        id: 'a',
        typeId: 'test.plain',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 50),
        data: RawJson.encode('other'),
        snapshotText: 'snap:other',
        rev: 'r-other',
      ).withConflicts([
        BoxConflict.tryRead(
          RawJson.parse('{"node":${a.withBounds(const Bounds(8, 4, 100, 50)).toRaw().text},"at":1$deleted}'),
        )!,
      ]);
      expect(consumedCopyHeld(pageOf([recording('')]), pageOf([a]), topOfChain: false), isNull);
      final sealed = a.withSeal(BoxSeal(rev: a.rev, at: 5, by: 'steward'));
      expect(consumedCopyHeld(pageOf([recording('')]), pageOf([sealed]), topOfChain: false), isNotNull);
      expect(consumedCopyHeld(pageOf([recording(',"deleted":true')]), pageOf([a]), topOfChain: false), isNotNull);
    });

    test('equal revs without the copy\'s recorded conflict fail, with it pass', () {
      final copy = pageOf([conflicted]);
      expect(conflicted.rev, a.rev);
      expect(consumedCopyHeld(pageOf([a]), copy, topOfChain: false), contains('recorded'));
      expect(consumedCopyHeld(pageOf([conflicted]), copy, topOfChain: false), isNull);
    });

    test('equal revs without the copy\'s landed marker fail, with any marker pass', () {
      final landed = a.withLanded(BoxLanded(at: 5));
      final copy = pageOf([landed]);
      expect(consumedCopyHeld(pageOf([a]), copy, topOfChain: false), contains('landed'));
      expect(consumedCopyHeld(pageOf([a.withLanded(BoxLanded(at: 9))]), copy, topOfChain: false), isNull);
    });

    test('a version placed beside its box is held, by a new box of its own', () {
      final here = edit(a, 'here');
      final there = edit(a, 'there');
      final copy = pageOf([there, b]);
      final placed = there.withId('new');
      // The same text under a revision of its own is another box (0199).
      expect(consumedCopyHeld(pageOf([here, b, placed]), copy, topOfChain: false), isNull);
      expect(consumedCopyHeld(pageOf([here, b]), copy, topOfChain: false), contains('older'));
      expect(consumedCopyHeld(pageOf([here, b, box('new', 'there')]), copy, topOfChain: false), contains('older'));
      // The copy's own box with that text stands for itself only.
      final twice = pageOf([there, there.withId('c')]);
      expect(consumedCopyHeld(pageOf([here, there.withId('c')]), twice, topOfChain: false), contains('older'));
      // One placed box holds one version.
      final two = pageOf([there, there.withId('b')]);
      expect(consumedCopyHeld(pageOf([here, b, placed]), two, topOfChain: false), contains('older'));
      expect(consumedCopyHeld(pageOf([here, b, placed, there.withId('n2')]), two, topOfChain: false), isNull);
      // The copy's recorded versions and landed marker stay with the box.
      final records = pageOf([there.withConflict(BoxConflict.other(node: v1.toRaw(), at: 3))]);
      expect(consumedCopyHeld(pageOf([here, placed]), records, topOfChain: false), isNotNull);
      final landed = pageOf([there.withLanded(BoxLanded(at: 5))]);
      expect(consumedCopyHeld(pageOf([here, placed]), landed, topOfChain: false), isNotNull);
    });
    test('a box that took a new id is found by revision', () {
      final copy = pageOf([b]);
      expect(consumedCopyHeld(pageOf([b.withId('n')]), copy, topOfChain: false), isNull);
    });

    test('disk nodes are claimed one to one', () {
      final twin = box('t', 'two').withId('t');
      // Two copy-only boxes with the same rev under other ids: one disk box
      // can't stand for both.
      final c1 = BoxRecord.create(
        id: 'c1',
        typeId: 'test.plain',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 10, 10),
        data: RawJson.encode('same'),
        snapshotText: 'snap:same',
        rev: 'r-same',
      );
      final c2 = c1.withId('c2');
      final copy = pageOf([c1, c2]);
      expect(consumedCopyHeld(pageOf([twin, c1.withId('n1')]), copy, topOfChain: false), isNotNull);
      expect(consumedCopyHeld(pageOf([c1.withId('n1'), c1.withId('n2')]), copy, topOfChain: false), isNull);
    });

    test('the end of this app\'s own edits holds the copy\'s box, by revision and content', () {
      final e1 = edit(a, '1'), e2 = edit(e1, '2'), e3 = edit(e2, '3');
      BoxRecord? step(BoxRecord? end, BoxRecord from, BoxRecord to) =>
          nextOwnEnd(copied: a, end: end, from: from, to: to);
      expect(step(null, a, e1), same(e1));
      expect(step(e1, e1, e2), same(e2));
      expect(step(e2, e2, e2.withBounds(const Bounds(9, 9, 9, 9))), same(e2), reason: 'a move is no step');
      expect(step(e1, e2, e3), isNull, reason: 'a step is missing');
      expect(step(null, e1, e2), same(e2), reason: 'e1 is one step from the copy, whoever made it');
      expect(step(null, e2, e3), isNull, reason: 'e2 is two steps from it, and was not this app\'s');
      final sealed = a.withSeal(BoxSeal(rev: a.rev, at: 5, by: 'steward'));
      expect(nextOwnEnd(copied: sealed, end: null, from: e1, to: e2), isNull, reason: 'changed after sealing');
      final back = e1.withContent(data: RawJson.encode('back'), dataVersion: 1, snapshotText: 'back', newRev: a.rev!);
      expect(nextOwnEnd(copied: back, end: null, from: e1, to: e2), isNull, reason: 'each names the other as its base');
      final taken = e1.withConflict(BoxConflict.other(node: e2.toRaw(), at: 1));
      expect(step(e1, taken, e2), isNull, reason: 'a recorded version taken over');
      final copy = pageOf([a]);
      String? held(BoxRecord d, Map<String, BoxRecord> ends) =>
          consumedCopyHeld(pageOf([d]), copy, ownEnds: ends, topOfChain: false);
      expect(held(e2, const {}), contains('older'));
      expect(held(e2, {'a': e2}), isNull);
      expect(held(e3, {'a': e2}), contains('older'));
      final other = e2.withContent(data: RawJson.encode('x'), dataVersion: 1, snapshotText: 'x', newRev: e2.rev!);
      expect(held(other, {'a': e2}), contains('older'));
    });

    test('touched boxes and a touched header are not checked', () {
      expect(consumedCopyHeld(pageOf([a]), pageOf([a, b]), touched: {'b'}, topOfChain: false), isNull);
      final strict = pageOf([a]).withMeta(pageOf([a]).meta.withAiAccess(AiAccess.guarded));
      final loose = pageOf([a]).withMeta(pageOf([a]).meta.withAiAccess(AiAccess.open));
      expect(consumedCopyHeld(loose, strict, topOfChain: false), contains('AI access'));
      expect(consumedCopyHeld(loose, strict, headerTouched: true, topOfChain: false), isNull);
      expect(consumedCopyHeld(strict, loose, topOfChain: false), isNull);
    });

    test('a foreign node needs its equal on disk, or a record at its id', () {
      const f = '{"id":"f","type":"text","x":0,"y":0,"width":5,"height":5,"text":"A"}';
      final copy = pageOf([raw(f, 'f')]);
      expect(consumedCopyHeld(pageOf([raw(f, 'f')]), copy, topOfChain: false), isNull);
      expect(consumedCopyHeld(pageOf([]), copy, topOfChain: false), isNotNull);
    });
  });

  // A revision match is the same version only with the same content.
  group('same rev, other content', () {
    BoxRecord sameRev(BoxRecord b, String data) => BoxRecord.create(
      id: b.id,
      typeId: b.typeId,
      dataVersion: b.dataVersion,
      bounds: b.bounds,
      data: RawJson.encode(data),
      snapshotText: 'snap:$data',
      rev: b.rev!,
    );

    test('consumedCopyHeld, same id: other data is older, same data or other bounds hold', () {
      final copy = pageOf([a]);
      expect(consumedCopyHeld(pageOf([sameRev(a, 'changed')]), copy, topOfChain: false), contains('older'));
      expect(consumedCopyHeld(pageOf([sameRev(a, 'one')]), copy, topOfChain: false), isNull);
      expect(
        consumedCopyHeld(pageOf([a.withBounds(const Bounds(9, 9, 100, 50))]), copy, topOfChain: false),
        isNull,
      );
    });

    test('consumedCopyHeld, re-id\'d copy box: the box with its content is claimed', () {
      final copy = pageOf([b]);
      final wrong = sameRev(b, 'other').withId('n1');
      final right = b.withId('n2');
      expect(consumedCopyHeld(pageOf([wrong, right]), copy, topOfChain: false), isNull);
      expect(consumedCopyHeld(pageOf([wrong]), copy, topOfChain: false), contains('older'));
      expect(consumedCopyHeld(pageOf([wrong, sameRev(b, 'else').withId('n2')]), copy, topOfChain: false),
          isNotNull);
    });

    test('merge records the copy\'s form; verify and consumedCopyHeld pass', () {
      final original = pageOf([sameRev(a, 'mine')]);
      final copy = pageOf([sameRev(a, 'theirs')]);
      final m = merge(original, copy);
      expect(m.conflictedIds, {'a'});
      final x = m.page.node('a')! as BoxRecord;
      expect(dataOf(x), 'mine');
      expect(x.conflicts.single.node, copy.node('a')!.toRaw());
      final disk = readPage(writePage(m.page));
      expect(verifyMerge(disk, original, copy), isNull);
      expect(consumedCopyHeld(disk, copy, topOfChain: false), isNull);
      // Verify rejects the original put back without the record.
      expect(verifyMerge(original, original, copy), isNotNull);
    });

    // A box whose base revision is its own revision proves no ancestry (R-4).
    BoxRecord selfBased(BoxRecord b, String data) => b.withContent(
      data: RawJson.encode(data),
      dataVersion: b.dataVersion,
      snapshotText: 'snap:$data',
      newRev: b.rev!,
    );

    test('a self-referential base revision is no ancestry: the copy\'s content is recorded', () {
      final original = pageOf([selfBased(a, 'mine')]);
      final copy = pageOf([sameRev(a, 'theirs')]);
      expect((original.node('a')! as BoxRecord).baseRev, (original.node('a')! as BoxRecord).rev);
      final m = merge(original, copy);
      expect(m.conflictedIds, {'a'});
      final x = m.page.node('a')! as BoxRecord;
      expect(dataOf(x), 'mine');
      expect(x.conflicts.single.node, copy.node('a')!.toRaw());
      // The other way round: the copy carries the self-reference.
      final m2 = merge(pageOf([sameRev(a, 'theirs')]), pageOf([selfBased(a, 'mine')]));
      expect(m2.conflictedIds, {'a'});
      expect(dataOf(m2.page.node('a')), 'theirs');
    });

    test('a self-referential base revision does not let verify or the consumed-copy recheck pass', () {
      final original = pageOf([selfBased(a, 'mine')]);
      final copy = pageOf([sameRev(a, 'theirs')]);
      // The original put back without the copy's version recorded.
      expect(verifyMerge(original, original, copy), isNotNull);
      expect(consumedCopyHeld(original, copy, topOfChain: false), isNotNull);
      final disk = readPage(writePage(merge(original, copy).page));
      expect(verifyMerge(disk, original, copy), isNull);
      expect(consumedCopyHeld(disk, copy, topOfChain: false), isNull);
    });

    // Two versions that each name the other as their base prove no ancestry
    // either (area-3 R-1).
    BoxRecord based(String rev, String baseRev, String data) =>
        BoxRecord.create(
          id: 'a',
          typeId: a.typeId,
          dataVersion: a.dataVersion,
          bounds: a.bounds,
          data: RawJson.encode(data),
          snapshotText: 'snap:$data',
          rev: baseRev,
        ).withContent(
          data: RawJson.encode(data),
          dataVersion: a.dataVersion,
          snapshotText: 'snap:$data',
          newRev: rev,
        );

    test('reciprocal base revisions: the original is kept and the copy recorded once, in both orders', () {
      final one = based('r1', 'r2', 'one');
      final two = based('r2', 'r1', 'two');
      for (final (o, c) in [(one, two), (two, one)]) {
        final original = pageOf([o]);
        final copy = pageOf([c]);
        for (final forRecovery in [false, true]) {
          PageMerge go(NotedPage into) => mergeConflictCopy(
            into,
            copy,
            registry(),
            copyTime: 777,
            topOfChain: false,
            forRecovery: forRecovery,
          );
          final m = go(original);
          expect(m.conflictedIds, {'a'});
          final x = m.page.node('a')! as BoxRecord;
          expect(dataOf(x), dataOf(o));
          expect(x.conflicts.single.node, c.toRaw());
          final disk = readPage(writePage(m.page));
          expect(verifyMerge(disk, original, copy, forRecovery: forRecovery), isNull);
          expect(consumedCopyHeld(disk, copy, topOfChain: false), isNull);
          expect((go(disk).page.node('a')! as BoxRecord).conflicts, hasLength(1), reason: 'a repeat adds nothing');
        }
      }
    });

    test('reciprocal base revisions: verify and the consumed-copy recheck refuse a lone survivor', () {
      final original = pageOf([based('r1', 'r2', 'one')]);
      final copy = pageOf([based('r2', 'r1', 'two')]);
      expect(verifyMerge(original, original, copy), contains('was lost'));
      expect(verifyMerge(copy, original, copy), contains('was lost'));
      expect(consumedCopyHeld(original, copy, topOfChain: false), contains('older'));
    });

    test('same rev and same content records nothing', () {
      final original = pageOf([a]);
      final copy = pageOf([a.withBounds(const Bounds(3, 3, 100, 50))]);
      final m = merge(original, copy);
      expect(m.conflictedIds, isEmpty);
      expect((m.page.node('a')! as BoxRecord).conflicts, isEmpty);
    });

    test('re-id after a foreign-id collision: a box changed under its rev is added again', () {
      const f = '{"id":"x","type":"text","x":0,"y":0,"width":5,"height":5,"text":"A"}';
      final x = sameRev(box('x', 'v'), 'copy');
      final original = pageOf([raw(f, 'x')]);
      final copy = pageOf([x]);
      final first = merge(original, copy).page;
      final reidd = first.nodes.whereType<BoxRecord>().single;
      expect(reidd.id, isNot('x'));
      // The same copy again adds nothing.
      expect(merge(first, copy).page.nodes, hasLength(2));
      // The kept box was changed under its rev: the copy's box is added again.
      final changed = first.replaceNode(sameRev(reidd, 'changed'));
      final again = merge(changed, copy).page;
      expect(again.nodes, hasLength(3));
      final disk = readPage(writePage(again));
      expect(consumedCopyHeld(disk, copy, topOfChain: false), isNull);
    });

    test('an unsupported type is compared byte for byte', () {
      BoxRecord u(String data) => BoxRecord.create(
        id: 'u',
        typeId: 'x.unregistered',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 10, 10),
        data: RawJson.trusted(data),
        snapshotText: 's',
        rev: 'r-u',
      );
      expect(sameBoxVersion(u('{"k":1}'), u('{"k":2}')), isFalse);
      expect(sameBoxVersion(u('{"k":1}'), u('{"k": 1}')), isFalse);
      expect(sameBoxVersion(u('{"k":1}'), u('{"k":1}')), isTrue);
    });
  });

  // A recorded version this build can't read is still a version: the page that
  // retires a copy must hold it as written (invariant 2).
  group('recorded versions as written', () {
    const newer = '{"at":5,"variant":{"text":"only here"}}';
    const other = '{"at":6,"variant":{"text":"another"}}';
    BoxRecord records(BoxRecord b, String field) {
      final fields = b.fields.set('noted', b.noted.set('conflicts', RawJson.trusted(field)).toRaw());
      return BoxRecord.tryRead(fields, fields.toRaw())!;
    }

    test('holdsConflictRecords compares the entries as written, the same one once', () {
      final plain = a;
      final one = records(a, '[$newer]');
      expect(holdsConflictRecords(plain, plain), isTrue);
      expect(holdsConflictRecords(plain, records(a, '[]')), isTrue);
      expect(holdsConflictRecords(plain, one), isFalse);
      expect(holdsConflictRecords(one, plain), isTrue);
      expect(holdsConflictRecords(records(a, '[$other, $newer]'), one), isTrue);
      expect(holdsConflictRecords(one, records(a, '[$newer,$newer]')), isTrue);
      expect(holdsConflictRecords(one, records(a, '[$newer,$other]')), isFalse);
      // Not an array: only the same field holds it.
      final odd = records(a, '{"v":2}');
      expect(holdsConflictRecords(odd, odd), isTrue);
      expect(holdsConflictRecords(one, odd), isFalse);
      expect(holdsConflictRecords(odd, one), isFalse);
    });

    test('withoutConflictRecords drops the settled entries only', () {
      final x = records(a, '[$newer,$other]');
      expect(withoutConflictRecords(x, {other}).noted['conflicts']!.text, '[$newer]');
      expect(withoutConflictRecords(x, {newer, other}).noted['conflicts'], isNull);
      expect(identical(withoutConflictRecords(x, {'{}'}), x), isTrue);
    });

    test('a copy whose only extra is an unreadable record is not verified without it', () {
      final original = pageOf([a, b]);
      final copy = pageOf([records(a, '[$newer]'), b]);
      expect(verifyMerge(original, original, copy), contains('recorded version'));
      expect(consumedCopyHeld(original, copy, topOfChain: false), contains('recorded version'));
      // The merge can't combine it either, so nothing it writes is accepted.
      expect(verifyMerge(merge(original, copy).page, original, copy), contains('recorded version'));
      expect(verifyMerge(copy, original, copy), isNull);
      expect(consumedCopyHeld(copy, copy, topOfChain: false), isNull);
    });

    test('the original loses no unreadable record, whether the copy has the box or not', () {
      final original = pageOf([records(a, '[$newer]'), b]);
      expect(verifyMerge(pageOf([a, b]), original, pageOf([a, b])), contains('recorded version'));
      expect(verifyMerge(pageOf([a, b]), original, pageOf([b])), contains('recorded version'));
      expect(verifyMerge(original, original, pageOf([b])), isNull);
    });

    test('the same record twice verifies when it is held once; an absent one fails', () {
      final readable = BoxConflict.other(node: edit(a, 'lost').toRaw(), at: 3).raw.text;
      for (final x in [readable, newer]) {
        final copy = pageOf([records(a, '[$x,$x]')]);
        final disk = pageOf([records(a, '[$x]')]);
        expect(verifyMerge(disk, pageOf([a]), copy), isNull);
        expect(consumedCopyHeld(disk, copy, topOfChain: false), isNull);
        expect(verifyMerge(pageOf([a]), pageOf([a]), copy), isNotNull);
        expect(verifyMerge(disk, pageOf([a]), pageOf([records(a, '[$x,$other]')])), isNotNull);
      }
      // The merge writes the readable one once.
      final original = pageOf([a]);
      final copy = pageOf([records(a, '[$readable,$readable]')]);
      final disk = readPage(writePage(merge(original, copy).page));
      expect((disk.node('a')! as BoxRecord).conflicts, hasLength(1));
      expect(verifyMerge(disk, original, copy), isNull);
    });

    test('a box that took a new id keeps its records; another box can not lend them', () {
      final c = records(b, '[$newer]');
      final copy = pageOf([a, c]);
      final original = pageOf([a]);
      expect(verifyMerge(pageOf([a, c.withId('n')]), original, copy), isNull);
      expect(consumedCopyHeld(pageOf([a, c.withId('n')]), copy, topOfChain: false), isNull);
      expect(verifyMerge(pageOf([a, b.withId('n')]), original, copy), isNotNull);
      expect(consumedCopyHeld(pageOf([a, b.withId('n')]), copy, topOfChain: false), isNotNull);
      final lent = pageOf([records(a, '[$newer]'), b.withId('n')]);
      expect(verifyMerge(lent, original, copy), isNotNull);
      expect(consumedCopyHeld(lent, copy, topOfChain: false), isNotNull);
    });

    test('a sibling with an id of its own does not stand for another box', () {
      final x = records(b, '[$newer]').withId('x');
      final y = b.withId('y');
      final original = pageOf([a]);
      final copy = pageOf([a, x, y]);
      expect(verifyMerge(merge(original, copy).page, original, copy), isNull);
      // The record of x sits on y: neither box is as it was.
      final swapped = pageOf([a, x.withoutConflicts(), records(y, '[$newer]')]);
      expect(verifyMerge(swapped, original, copy), 'box x is missing');
      // A box the user changed since the merge is no evidence for another one.
      final disk = pageOf([a, records(y, '[$newer]')]);
      expect(consumedCopyHeld(disk, copy, touched: {'y'}, topOfChain: false), 'box x is missing');
      expect(consumedCopyHeld(disk, copy, touched: {'x'}, topOfChain: false), isNull);
    });

    test('a merge nested deeper than the reader goes is refused', () {
      final deep = box('u', 'x').withContent(
        data: RawJson.trusted('${'[' * 506}1${']' * 506}'),
        dataVersion: 1,
        snapshotText: 'deep',
        newRev: 'd1',
      );
      final original = pageOf([edit(box('u', 'x'), 'mine')]);
      final copy = readPage(writePage(pageOf([deep])));
      final m = merge(original, copy).page;
      expect(() => readPage(writePage(m)), throwsA(isA<PageFormatException>()));
      expect(verifyMerge(m, original, copy), contains('Nesting too deep'));
    });

    test('twins of one version: the plain one does not take the node the other needs', () {
      final c1 = b.withId('c1');
      final c2 = records(b, '[$newer]').withId('c2');
      final original = pageOf([a]);
      final copy = pageOf([c1, c2]);
      final disk = pageOf([a, c2.withId('n1'), c1.withId('n2')]);
      expect(verifyMerge(disk, original, copy), isNull);
      expect(consumedCopyHeld(disk, copy, topOfChain: false), isNull);
    });

    test('a version with a record finds its node whatever the order, and nothing is added a second time', () {
      String f(String id) => '{"id":"$id","type":"text","x":0,"y":0,"width":5,"height":5,"text":"$id"}';
      final v = box('v', 'same');
      final kept = [records(v, '[$newer]').withId('R'), v.withId('S')];
      final copies = [v.withId('X'), records(v, '[$newer]').withId('Y')];
      for (final own in [kept, kept.reversed.toList()]) {
        for (final (x, y) in [('X', 'Y'), ('Y', 'X')]) {
          final original = pageOf([raw(f(x), x), raw(f(y), y), ...own]);
          for (final c in [copies, copies.reversed.toList()]) {
            final copy = pageOf(c);
            final merged = readPage(writePage(merge(original, copy).page));
            expect(merged.nodes, hasLength(4), reason: 'the original holds both versions already');
            expect(verifyMerge(merged, original, copy), isNull);
          }
        }
      }
    });

    test('a node taken first is given up for one that can use no other', () {
      final v = box('v', 'same');
      const third = '{"at":7,"variant":{}}';
      final c1 = records(v, '[$newer,$other]').withId('c1');
      final c2 = records(v, '[$third]').withId('c2');
      final all = records(v, '[$newer,$other,$third]').withId('n1');
      final two = records(v, '[$newer,$other]').withId('n2');
      for (final nodes in [[all, two], [two, all]]) {
        for (final c in [[c1, c2], [c2, c1]]) {
          expect(verifyMerge(pageOf([a, ...nodes]), pageOf([a]), pageOf(c)), isNull);
          expect(consumedCopyHeld(pageOf([a, ...nodes]), pageOf(c), topOfChain: false), isNull);
        }
      }
      // One node still stands for one box only.
      expect(verifyMerge(pageOf([a, all]), pageOf([a]), pageOf([c1, c2])), isNotNull);
      expect(consumedCopyHeld(pageOf([a, all]), pageOf([c1, c2]), topOfChain: false), isNotNull);
    });

    test('a box the original already holds without the record is not dropped from the merge as held', () {
      const f = '{"id":"x","type":"text","x":0,"y":0,"width":5,"height":5,"text":"A"}';
      final x = records(box('x', 'v'), '[$newer]');
      final original = pageOf([raw(f, 'x'), box('x', 'v').withId('k')]);
      final copy = pageOf([x]);
      final disk = readPage(writePage(merge(original, copy).page));
      expect(disk.nodes.whereType<BoxRecord>().where((d) => holdsConflictRecords(d, x)), hasLength(1));
      expect(verifyMerge(disk, original, copy), isNull);
      expect(verifyMerge(original, original, copy), isNotNull);
    });
  });
}
