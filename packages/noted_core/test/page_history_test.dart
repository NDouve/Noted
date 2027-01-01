// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

BoxRecord box(String id, {double x = 0}) => BoxRecord.create(
  id: id,
  typeId: 't',
  dataVersion: 1,
  bounds: Bounds(x, 0, 10, 10),
  data: RawJson.nullValue,
  snapshotText: '',
  rev: 'r',
);

final codecs = CodecRegistry();

void main() {
  orderTests();
  final empty = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));

  test('undo and redo an add, a move and a remove', () {
    final h = PageHistory();
    var page = empty.insertNode(box('a'));
    h.record(const PageChange.added('a'));

    final a = page.node('a')! as BoxRecord;
    page = page.replaceNode(a.withBounds(const Bounds(50, 0, 10, 10)));
    h.record(PageChange.bounds('a', a.bounds));

    page = page.insertNode(box('b'));
    h.record(const PageChange.added('b'));
    final bIndex = page.indexOf('b');
    page = page.removeNode('b');
    h.record(PageChange.removed(box('b'), bIndex));

    page = h.undo(page, codecs).page!; // remove b undone
    expect(page.node('b'), isNotNull);
    page = h.undo(page, codecs).page!; // add b undone
    expect(page.node('b'), isNull);
    page = h.undo(page, codecs).page!; // move undone
    expect(page.node('a')!.bounds!.x, 0);
    page = h.redo(page, codecs).page!;
    expect(page.node('a')!.bounds!.x, 50);
    page = h.undo(page, codecs).page!;
    page = h.undo(page, codecs).page!; // add a undone
    expect(page.nodes, isEmpty);
    expect(h.undo(page, codecs).page, isNull);
    page = h.redo(page, codecs).page!;
    expect(page.node('a'), isNotNull);
  });

  test('lastUndoStep is the step undo would take, and no other', () {
    final h = PageHistory(limit: 2);
    expect(h.lastUndoStep, isNull);
    final page = empty.insertNode(box('a')).insertNode(box('b'));
    h.record(const PageChange.added('a'));
    final first = h.lastUndoStep;
    expect(first, isNotNull);
    expect(h.lastUndoStep, same(first));

    // The same change again is another step.
    h.record(const PageChange.added('a'));
    final second = h.lastUndoStep;
    expect(second, isNot(same(first)));
    final back = h.undo(page, codecs).page!;
    expect(h.lastUndoStep, same(first));
    h.redo(back, codecs);
    expect(h.lastUndoStep, isNot(anyOf(same(first), same(second))));

    // At the limit the number of steps stays, and the step is another.
    final third = h.lastUndoStep;
    h.record(const PageChange.added('b'));
    expect(h.lastUndoStep, isNot(same(third)));
  });

  test('changes that no longer apply are skipped', () {
    final h = PageHistory();
    var page = empty.insertNode(box('a'));
    h.record(const PageChange.added('a'));
    h.record(const PageChange.bounds('gone', Bounds.zero));
    page = h.undo(page, codecs).page!;
    expect(page.nodes, isEmpty);
  });

  test('forgetAdded drops a discarded empty box', () {
    final h = PageHistory()..record(const PageChange.added('a'));
    h.forgetAdded('a');
    expect(h.canUndo, isFalse);
  });

  test('forgetAdded works when a later box was added first', () {
    final h = PageHistory()
      ..record(const PageChange.added('a'))
      ..record(const PageChange.bounds('a', Bounds.zero))
      ..record(const PageChange.added('b'));
    h.forgetAdded('a');
    var page = empty.insertNode(box('b'));
    page = h.undo(page, codecs).page!;
    expect(page.nodes, isEmpty);
    expect(h.canUndo, isFalse);
  });

  test('undoing a height resize restores auto height too', () {
    final h = PageHistory();
    final a = box('a');
    var page = empty.insertNode(a.withBounds(const Bounds(0, 0, 10, 50)).withFixedHeight(true));
    h.record(PageChange.bounds('a', a.bounds));
    page = h.undo(page, codecs).page!;
    final undone = page.node('a')! as BoxRecord;
    expect(undone.bounds.height, 10);
    expect(undone.fixedHeight, isFalse);
    page = h.redo(page, codecs).page!;
    expect((page.node('a')! as BoxRecord).fixedHeight, isTrue);
  });

  test('content changes are replayed as diffs through the codec', () {
    const codec = _SetCodec();
    final registry = CodecRegistry()..register(codec);
    final h = PageHistory();
    // The box had [a]; an edit added b and grew the box.
    final before = BoxRecord.create(
      id: 's',
      typeId: 'test.set',
      dataVersion: 1,
      bounds: const Bounds(0, 0, 10, 10),
      data: RawJson.encode(['a']),
      snapshotText: 'a',
      rev: 'r0',
    );
    final after = commitBox(before, codec, ['a', 'b']).withBounds(const Bounds(0, 0, 20, 10));
    var page = empty.insertNode(after);
    h.record(PageChange.content('s', const _SetEdit(remove: ['b']), boundsBefore: before.bounds));

    page = h.undo(page, registry).page!;
    var box = page.node('s')! as BoxRecord;
    expect(box.data!.decode(), ['a']);
    expect(box.bounds.width, 10);
    expect(box.rev, isNot(after.rev));

    page = h.redo(page, registry).page!;
    box = page.node('s')! as BoxRecord;
    expect(box.data!.decode(), ['a', 'b']);
    expect(box.bounds.width, 20);

    // Without the box's codec the change can't apply and is skipped.
    expect(h.undo(page, CodecRegistry()).page, isNull);
  });

  group('discardEmpty', () {
    const codec = _SetCodec();
    final registry = CodecRegistry()..register(codec);
    final blank = BoxRecord.create(
      id: 's',
      typeId: 'test.set',
      dataVersion: 1,
      bounds: const Bounds(0, 0, 10, 10),
      data: RawJson.encode(const <String>[]),
      snapshotText: '',
      rev: 'r0',
    );
    bool blankBox(BoxRecord b) => b.data!.text == '[]';

    test('a box the last step emptied is one removal, undone whole', () {
      final h = PageHistory()..record(const PageChange.content('s', _SetEdit(add: ['a'])));
      var page = h.discardEmpty('s', empty.insertNode(blank), registry, isEmpty: blankBox);
      expect(page.nodes, isEmpty);
      page = h.undo(page, registry).page!;
      expect((page.node('s')! as BoxRecord).data!.decode(), ['a']);
      expect(h.canUndo, isFalse, reason: 'emptying and removing are one step');
      page = h.redo(page, registry).page!;
      expect(page.nodes, isEmpty);
    });

    // The steps on top of the one that emptied the box, and what they need.
    final moved = blank.withBounds(const Bounds(50, 0, 10, 10));
    for (final (name, later, now) in [
      ('a move of the box', PageChange.bounds('s', blank.bounds), moved),
      ('the page background', const PageChange.background(null), blank),
    ]) {
      test('emptied beneath $name: the removal holds the content', () {
        final h = PageHistory()
          ..record(const PageChange.content('s', _SetEdit(add: ['a'])))
          ..record(later);
        var page = h.discardEmpty('s', empty.insertNode(now), registry, isEmpty: blankBox);
        expect(page.nodes, isEmpty);
        for (var round = 0; round < 2; round++) {
          page = h.undo(page, registry).page!;
          final box = page.node('s')! as BoxRecord;
          expect(box.data!.decode(), ['a']);
          expect(box.bounds, now.bounds);
          page = h.undo(page, registry).page!;
          expect((page.node('s')! as BoxRecord).bounds, blank.bounds);
          expect(h.canUndo, isFalse, reason: 'the emptying is part of the removal');
          page = h.redo(page, registry).page!;
          page = h.redo(page, registry).page!;
          expect(page.nodes, isEmpty);
        }
      });
    }

    test('added, filled, emptied and moved: undone back to the add', () {
      final h = PageHistory()
        ..record(const PageChange.added('s'))
        ..record(const PageChange.content('s', _SetEdit(remove: ['a'])))
        ..record(const PageChange.content('s', _SetEdit(add: ['a'])))
        ..record(PageChange.bounds('s', blank.bounds));
      var page = h.discardEmpty('s', empty.insertNode(moved), registry, isEmpty: blankBox);
      page = h.undo(page, registry).page!;
      expect((page.node('s')! as BoxRecord).data!.decode(), ['a']);
      page = h.undo(page, registry).page!;
      page = h.undo(page, registry).page!;
      expect((page.node('s')! as BoxRecord).data!.decode(), isEmpty);
      page = h.undo(page, registry).page!;
      expect(page.nodes, isEmpty);
      expect(h.canUndo, isFalse);
    });

    test('emptied with another box in one step: the other keeps its undo', () {
      final other = commitBox(blank, codec, const <String>[]).withId('o');
      final h = PageHistory()
        ..record(
          const PageChange.group([
            PageChange.content('o', _SetEdit(add: ['b'])),
            PageChange.content('s', _SetEdit(add: ['a'])),
          ]),
        )
        ..record(const PageChange.background(null));
      var page = h.discardEmpty('s', empty.insertNode(other).insertNode(blank), registry, isEmpty: blankBox);
      page = h.undo(page, registry).page!;
      expect((page.node('s')! as BoxRecord).data!.decode(), ['a']);
      page = h.undo(page, registry).page!;
      page = h.undo(page, registry).page!;
      expect((page.node('o')! as BoxRecord).data!.decode(), ['b']);
      expect((page.node('s')! as BoxRecord).data!.decode(), ['a']);
    });

    test('an encrypted box gets no such removal', () {
      final sealed = CodecRegistry()..register(const _SetCodec('noted.encrypted'));
      final box = BoxRecord.create(
        id: 's',
        typeId: 'noted.encrypted',
        dataVersion: 1,
        bounds: blank.bounds,
        data: blank.data!,
        snapshotText: '',
        rev: 'r0',
      );
      final h = PageHistory()
        ..record(const PageChange.added('s'))
        ..record(const PageChange.content('s', _SetEdit(add: ['a'])));
      expect(h.discardEmpty('s', empty.insertNode(box), sealed, isEmpty: blankBox).nodes, isEmpty);
      expect((h.canUndo, h.canRedo), (false, false));
    });

    test('a box that was never filled is forgotten', () {
      final h = PageHistory()..record(const PageChange.added('s'));
      expect(h.discardEmpty('s', empty.insertNode(blank), registry, isEmpty: blankBox).nodes, isEmpty);
      expect((h.canUndo, h.canRedo), (false, false));
    });

    test('a box whose content redo would bring back comes back with it (N-15)', () {
      final h = PageHistory()
        ..record(const PageChange.added('s'))
        ..recordUndone(const PageChange.content('s', _SetEdit(add: ['a'])));
      var page = h.discardEmpty('s', empty.insertNode(blank), registry, isEmpty: blankBox);
      expect(page.nodes, isEmpty);
      expect(h.canUndo, isFalse);
      page = h.redo(page, registry).page!;
      page = h.redo(page, registry).page!;
      expect((page.node('s')! as BoxRecord).data!.decode(), ['a']);
      page = h.undo(page, registry).page!;
      page = h.undo(page, registry).page!;
      expect(page.nodes, isEmpty);
    });

    test('recordUndone drops what could be redone before', () {
      final h = PageHistory()..record(const PageChange.background(null));
      final page = h.undo(empty.insertNode(blank), registry).page!;
      expect(h.canRedo, isTrue);
      h.recordUndone(const PageChange.content('s', _SetEdit(add: ['a'])));
      expect((h.redo(page, registry).page!.node('s')! as BoxRecord).data!.decode(), ['a']);
      expect(h.canRedo, isFalse);
    });

    test('a stale step does not bring its box back', () {
      final page = empty.insertNode(blank);
      final h = PageHistory()..record(const PageChange.content('s', _SetEdit(add: ['a'])));
      h.changedElsewhere(page, page.replaceNode(commitBox(blank, codec, ['theirs'])));
      final after = h.discardEmpty('s', page, registry, isEmpty: blankBox);
      expect(h.undo(after, registry).page, isNull);
    });
  });
}

