// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// When Keep the other version settles the version it discards, in the mark of a
// merged copy.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/merged_copies.dart';
import 'package:noted_core/noted_core.dart';

BoxRecord _box(String text, {String? rev, String? base, String id = 'a'}) {
  final box = BoxRecord.create(
    id: id,
    typeId: 'test.plain',
    dataVersion: 1,
    bounds: const Bounds(0, 0, 100, 50),
    data: RawJson.encode(text),
    snapshotText: text,
    rev: rev ?? 'none',
  );
  if (rev == null) return readNode(RawJson.parse(box.toRaw().text.replaceFirst('"rev":"none",', '')), fallbackId: id) as BoxRecord;
  if (base == null) return box;
  return readNode(RawJson.parse(box.toRaw().text.replaceFirst('"rev":"$rev"', '"rev":"$rev","baseRev":"$base"')), fallbackId: id) as BoxRecord;
}

NotedPage _page(List<BoxRecord> boxes) {
  var page = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0));
  for (final b in boxes) {
    page = page.insertNode(b);
  }
  return page;
}

BoxRecord _asking(BoxRecord shown, BoxRecord other) => shown.withConflicts([BoxConflict.other(node: other.toRaw(), at: 1)]);

// What the mark of [copied] takes as settled when this app changes [before] to
// [after].
Set<String?> _settled(BoxRecord copied, List<BoxRecord> before, List<BoxRecord> after) {
  final mark = ConsumedCopy('g', 'p', 0, DateTime(2027), _page([copied]))..takeEdits(ownEditsOf(_page(before), _page(after)));
  return {
    for (final records in mark.resolved.values)
      for (final k in records) (readNode(k.node!, fallbackId: 'a') as BoxRecord).snapshotText,
  };
}

void main() {
  final kept = _box('kept', rev: 'r1');
  final copied = _box('copied', rev: 'r2', base: 'r1');

  test('the version that gave way is settled where the copy holds it as an edit of the kept one', () {
    expect(_settled(copied, [_asking(copied, kept)], [kept]), {'copied'});
  });

  test('not where the copy holds another edit of the kept one', () {
    final shown = _box('shown', rev: 'r3', base: 'r1');
    expect(_settled(copied, [_asking(shown, kept)], [kept]), isEmpty);
  });

  test('not where neither has a revision to tell an edit by', () {
    final old = _box('old'), other = _box('other');
    expect(_settled(old, [_asking(old, other)], [other]), isEmpty);
  });

  test('not while another box shows it', () {
    final twin = _box('copied', rev: 'r2', base: 'r1', id: 'b');
    expect(_settled(copied, [_asking(copied, kept)], [kept, twin]), isEmpty);
  });

  test('not when no record left the box, as when typing is undone', () {
    expect(_settled(copied, [copied], [kept]), isEmpty);
  });
}
