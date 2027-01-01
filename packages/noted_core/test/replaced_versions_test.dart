// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An older version of a page file put back by sync, as the device that wrote the
// newer one takes it in.

import 'dart:math';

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
  for (final c in _boxOf(p, id).conflicts)
    if (c.node case final node?) (readNode(node, fallbackId: '') as BoxRecord).snapshotText else '(deleted)',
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
  bool take(NotedPage file, {CodecRegistry? codecs}) {
    final merged = memory.merge(base, page, file, codecs ?? CodecRegistry(), theirsTime: 9).page;
    expect(mergeLosesRecord(base: base, mine: page, theirs: file, merged: merged), isNull);
    base = file;
    page = merged;
    return writePage(page) != writePage(file);
  }
}

// How many runs of the devices; more with --dart-define=DEVICE_RUNS=100000.
const _runs = int.fromEnvironment('DEVICE_RUNS', defaultValue: 1000);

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

  test('with typing that is not saved yet: it stays (guard)', () {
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

  test('the same file again and again, nothing typed: both texts are kept', () {
    a
      ..take(old)
      ..save();
    for (var i = 2; i <= 5; i++) {
      expect(a.take(old), isTrue, reason: 'time $i');
      expect(_texts(a.page), ['old', 'new'], reason: 'time $i');
      a.save();
    }
    // Until it is settled here.
    a
      ..page = keepMine(a.page, 'b')
      ..save();
    expect(a.take(old), isFalse);
    expect(_texts(a.page), ['old']);
  });

  test('another device\'s version put back again and again: the newer text stays recorded', () {
    final theirs = _page([_box('theirs')]);
    a
      ..take(theirs)
      ..type('newest')
      ..save();
    for (var i = 1; i <= 5; i++) {
      a.take(theirs);
      expect(_texts(a.page).toSet(), {'newest', 'theirs'}, reason: 'time $i');
      a.save();
    }
  });

  test('another device\'s version put back over one that was undone to: the newer stays recorded', () {
    final undone = a.page;
    final theirs = _page([_box('theirs')]);
    a
      ..take(theirs)
      ..page = undone
      ..save();
    for (var i = 1; i <= 5; i++) {
      a.take(theirs);
      expect(_texts(a.page).toSet(), {'new', 'theirs'}, reason: 'time $i');
      a.save();
    }
  });

  test('the same file again over something typed: the newer text stays recorded', () {
    a
      ..take(old)
      ..save()
      ..take(old)
      ..save()
      ..type('typed')
      ..take(old);
    expect(_texts(a.page), ['typed', 'new']);
  });

  test('the newer file coming back after the older one twice clears the conflict soon', () {
    final newer = a.base;
    a
      ..take(old)
      ..save()
      ..take(old)
      ..save()
      ..take(newer)
      ..save()
      ..take(newer);
    expect(_texts(a.page), ['new']);
  });

  test('a version undone here is the older one from then on', () {
    a
      ..page = old
      ..save();
    final undone = a.base;
    a.take(_page([_box('new')]));
    expect(_texts(a.page), ['old', 'new']);
    a
      ..save()
      ..take(undone);
    expect(_texts(a.page), ['old']);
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

  test('the newer file coming back clears the conflict (guard)', () {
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

  test('an ordinary conflict settled elsewhere, by keeping this version, does not return (guard)', () {
    a.type('mine');
    a.take(_page([_box('theirs')]));
    final file = a.save();
    a.take(_read(keepMine(file, 'b')));
    expect(_texts(a.page), ['mine']);
  });

  group('a recorded version, settled here and put back by sync:', () {
    final theirs = _page([_box('theirs')]);

    // The box shows 'newest' and records 'theirs', here and in the file; this
    // device never replaced 'theirs' itself.
    setUp(() {
      final file = _page([
        _box('newest').withConflicts([BoxConflict.other(node: _boxOf(theirs).toRaw(), at: 3)]),
      ]);
      a = _Device(file);
    });

    test('Keep this version: the newer text stays each time, and it is recorded again', () {
      a
        ..page = keepMine(a.page, 'b')
        ..save();
      expect(_texts(a.page), ['newest'], reason: 'control');
      a.take(theirs);
      expect(_texts(a.page), ['newest', 'theirs']);
      for (var i = 2; i <= 5; i++) {
        a
          ..save()
          ..take(theirs);
        expect(_texts(a.page).toSet(), {'newest', 'theirs'}, reason: 'time $i');
      }
    });

    test('settled by a text made of both: that text stays', () {
      a
        ..type('merged')
        ..page = keepMine(a.page, 'b')
        ..save()
        ..take(theirs);
      expect(_texts(a.page), ['merged', 'theirs']);
    });

    test('the one recorded inside another version counts too', () {
      final deep = _box('other').withConflict(BoxConflict.other(node: _boxOf(theirs).toRaw(), at: 3));
      a = _Device(_page([_box('newest').withConflict(BoxConflict.other(node: deep.toRaw(), at: 5))]));
      a
        ..page = a.page.replaceNode(_boxOf(a.page).withoutConflicts())
        ..save()
        ..take(theirs);
      expect(_texts(a.page), ['newest', 'theirs']);
    });

    test('Keep the other version: it is shown, and coming back it changes nothing (guard)', () {
      a
        ..page = keepOther(a.page, 'b')
        ..save();
      expect(_texts(a.page), ['theirs']);
      expect(a.take(theirs), isFalse);
      expect(_texts(a.page), ['theirs']);
      a.take(_page([_box('newest')]));
      expect(_texts(a.page), ['theirs', 'newest'], reason: 'the version not chosen is the older one');
    });

    test('one still recorded is not replaced by a save (guard)', () {
      a
        ..page = a.page.replaceNode(_boxOf(a.page).withLabel(BoxLabel.values.last))
        ..save()
        ..take(theirs);
      expect(_texts(a.page), ['theirs']);
    });

    test('a sealed record, and one this build can\'t read, are left as they are (guard)', () {
      final sealed = _box('theirs').withSeal(
        BoxSeal.tryRead(RawJson.parse('{"box":"b","rev":"rev-theirs","at":1,"by":"steward"}'))!,
      );
      a = _Device(_page([_box('newest').withConflicts([BoxConflict.other(node: sealed.toRaw(), at: 3)])]));
      a
        ..page = a.page.replaceNode(_boxOf(a.page).withoutConflicts())
        ..save()
        ..take(theirs);
      expect(_texts(a.page), ['theirs'], reason: 'sealed: merged as before');

      final b = _box('newest');
      final records = '[{"future":1},{"node":${_boxOf(theirs).toRaw().text},"at":3}]';
      final fields = b.fields.set('noted', b.noted.set('conflicts', RawJson.trusted(records)).toRaw());
      a = _Device(_read(_page([b]).replaceNode(BoxRecord.tryRead(fields, fields.toRaw())!)));
      final before = _boxOf(a.page).noted['conflicts']!.text;
      a
        ..page = a.page.replaceNode(_boxOf(a.page).withLabel(BoxLabel.values.last))
        ..save();
      expect(_boxOf(a.page).noted['conflicts']!.text, before);
    });

    test('two devices settle it in different ways: the same page within 3 exchanges, both texts kept', () {
      for (final bWins in [true, false]) {
        final file = a.base;
        final c = _Device(file)
          ..page = keepMine(file, 'b')
          ..save();
        final d = _Device(file)
          ..page = keepOther(file, 'b')
          ..save();
        // Both were written over the same file; sync keeps one of them.
        var (from, to) = bWins ? (d, c) : (c, d);
        var last = from.base;
        var exchanges = 0;
        for (; to.take(last); (from, to) = (to, from)) {
          last = to.save();
          expect(++exchanges, lessThanOrEqualTo(3));
        }
        for (final x in [c, d]) {
          if (writePage(x.page) != writePage(last)) x.take(last);
        }
        expect(writePage(c.page), writePage(d.page));
        expect(_texts(c.page).toSet(), {'newest', 'theirs'}, reason: 'neither choice took the other text away');
      }
    });

    test('the limit holds with many recorded versions settled at once', () {
      const n = ReplacedVersions.limit + 20;
      a = _Device(
        _page([
          _box('newest').withConflicts([
            for (var i = 0; i < n; i++) BoxConflict.other(node: _box('t$i').toRaw(), at: i),
          ]),
        ]),
      );
      a
        ..page = a.page.replaceNode(_boxOf(a.page).withoutConflicts())
        ..save();
      final settled = a.page;
      a.take(_page([_box('t${n - 1}')]));
      expect(_texts(a.page), ['newest', 't${n - 1}']);
      a
        ..base = settled
        ..page = settled
        ..take(_page([_box('t0')]));
      expect(_texts(a.page), ['t0'], reason: 'the oldest are forgotten');
    });
  });

  test('the box moved there: the move and the newer text are both kept', () {
    final moved = _boxOf(old)
        .withBounds(const Bounds(300, 200, 50, 60))
        .withFixedHeight(true)
        .withLabel(BoxLabel.values.first);
    a.take(_read(old.replaceNode(moved)), codecs: CodecRegistry()..register(_Framed(null, false)));
    final box = _boxOf(a.page);
    expect(_texts(a.page), ['new', 'old']);
    expect(box.bounds, const Bounds(300, 200, 50, 60));
    expect(box.fixedHeight, isTrue);
    expect(box.label, BoxLabel.values.first);
  });

  test('the box moved there, and no codec here to tell whether its data depends on its place: each keeps its own', () {
    const there = Bounds(300, 200, 50, 60);
    a.take(_read(old.replaceNode(_boxOf(old).withBounds(there))));
    final box = _boxOf(a.page);
    expect(_texts(a.page), ['new', 'old']);
    expect(box.bounds, const Bounds(0, 0, 10, 10));
    expect((readNode(box.conflicts.single.node!, fallbackId: '') as BoxRecord).bounds, there);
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

  test('over a version from elsewhere the file is taken as it is (known limit)', () {
    a
      ..take(_page([_box('theirs')]))
      ..take(old);
    expect(_texts(a.page), ['old'], reason: 'nothing was saved over theirs here; its writer, if it runs, puts it back');
  });

  test('over something written on a version from elsewhere the newer stays', () {
    a
      ..take(_page([_box('theirs')]))
      ..type('mine')
      ..save()
      ..take(old);
    expect(_texts(a.page), ['mine', 'old']);
  });

  test('a box deleted, saved, put back by undo and saved is still known', () {
    final box = _boxOf(a.page);
    a
      ..page = a.page.removeNode('b')
      ..save()
      ..page = a.page.insertNode(box)
      ..save()
      ..take(old);
    expect(_texts(a.page), ['new', 'old']);
  });

  test('two older versions arrive while something is typed, and one again after the save', () {
    final saved = a.base;
    a
      ..type('newer')
      ..take(old)
      ..take(saved);
    expect(_texts(a.page).toSet(), {'newer', 'new', 'old'}, reason: 'control');
    a
      ..save()
      ..take(saved);
    expect(_texts(a.page).toSet(), {'newer', 'new', 'old'});
  });

  // Devices that take, change and save one file, which now and then goes back to
  // an earlier one: once nobody does anything, each has the same page soon.
  test('any number of devices come to rest', () {
    for (var seed = 0; seed < _runs; seed++) {
      final r = Random(seed);
      final first = _page([_box('v0'), _box('w0', id: 'c')]);
      final files = [first];
      final devices = [for (var i = 2 + r.nextInt(2); i > 0; i--) _Device(first)];
      final gone = <_Device, BoxRecord>{};
      final log = <String>[];
      var count = 0;
      bool take(_Device d) => writePage(d.base) != writePage(files.last) && d.take(files.last);
      void save(_Device d) => files.add(d.save());
      for (var step = 0; step < 14; step++) {
        final d = devices[r.nextInt(devices.length)];
        final id = r.nextInt(4) == 0 ? 'c' : 'b';
        final box = d.page.node(id) as BoxRecord?;
        final what = r.nextInt(11);
        log.add('${devices.indexOf(d)}:$what:$id');
        switch (what) {
          case 0 || 1 when box != null:
            d.type('v${++count}', id: id);
          case 2:
            files.add(files[r.nextInt(files.length)]); // an older file is put back
          case 3 when box != null && box.conflicts.isNotEmpty:
            d.page = keepOther(d.page, id);
          case 4 when box != null && box.conflicts.isNotEmpty:
            d.page = keepMine(d.page, id);
          case 5 when box != null:
            gone[d] = box;
            d.page = d.page.removeNode(id);
          case 6 when gone[d] != null && d.page.node(gone[d]!.id) == null:
            d.page = d.page.insertNode(gone[d]!);
          case 7 when box != null:
            d.page = d.page.replaceNode(box.withLabel(BoxLabel.values[r.nextInt(BoxLabel.values.length)]));
          case 8 when box != null:
            d.page = d.page.replaceNode(box.withBounds(Bounds(r.nextInt(90) * 1.0, 0, 10, 10)));
          default:
            take(d);
        }
        // A save takes in what is in the file first.
        if (r.nextBool()) {
          take(d);
          if (writePage(d.page) != writePage(files.last)) save(d);
        }
      }
      var saves = 0;
      for (var quiet = 0, i = 0; quiet < devices.length; i++) {
        final d = devices[i % devices.length];
        take(d);
        if (writePage(d.page) == writePage(files.last)) {
          quiet++;
          continue;
        }
        quiet = 0;
        save(d);
        expect(++saves, lessThanOrEqualTo(12), reason: 'run $seed: $log');
      }
      expect({for (final d in devices) writePage(d.page)}, hasLength(1), reason: 'run $seed: $log');
    }
  });

  group('an open version stays while another is settled and an older file is put back:', () {
    // The box shows 'a' and records 'c' and 'b', after 'a' with an unknown 'c'
    // was put back twice over 'b'.
    late NotedPage first;
    setUp(() {
      first = _page([_box('a')]);
      final back = _page([
        _box('a').withConflicts([BoxConflict.other(node: _box('c').toRaw(), at: 3)]),
      ]);
      a = _Device(first)
        ..type('b')
        ..save()
        ..take(back)
        ..save()
        ..take(back)
        ..save();
      expect(_texts(a.page), ['a', 'c', 'b'], reason: 'control');
    });

    BoxConflict recorded(String text) => _boxOf(
      a.page,
    ).conflicts.firstWhere((c) => (readNode(c.node!, fallbackId: '') as BoxRecord).snapshotText == text);

    test('Keep this version for one, then the older file', () {
      a
        ..page = keepMine(a.page, 'b', conflict: recorded('c'))
        ..save()
        ..take(first);
      expect(_texts(a.page), ['a', 'b']);
    });

    test('Keep the other version for one, then the older file', () {
      a
        ..page = keepOther(a.page, 'b', conflict: recorded('c'))
        ..save()
        ..take(first);
      expect(_texts(a.page), ['c', 'b', 'a']);
    });

    test('nothing settled, then the file as it was before the version was recorded', () {
      a = _Device(_page([_box('a')]))
        ..type('b')
        ..save();
      final bare = a.base;
      a
        ..take(
          _page([
            _box('a').withConflicts([BoxConflict.other(node: _box('c').toRaw(), at: 3)]),
          ]),
        )
        ..save();
      expect(_texts(a.page), ['b', 'c', 'a'], reason: 'control');
      a.take(bare);
      expect(_texts(a.page), ['b', 'c'], reason: 'a was typed over here');
    });

    test('a settlement undone here opens the version again', () {
      final open = a.page;
      a
        ..page = keepMine(a.page, 'b', conflict: recorded('c'))
        ..save()
        ..page = open
        ..save()
        ..take(first);
      expect(_texts(a.page), ['a', 'c', 'b']);
    });
  });

  // As the test above, asking after each file taken in where every version that
  // was open went.
  test('no open version is lost: random edits, settlements and older files', () {
    for (var seed = 0; seed < _runs; seed++) {
      final r = Random(seed);
      final first = _page([_box('v0')]);
      final files = [first];
      final devices = [for (var i = 0; i < 2; i++) _Device(first)];
      final undo = <_Device, BoxRecord>{};
      // Per device: the boxes it saved over, and the versions it put aside, by
      // typing over them or by settling them. In [ended], until they were opened
      // again, by an undo or in a file that records them.
      final over = {for (final d in devices) d: <String>{}};
      final aside = {for (final d in devices) d: <String>{}};
      final ended = {for (final d in devices) d: <String>{}};
      final log = <String>[];
      var count = 0;
      String state(NotedPage p) {
        final [shown, ...recorded] = _texts(p);
        return [shown, ...recorded..sort()].join(' ');
      }

      void take(_Device d) {
        final file = files.last;
        if (writePage(d.base) == writePage(file)) return;
        final open = _texts(d.page).skip(1).toSet();
        ended[d]!.removeAll(_texts(file).skip(1).toSet().difference(_texts(d.base).toSet()));
        d.take(file);
        final lost = open.difference(_texts(d.page).toSet());
        log.add('${devices.indexOf(d)} takes ${state(file)}: ${state(d.page)}');
        if (aside[d]!.contains(_texts(file).first)) {
          expect(lost, isEmpty, reason: 'an older file, run $seed: $log');
        } else if (over[d]!.contains(state(file))) {
          expect(lost.difference(ended[d]!), isEmpty, reason: 'a file saved over here, run $seed: $log');
        }
      }

      void save(_Device d) {
        final before = _texts(d.base), now = _texts(d.page);
        final gone = before.toSet().difference(now.toSet());
        if (state(d.base) != state(d.page)) over[d]!.add(state(d.base));
        aside[d]!.addAll(gone);
        ended[d]!
          ..addAll(gone)
          ..removeAll(now.toSet().difference(before.toSet()));
        // Shown by a choice, not because a file brought it back.
        if (gone.contains(before.first) || gone.isNotEmpty && now.length == 1) aside[d]!.remove(now.first);
        files.add(d.save());
        log.add('${devices.indexOf(d)} saves ${state(d.page)}');
      }

      for (var step = 0; step < 24; step++) {
        final d = devices[r.nextInt(devices.length)];
        final box = _boxOf(d.page);
        final conflict = box.conflicts.isEmpty ? null : box.conflicts[r.nextInt(box.conflicts.length)];
        switch (r.nextInt(9)) {
          case 0 || 1:
            undo[d] = box;
            d.type('v${++count}');
          case 2 || 3 || 4:
            files.add(files[r.nextInt(files.length)]); // an older file is put back
            log.add('back: ${state(files.last)}');
          case 5 when conflict != null:
            undo[d] = box;
            d.page = keepMine(d.page, 'b', conflict: conflict);
          case 6 when conflict != null:
            undo[d] = box;
            d.page = keepOther(d.page, 'b', conflict: conflict);
            aside[d]!.remove(_texts(d.page).first);
          case 7 when undo[d] != null:
            d.page = d.page.replaceNode(undo.remove(d)!);
            aside[d]!.remove(_texts(d.page).first);
          default:
            take(d);
        }
        if (r.nextBool()) {
          take(d);
          if (writePage(d.page) != writePage(files.last)) save(d);
        }
      }
      for (var quiet = 0, i = 0, saves = 0; quiet < devices.length; i++) {
        final d = devices[i % devices.length];
        take(d);
        if (writePage(d.page) == writePage(files.last)) {
          quiet++;
          continue;
        }
        quiet = 0;
        save(d);
        expect(++saves, lessThanOrEqualTo(12), reason: 'run $seed: $log');
      }
      expect({for (final d in devices) writePage(d.page)}, hasLength(1), reason: 'run $seed: $log');
    }
  });

  test('the records of the version put back are kept, each once and at the top', () {
    final file = _page([
      _box('old').withConflicts([BoxConflict.other(node: _box('older').toRaw(), at: 1)]),
    ]);
    a.take(file);
    expect(_texts(a.page), ['new', 'older', 'old']);
    expect(_boxOf(a.page).conflicts.where((c) => c.node!.text.contains('conflicts')), isEmpty);
  });

  // As a file of an older build has it: a merge records them side by side.
  test('a version chosen elsewhere takes along no version that was recorded inside it', () {
    final deep = _box('old').withConflict(BoxConflict.other(node: _box('inside').toRaw(), at: 3));
    final file = _page([_box('new').withConflict(BoxConflict.other(node: deep.toRaw(), at: 5))]);
    a
      ..base = file
      ..page = file
      ..take(old);
    expect(_texts(a.page), ['old', 'inside', 'new']);
  });

  test('a version put back that records the newer one\'s text keeps what is inside that record', () {
    final deep = _box('newer').withConflict(BoxConflict.other(node: _box('inside').toRaw(), at: 3));
    a.type('newer'); // typed, not saved: the file's record of it is the page's own version
    a.take(_page([_box('old').withConflict(BoxConflict.other(node: deep.toRaw(), at: 5))]));
    expect(_texts(a.page), ['newer', 'inside', 'old']);
  });

  // 0320: a plain deletion inside a version holds nothing for the box shown.
  test('a version put back: a deletion recorded inside it on the newer one is not lifted out', () {
    final deep = _box('old').withConflict(BoxConflict.deleted(at: 3));
    final file = _page([_box('new').withConflict(BoxConflict.other(node: deep.toRaw(), at: 5))]);
    a
      ..base = file
      ..page = file
      ..take(old);
    expect(_texts(a.page), ['old', 'new']);
  });

  test('a version put back that records the newer one\'s text: a deletion inside that record is not lifted out', () {
    final deep = _box('newer').withConflict(BoxConflict.deleted(at: 3));
    a.type('newer');
    a.take(_page([_box('old').withConflict(BoxConflict.other(node: deep.toRaw(), at: 5))]));
    expect(_texts(a.page), ['newer', 'old']);
  });

  test('a deletion recorded on the box itself stays when an older version is put back (guard)', () {
    final file = _page([
      _box('new').withConflicts([
        BoxConflict.other(node: _box('old').toRaw(), at: 5),
        BoxConflict.deleted(at: 3),
      ]),
    ]);
    a
      ..base = file
      ..page = file
      ..take(old);
    expect(_texts(a.page), containsAll(['old', '(deleted)', 'new']));
  });

  test('the same revision with other content, or no revision, is not a known version (guard)', () {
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

  test('a sealed box is merged as before: sealed there, here, or in both files (guard)', () {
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

  test('a box sealed here, not yet in the file, and the older version put back: merged as before', () {
    final recorded = _boxOf(a.page).withConflicts([BoxConflict.other(node: _box('x').toRaw(), at: 3)]);
    a.take(_read(a.page.replaceNode(recorded)));
    a.page = a.page.replaceNode(
      _boxOf(a.page).withSeal(BoxSeal.tryRead(RawJson.parse('{"box":"b","rev":"rev-new","at":1,"by":"steward"}'))!),
    );
    final want = mergePage(a.base, a.page, old, CodecRegistry(), theirsTime: 9).page;
    a.take(old);
    expect(writePage(a.page), writePage(want));
  });

  test('an encrypted box is compared and kept by its stored bytes (guard)', () {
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

  group('the newer content in the older version\'s place (BoxCodec.mergeFrame):', () {
    const older = Bounds(0, 0, 10, 10), newer = Bounds(-5, 0, 15, 10);
    late NotedPage before, file;

    setUp(() {
      before = _page([_box('old')]);
      file = _read(before.replaceNode(_box('new').withBounds(newer)));
    });

    BoxRecord taken(_Framed codec) {
      final memory = ReplacedVersions()..saved(before, file);
      return _boxOf(memory.merge(file, file, before, CodecRegistry()..register(codec), theirsTime: 9).page);
    }

    test('a codec without an answer: the newer data in the older bounds, the same revision', () {
      final box = taken(_Framed());
      expect((box.snapshotText, box.bounds, box.rev), ('new', older, 'rev-new'));
    });

    test('the codec is asked with the older version as base and theirs, and its answer is used', () {
      const fitted = Bounds(-5, 0, 15, 12);
      final codec = _Framed(() => (data: 'fitted', bounds: fitted));
      final box = taken(codec);
      expect(codec.calls.first, ['old', older, 'new', newer, 'old', older, 'new', older, false]);
      expect((box.snapshotText, box.bounds), ('fitted', fitted));
      expect(box.rev, isNot('rev-new'), reason: 'other content, another revision');
    });

    test('a newer text written outside Noted that would need other data: kept whole, in its own place', () {
      file = _read(before.replaceNode(BoxRecord.create(
        id: 'b',
        typeId: 'x.none',
        dataVersion: 1,
        bounds: newer,
        data: RawJson.encode({'t': 'new'}),
        snapshotText: 'written elsewhere',
        rev: 'rev-new',
      )));
      final box = taken(_Framed(() => (data: 'fitted', bounds: older)));
      expect((box.snapshotText, box.bounds, box.rev), ('written elsewhere', newer, 'rev-new'));
      expect((readNode(box.conflicts.single.node!, fallbackId: '') as BoxRecord).snapshotText, 'old');
    });

    test('a codec that throws: as without an answer', () {
      final box = taken(_Framed(() => throw StateError('no')));
      expect((box.snapshotText, box.bounds, box.rev), ('new', older, 'rev-new'));
    });
  });
}

/// The box type of these tests; [fit] is its answer to [mergeFrame].
class _Framed extends BoxCodec<Object?> {
  _Framed([this.fit, this.fits = true]);

  final bool fits;
  final ({Object? data, Bounds bounds})? Function()? fit;
  final List<List<Object?>> calls = [];

  @override
  String get typeId => 'x.none';
  @override
  bool get fitsFrame => fits;
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  Object? create() => null;
  @override
  Object? decode(Object? json, int storedVersion) => (json! as Map)['t'];
  @override
  Object? encode(Object? data) => {'t': data};
  @override
  String snapshotText(Object? data) => '$data';
  @override
  AiExposure aiExposure(Object? data) => AiText('$data');
  @override
  ({Object? data, Bounds bounds})? mergeFrame({
    required Object? base,
    required Bounds baseBounds,
    required Object? mine,
    required Bounds mineBounds,
    required Object? theirs,
    required Bounds theirsBounds,
    required Object? merged,
    required Bounds mergedBounds,
    required bool positionFromLayout,
  }) {
    calls.add([base, baseBounds, mine, mineBounds, theirs, theirsBounds, merged, mergedBounds, positionFromLayout]);
    return fit?.call();
  }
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
