// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An older version of a page file put back by sync, as the device that wrote the
// newer one takes it in.

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

BoxRecord _box(String text, {String id = 'b', String type = 'x.none', String? rev}) => BoxRecord.create(
  id: id,
  typeId: type,
  dataVersion: 1,
  bounds: const Bounds(0, 0, 10, 10),
  data: RawJson.encode({'t': text}),
  snapshotText: text,
  rev: rev ?? 'rev-$text',
);

NotedPage _page(List<BoxRecord> boxes) {
  var p = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
  for (final b in boxes) {
    p = p.insertNode(b);
  }
  return _read(p);
}

NotedPage _read(NotedPage p) => readPage(writePage(p));

BoxRecord _boxOf(NotedPage p, [String id = 'b']) => p.node(id)! as BoxRecord;

// The text shown, then the recorded ones.
List<String> _texts(NotedPage p, [String id = 'b']) => [
  _boxOf(p, id).snapshotText,
  for (final c in _boxOf(p, id).conflicts) (readNode(c.node!, fallbackId: '') as BoxRecord).snapshotText,
];

// Noted on one computer with the page open.
class _Device {
  _Device(NotedPage file) : base = file, page = file;

  NotedPage base;
  NotedPage page;
  final memory = ReplacedVersions();

  void type(String text, {String id = 'b'}) => page = page.replaceNode(
    _box(text, id: id, type: _boxOf(page, id).typeId).withConflicts(_boxOf(page, id).conflicts),
  );

  // Saves the page; the file.
  NotedPage save() {
    memory.saved(base, page);
    return base = page = _read(page);
  }

  // Takes [file] in; whether the page then has something to save.
  bool take(NotedPage file) {
    final merged = memory.merge(base, page, file, CodecRegistry(), theirsTime: 9).page;
    expect(mergeLosesRecord(base: base, mine: page, theirs: file, merged: merged), isNull);
    base = file;
    page = merged;
    return writePage(page) != writePage(file);
  }
}