/// Data is a sorted list of strings; edits add or remove items.
class _SetCodec extends BoxCodec<List<String>> {
  const _SetCodec([this.typeId = 'test.set']);
  @override
  final String typeId;
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  List<String> create() => const [];
  @override
  List<String> decode(Object? json, int storedVersion) => (json! as List).cast<String>();
  @override
  Object? encode(List<String> data) => data;
  @override
  String snapshotText(List<String> data) => data.join(',');
  @override
  AiExposure aiExposure(List<String> data) => const AiHidden();
}

class _SetEdit implements BoxEdit {
  const _SetEdit({this.add = const [], this.remove = const []});
  final List<String> add;
  final List<String> remove;
  @override
  (Object?, BoxEdit) apply(Object? data) {
    final items = (data! as List<String>).where((e) => !remove.contains(e)).toList()
      ..addAll(add)
      ..sort();
    return (items, _SetEdit(add: remove, remove: add));
  }
}

void orderTests() {
  final empty = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
  NotedPage three() => empty.insertNode(box('a')).insertNode(box('b')).insertNode(box('c'));
  List<String> ids(NotedPage p) => [for (final n in p.nodes) n.id];

  test('an order change undoes and redoes', () {
    final h = PageHistory();
    var page = three();
    // a brought to front: it was bottom-most.
    h.record(const PageChange.order('a', index: 0));
    page = page.moveNode('a', 2);
    expect(ids(page), ['b', 'c', 'a']);
    page = h.undo(page, codecs).page!;
    expect(ids(page), ['a', 'b', 'c']);
    page = h.redo(page, codecs).page!;
    expect(ids(page), ['b', 'c', 'a']);
    page = h.undo(page, codecs).page!;
    expect(ids(page), ['a', 'b', 'c']);
  });

  test('undo puts the node after its recorded predecessor, even when others moved', () {
    final h = PageHistory();
    var page = three();
    h.record(const PageChange.order('c', after: 'b', index: 2));
    page = page.moveNode('c', 0); // c sent to back
    page = page.moveNode('b', 2); // then b moved away: [c, a, b]
    page = h.undo(page, codecs).page!;
    expect(ids(page), ['a', 'b', 'c']);
  });

  test('a predecessor that is gone falls back to the clamped index', () {
    final h = PageHistory();
    var page = three();
    h.record(const PageChange.order('c', after: 'gone', index: 9));
    page = page.moveNode('c', 0);
    page = h.undo(page, codecs).page!;
    expect(ids(page), ['a', 'b', 'c']);
  });

  test('with no predecessor id recorded, undo goes by the index', () {
    final h = PageHistory()..record(const PageChange.order('c', index: 1));
    var page = three().moveNode('c', 0);
    page = h.undo(page, codecs).page!;
    expect(ids(page), ['a', 'c', 'b']);
  });

  test('a node that is gone is skipped', () {
    final h = PageHistory()..record(const PageChange.order('zz', index: 0));
    expect(h.undo(three(), codecs).page, isNull);
    expect(h.canRedo, isFalse);
  });

  test('forgetAdded drops the order records of a discarded box', () {
    final h = PageHistory()
      ..record(const PageChange.added('a'))
      ..record(const PageChange.order('a', index: 0))
      ..record(const PageChange.order('b', index: 0));
    h.forgetAdded('a');
    var page = three().moveNode('b', 2);
    page = h.undo(page, codecs).page!;
    expect(ids(page), ['b', 'a', 'c']);
    expect(h.canUndo, isFalse);
  });
}
