// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The mark of a merged conflict copy (ConsumedCopy), read back from its entry:
// a placed version whose box was encrypted since can't be compared, so the mark
// says it is unsure, and neither asks for the version nor drops it.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/consumed_copy.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  final merged = DateTime.utc(2026, 12, 29, 10);
  final before = merged.millisecondsSinceEpoch - 1,
      after = merged.millisecondsSinceEpoch + 1;

  BoxRecord box(String id, String type, String text, {int? at}) =>
      BoxRecord.create(
        id: id,
        typeId: type,
        dataVersion: 1,
        bounds: const Bounds(0, 0, 100, 40),
        data: RawJson.encode({'text': text}),
        snapshotText: text,
        rev: 'rev-0',
      ).withContent(
        data: RawJson.encode({'text': text}),
        dataVersion: 1,
        snapshotText: text,
        newRev: 'rev-$text',
        device: 'PC',
        at: at,
      );

  NotedPage page(List<CanvasNode> nodes) => nodes.fold(
    NotedPage.create(PageMeta.create(id: 'p', title: 'P', order: 0)),
    (p, n) => p.insertNode(n),
  );

  final a = box('a', 'test.plain', 'A');
  final b = box('b', 'test.plain', 'B');
  final copy = page([
    a.withConflicts([BoxConflict.other(node: b.toRaw(), at: 1)]),
  ]);

  // What the re-check asks of [x] beside A: how often it is unsure, and whether
  // it still asks for B.
  (int, bool) asked(BoxRecord x, {required bool strict}) {
    final mark = ConsumedCopy('g', copy, 0, merged, merged)
      ..takeOwn(RecoveryConsumed(copyTime: 0));
    var unsure = 0;
    final need = mark.required(
      copy.node('a')!,
      page([a, x]),
      CodecRegistry(),
      strict: strict,
      unsure: () => unsure++,
    );
    return (unsure, (need! as BoxRecord).conflicts.isNotEmpty);
  }

  test('a box encrypted since the merge may hold the placed version: unsure, not asked for', () {
    final x = box('x', 'noted.encrypted', 'sealed', at: after);
    expect(asked(x, strict: false), (1, false));
    expect(asked(x, strict: true), (0, true));
  });

  test('a box of another type, or last edited before the merge, holds nothing: B is asked for', () {
    expect(asked(box('x', 'test.other', 'x', at: after), strict: false), (
      0,
      true,
    ));
    expect(asked(box('x', 'test.plain', 'x', at: before), strict: false), (
      0,
      true,
    ));
    expect(asked(box('x', 'test.plain', 'x'), strict: false), (0, true));
  });

  // Without a restart the box is known by its id, whatever type it gets.
  test('the box B was placed in, or A itself, encrypted later: B is asked for only while that box is missing', () {
    final mark = ConsumedCopy('g', copy, 0, merged, merged);
    final x = box('x', 'test.plain', 'x edited twice', at: after);
    mark.noteEdits(copy, page([a, x]));
    final sealedX = box('x', 'noted.encrypted', 'sealed', at: after);
    final sealedA = box('a', 'noted.encrypted', 'sealed A', at: after);
    mark.noteEdits(page([a, x]), page([sealedA, sealedX]));
    bool asksFor(NotedPage disk) => switch (mark.required(copy.node('a')!, disk, CodecRegistry())) {
      final BoxRecord need => need.conflicts.any((k) => k.node == b.toRaw()),
      _ => false,
    };
    expect(asksFor(page([sealedA, sealedX])), isFalse);
    expect(asksFor(page([a, x])), isFalse);
    expect(asksFor(page([sealedA])), isTrue);
    expect(asksFor(page([a])), isTrue);
  });
}
