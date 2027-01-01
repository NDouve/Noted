// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_core/noted_core.dart';

Map<String, Object?> para(
  String text, {
  Map<String, Object?>? attrs,
  Map<String, Object?>? extra,
  String type = 'paragraph',
}) => {
  'type': type,
  'data': {
    'delta': [
      if (text.isNotEmpty) {'insert': text, 'attributes': ?attrs},
    ],
    ...?extra,
  },
};

Map<String, Object?> runs(List<Map<String, Object?>> ops) => {
  'type': 'paragraph',
  'data': {'delta': ops},
};

NoteData doc(List<Map<String, Object?>> children) => NoteData({
  'document': {'type': 'page', 'children': children},
});

List<String> texts(MergeResult<NoteData> r) {
  final d = (r as Merged<NoteData>).data.document['document']! as Map;
  return [
    for (final b in d['children']! as List)
      [
        for (final op in ((b as Map)['data'] as Map)['delta'] as List)
          (op as Map)['insert'] as String,
      ].join(),
  ];
}

List<Object?> blocks(MergeResult<NoteData> r) =>
    ((r as Merged<NoteData>).data.document['document']! as Map)['children']!
        as List<Object?>;

void main() {
  const codec = NoteCodec();

  MergeResult<NoteData> merge(
    List<Map<String, Object?>> b,
    List<Map<String, Object?>> m,
    List<Map<String, Object?>> t,
  ) => codec.merge(doc(b), doc(m), doc(t));

  void conflicts(
    List<Map<String, Object?>> b,
    List<Map<String, Object?>> m,
    List<Map<String, Object?>> t,
  ) => expect(merge(b, m, t), isA<Conflicted<NoteData>>());

  group('blocks inserted', () {
    test('both append a paragraph: mine first, then theirs', () {
      final base = [para('a'), para('b')];
      expect(
        texts(merge(base, [...base, para('mine')], [...base, para('theirs')])),
        ['a', 'b', 'mine', 'theirs'],
      );
    });

    test('inserts at different positions keep both', () {
      final base = [para('a'), para('b'), para('c')];
      final m = [para('a'), para('m'), para('b'), para('c')];
      final t = [para('a'), para('b'), para('c'), para('t')];
      expect(texts(merge(base, m, t)), ['a', 'm', 'b', 'c', 't']);
      expect(texts(merge(base, t, m)), ['a', 'm', 'b', 'c', 't']);
    });

    test('an insert between duplicate identical base blocks', () {
      final base = [para('a'), para('a'), para('a')];
      final m = [para('a'), para('x'), para('a'), para('a')];
      final t = [para('a'), para('a'), para('y'), para('a')];
      expect(texts(merge(base, m, t)), ['a', 'x', 'a', 'y', 'a']);
      final both = [para('a'), para('x'), para('a'), para('y'), para('a')];
      expect(texts(merge(base, m, both)), ['a', 'x', 'a', 'y', 'a']);
    });

    test('a large document merges within a generous bound', () {
      final base = [for (var i = 0; i < 3000; i++) para('line $i')];
      final m = [...base, para('mine')];
      final t = [para('first'), ...base];
      final sw = Stopwatch()..start();
      final r = merge(base, m, t);
      expect(texts(r), hasLength(3002));
      expect(sw.elapsed, lessThan(const Duration(seconds: 5)));
      // An edit deep inside is found as a conflict in the same time.
      final edited = [...base]..[2999] = para('changed');
      conflicts(base, edited, t);
      expect(sw.elapsed, lessThan(const Duration(seconds: 10)));
    });

    test('insert at the same position: mine first', () {
      final base = [para('a'), para('b')];
      final m = [para('a'), para('m'), para('b')];
      final t = [para('a'), para('t1'), para('t2'), para('b')];
      expect(texts(merge(base, m, t)), ['a', 'm', 't1', 't2', 'b']);
    });

    test('prepend on one side, append on the other', () {
      final base = [para('a'), para('b')];
      expect(
        texts(merge(base, [para('first'), ...base], [...base, para('last')])),
        ['first', 'a', 'b', 'last'],
      );
    });

    test('the same insert on both sides is kept once', () {
      final base = [para('a')];
      final m = [...base, para('same'), para('also')];
      expect(texts(merge(base, m, [...m])), ['a', 'same', 'also']);
    });

    test('only one side changed', () {
      final base = [para('a')];
      final m = [...base, para('m')];
      expect(texts(merge(base, m, base)), ['a', 'm']);
      expect(texts(merge(base, base, m)), ['a', 'm']);
    });

    test('block types and data of inserted blocks come through untouched', () {
      final base = [para('a')];
      final heading = para(
        'H',
        type: 'heading',
        extra: {'level': 2, 'unknown': {'x': 1}},
      );
      final r = merge(base, [...base, heading], [...base, para('t')]);
      expect(blocks(r)[1], heading);
      expect(texts(r), ['a', 'H', 't']);
    });

    test('an equation block or a table can be inserted', () {
      final base = [para('a')];
      final eq = {
        'type': NoteFormat.mathBlockType,
        'data': {NoteFormat.formulaKey: 'x^2'},
      };
      final r = codec.merge(
        doc(base),
        doc([...base, eq]),
        doc([para('t'), ...base]),
      );
      expect(blocks(r), [para('t'), para('a'), eq]);
    });

    test('no blocks at all in the base', () {
      expect(
        texts(merge([], [para('m')], [para('t')])),
        ['m', 't'],
      );
    });
  });

  group('text added to the end of the last block, or the start of the first',
      () {
    test('both append different text to the last block: conflict', () {
      conflicts(
        [para('a'), para('Total: ')],
        [para('a'), para('Total: 5')],
        [para('a'), para('Total: 07')],
      );
    });

    test('both prepend different text to the first block: conflict', () {
      conflicts(
        [para('hi'), para('z')],
        [para('one hi'), para('z')],
        [para('two hi'), para('z')],
      );
    });

    test('one appends text to the last block, the other prepends to the '
        'first (a single block)', () {
      final r = merge([para('hi')], [para('hi there')], [para('Oh hi')]);
      expect(texts(r), ['Oh hi there']);
    });

    test('an appended run joins the base run only at the seam', () {
      final r = merge(
        [para('a'), para('hi')],
        [para('a'), para('hi there')],
        [para('a'), para('hi'), para('new')],
      );
      expect(texts(r), ['a', 'hi there', 'new']);
      final delta = ((blocks(r)[1] as Map)['data'] as Map)['delta'];
      expect(delta, [
        {'insert': 'hi there'},
      ]);
    });

    test('runs with other keys are never joined or dropped', () {
      final odd = {
        'insert': 'x',
        'attributes': {'bold': true},
        'future': 1,
      };
      final base = [
        runs([odd]),
      ];
      final m = [
        runs([
          odd,
          {'insert': 'y'},
        ]),
      ];
      final r = merge(base, m, [...base, para('t')]);
      expect(((blocks(r).first as Map)['data'] as Map)['delta'], [
        odd,
        {'insert': 'y'},
      ]);
      // A grown run that carries an unknown key is not an append.
      conflicts(
        [
          runs([
            {'insert': 'x', 'future': 1},
          ]),
        ],
        [
          runs([
            {'insert': 'xy', 'future': 1},
          ]),
        ],
        [
          runs([
            {'insert': 'x', 'future': 1},
          ]),
          para('t'),
        ],
      );
    });

    test('one appends text, the other appends a block', () {
      final r = merge(
        [para('a'), para('hi')],
        [para('a'), para('hi!')],
        [para('a'), para('hi'), para('new')],
      );
      expect(texts(r), ['a', 'hi!', 'new']);
    });

    test('a single block: mine appends, theirs prepends', () {
      final r = merge([para('mid')], [para('mid end')], [para('start mid')]);
      expect(texts(r), ['start mid end']);
    });

    test('the same appended text on both sides counts once', () {
      final r = merge([para('hi')], [para('hi!')], [para('hi!')]);
      expect(texts(r), ['hi!']);
    });

    test('appended runs with other attributes stay separate runs', () {
      final bold = {'bold': true};
      final r = merge(
        [para('hi')],
        [
          runs([
            {'insert': 'hi'},
            {'insert': ' B', 'attributes': bold},
          ]),
        ],
        [para('Oh hi')],
      );
      final delta = (blocks(r).first as Map)['data'] as Map;
      expect(delta['delta'], [
        {'insert': 'Oh hi'},
        {'insert': ' B', 'attributes': bold},
      ]);
    });

    test('text typed into an empty first block on both sides: conflict', () {
      conflicts([para('')], [para('m')], [para('t')]);
      conflicts([para('')], [para('same')], [para('other')]);
    });

    test('the same text typed into an empty block on both sides merges once',
        () {
      expect(texts(merge([para('')], [para('x')], [para('x')])), ['x']);
    });

    test('the other data of the extended block is kept', () {
      final base = [para('hi', extra: {'x': 1}, type: 'bulleted_list')];
      final m = [para('hi A', extra: {'x': 1}, type: 'bulleted_list')];
      final r = merge(base, m, base);
      expect((blocks(r).first as Map)['type'], 'bulleted_list');
      expect(((blocks(r).first as Map)['data'] as Map)['x'], 1);
    });
  });

  group('trailing blank paragraph', () {
    test('typing into the trailing blank line (after other blocks) on both '
        'sides: two added blocks', () {
      final base = [para('a'), para('')];
      final r = merge(base, [para('a'), para('m')], [para('a'), para('t')]);
      expect(texts(r), ['a', 'm', 't']);
    });

    test('a side that dropped the blank line (AI append) and a user append',
        () {
      final base = [para('a'), para('')];
      final m = [para('a'), para('ai block')];
      final t = [para('a'), para(''), para('user')];
      final r = merge(base, m, t);
      expect(texts(r), ['a', 'ai block', '', 'user']);
    });

    test('both keep the blank line: it stays at the end', () {
      final base = [para('a'), para('')];
      final r = merge(
        base,
        [para('a'), para('m'), para('')],
        [para('a'), para('t'), para('')],
      );
      expect(texts(r), ['a', 'm', 't', '']);
    });

    test('one side dropped the blank line: it goes', () {
      final base = [para('a'), para('')];
      final r = merge(base, [para('a'), para('m')], base);
      expect(texts(r), ['a', 'm']);
    });

    test('a blank line only one side added is kept', () {
      final base = [para('a')];
      expect(
        texts(merge(base, [para('a'), para('')], base)),
        ['a', ''],
      );
    });

    test('a blank line given attributes is an added block, nothing is lost',
        () {
      final base = [para('a'), para('')];
      final styled = [
        para('a'),
        {
          'type': 'paragraph',
          'data': {
            'delta': <Object?>[],
            'align': 'center',
          },
        },
      ];
      // The styled line is not a plain blank, so it is not ignored: it is
      // kept as an added block, and so are theirs.
      expect(
        texts(merge(base, styled, [...base, para('t')])),
        ['a', '', '', 't'],
      );
    });
  });

  group('anything else is a conflict', () {
    final base = [para('a'), para('b'), para('c')];

    test('a sub-bullet added under a base list item', () {
      final item = para('item', type: 'bulleted_list');
      final withChild = {
        ...item,
        'children': [para('sub', type: 'bulleted_list')],
      };
      conflicts([item], [withChild], [item, para('t')]);
    });

    test('an edit of one of two identical base blocks', () {
      conflicts(
        [para('a'), para('a')],
        [para('a'), para('A')],
        [para('a'), para('a'), para('t')],
      );
    });

    test('an edited block', () {
      conflicts(
        base,
        [para('a'), para('B'), para('c')],
        [...base, para('t')],
      );
    });

    test('text added in the middle of a block', () {
      conflicts(
        [para('hello world')],
        [para('hello big world')],
        [para('hello world!')],
      );
    });

    test('a deleted block', () {
      conflicts(base, [para('a'), para('c')], [...base, para('t')]);
    });

    test('a reordered block', () {
      conflicts(
        base,
        [para('b'), para('a'), para('c')],
        [...base, para('t')],
      );
    });

    test('an attribute change on a base run', () {
      conflicts(
        [para('a')],
        [para('a', attrs: {'bold': true})],
        [para('a'), para('t')],
      );
    });

    test('a block data change (to-do ticked, heading level)', () {
      conflicts(
        [para('a', extra: {'checked': false}, type: 'todo_list')],
        [para('a', extra: {'checked': true}, type: 'todo_list')],
        [para('a', extra: {'checked': false}, type: 'todo_list'), para('t')],
      );
    });

    test('a block turned into another type', () {
      conflicts(
        [para('a')],
        [para('a', type: 'heading')],
        [para('a'), para('t')],
      );
    });

    test('text appended to a block that is not the last, or prepended to '
        'one that is not the first', () {
      conflicts(
        [para('a'), para('b'), para('c')],
        [para('a!'), para('b'), para('c')],
        [para('a'), para('b'), para('c'), para('t')],
      );
      conflicts(
        [para('a'), para('b'), para('c')],
        [para('a'), para('b'), para('x c')],
        [para('a'), para('b'), para('c'), para('t')],
      );
      conflicts(
        [para('a'), para('b')],
        [para('a'), para('x b')],
        [para('a'), para('b'), para('t')],
      );
    });

    test('text appended to the last block, and a block before it edited', () {
      conflicts(
        [para('a'), para('hi')],
        [para('a'), para('hi!')],
        [para('A'), para('hi')],
      );
    });

    test('text both prepended and appended by one side', () {
      conflicts(
        [para('mid')],
        [para('pre mid post')],
        [para('mid2'), para('t')],
      );
    });

    test('the same block edited the same way on both sides is still a '
        'change, not an addition', () {
      conflicts(
        [para('a'), para('b')],
        [para('a'), para('B')],
        [para('a'), para('B')],
      );
    });

    test('an inline equation in the last run is not extended', () {
      final f = NoteFormat.inlineMathChar;
      final base = [
        runs([
          {
            'insert': f,
            'attributes': {NoteFormat.formulaKey: 'x'},
          },
        ]),
      ];
      final m = [
        runs([
          {
            'insert': '$f!',
            'attributes': {NoteFormat.formulaKey: 'x'},
          },
        ]),
      ];
      conflicts(base, m, [...base, para('t')]);
    });

    test('a changed root type, or a table cell edit, is a conflict', () {
      final r = codec.merge(
        doc([para('a')]),
        NoteData({
          'document': {
            'type': 'other',
            'children': [para('a'), para('m')],
          },
        }),
        doc([para('a'), para('t')]),
      );
      expect(r, isA<Conflicted<NoteData>>());
      final table = {
        'type': NoteFormat.tableType,
        'children': [para('cell')],
      };
      final edited = {
        'type': NoteFormat.tableType,
        'children': [para('cell2')],
      };
      conflicts([table], [edited], [table, para('t')]);
    });

    test('a malformed document is a conflict, never a throw', () {
      expect(
        codec.merge(
          NoteData(const {'document': 5}),
          doc([para('a')]),
          doc([para('a')]),
        ),
        isA<Conflicted<NoteData>>(),
      );
    });
  });

  group('other top-level keys', () {
    test('unknown keys pass through; one side changing one wins', () {
      final b = NoteData({
        'document': {
          'type': 'page',
          'children': [para('a')],
        },
        'future': {'x': 1},
      });
      final m = NoteData({
        'document': {
          'type': 'page',
          'children': [para('a'), para('m')],
        },
        'future': {'x': 1},
      });
      final t = NoteData({
        'document': {
          'type': 'page',
          'children': [para('a')],
        },
        'future': {'x': 2},
        'added': true,
      });
      final r = (codec.merge(b, m, t) as Merged<NoteData>).data.document;
      expect(r['future'], {'x': 2});
      expect(r['added'], true);
    });

    test('a key both sides changed differently is a conflict', () {
      NoteData withKey(Object? v) => NoteData({
        'document': {
          'type': 'page',
          'children': [para('a')],
        },
        'k': v,
      });
      expect(
        codec.merge(withKey(1), withKey(2), withKey(3)),
        isA<Conflicted<NoteData>>(),
      );
    });
  });

  group('a first block that has grown, with an equal block further down', () {
    test('is merged with an appended paragraph', () {
      final base = [para('a'), para('a')];
      final m = [para('pre a'), para('a')];
      final t = [...base, para('c')];
      expect(texts(merge(base, m, t)), ['pre a', 'a', 'c']);
      expect(texts(merge(base, t, m)), ['pre a', 'a', 'c']);
    });

    test('is a conflict where two blocks could be the grown one', () {
      final base = [para('a'), para('a')];
      conflicts(base, [para('x a'), para('y a'), para('a')], [...base, para('c')]);
    });

    test('random edits: no block is lost, no word added twice, and both devices agree', () {
      List<String> words(List<String> blocks) => [for (final b in blocks) ...b.split(' ').where((w) => w.isNotEmpty)];
      Map<String, int> count(Iterable<String> w) {
        final n = <String, int>{};
        for (final x in w) {
          n[x] = (n[x] ?? 0) + 1;
        }
        return n;
      }

      final random = Random(121);
      var merged = 0;
      for (var round = 0; round < 20000; round++) {
        // Few words, so that equal blocks are common.
        String any(List<String> of) => of[random.nextInt(of.length)];
        final base = [for (var i = 1 + random.nextInt(4); i > 0; i--) any(['a', 'a', 'b', 'a a', ''])];
        var token = 0;
        List<String> side(String name) {
          final out = [...base];
          if (random.nextBool()) out[0] = '$name${token++} ${out[0]}';
          if (random.nextBool()) out[out.length - 1] = '${out.last} $name${token++}';
          for (var i = random.nextInt(3); i > 0; i--) {
            out.insert(random.nextInt(out.length + 1), random.nextBool() ? any(base) : '$name${token++}');
          }
          // Now and then also a delete, a split or a join.
          final at = random.nextInt(out.length), parts = out[at].split(' ');
          switch (random.nextInt(8)) {
            case 0 when out.length > 1:
              out.removeAt(at);
            case 1 when parts.length > 1:
              out.replaceRange(at, at + 1, [parts.first, parts.skip(1).join(' ')]);
            case 2 when at + 1 < out.length:
              out.replaceRange(at, at + 2, ['${out[at]} ${out[at + 1]}']);
          }
          return out;
        }

        final m = side('m'), t = side('t');
        List<Map<String, Object?>> paras(List<String> blocks) => [for (final b in blocks) para(b)];
        final one = merge(paras(base), paras(m), paras(t)), other = merge(paras(base), paras(t), paras(m));
        final what = 'round $round: $base, $m, $t';
        expect(other.runtimeType, one.runtimeType, reason: what);
        if (one is! Merged<NoteData>) continue;
        merged++;
        final got = words(texts(one));
        final n = count(got), nb = count(words(base)), nm = count(words(m)), nt = count(words(t));
        expect(count(words(texts(other))), n, reason: what);
        for (final w in {...nm.keys, ...nt.keys, ...n.keys}) {
          final inM = nm[w] ?? 0, inT = nt[w] ?? 0;
          expect(n[w] ?? 0, inInclusiveRange(max(inM, inT), inM + inT - (nb[w] ?? 0)), reason: '$what: "$w" in $got');
        }
        // Each device's blocks are there, whole or grown.
        for (final block in [...m, ...t]) {
          if (block.isEmpty) continue;
          expect(texts(one).any((r) => ' $r '.contains(' $block ')), isTrue, reason: '$what: "$block" in ${texts(one)}');
        }
        // Each device's words stay in its order.
        for (final own in [words(m), words(t)]) {
          var at = 0;
          for (final w in got) {
            if (at < own.length && own[at] == w) at++;
          }
          expect(at, own.length, reason: '$what: $got');
        }
      }
      expect(merged, greaterThan(5000));
    });
  });

  test('inputs are not changed', () {
    final b = doc([para('a'), para('')]);
    final m = doc([para('a'), para('m')]);
    final t = doc([para('a'), para(''), para('t')]);
    String snap(NoteData d) => d.document.toString();
    final before = [snap(b), snap(m), snap(t)];
    codec.merge(b, m, t);
    expect([snap(b), snap(m), snap(t)], before);
  });
}
