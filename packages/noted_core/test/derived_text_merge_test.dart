// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The saved text of a box that is worked out from other boxes of its page too,
// after a merge that combines those of two devices.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

BoxRecord _box(
  String id,
  String type,
  String data, {
  String text = '',
  String rev = 'r0',
  double x = 0,
}) => BoxRecord.create(
  id: id,
  typeId: type,
  dataVersion: 1,
  bounds: Bounds(x, 0, 100, 50),
  data: RawJson.trusted(data),
  snapshotText: text,
  rev: rev,
);

final BoxRecord _source = _box('s', 'test.source', '{"n":1}', x: 200);
final BoxRecord _filter = _box('f', 'test.filter', '{"n":1}', x: 400);
final BoxRecord _note = _box('n', 'test.note', '{"n":1}', x: 600);
final BoxRecord _chart = _box(
  'v',
  'test.chart',
  '{"of":"s"}',
  text: 'rows of base',
);

/// [box] as written after it, by another device.
BoxRecord _wrote(
  BoxRecord box,
  String rev, {
  String? data,
  String? text,
  int at = 1,
}) => box.withContent(
  data: data == null ? box.data! : RawJson.trusted(data),
  dataVersion: 1,
  snapshotText: text ?? box.snapshotText,
  newRev: rev,
  device: 'device-$rev',
  at: at,
);

BoxRecord _header(BoxRecord box, String key, String json) {
  final fields = box.fields.set(
    'noted',
    box.noted.set(key, RawJson.trusted(json)).toRaw(),
  );
  return BoxRecord.tryRead(fields, fields.toRaw())!;
}

NotedPage _page(List<CanvasNode> nodes) => NotedPage.fromParts(
  RawObject.parse('{}'),
  PageMeta.create(id: 'p', title: 'T', order: 0),
  nodes,
);

NotedPage _off(NotedPage page) =>
    page.withMeta(page.meta.withBoxType('test.chart', false));

final NotedPage _base = _page([_chart, _source, _filter, _note]);

/// A changed the source, B the filter, and each wrote the text it then had.
final NotedPage _a = _page([
  _wrote(_chart, 'va', text: 'rows of A', at: 3),
  _wrote(_source, 'sa', data: '{"n":2}'),
  _filter,
  _note,
]);
final NotedPage _b = _page([
  _wrote(_chart, 'vb', text: 'rows of B', at: 2),
  _source,
  _wrote(_filter, 'fb', data: '{"n":2}'),
  _note,
]);

CodecRegistry _codecs() => CodecRegistry()..register(const _Chart());

BoxRecord _chartOf(NotedPage page) => page.node('v')! as BoxRecord;

PageMerge _copy(NotedPage original, NotedPage copy, [CodecRegistry? codecs]) =>
    mergeConflictCopy(
      original,
      copy,
      codecs ?? _codecs(),
      copyTime: 9,
      topOfChain: true,
    );

PageMerge _three(NotedPage mine, NotedPage theirs, [CodecRegistry? codecs]) =>
    mergePage(_base, mine, theirs, codecs ?? _codecs(), theirsTime: 9);

/// Both merges, in both orders.
List<NotedPage> _merges(NotedPage a, NotedPage b, [CodecRegistry? codecs]) => [
  for (final (x, y) in [(a, b), (b, a)]) ...[
    _copy(x, y, codecs).page,
    _three(x, y, codecs).page,
  ],
];

String? _verify(NotedPage merged, NotedPage original, NotedPage copy) =>
    verifyConflictCopyMerge(
      merged,
      original,
      copy,
      topOfChain: true,
      codecs: _codecs(),
    );

String? _held(NotedPage disk, NotedPage copy) =>
    consumedCopyHeld(disk, copy, topOfChain: true, codecs: _codecs());

String? _recordedData(BoxConflict c) => BoxRecord.tryRead(RawObject.parse(c.node!.text), c.node!)?.data?.text;

String? _recordedText(BoxConflict c) => BoxRecord.tryRead(RawObject.parse(c.node!.text), c.node!)?.snapshotText;

/// [box] with another text and the same `rev`, as another program writes it.
BoxRecord _outside(BoxRecord box, String text) {
  final fields = box.fields.set('text', RawJson.encode(text));
  return BoxRecord.tryRead(fields, fields.toRaw())!;
}

