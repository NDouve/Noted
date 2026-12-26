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
}
