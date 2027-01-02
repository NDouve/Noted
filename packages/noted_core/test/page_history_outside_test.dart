// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

BoxRecord box(String id, {String rev = 'r1'}) => BoxRecord.create(
  id: id,
  typeId: 'test.set',
  dataVersion: 1,
  bounds: const Bounds(0, 0, 10, 10),
  data: RawJson.encode(['a']),
  snapshotText: 'a',
  rev: rev,
);

final registry = CodecRegistry()..register(const _SetCodec());
final empty = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));

BoxRecord edited(BoxRecord b, List<String> data) =>
    commitBox(b, const _SetCodec(), data);

/// What every step type expects, and an outside change that alters it.
void main() {
  test('changeRemoved: a deleted box comes back changed, alone or in a group, by the same step', () {
    final start = empty.insertNode(box('a'), 0).insertNode(box('b'), 1);
    for (final change in [
      PageChange.removed(box('a'), 0),
      PageChange.group([PageChange.removed(box('a'), 0), PageChange.removed(box('b'), 1)]),
      PageChange.group([
        PageChange.group([PageChange.removed(box('b'), 1), PageChange.removed(box('a'), 0)]),
      ]),
    ]) {
      final h = PageHistory()..record(change);
      h.changeRemoved('a', (b) => edited(b, ['changed']));
      h.changeRemoved('b', (_) => null);
      h.changeRemoved('c', (_) => fail('not in the history'));
      final gone = [for (final id in ['a', 'b']) if (change.expects.contains('node:$id')) id];
      final page = gone.fold<NotedPage>(start, (p, id) => p.removeNode(id));
      final back = h.undo(page, registry).page!;
      expect((back.node('a')! as BoxRecord).data!.decode(), ['changed']);
      expect((back.node('b')! as BoxRecord).data!.decode(), ['a']);
      expect(h.canUndo, isFalse);
      // Undone and redone: the version that Undo brings back then is the one deleted.
      h.redo(back, registry);
      h.changeRemoved('a', (b) => edited(b, ['again']));
      expect((h.undo(page, registry).page!.node('a')! as BoxRecord).data!.decode(), ['again']);
    }
  });

  group('expects names the keys of every step type', () {
    test('keys per step', () {
      Set<String> keys(PageChange c) => c.expects;
      expect(keys(const PageChange.added('a')), {'node:a'});
      expect(keys(PageChange.removed(box('a'), 0)), {'node:a'});
      expect(keys(PageChange.replaced(box('a'))), {'node:a'});
      expect(keys(const PageChange.bounds('a', Bounds.zero)), {'bounds:a'});
      expect(keys(PageChange.landed('a', null)), {'landed:a'});
      expect(keys(const PageChange.order('a', index: 0)), {'order:a'});
      expect(keys(const PageChange.background(null)), {'background'});
      expect(keys(const PageChange.content('a', _SetEdit())), {'content:a'});
      expect(
        keys(
          const PageChange.content('a', _SetEdit(), boundsBefore: Bounds.zero),
        ),
        {'content:a', 'bounds:a'},
      );
      expect(
        keys(
          const PageChange.group([
            PageChange.added('a'),
            PageChange.added('b'),
          ]),
        ),
        {'node:a', 'node:b'},
      );
    });
  });

  // One case per step type: [make] returns the page after the own change and
  // the step; [outside] the page after another device changed what it expects.
  final cases = <String, _Case>{
    'added': _Case(
      own: () => empty.insertNode(box('a')),
      step: const PageChange.added('a'),
      outside: (p) => p.node('a') == null
          ? p.insertNode(box('a', rev: 'r9'))
          : p.replaceNode(edited(p.node('a')! as BoxRecord, ['a', 'x'])),
    ),
    'replaced': _Case(
      own: () => empty.insertNode(edited(box('a'), ['b'])),
      step: PageChange.replaced(box('a')),
      outside: (p) => p.replaceNode(edited(p.node('a')! as BoxRecord, ['c'])),
    ),
    'removed': _Case(
      own: () => empty,
      step: PageChange.removed(box('a'), 0),
      outside: (p) => p.node('a') == null
          ? p.insertNode(box('a'))
          : p.replaceNode(edited(p.node('a')! as BoxRecord, ['q'])),
    ),
    'bounds': _Case(
      own: () =>
          empty.insertNode(box('a').withBounds(const Bounds(5, 0, 10, 10))),
      step: const PageChange.bounds('a', Bounds(0, 0, 10, 10)),
      outside: (p) => p.replaceNode(
        (p.node('a')! as BoxRecord).withBounds(const Bounds(9, 9, 10, 10)),
      ),
    ),
    'landed': _Case(
      own: () => empty.insertNode(box('a')),
      step: PageChange.landed('a', BoxLanded(at: 1)),
      outside: (p) => p.replaceNode(
        (p.node('a')! as BoxRecord).withLanded(BoxLanded(at: 7)),
      ),
    ),
    'order': _Case(
      own: () =>
          empty.insertNode(box('a')).insertNode(box('b')).insertNode(box('c')),
      step: const PageChange.order('c', after: 'a', index: 1),
      // A node inserted directly below c changes what sits under it.
      outside: (p) => p.insertNode(box('x'), p.indexOf('c')),
    ),
    'background': _Case(
      own: () => empty.withMeta(empty.meta.withBackground(PageBackground.dots)),
      step: const PageChange.background(null),
      outside: (p) => p.withMeta(p.meta.withBackground(PageBackground.graph)),
    ),
    'content': _Case(
      own: () => empty.insertNode(edited(box('a'), ['a', 'b'])),
      step: const PageChange.content('a', _SetEdit(remove: ['b'])),
      outside: (p) =>
          p.replaceNode(edited(p.node('a')! as BoxRecord, ['a', 'b', 'z'])),
    ),
  };

  for (final MapEntry(key: name, value: c) in cases.entries) {
    test(
      '$name: undo after an outside change is refused and changes nothing',
      () {
        final h = PageHistory()..record(c.step);
        final page = c.own();
        final outside = c.outside(page);
        h.changedElsewhere(page, outside);
        expect(h.canUndo, isTrue);
        final r = h.undo(outside, registry);
        expect(r.isChangedElsewhere, isTrue);
        expect(r.page, isNull);
        // The stale step is dropped: the next press has nothing.
        expect(h.canUndo, isFalse);
        expect(h.undo(outside, registry).isChangedElsewhere, isFalse);
      },
    );

    test('$name: redo after an outside change is refused', () {
      final h = PageHistory()..record(c.step);
      var page = c.own();
      final undone = h.undo(page, registry).page;
      expect(
        undone,
        isNotNull,
        reason: 'the step applies before any outside change',
      );
      page = undone!;
      final outside = c.outside(page);
      h.changedElsewhere(page, outside);
      expect(h.canRedo, isTrue);
      final r = h.redo(outside, registry);
      expect(r.isChangedElsewhere, isTrue);
      expect(r.page, isNull);
      expect(h.canRedo, isFalse);
    });
  }

  test('an outside change to an unrelated box leaves undo working', () {
    final h = PageHistory()
      ..record(const PageChange.bounds('a', Bounds(0, 0, 10, 10)));
    final page = empty
        .insertNode(box('a').withBounds(const Bounds(5, 0, 10, 10)))
        .insertNode(box('z'));
    final outside = page.replaceNode(
      edited(page.node('z')! as BoxRecord, ['q']),
    );
    h.changedElsewhere(page, outside);
    expect(h.undo(outside, registry).page!.node('a')!.bounds!.x, 0);
  });

  test(
    'an outside change to another key of the same box leaves undo working',
    () {
      final h = PageHistory()
        ..record(const PageChange.bounds('a', Bounds(0, 0, 10, 10)));
      final page = empty.insertNode(
        box('a').withBounds(const Bounds(5, 0, 10, 10)),
      );
      final outside = page.replaceNode(
        edited(page.node('a')! as BoxRecord, ['q']),
      );
      h.changedElsewhere(page, outside);
      final r = h.undo(outside, registry).page!;
      expect(r.node('a')!.bounds!.x, 0);
      expect((r.node('a')! as BoxRecord).data!.decode(), ['q']);
    },
  );

  test('an outside change that leaves every byte as it was marks nothing', () {
    final h = PageHistory()..record(const PageChange.added('a'));
    final page = empty.insertNode(box('a'));
    h.changedElsewhere(page, empty.insertNode(box('a')));
    expect(h.undo(page, registry).page, isNotNull);
  });

  test('a stale step under a skipped one is refused, not applied', () {
    final h = PageHistory()
      ..record(const PageChange.bounds('a', Bounds(0, 0, 10, 10)))
      ..record(const PageChange.bounds('gone', Bounds.zero));
    final page = empty.insertNode(
      box('a').withBounds(const Bounds(5, 0, 10, 10)),
    );
    final outside = page.replaceNode(
      (page.node('a')! as BoxRecord).withBounds(const Bounds(9, 9, 10, 10)),
    );
    h.changedElsewhere(page, outside);
    final r = h.undo(outside, registry);
    expect(r.isChangedElsewhere, isTrue);
    expect(h.canUndo, isFalse);
  });

  test('a blocked top entry stays and nothing happens, stale or not', () {
    final h = PageHistory()..record(const PageChange.content('a', _SetEdit()));
    final page = empty.insertNode(box('a'));
    final outside = page.replaceNode(
      edited(page.node('a')! as BoxRecord, ['z']),
    );
    h.changedElsewhere(page, outside);
    final r = h.undo(outside, registry, blockedTypes: {'test.set'});
    expect(r.page, isNull);
    expect(r.isChangedElsewhere, isFalse);
    expect(h.canUndo, isTrue);
  });

  group('groups', () {
    // Keep both: the box is replaced and a copy is added.
    test('a dependent group with one stale member is refused whole', () {
      final h = PageHistory()
        ..record(
          PageChange.group([
            PageChange.replaced(box('a')),
            const PageChange.added('copy'),
          ]),
        )
        ..record(const PageChange.added('below'));
      var page = empty
          .insertNode(box('a'))
          .insertNode(box('copy'))
          .insertNode(box('below'));
      page = h.undo(page, registry).page!; // below
      final outside = page.replaceNode(
        edited(page.node('a')! as BoxRecord, ['q']),
      );
      h.changedElsewhere(page, outside);
      expect(h.undo(outside, registry).isChangedElsewhere, isTrue);
      // The copy stays and the group is gone.
      expect(outside.node('copy'), isNotNull);
      expect(h.canUndo, isFalse);
    });

    test('an independent group loses only its stale members', () {
      final h = PageHistory()
        ..record(
          PageChange.group([
            const PageChange.bounds('a', Bounds(0, 0, 10, 10)),
            PageChange.landed('a', BoxLanded(at: 1)),
          ], independent: true),
        );
      final page = empty.insertNode(
        box('a').withBounds(const Bounds(5, 0, 10, 10)),
      );
      final outside = page.replaceNode(
        (page.node('a')! as BoxRecord).withLanded(BoxLanded(at: 9)),
      );
      h.changedElsewhere(page, outside);
      expect(h.undo(outside, registry).isChangedElsewhere, isTrue);
      expect(h.canUndo, isTrue);
      final r = h.undo(outside, registry).page!;
      expect(r.node('a')!.bounds!.x, 0);
      expect((r.node('a')! as BoxRecord).landed!.at, 9);
      // The rest redoes as one step.
      expect(h.redo(r, registry).page!.node('a')!.bounds!.x, 5);
    });
  });

  group('a replacement recorded with the version that replaced it', () {
    final before = box('a');
    final after = edited(before, ['after']);
    List<Object?> data(NotedPage p, [String id = 'a']) => (p.node(id)! as BoxRecord).data!.decode()! as List;
    NotedPage pageOf(BoxRecord b) => empty.insertNode(b);

    test('is undone and redone while the box is as it was left', () {
      final h = PageHistory()..record(PageChange.replaced(before, over: after));
      final undone = h.undo(pageOf(after), registry).page!;
      expect(data(undone), ['a']);
      final redone = h.redo(undone, registry).page!;
      expect(data(redone), ['after']);
      expect(data(h.undo(redone, registry).page!), ['a']);
    });

    test('is refused both ways over anything else, and the step below is next', () {
      final typed = edited(after, ['typed']);
      final h = PageHistory()
        ..record(const PageChange.bounds('a', Bounds(5, 0, 10, 10)))
        ..record(PageChange.replaced(before, over: after));
      expect(h.undo(pageOf(typed), registry).isChangedElsewhere, isTrue);
      expect(data(h.undo(pageOf(typed), registry).page!), ['typed']);

      final r = PageHistory()..record(PageChange.replaced(before, over: after));
      r.undo(pageOf(after), registry);
      expect(r.redo(pageOf(typed), registry).isChangedElsewhere, isTrue);
      expect(r.canRedo, isFalse);
    });

    test('follows what its module makes of the box without an edit', () {
      final measured = edited(after, ['after', 'measured']);
      final h = PageHistory()
        ..record(PageChange.replaced(before, over: after))
        ..reworked(after, measured);
      expect(data(h.undo(pageOf(measured), registry).page!), ['a']);
    });

    test('in an independent group over two boxes only the changed box is refused', () {
      final other = edited(box('b'), ['after']);
      final h = PageHistory()
        ..record(
          PageChange.group([
            PageChange.replaced(before, over: after),
            PageChange.replaced(box('b'), over: other),
          ], independent: true),
        );
      final page = pageOf(edited(after, ['typed'])).insertNode(other);
      expect(h.undo(page, registry).isChangedElsewhere, isTrue);
      final undone = h.undo(page, registry).page!;
      expect([data(undone), data(undone, 'b')], [['typed'], ['a']]);
      final redone = h.redo(undone, registry).page!;
      expect([data(redone), data(redone, 'b')], [['typed'], ['after']]);
    });

    test('a step to redo after the one undone next is redone second', () {
      final later = edited(after, ['later']);
      final h = PageHistory()
        ..record(PageChange.replaced(before, over: after))
        ..keepRedo(PageChange.replaced(later, over: after));
      final undone = h.undo(pageOf(after), registry).page!;
      final first = h.redo(undone, registry).page!;
      expect(data(first), ['after']);
      expect(data(h.redo(first, registry).page!), ['later']);
    });
  });

  test('an edit without a step ends Redo of that box\'s content only, until it is taken back', () {
    final now = edited(box('a'), ['after']);
    final h = PageHistory()
      ..record(const PageChange.bounds('b', Bounds(5, 0, 10, 10)))
      ..record(PageChange.replaced(box('a')));
    var page = empty.insertNode(now).insertNode(box('b'));
    page = h.undo(page, registry).page!;
    page = h.undo(page, registry).page!;
    h.endRedo('a');
    expect(h.canRedo, isTrue, reason: 'the other box\'s move');
    h.resumeRedo();
    page = h.redo(page, registry).page!;
    expect(h.canRedo, isTrue);
    h.endRedo('a');
    expect(h.canRedo, isFalse);
  });

  // A passphrase change: the box's content gets a boundary that no step crosses.
  group('endContentHistory', () {
    const move = PageChange.bounds('a', Bounds(5, 0, 10, 10));
    // How many steps Undo has on [page], and the page after them all.
    (int, NotedPage) undoAll(PageHistory h, NotedPage page) {
      var n = 0;
      while (h.canUndo) {
        final step = h.undo(page, registry);
        expect(step.page, isNotNull);
        page = step.page!;
        n++;
      }
      return (n, page);
    }

    String data(NotedPage p, String id) => ((p.node(id)! as BoxRecord).data!.decode()! as List).join();
    final page = empty.insertNode(edited(box('a'), ['new'])).insertNode(edited(box('b'), ['new']));

    test('the content steps of that box go; its adding, its moves and other boxes\' steps stay', () {
      final h = PageHistory()
        ..record(const PageChange.added('a'))
        ..record(const PageChange.content('a', _SetEdit()))
        ..record(move)
        ..record(PageChange.replaced(box('a')))
        ..record(PageChange.replaced(box('b')));
      expect(h.endContentHistory('a'), isTrue);
      final (steps, before) = undoAll(h, page);
      expect((steps, before.node('a'), data(before, 'b')), (3, null, 'a'));
      // Redo of the adding brings back the box as it was when that was undone.
      expect(data(h.redo(before, registry).page!, 'a'), 'new');
      expect(h.endContentHistory('c'), isFalse);
    });

    test('a group of independent parts loses only the box\'s own, nested or not; a dependent one goes whole', () {
      for (final nested in [false, true]) {
        for (final independent in [true, false]) {
          final parts = PageChange.group([PageChange.replaced(box('a')), PageChange.replaced(box('b'))], independent: independent);
          final h = PageHistory()
            ..record(nested ? PageChange.group([const PageChange.bounds('b', Bounds(5, 0, 10, 10)), parts], independent: true) : parts);
          expect(h.endContentHistory('a'), isTrue);
          final (steps, before) = undoAll(h, page);
          expect(data(before, 'a'), 'new');
          expect((steps, data(before, 'b')), (nested || independent ? 1 : 0, independent ? 'a' : 'new'));
          if (nested) expect((before.node('b')! as BoxRecord).bounds.x, 5);
        }
      }
    });

    test('Place both goes whole, whichever of the two boxes it is, and leaves the copy', () {
      for (final id in ['a', 'b']) {
        final h = PageHistory()
          ..record(PageChange.group([PageChange.replaced(box('a')), const PageChange.added('b')]));
        expect(h.endContentHistory(id), isTrue);
        expect(h.canUndo, isFalse);
      }
      // Boxes only added together stay one step.
      final h = PageHistory()..record(const PageChange.group([PageChange.added('a'), PageChange.added('b')]));
      expect(h.endContentHistory('a'), isFalse);
      expect(undoAll(h, page).$2.nodes, isEmpty);
    });

    test('Redo too, and Redo that an edit ended and may give back', () {
      for (final ended in [false, true]) {
        final h = PageHistory()
          ..record(PageChange.replaced(box('a')))
          ..record(move);
        var p = h.undo(page, registry).page!;
        p = h.undo(p, registry).page!;
        if (ended) h.endRedo('a');
        expect(h.endContentHistory('a'), !ended, reason: 'what was ended already is no loss to tell of');
        h.resumeRedo();
        // The move is left, and the content step isn't.
        expect(h.canRedo, isTrue);
        p = h.redo(p, registry).page!;
        expect((h.canRedo, data(p, 'a')), (false, 'a'));
      }
    });

    test('an undone deletion is still redone, and a deletion on Undo never brings the old content back', () {
      final h = PageHistory()..record(PageChange.removed(box('a'), 0));
      final back = h.undo(empty, registry).page!;
      expect(h.endContentHistory('a'), isFalse);
      final gone = h.redo(back, registry).page!;
      expect(gone.node('a'), isNull);
      // The box came back by a sync, and its passphrase changed then.
      expect(h.endContentHistory('a'), isTrue);
      expect(h.canUndo, isFalse);
    });

    test('merged with an outside change: the box\'s adding stays valid, other steps on what changed do not', () {
      for (final own in ['a', null]) {
        final h = PageHistory()
          ..record(const PageChange.added('a'))
          ..record(PageChange.replaced(box('b')));
        final after = page.replaceNode(edited(page.node('a')! as BoxRecord, ['x'])).replaceNode(edited(page.node('b')! as BoxRecord, ['x']));
        h.changedElsewhere(page, after, own: own);
        expect(h.undo(after, registry).page, isNull, reason: 'b changed elsewhere');
        expect(h.undo(after, registry).page?.node('a') == null && h.canRedo, own != null, reason: 'own: $own');
      }
    });
  });

  test('Redo that an edit ended doesn\'t come back after an outside change or another commit', () {
    for (final outside in [true, false]) {
      final h = PageHistory()..record(PageChange.replaced(box('a')));
      final page = h.undo(empty.insertNode(edited(box('a'), ['after'])).insertNode(box('b')), registry).page!;
      h.endRedo('a');
      if (outside) {
        h.record(const PageChange.bounds('b', Bounds(5, 0, 10, 10)));
        h.endRedo('a');
        h.changedElsewhere(page, page.replaceNode(edited(box('b'), ['q'])));
      } else {
        h.keptRedo();
      }
      h.resumeRedo();
      expect(h.canRedo, isFalse);
    }
  });

  test('pin: an undone replacement merged with another device edit is not a silent loss', () {
    final r1 = box('a');
    final r2 = edited(r1, ['two']);
    final r3 = edited(r2, ['three']); // another device, from r2
    final h = PageHistory()..record(PageChange.replaced(r1));
    final window = empty.insertNode(r2);
    final undone = h.undo(window, registry).page!; // r1 is put back
    expect((undone.node('a')! as BoxRecord).rev, r1.rev);
    final merged =
        mergePage(
              window, // what the window loaded
              undone,
              empty.insertNode(r3),
              registry,
              theirsTime: 1000,
            ).page.node('a')!
            as BoxRecord;
    // Both sides changed it: merged or conflicted, never r1 alone.
    expect(
      merged.isConflicted || (merged.data!.decode()! as List).contains('three'),
      isTrue,
    );
  });
  test('with nothing to protect an outside change is not counted', () {
    final h = PageHistory();
    final page = empty.insertNode(box('a'));
    h.changedElsewhere(
      page,
      page.replaceNode(edited(page.node('a')! as BoxRecord, ['q'])),
    );
    expect(h.mark, 0);
  });

  group('late records', () {
    test(
      'a step recorded since a mark that an outside change touched is stale',
      () {
        final h = PageHistory();
        final mark = h.openMark();
        final page = empty.insertNode(box('a'));
        final outside = page.replaceNode(
          (page.node('a')! as BoxRecord).withBounds(const Bounds(9, 9, 10, 10)),
        );
        h.changedElsewhere(page, outside);
        h.record(
          const PageChange.bounds('a', Bounds(0, 0, 10, 10)),
          since: mark,
        );
        h.closeMark(mark);
        expect(h.undo(outside, registry).isChangedElsewhere, isTrue);
      },
    );

    test('an outside change to another key leaves the late step applying', () {
      final h = PageHistory();
      final mark = h.openMark();
      final page = empty.insertNode(box('a'));
      final outside = page.replaceNode(
        edited(page.node('a')! as BoxRecord, ['z']),
      );
      h.changedElsewhere(page, outside);
      h.record(const PageChange.bounds('a', Bounds(0, 0, 10, 10)), since: mark);
      h.closeMark(mark);
      expect(h.undo(outside, registry).page, isNotNull);
    });

    test('an outside change before the mark does not count', () {
      final h = PageHistory();
      final page = empty.insertNode(box('a'));
      final outside = page.replaceNode(
        (page.node('a')! as BoxRecord).withBounds(const Bounds(9, 9, 10, 10)),
      );
      h.changedElsewhere(page, outside);
      final mark = h.openMark();
      h.record(const PageChange.bounds('a', Bounds(0, 0, 10, 10)), since: mark);
      h.closeMark(mark);
      expect(h.undo(outside, registry).page, isNotNull);
    });

    test('the key log is kept while any mark is open and cleared after', () {
      final h = PageHistory();
      final m1 = h.openMark();
      final page = empty.insertNode(box('a'));
      final outside = page.replaceNode(
        (page.node('a')! as BoxRecord).withBounds(const Bounds(9, 9, 10, 10)),
      );
      final m2 = h.openMark();
      h.changedElsewhere(page, outside);
      h.closeMark(m2);
      h.record(const PageChange.bounds('a', Bounds.zero), since: m1);
      expect(h.undo(outside, registry).isChangedElsewhere, isTrue);
      h.closeMark(m1);
      expect(h.mark, 1);
    });

    test('a late record in a group marks only the stale members', () {
      final h = PageHistory();
      final mark = h.openMark();
      final page = empty.insertNode(box('a'));
      final outside = page.replaceNode(
        (page.node('a')! as BoxRecord).withBounds(const Bounds(9, 9, 10, 10)),
      );
      h.changedElsewhere(page, outside);
      h.record(
        PageChange.group([
          const PageChange.bounds('a', Bounds(0, 0, 10, 10)),
          PageChange.landed('a', BoxLanded(at: 1)),
        ], independent: true),
        since: mark,
      );
      h.closeMark(mark);
      expect(h.undo(outside, registry).isChangedElsewhere, isTrue);
      expect(h.undo(outside, registry).page, isNotNull);
    });
  });
}

class _Case {
  _Case({required this.own, required this.step, required this.outside});
  final NotedPage Function() own;
  final PageChange step;
  final NotedPage Function(NotedPage) outside;
}

class _SetCodec extends BoxCodec<List<String>> {
  const _SetCodec();
  @override
  String get typeId => 'test.set';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  List<String> create() => const [];
  @override
  List<String> decode(Object? json, int storedVersion) =>
      (json! as List).cast<String>();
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
    final items =
        (data! as List<String>).where((e) => !remove.contains(e)).toList()
          ..addAll(add)
          ..sort();
    return (items, _SetEdit(add: remove, remove: add));
  }
}