void main() {
  // The source and the filter have no base to go by in a folder copy: each is the
  // newer one by its `baseRev`.
  test('inputs of both sides: the text is the one of the data, under a revision of its own', () {
    for (final merged in _merges(_a, _b)) {
      final box = _chartOf(merged);
      expect((merged.node('s')! as BoxRecord).rev, 'sa');
      expect((merged.node('f')! as BoxRecord).rev, 'fb');
      expect((box.snapshotText, box.data), ('Chart', _chart.data));
      expect(box.rev, isNot(anyOf('r0', 'va', 'vb')));
      expect(
        box.baseRev,
        anyOf('r0', 'va', 'vb'),
        reason: 'a revision that a file has',
      );
      expect(box.hasRecordedConflicts, isFalse);
    }
  });

  test('one side unchanged: the other side\'s text stays byte for byte, in its revision', () {
    for (final side in [_a, _b]) {
      for (final merged in _merges(side, _base)) {
        expect(_chartOf(merged).toRaw(), _chartOf(side).toRaw());
      }
    }
  });

  test(
    'a note the chart does not read changed on the other side: the text stays',
    () {
      final other = _page([
        _chart,
        _source,
        _filter,
        _wrote(_note, 'nb', data: '{"n":2}'),
      ]);
      for (final merged in _merges(_a, other)) {
        expect((merged.node('n')! as BoxRecord).rev, 'nb');
        expect(_chartOf(merged).toRaw(), _chartOf(_a).toRaw());
      }
    },
  );

  test('only the earlier text fits: it is taken with its stamps, under a revision of its own', () {
    // Both wrote the chart, and B, whose text is the later, still has the old source.
    final late = _page([
      _wrote(_chart, 'vb', text: 'rows of B', at: 9),
      _source,
      _filter,
      _note,
    ]);
    for (final merged in _merges(_a, late)) {
      final box = _chartOf(merged);
      expect(
        (box.snapshotText, box.device, box.editedAt),
        ('rows of A', 'device-va', 3),
      );
      expect(box.rev, isNot(anyOf('va', 'vb')));
    }
  });

  test(
    'the source sealed or encrypted on one side: no text of the other source',
    () {
      for (final (key, json) in [('seal', '{}'), ('encrypted', 'true')]) {
        final shut = _page([
          _chart,
          _header(_wrote(_source, 'sb'), key, json),
          _filter,
          _note,
        ]);
        final shown = _b;
        for (final merged in _merges(shown, shut)) {
          expect(_chartOf(merged).snapshotText, 'Chart', reason: key);
        }
      }
    },
  );

  test('the source gone on one side: no text worked out from it', () {
    final gone = _page([_chart, _filter, _note]);
    final shown = _b;
    for (final (x, y) in [(gone, shown), (shown, gone)]) {
      final merged = _three(x, y).page;
      expect(merged.node('s'), isNull);
      expect(_chartOf(merged).snapshotText, 'Chart');
    }
  });

  test('left as it is, and not decoded: a type a page disallows, a module that is off, a sealed chart, one without a revision', () {
    String? text(NotedPage a, NotedPage b, [CodecRegistry? codecs]) =>
        _chartOf(_copy(a, b, codecs).page).snapshotText;
    final counting = _Counting();
    final codecs = CodecRegistry()..register(counting);
    expect(text(_off(_a), _b, codecs), isNot('Chart'));
    expect(text(_a, _off(_b), codecs), isNot('Chart'));
    expect(
      text(_a, _b, CodecRegistry()..register(counting, enabled: false)),
      isNot('Chart'),
    );
    NotedPage withChart(NotedPage page, BoxRecord Function(BoxRecord) change) =>
        page.replaceNode(change(_chartOf(page)));
    expect(
      text(withChart(_a, (c) => _header(c, 'seal', '{}')), _b, codecs),
      isNot('Chart'),
    );
    expect(
      text(
        withChart(_a, (c) => _header(c, 'encrypted', 'true')),
        withChart(_b, (c) => _header(c, 'encrypted', 'true')),
        codecs,
      ),
      isNot('Chart'),
    );
    BoxRecord bare(BoxRecord c) => _header(c, 'rev', 'null');
    expect(
      text(withChart(_a, bare), withChart(_b, bare), codecs),
      isNot('Chart'),
    );
    expect(counting.decodes, 0);
  });

  test('a codec that fails leaves the text', () {
    expect(
      _chartOf(_copy(_a, _b, CodecRegistry()..register(const _Failing())).page)
          .snapshotText,
      'rows of A',
    );
  });

  group('the data of the chart changed on one side, a box that it reads on the other', () {
    const edited = '{"of":"s","k":1}';
    final a = _base.replaceNode(_wrote(_chart, 'va', data: edited, text: 'rows of A', at: 3));
    final inputs = {
      'the source': _base.replaceNode(_wrote(_source, 'sb', data: '{"n":2}')),
      'a filter': _base.replaceNode(_wrote(_filter, 'fb', data: '{"n":2}')),
    };

    void isSettled(PageMerge merge, String reason) {
      final box = _chartOf(merge.page);
      expect(merge.conflictedIds, isEmpty, reason: reason);
      expect(box.hasRecordedConflicts, isFalse, reason: reason);
      expect((box.data?.text, box.snapshotText), (edited, 'Chart'), reason: reason);
    }

    for (final MapEntry(key: name, value: b) in inputs.entries) {
      test('$name: no conflict, and the checks hold', () {
        for (final (x, y) in [(a, b), (b, a)]) {
          final copy = _copy(x, y);
          isSettled(copy, 'copy');
          isSettled(_three(x, y), 'three-way');
          final disk = readPage(writePage(copy.page));
          expect(_verify(disk, x, y), isNull);
          expect(_held(disk, y), isNull);
        }
      });

      test('$name: a page still at either version adds no conflict later', () {
        for (final settled in _merges(a, b)) {
          for (final (old, page) in [('r0', _base), ('r0 and the input', b), ('va', a)]) {
            for (final (x, y) in [(settled, page), (page, settled)]) {
              final copy = _copy(x, y);
              isSettled(copy, 'copy, $old');
              isSettled(_three(x, y), 'three-way, $old');
              expect(_verify(copy.page, x, y), isNull, reason: old);
              expect(_held(copy.page, y), isNull, reason: old);
            }
          }
        }
      });

      // Nothing says that such an edit came after the merge.
      test('$name: a later edit of the chart from either version keeps both versions', () {
        const later = '{"of":"s","k":2}';
        for (final settled in _merges(a, b)) {
          for (final from in [_base, a]) {
            final page = from.replaceNode(_wrote(_chartOf(from), 'vc', data: later, text: 'rows of C', at: 5));
            for (final (x, y) in [(settled, page), (page, settled)]) {
              final copy = _copy(x, y);
              for (final merge in [copy, _three(x, y)]) {
                final box = _chartOf(merge.page);
                expect(merge.conflictedIds, {'v'});
                expect(
                  {box.data?.text, for (final c in box.conflicts) _recordedData(c)},
                  {edited, later},
                );
              }
              expect(_verify(copy.page, x, y), isNull);
              expect(_held(copy.page, y), isNull);
            }
          }
        }
      });
    }

    test('a chart edited twice, against the version between: that one is the base', () {
      final twice = a.replaceNode(_wrote(_chartOf(a), 'vb', data: '{"of":"s","k":2}', text: 'rows of B', at: 4));
      final between = a.replaceNode(_wrote(_source, 'sb', data: '{"n":2}'));
      for (final (x, y) in [(twice, between), (between, twice)]) {
        final merge = _copy(x, y);
        expect(merge.conflictedIds, isEmpty);
        expect(_chartOf(merge.page).baseRev, 'va');
        expect(_verify(merge.page, x, y), isNull);
        expect(_held(merge.page, y), isNull);
      }
      // Against the first version neither descends from the other, as without a
      // settled text: recorded.
      for (final b in inputs.values) {
        for (final (x, y) in [(twice, b), (b, twice)]) {
          final merge = _copy(x, y);
          expect(merge.conflictedIds, {'v'});
          expect(_verify(merge.page, x, y), isNull);
          expect(_held(merge.page, y), isNull);
        }
      }
    });
  });

  // Another program changed the text and kept the `rev` (0199).
  group('a text changed outside Noted', () {
    final outside = _outside(_chart, 'written by hand');
    final source = _wrote(_source, 'sb', data: '{"n":2}');
    final filter = _wrote(_filter, 'fb', data: '{"n":2}');
    final written = _wrote(_chart, 'vb', text: 'rows of B', at: 9);
    final only = _base.replaceNode(outside);
    final withFilter = only.replaceNode(filter);
    final other = _base.replaceNode(source);

    Set<String> texts(NotedPage page) {
      final box = _chartOf(page);
      return {box.snapshotText, for (final c in box.conflicts) ?_recordedText(c)};
    }

    for (final (name, mine) in [('a Sheet changed', only), ('a Sheet and a filter changed', withFilter)]) {
      for (final (order, x, y) in [('outside first', mine, other), ('outside second', other, mine)]) {
        test('$name: a folder copy keeps both texts, $order', () {
          final disk = readPage(writePage(_copy(x, y).page));
          expect(_verify(disk, x, y), isNull);
          expect(_held(disk, y), isNull);
          expect(texts(disk), {'written by hand', 'rows of base'});
          expect(_chartOf(disk).snapshotText, _chartOf(x).snapshotText);
          final again = _copy(disk, y).page;
          expect(again.nodes.map((n) => n.toRaw()), disk.nodes.map((n) => n.toRaw()));
        });
      }

      final changed = other.replaceNode(written);
      for (final (order, x, y) in [('outside first', mine, changed), ('outside second', changed, mine)]) {
        test('$name: a three-way merge keeps both texts, $order', () {
          final disk = readPage(writePage(_three(x, y).page));
          expect(_verify(disk, x, y), isNull);
          expect(_held(disk, y), isNull);
          expect(texts(disk), {'written by hand', 'rows of B'});
        });
      }

      for (final (order, x, y) in [('outside first', mine, other), ('outside second', other, mine)]) {
        test('$name: a three-way merge keeps the text when the other side has the chart of the base, $order', () {
          final merge = _three(x, y);
          expect(merge.conflictedIds, isEmpty);
          expect(_chartOf(readPage(writePage(merge.page))).toRaw(), outside.toRaw());
        });
      }
    }

    test('both texts stay when a page that has them is merged again', () {
      final both = _copy(only, _base).page;
      for (final (x, y) in [(both.replaceNode(source), both.replaceNode(filter)), (both.replaceNode(filter), both.replaceNode(source))]) {
        final copy = readPage(writePage(_copy(x, y).page));
        expect(_verify(copy, x, y), isNull);
        expect(_held(copy, y), isNull);
        expect(texts(copy), {'written by hand', 'rows of base'});
        expect(texts(mergePage(both, x, y, _codecs(), theirsTime: 9).page), {'written by hand', 'rows of base'});
      }
    });

    test('the check of a merge refuses a page without it', () {
      // As a merge that took the text for a derived one would write it.
      for (final (x, y) in [(only, other), (other, only)]) {
        final lost = _copy(x, y).page.replaceNode(
          _wrote(_chart, 'w', text: 'Chart').withConflict(BoxConflict.other(node: _chart.toRaw(), at: 9)),
        );
        expect(_verify(lost, x, y), isNotNull);
      }
    });

    test('a later check refuses a page without it, and the copy is merged again', () {
      final later = _wrote(_wrote(_chart, 'vk'), 'w', text: 'Chart');
      final lost = other.replaceNode(later.withConflict(BoxConflict.other(node: _chart.toRaw(), at: 9)));
      expect(_held(lost, only), isNotNull);
      final again = _copy(lost, only).page;
      expect(texts(again), contains('written by hand'));
      expect(_held(again, only), isNull);
    });
  });

  group('the checks of a merged page', () {
    void holds(
      NotedPage original,
      NotedPage copy, {
      Set<String> conflicts = const {},
    }) {
      final merge = _copy(original, copy);
      expect(merge.conflictedIds, conflicts);
      expect(_chartOf(merge.page).snapshotText, 'Chart');
      final disk = readPage(writePage(merge.page));
      expect(_verify(disk, original, copy), isNull);
      expect(_held(disk, copy), isNull);
      // The copy is still there: merging it again changes nothing.
      final again = _copy(disk, copy);
      expect(
        again.page.nodes.map((n) => n.toRaw()),
        disk.nodes.map((n) => n.toRaw()),
      );
      // Other data than either version is refused as before.
      final chart = _chartOf(disk);
      final wrong = disk.replaceNode(
        chart.withContent(
          data: const RawJson.trusted('{"of":"x"}'),
          dataVersion: 1,
          snapshotText: 'Chart',
          newRev: 'w',
        ),
      );
      expect(_verify(wrong, original, copy), isNotNull);
      if (conflicts.isEmpty && copy.node('v') != null) {
        expect(_held(wrong, copy), isNotNull); // else it is recorded
      }
    }

    test('hold for a text that fits neither side', () {
      holds(_a, _b);
      holds(_b, _a);
    });

    test('hold when both changed the chart: the other version stays recorded with its text', () {
      NotedPage with_(NotedPage page, String data) => page.replaceNode(
        _wrote(_chartOf(page), 'x${_chartOf(page).rev}', data: data),
      );
      final a = with_(_a, '{"of":"s","k":1}'),
          b = with_(_b, '{"of":"s","k":2}');
      for (final (o, c) in [(a, b), (b, a)]) {
        holds(o, c, conflicts: {'v'});
        expect(
          _chartOf(_copy(o, c).page).conflicts.single.node,
          _chartOf(c).toRaw(),
        );
      }
    });

    test(
      'hold for a chart that only the copy has, also one that landed on a box',
      () {
        for (final x in [0.0, 1000.0]) {
          final without = _page([
            _wrote(_source, 'sa', data: '{"n":2}'),
            _filter,
            _note,
            _box('o', 'test.note', '{}'),
          ]);
          final only = _chart.withBounds(Bounds(x, 0, 100, 50));
          final copy = _page([
            only,
            _source,
            _wrote(_filter, 'fb', data: '{"n":2}'),
            _note,
          ]);
          holds(without, copy);
          expect(
            _chartOf(_copy(without, copy).page).landed,
            x == 0 ? isNotNull : isNull,
          );
        }
      },
    );

    test('hold for a chart that only the original has', () {
      final without = _page([
        _source,
        _wrote(_filter, 'fb', data: '{"n":2}'),
        _note,
      ]);
      holds(
        _page([_chart, _wrote(_source, 'sa', data: '{"n":2}'), _filter, _note]),
        without,
      );
    });

    test('a chart that took a new id keeps its version, so a second merge of the copy adds none', () {
      final foreign = ForeignNode.read(
        RawJson.trusted(
          '{"id":"v","type":"group","x":0,"y":0,"width":1,"height":1}',
        ),
        fallbackId: 'v',
      );
      final original = _page([
        foreign,
        _wrote(_source, 'sa', data: '{"n":2}'),
        _filter,
        _note,
      ]);
      final once = _copy(original, _b).page;
      final twice = _copy(once, _b).page;
      expect(_verify(once, original, _b), isNull);
      expect(_held(once, _b), isNull);
      expect(twice.nodes.length, once.nodes.length);
    });
  });
}

