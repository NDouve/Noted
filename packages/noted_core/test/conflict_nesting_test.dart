// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// No codec runs this type, so two changes are always a conflict.
BoxRecord _box(
  String text, {
  List<BoxConflict> records = const [],
  BoxLabel? label,
}) {
  final b = BoxRecord.create(
    id: 'b',
    typeId: 'x.none',
    dataVersion: 1,
    bounds: const Bounds(0, 0, 10, 10),
    data: RawJson.encode({'t': text}),
    snapshotText: text,
    rev: 'rev-$text',
  );
  return b.withLabel(label).withConflicts(records);
}

BoxConflict _record(BoxRecord b, {int at = 1, String? device}) =>
    BoxConflict.other(node: b.toRaw(), at: at, device: device);

NotedPage _page(BoxRecord b) =>
    NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
        .insertNode(b);

BoxRecord _boxOf(NotedPage p) => p.node('b')! as BoxRecord;

// The page as the next reader has it.
NotedPage _read(NotedPage p) => readPage(writePage(p));

// The texts of the versions recorded at the top; a nested one fails.
List<String> _versions(NotedPage p) => [
  for (final c in _boxOf(p).conflicts)
    if (c.node case final node?)
      () {
        final b = BoxRecord.tryRead(RawObject.parse(node.text), node)!;
        expect(
          b.hasRecordedConflicts,
          isFalse,
          reason: 'a record inside the record of ${b.snapshotText}',
        );
        return b.snapshotText;
      }(),
];

NotedPage _merge(
  NotedPage base,
  NotedPage mine,
  NotedPage theirs, {
  int at = 9,
}) {
  final merged = mergePage(
    base,
    mine,
    theirs,
    CodecRegistry(),
    theirsTime: at,
  ).page;
  expect(
    mergeLosesRecord(base: base, mine: mine, theirs: theirs, merged: merged),
    isNull,
  );
  return _read(merged);
}