void main() {
  late NotedPage old;
  late _Device a;

  // The box is 'old' in [old], and 'new' here and in the file.
  setUp(() {
    old = _page([_box('old')]);
    a = _Device(old)
      ..type('new')
      ..save();
  });

  test('an older version put back: the newer stays, the older is recorded', () {
    expect(a.take(old), isTrue);
    expect(_texts(a.page), ['new', 'old']);
    a.save();
    expect(a.take(a.base), isFalse, reason: 'the file is taken in');
  });

  test('with typing that is not saved yet: it stays', () {
    a.type('newer');
    a.take(old);
    expect(_texts(a.page), ['newer', 'old']);
  });

  test('put back twice before a save, by another older version each time: all are kept', () {
    a
      ..type('newer')
      ..save()
      ..take(_page([_box('new')]))
      ..take(old);
    expect(_texts(a.page), ['newer', 'new', 'old']);
  });

  test('after a repair the version saved before is known too', () {
    final before = a.base;
    a
      ..take(old)
      ..type('newer')
      ..save()
      ..take(before);
    expect(_texts(a.page), ['newer', 'old', 'new']);
  });

  test('the same file again: both texts are kept; a third time loses one (known limit)', () {
    a
      ..take(old)
      ..save()
      ..take(old);
    expect(_texts(a.page), ['old', 'new']);
    a
      ..save()
      ..take(old);
    expect(_texts(a.page), ['old'], reason: 'the known limit: change this when it is fixed');
  });

  test('put back ten times with typing between: every text is kept', () {
    final typed = <String>{'new'};
    for (var i = 0; i < 10; i++) {
      a.take(old);
      a.type('typed $i');
      typed.add('typed $i');
      a.save();
      final [live, ...recorded] = _texts(a.page);
      expect(live, 'typed $i');
      expect(recorded.toSet(), hasLength(recorded.length));
    }
    a.take(old);
    final [live, ...recorded] = _texts(a.page);
    expect({live, ...recorded}, containsAll(['old', 'typed 9']));
  });

  test('the newer file coming back clears the conflict', () {
    final newer = a.base;
    a
      ..take(old)
      ..save()
      ..take(newer);
    expect(_texts(a.page), ['new']);
  });

  test('two devices that both guard, and Keep the other version: at rest within 3 exchanges, both texts kept', () {
    final b = _Device(a.base)
      ..type('from b')
      ..save();
    a
      ..take(b.base)
      ..type('from a')
      ..save();
    b.take(a.base);
    // The file goes back to 'from b' for both.
    final older = _page([_box('from b')]);
    b.take(older);
    a.take(older);
    b.take(a.save());
    expect(_texts(b.page), ['from a', 'from b']);
    b.page = keepOther(b.page, 'b');
    expect(_texts(b.page), ['from b'], reason: 'control');
    var file = b.save();
    var exchanges = 0;
    for (var from = b, to = a; to.take(file); (from, to) = (to, from)) {
      file = to.save();
      expect(++exchanges, lessThanOrEqualTo(3));
    }
    for (final d in [a, b]) {
      if (writePage(d.page) != writePage(file)) d.take(file);
      expect(_texts(d.page), ['from b', 'from a'], reason: 'the choice stands, the newer text is recorded');
    }
  });

  test('a file whose box records the newer version is taken as it is', () {
    final chosen = _page([
      _box('old').withConflicts([BoxConflict.other(node: _boxOf(a.page).toRaw(), at: 3)]),
    ]);
    expect(a.take(chosen), isFalse);
    expect(_texts(a.page), ['old', 'new']);
  });

  test('an ordinary conflict settled elsewhere does not return', () {
    a.type('mine');
    a.take(_page([_box('theirs')]));
    final file = a.save();
    expect(_texts(file), ['mine', 'theirs'], reason: 'control');
    a.take(_read(keepOther(file, 'b')));
    expect(_texts(a.page), ['theirs']);
  });

  test('an ordinary conflict settled elsewhere, by keeping this version, does not return', () {
    a.type('mine');
    a.take(_page([_box('theirs')]));
    final file = a.save();
    a.take(_read(keepMine(file, 'b')));
    expect(_texts(a.page), ['mine']);
  });

  test('the box moved there: the move and the newer text are both kept', () {
    final moved = _boxOf(old)
        .withBounds(const Bounds(300, 200, 50, 60))
        .withFixedHeight(true)
        .withLabel(BoxLabel.values.first);
    a.take(_read(old.replaceNode(moved)));
    final box = _boxOf(a.page);
    expect(_texts(a.page), ['new', 'old']);
    expect(box.bounds, const Bounds(300, 200, 50, 60));
    expect(box.fixedHeight, isTrue);
    expect(box.label, BoxLabel.values.first);
  });

  test('a box deleted there stays deleted, beside one put back', () {
    old = _page([_box('old'), _box('gone', id: 'c')]);
    a = _Device(old)
      ..type('new')
      ..save()
      ..take(_page([_box('old')]));
    expect(a.page.node('c'), isNull);
    expect(_texts(a.page), ['new', 'old']);
  });

  test('a version from elsewhere starts over: what was replaced before it is no longer known', () {
    a
      ..take(_page([_box('theirs')]))
      ..take(old);
    expect(_texts(a.page), ['old'], reason: 'its writer guards it');
  });

  test('and so once something was written over that version', () {
    a
      ..take(_page([_box('theirs')]))
      ..type('mine')
      ..save()
      ..take(old);
    expect(_texts(a.page), ['old']);
  });

  test('the records of the version put back are kept, each once and at the top', () {
    final file = _page([
      _box('old').withConflicts([BoxConflict.other(node: _box('older').toRaw(), at: 1)]),
    ]);
    a.take(file);
    expect(_texts(a.page), ['new', 'older', 'old']);
    expect(_boxOf(a.page).conflicts.where((c) => c.node!.text.contains('conflicts')), isEmpty);
  });

  test('the same revision with other content, or no revision, is not a known version', () {
    a.take(_page([_box('edited outside', rev: 'rev-old')]));
    expect(_texts(a.page), ['edited outside']);
  });

  test('a record this build can\'t read: the file is taken as before', () {
    final b = _box('old');
    final fields = b.fields.set('noted', b.noted.set('conflicts', const RawJson.trusted('[{"future":1}]')).toRaw());
    a.take(_read(old.replaceNode(BoxRecord.tryRead(fields, fields.toRaw())!)));
    expect(_boxOf(a.page).snapshotText, 'old');
    expect(writePage(a.page), contains('{"future":1}'));
  });

  test('a sealed box is merged as before: sealed there, here, or in both files', () {
    BoxRecord sealed(BoxRecord b) =>
        b.withSeal(BoxSeal.tryRead(RawJson.parse('{"box":"b","rev":"${b.rev}","at":1,"by":"steward"}'))!);
    void same(NotedPage file) {
      final want = mergePage(a.base, a.page, file, CodecRegistry(), theirsTime: 9).page;
      final got = a.memory.merge(a.base, a.page, file, CodecRegistry(), theirsTime: 9).page;
      expect(writePage(got), writePage(want));
    }

    same(_read(old.replaceNode(sealed(_box('old')))));
    a.page = _read(a.page.replaceNode(sealed(_boxOf(a.page))));
    same(old);
    a.save();
    same(old);
  });
  test('an encrypted box is compared and kept by its stored bytes', () {
    final codecs = CodecRegistry()..register(const _NeverRead());
    old = _page([_box('c1', type: 'noted.encrypted')]);
    a = _Device(old)
      ..type('c2')
      ..save()
      ..type('c3');
    final page = a.memory.merge(a.base, a.page, old, codecs, theirsTime: 9).page;
    expect(_boxOf(page).data, _box('c3').data);
    expect(_boxOf(page).conflicts.single.node, _boxOf(old).toRaw());
  });

  test('at most ${ReplacedVersions.limit} versions are remembered, the oldest forgotten first', () {
    for (var i = 0; i < ReplacedVersions.limit; i++) {
      a
        ..type('v$i')
        ..save();
    }
    final last = a.page;
    a.take(_page([_box('new')]));
    expect(_texts(a.page), ['v${ReplacedVersions.limit - 1}', 'new'], reason: 'the oldest still known');
    a
      ..base = last
      ..page = last
      ..take(old);
    expect(_texts(a.page), ['old']);
  });
}

class _NeverRead extends BoxCodec<Object?> {
  const _NeverRead();

  @override
  String get typeId => 'noted.encrypted';
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Object? create() => null;
  @override
  Object? decode(Object? json, int storedVersion) => throw StateError('decoded');
  @override
  Object? encode(Object? data) => throw StateError('encoded');
  @override
  String snapshotText(Object? data) => throw StateError('read');
  @override
  AiExposure aiExposure(Object? data) => throw StateError('read');
  @override
  MergeResult<Object?> merge(Object? base, Object? mine, Object? theirs) => throw StateError('merged');
}