/// A chart that reads the source it names and every filter.
base class _Chart extends BoxCodec<Map<String, Object?>> {
  const _Chart();

  @override
  String get typeId => 'test.chart';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Map<String, Object?> create() => {};
  @override
  Map<String, Object?> decode(Object? json, int storedVersion) =>
      (json! as Map).cast();
  @override
  Object? encode(Map<String, Object?> data) => data;
  @override
  String snapshotText(Map<String, Object?> data) => 'Chart';
  @override
  MergeResult<Map<String, Object?>> merge(
    Map<String, Object?> base,
    Map<String, Object?> mine,
    Map<String, Object?> theirs,
  ) => '$mine' == '$theirs' ? Merged(mine) : Conflicted();
  @override
  AiExposure aiExposure(Map<String, Object?> data) => const AiHidden();
  @override
  bool get savedTextIsDerived => true;
  @override
  bool savedTextReads(
    Map<String, Object?> data, {
    required String boxId,
    required String typeId,
  }) => boxId == data['of'] || typeId == 'test.filter';
}

final class _Counting extends _Chart {
  int decodes = 0;

  @override
  Map<String, Object?> decode(Object? json, int storedVersion) {
    decodes++;
    return super.decode(json, storedVersion);
  }
}

final class _Failing extends _Chart {
  const _Failing();

  @override
  bool savedTextReads(
    Map<String, Object?> data, {
    required String boxId,
    required String typeId,
  }) => throw StateError('no');
}