void main() {
  test('two sides that keep typing in one box: each version is recorded once, at the top', () {
    var disk = _page(_box('start'));
    var a = disk;
    var b = disk;
    NotedPage typed(NotedPage p, String text) =>
        p.replaceNode(_box(text, records: _boxOf(p).conflicts));
    for (var k = 1; k <= 6; k++) {
      disk = a = _merge(a, typed(a, 'A$k'), disk, at: 10 * k);
      disk = b = _merge(b, typed(b, 'B$k'), disk, at: 10 * k + 1);
    }
    final versions = _versions(disk);
    expect(versions.toSet(), hasLength(versions.length), reason: '$versions');
    expect(writePage(disk).length, lessThan(5000));
  });

  // What builds before this one wrote: B3 holds B2 and A1, and B2 holds B1 and A1.
  BoxConflict nested() {
    final b2 = _box(
      'B2',
      records: [
        _record(_box('B1'), at: 1, device: 'laptop'),
        _record(_box('A1'), at: 2),
      ],
    );
    return _record(
      _box('B3', records: [_record(b2, at: 3), _record(_box('A1'), at: 4)]),
      at: 5,
      device: 'desk',
    );
  }

  test('a file with nested records reads and writes back byte for byte', () {
    final page = _page(_box('live', records: [nested()]));
    expect(writePage(_read(page)), writePage(page));
    // No clash, no change: also not when the other side changed something else.
    final other = page.insertNode(
      BoxRecord.create(
        id: 'c',
        typeId: 'x.none',
        dataVersion: 1,
        bounds: const Bounds(50, 0, 10, 10),
        data: RawJson.encode('c'),
        snapshotText: 'c',
        rev: 'rev-c',
      ),
    );
    expect(_boxOf(_merge(page, page, other)).toRaw(), _boxOf(page).toRaw());
  });

  test('the next clash lifts nested records out, each version once, with its time and computer', () {
    final base = _page(_box('live', records: [nested()]));
    final mine = _page(_box('mine', records: [nested()]));
    final theirs = _page(_box('theirs', records: [nested()]));
    final merged = _merge(base, mine, theirs);
    expect(_versions(merged), ['B3', 'B2', 'B1', 'A1', 'theirs']);
    final records = _boxOf(merged).conflicts;
    expect([for (final c in records) c.at], [5, 3, 1, 2, 9]);
    expect(
      [for (final c in records) c.device],
      ['desk', null, 'laptop', null, null],
    );
    // Both computers may do it: the second finds nothing left to do.
    expect(writePage(_merge(base, mine, merged)), writePage(merged));
  });

  test(
    'a conflict copy with nested records: the same, and the check accepts it',
    () {
      final original = _page(_box('mine', records: [nested()]));
      final copy = _page(
        _box('theirs', records: [_record(_box('B0')), nested()]),
      );
      final merged = _read(
        mergeConflictCopy(
          original,
          copy,
          CodecRegistry(),
          copyTime: 9,
          topOfChain: true,
        ).page,
      );
      expect(_versions(merged), ['B3', 'B2', 'B1', 'A1', 'B0', 'theirs']);
      expect(
        verifyConflictCopyMerge(merged, original, copy, topOfChain: true),
        isNull,
      );
      expect(consumedCopyHeld(merged, copy, topOfChain: true), isNull);
      // One lifted version missing is a loss.
      final box = _boxOf(merged);
      for (final gone in box.conflicts) {
        final less = merged.replaceNode(
          box.withConflicts([
            for (final c in box.conflicts)
              if (c != gone) c,
          ]),
        );
        expect(
          verifyConflictCopyMerge(less, original, copy, topOfChain: true),
          isNotNull,
        );
        expect(consumedCopyHeld(less, copy, topOfChain: true), isNotNull);
      }
    },
  );

  // 0320: a deletion recorded inside a version says nothing about the box.
  group('a deletion inside a recorded version is not lifted to the box:', () {
    final deletion = BoxConflict.deleted(at: 4);
    BoxConflict holding(String text) => _record(
      _box(text, records: [deletion, _record(_box('$text-inner'))]),
      at: 5,
    );
    bool deletes(NotedPage p) => _boxOf(p).conflicts.any((c) => c.deleted);

    test('by a merge, nor by settling what it recorded', () {
      final record = holding('B');
      var merged = _merge(
        _page(_box('live', records: [record])),
        _page(_box('mine', records: [record])),
        _page(_box('theirs', records: [record])),
      );
      expect(_versions(merged), ['B', 'B-inner', 'theirs']);
      expect(deletes(merged), isFalse);
      while (_boxOf(merged).conflicts.isNotEmpty) {
        final next = _boxOf(merged).conflicts.first;
        merged = keepMine(merged, 'b', conflict: next);
        expect(deletes(merged), isFalse);
      }
    });

    test('by a conflict copy, and its checks accept that', () {
      final original = _page(_box('mine', records: [holding('B')]));
      final copy = _page(_box('theirs', records: [holding('C')]));
      final merged = _read(
        mergeConflictCopy(
          original,
          copy,
          CodecRegistry(),
          copyTime: 9,
          topOfChain: true,
        ).page,
      );
      expect(_versions(merged), ['B', 'B-inner', 'C', 'C-inner', 'theirs']);
      expect(deletes(merged), isFalse);
      expect(
        verifyConflictCopyMerge(merged, original, copy, topOfChain: true),
        isNull,
      );
      expect(consumedCopyHeld(merged, copy, topOfChain: true), isNull);
    });

    test('and one recorded on the box itself stays, and is required', () {
      final record = holding('B');
      final base = _page(_box('live', records: [record]));
      final mine = _page(_box('mine', records: [record, deletion]));
      final theirs = _page(_box('theirs', records: [record]));
      final merged = _merge(base, mine, theirs);
      expect(_boxOf(merged).conflicts.where((c) => c.deleted), [deletion]);
      final box = _boxOf(merged);
      final less = merged.replaceNode(
        box.withConflicts([
          for (final c in box.conflicts)
            if (!c.deleted) c,
        ]),
      );
      expect(
        mergeLosesRecord(base: base, mine: mine, theirs: theirs, merged: less),
        isNotNull,
      );
    });
  });

  test('a merge that lost a version from inside a record is refused', () {
    final base = _page(_box('live', records: [nested()]));
    final mine = _page(_box('mine', records: [nested()]));
    final theirs = _page(
      _box('theirs', records: [nested(), _record(_box('B0'))]),
    );
    final merged = mergePage(
      base,
      mine,
      theirs,
      CodecRegistry(),
      theirsTime: 9,
    ).page;
    expect(
      mergeLosesRecord(base: base, mine: mine, theirs: theirs, merged: merged),
      isNull,
    );
    final box = _boxOf(merged);
    for (final gone in box.conflicts.where(
      (c) => c.node != _box('theirs').toRaw(),
    )) {
      final less = merged.replaceNode(
        box.withConflicts([
          for (final c in box.conflicts)
            if (c != gone) c,
        ]),
      );
      // Records [mine] still has as in the base are held by its side of the file.
      expect(
        mergeLosesRecord(base: null, mine: mine, theirs: theirs, merged: less),
        isNotNull,
      );
    }
  });

  test('a record with one inside that this build can\'t read stays whole', () {
    const odd = '{"future":true,"at":3}';
    final inner = _box('B2');
    final fields = inner.fields.set(
      'noted',
      inner.noted.set('conflicts', const RawJson.trusted('[$odd]')).toRaw(),
    );
    final whole = _record(BoxRecord.tryRead(fields, fields.toRaw())!);
    final base = _page(_box('live', records: [whole]));
    final merged = _merge(
      base,
      _page(_box('mine', records: [whole])),
      _page(_box('theirs', records: [whole, nested()])),
    );
    expect(_boxOf(merged).conflicts.first, whole);
    expect(writePage(merged), contains(odd));
  });

  test('an entry with a field this build doesn\'t know stays whole', () {
    final raw = RawObject.parse(nested().raw.text)
        .set('note', RawJson.encode('kept'))
        .toRaw();
    final whole = BoxConflict.tryRead(raw)!;
    final merged = _merge(
      _page(_box('live', records: [whole])),
      _page(_box('mine', records: [whole])),
      _page(_box('theirs', records: [whole])),
    );
    expect(_boxOf(merged).conflicts.first, whole);
  });

  test(
    'a lifted version that is the box itself is left out, another label is not',
    () {
      final label = BoxLabel.values.first;
      final record = _record(
        _box(
          'B1',
          records: [
            _record(_box('mine')),
            _record(_box('B0')),
            _record(_box('B0', label: label)),
          ],
        ),
      );
      final merged = _merge(
        _page(_box('live', records: [record])),
        _page(_box('mine', records: [record])),
        _page(_box('theirs', records: [record])),
      );
      expect(_versions(merged), ['B1', 'B0', 'B0', 'theirs']);
    },
  );

  test('a conflict settled here doesn\'t come back inside the other side\'s version', () {
    final base = _page(_box('live', records: [_record(_box('old'))]));
    final merged = _merge(
      base,
      _page(_box('mine')),
      _page(_box('theirs', records: [_record(_box('old'))])),
    );
    expect(_versions(merged), ['theirs']);
    expect(writePage(merged), isNot(contains('rev-old')));
  });

  group('an entry that is a deletion and a version at once', () {
    // Which of the two it is can't be read, so it is only ever kept as written.
    BoxConflict both(BoxRecord version, {int at = 3}) => BoxConflict.tryRead(
      RawJson.trusted('{"deleted":true,"node":${version.toRaw().text},"at":$at}'),
    )!;
    final withC = both(_box('B', records: [_record(_box('C'))]));
    final deletion = BoxConflict.deleted(at: 4);
    List<String> raw(NotedPage p) => [
      for (final c in _boxOf(p).conflicts) c.raw.text,
    ];
    NotedPage copied(NotedPage original, NotedPage copy) {
      final merged = _read(
        mergeConflictCopy(
          original,
          copy,
          CodecRegistry(),
          copyTime: 9,
          topOfChain: true,
        ).page,
      );
      expect(
        verifyConflictCopyMerge(merged, original, copy, topOfChain: true),
        isNull,
      );
      expect(consumedCopyHeld(merged, copy, topOfChain: true), isNull);
      return merged;
    }

    test('stays beside a deletion of a conflict copy, on either side', () {
      final odd = _page(_box('live', records: [withC]));
      final plain = _page(_box('live', records: [deletion, nested()]));
      for (final merged in [copied(odd, plain), copied(plain, odd)]) {
        expect(raw(merged), containsAll([withC.raw.text, deletion.raw.text]));
      }
    });

    test('stays beside a deletion of the other side of a merge', () {
      final merged = _merge(
        _page(_box('live')),
        _page(_box('live', records: [withC])),
        _page(_box('live', records: [deletion, nested()])),
      );
      expect(raw(merged), containsAll([withC.raw.text, deletion.raw.text]));
    });

    test('a page without it is refused, whatever else it records', () {
      final original = _page(_box('live', records: [withC]));
      final copy = _page(_box('live', records: [deletion]));
      final without = _page(
        _box(
          'live',
          records: [
            deletion,
            _record(_box('B', records: [_record(_box('C'))])),
            _record(_box('B')),
            _record(_box('C')),
          ],
        ),
      );
      expect(
        verifyConflictCopyMerge(without, original, copy, topOfChain: true),
        isNotNull,
      );
      expect(consumedCopyHeld(without, original, topOfChain: true), isNotNull);
      expect(
        mergeLosesRecord(
          base: null,
          mine: original,
          theirs: copy,
          merged: without,
        ),
        isNotNull,
      );
    });

    test('never stands in for the version it names', () {
      final b = _record(_box('B'));
      final odd = both(_box('B'));
      final page = _page(_box('live', records: [odd]));
      // Recorded by the other side, or shown there.
      for (final merged in [
        copied(page, _page(_box('live', records: [b]))),
        copied(_page(_box('live', records: [b])), page),
        _merge(_page(_box('live')), page, _page(_box('live', records: [b]))),
      ]) {
        expect(raw(merged), unorderedEquals([odd.raw.text, b.raw.text]));
      }
      final shown = _record(_box('B'), at: 9);
      expect(
        raw(copied(page, _page(_box('B')))),
        unorderedEquals([odd.raw.text, shown.raw.text]),
      );
      expect(
        raw(_merge(_page(_box('live0')), page, _page(_box('B')))),
        unorderedEquals([odd.raw.text, shown.raw.text]),
      );
      // The checks refuse a page with only the odd one.
      final original = _page(_box('live', records: [b]));
      expect(
        verifyConflictCopyMerge(page, original, page, topOfChain: true),
        isNotNull,
      );
      expect(
        consumedCopyHeld(page, _page(_box('B')), topOfChain: true),
        isNotNull,
      );
    });

    test('never stands in for a node of another app', () {
      const text = '{"id":"b","type":"text","text":"theirs"}';
      final foreign = readPage(
        writePage(_page(_box('live'))).replaceFirst(
          RegExp(r'"nodes":\s*\[[\s\S]*\](?=\s*[,}])'),
          '"nodes":[$text]',
        ),
      );
      expect(foreign.node('b'), isA<ForeignNode>());
      final odd = BoxConflict.tryRead(
        const RawJson.trusted('{"deleted":true,"node":$text,"at":3}'),
      )!;
      final page = _page(_box('live', records: [odd]));
      expect(_boxOf(copied(page, foreign)).conflicts, hasLength(2));
      expect(
        verifyConflictCopyMerge(page, page, foreign, topOfChain: true),
        isNotNull,
      );
      expect(consumedCopyHeld(page, foreign, topOfChain: true), isNotNull);
    });

    test('stays when edits another writer replaced are recorded again', () {
      final base = _page(_box('live'));
      final mine = _page(_box('mine', records: [withC]));
      final now = _page(_box('now', records: [deletion]));
      final out = recordLostEdits(base, mine, mine, now, at: 9);
      expect(out.recordsLost, isFalse);
      expect(
        raw(out.page),
        containsAll([withC.raw.text, deletion.raw.text]),
      );
      // Nor does it stand in for the edit itself, or for a deletion.
      final edit = _page(_box('B'));
      final odd = both(_box('B'));
      final other = _page(_box('now', records: [odd]));
      expect(
        raw(recordLostEdits(base, edit, edit, other, at: 9).page),
        unorderedEquals([odd.raw.text, _record(_box('B'), at: 9).raw.text]),
      );
      final none = NotedPage.create(
        PageMeta.create(id: 'p', title: '', order: 0),
      );
      expect(
        raw(recordLostEdits(base, none, none, other, at: 9).page),
        unorderedEquals([
          odd.raw.text,
          BoxConflict.deleted(at: 9).raw.text,
        ]),
      );
    });

    test('stays when a replay takes the file\'s box', () {
      final base = _page(_box('live'));
      final mine = _page(_box('mine', records: [withC]));
      final file = _page(
        _box('theirs', records: [_record(_box('mine')), deletion]),
      );
      expect(
        raw(settledInFile(base, mine, file)),
        containsAll([withC.raw.text, deletion.raw.text]),
      );
    });

    test('a version still owed is asked for beside it', () {
      final odd = both(_box('B'));
      final disk = _page(_box('now', records: [odd]));
      final copy = _box('old', records: [_record(_box('B'))]);
      final open = withoutSettledRecords(copy, [_record(_box('old'))], disk);
      expect(open?.conflicts.map((c) => c.raw.text), contains(_record(_box('B')).raw.text));
      // As written on the box, it is still open there.
      expect(recordsStillOpen([odd], _boxOf(disk), const []), [odd]);
    });
  });
}
