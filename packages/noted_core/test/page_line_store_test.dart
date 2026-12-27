// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What PageLine keeps, for how long, and its JSON.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/line_support.dart';

void main() {
  final day = const Duration(days: 1).inMilliseconds;
  late Device a;
  setUp(() {
    a = Device(pageOf([para(['0'], rev: 'r0', at: 0)]));
    a.save();
  });

  List<Map<String, Object?>> past(PageLine line, [String id = 'b']) =>
      (((line.toJson()!['boxes']! as Map)[id]! as Map)['past']! as List).cast<Map<String, Object?>>();
  int withBytes(PageLine line) => past(line).where((x) => x.containsKey('node')).length;

  // The line as it is after its JSON was written and read.
  PageLine stored(PageLine line) => PageLine.tryRead(jsonDecode(jsonEncode(line.toJson())))!;

  test('a version goes 30 days after it was replaced, a page 30 days after its last save', () {
    a.saved('1'); // replaces 0 at a.clock
    final first = a.clock;
    a.clock = 20 * day;
    a.saved('2');
    a.line.prune(first + 30 * day);
    expect(past(a.line), hasLength(2));
    a.line.prune(first + 30 * day + 1);
    expect([for (final x in past(a.line)) x['rev']], ['A0']);
    expect(a.line.expired(a.clock + 30 * day), isFalse);
    expect(a.line.expired(a.clock + 30 * day + 1), isTrue);
  });

  test('at most ${PageLine.bytesLimit} versions of a box with their bytes', () {
    for (var i = 0; i < 12; i++) {
      a.saved('$i');
    }
    expect(past(a.line), hasLength(12));
    expect(withBytes(a.line), PageLine.bytesLimit);
    expect([for (final x in past(a.line).take(4)) x['node']], everyElement(isNull));
  });

  test('at most 1 MB of earlier versions a page, the oldest go first', () {
    final big = 'é' * (PageLine.pageBytesLimit ~/ 10);
    a.page = a.page.insertNode(para(['small'], id: 'c', rev: 'c0'));
    a
      ..save()
      ..saved('later', id: 'c');
    for (var i = 0; i < 3; i++) {
      a.saved('$big$i'); // 1, 2 and 3 times 0.4 MB with the snapshot
    }
    a.saved('x');
    expect(past(a.line, 'c').single, isNot(contains('node')), reason: 'the oldest');
    final kept = [for (final x in past(a.line)) x['node'] != null];
    expect(kept, [false, false, false, false], reason: 'the last alone is over it');
    a.saved('y');
    a.put(edited(a.box(), ['short'], rev: 's1'));
    a.save();
    a.saved('z');
    expect(withBytes(a.line), 1);
  });

  test('at most ${PageLine.seenLimit} nodes and headers are remembered', () {
    a.page = NotedPage.fromParts(a.page.top, a.page.meta, [
      ...a.page.nodes,
      for (var i = 0; i < PageLine.seenLimit; i++) para(['$i'], id: 'n$i', rev: 'n$i'),
    ]);
    a.save();
    expect(a.line.toJson()!['seen'], hasLength(PageLine.seenLimit));
  });

  test('to and from JSON: it does the same after a restart', () {
    final v1 = a.saved('1');
    a
      ..saved('2')
      ..page = a.page.insertNode(para(['gone'], id: 'c', rev: 'c0'))
      ..save()
      ..page = a.page.removeNode('c')
      ..save();
    final again = stored(a.line);
    expect(jsonEncode(again.toJson()), jsonEncode(a.line.toJson()));
    expect(writePage(again.newest!), writePage(a.file));
    expect(again.savedAt, a.clock);
    for (final line in [a.line, again]) {
      expect(texts(line.repair(v1, a.codecs, fileTime: 9)!.page), [
        ['0', '1', '2'],
        ['0', '1'],
      ]);
    }
  });

  test('nothing saved here: no JSON and no repair', () {
    final line = PageLine();
    expect(line.toJson(), isNull);
    expect(line.newest, isNull);
    expect(line.repair(a.file, a.codecs, fileTime: 9), isNull);
  });

  test('damaged, or of another format: null, never an error', () {
    a.saved('1');
    final good = jsonEncode(a.line.toJson());
    expect(PageLine.tryRead(jsonDecode(good)), isNotNull, reason: 'control');
    for (final x in [null, 3, 'x', <Object?>[], <String, Object?>{}]) {
      expect(PageLine.tryRead(x), isNull);
    }
    Object? changed(void Function(Map<String, Object?> o) f) {
      final o = jsonDecode(good) as Map<String, Object?>;
      f(o);
      return o;
    }

    Map<String, Object?> firstPast(Map<String, Object?> o) =>
        (((o['boxes']! as Map)['b']! as Map)['past']! as List).first as Map<String, Object?>;
    for (final (what, o) in [
      ('newer', changed((o) => o['format'] = PageLine.format + 1)),
      ('no format', changed((o) => o.remove('format'))),
      ('page cut', changed((o) => o['page'] = (o['page']! as String).substring(0, 40))),
      ('page of a newer version than the line', changed((o) => o['page'] = (o['page']! as String).replaceAll('"A0"', '"A9"'))),
      ('a version that is not the one it says', changed((o) => firstPast(o)['hash'] = 'f' * 32)),
      ('bytes of another version', changed((o) => firstPast(o)['node'] = a.box().toRaw().text)),
      ('time as text', changed((o) => firstPast(o)['replaced'] = 'x')),
      ('boxes a list', changed((o) => o['boxes'] = <Object?>[])),
      ('seen of numbers', changed((o) => o['seen'] = [1])),
    ]) {
      expect(PageLine.tryRead(o), isNull, reason: what);
    }
    for (final k in ['savedAt', 'page', 'boxes', 'seen']) {
      expect(PageLine.tryRead(changed((o) => o.remove(k))), isNull, reason: k);
    }
  });

  test('changing nothing when it is only asked', () {
    final v1 = a.saved('1');
    a.saved('2');
    final before = jsonEncode(a.line.toJson());
    a.line
      ..merge(a.file, a.page, v1, a.codecs, theirsTime: 9)
      ..repair(v1, a.codecs, fileTime: 9);
    expect(jsonEncode(a.line.toJson()), before);
  });

  group('set aside', () {
    List<String?> aside(PageLine line) => [for (final x in line.setAside) x.node.rev];

    // A page whose box records [other], saved here; then the file without it.
    BoxRecord dropRecord(BoxRecord other) {
      final bare = reread(a.file.replaceNode(boxOf(a.file).withoutConflicts()));
      a.put(a.box().withConflict(BoxConflict.other(node: other.toRaw(), at: 5)));
      a.save();
      a.clock += minute;
      a.take(bare);
      expect(a.box().isConflicted, isFalse, reason: 'control');
      return other;
    }

    test('a recorded version that goes with an arriving file, byte for byte', () {
      final other = dropRecord(
        para(['x'], rev: 'x', at: 7).withLayoutRestored(RawJson.parse('{ "col": 0,  "odd":[1] }'), rev: 'x', baseRev: null),
      );
      final x = a.line.setAside.single;
      expect((x.boxId, x.rev, x.editedAt, x.device, x.replacedAt), ('b', 'x', 7, null, a.clock));
      expect(x.node.toRaw(), other.toRaw());
      expect(past(a.line), isEmpty, reason: 'it tells nothing of the order');
      expect(() => a.line.setAside.clear(), throwsUnsupportedError);
      expect(stored(a.line).setAside.single.node.toRaw(), other.toRaw());
      expect(jsonEncode(stored(a.line).toJson()), jsonEncode(a.line.toJson()));
    });

    test('a recorded version without a revision, or sealed', () {
      dropRecord(para(['x'], rev: 'x').withLayoutRestored(null, rev: null, baseRev: null));
      dropRecord(para(['y'], rev: 'y').withSeal(BoxSeal(rev: 'y', at: 1, by: 'user')));
      expect([for (final x in stored(a.line).setAside) linesOf(x.node)], [
        ['x'],
        ['y'],
      ]);
    });

    test('beside a version from elsewhere: the one it replaced, those before it stay in the line', () {
      a.saved('1');
      a.saved('2');
      a.clock += minute;
      // From elsewhere, and not the later one.
      a.take(reread(a.file.replaceNode(para(['u'], rev: 'u', at: a.box().editedAt! - 1))));
      expect(linesOf(a.box()), ['u'], reason: 'control');
      expect([for (final x in past(a.line)) (x as Map)['rev']], ['r0', 'A0']);
      expect(aside(a.line), ['A1']);
      expect([for (final x in a.line.setAside) x.replacedAt], [a.clock]);
    });

    test('a version with others recorded in it: each apart', () {
      a.put(a.box().withConflict(BoxConflict.other(node: para(['x'], rev: 'x', at: 7).toRaw(), at: 5)));
      a.save();
      a.take(reread(a.file.replaceNode(para(['u'], rev: 'u', at: -1))));
      expect(linesOf(a.box()), ['u'], reason: 'control');
      expect(aside(a.line), unorderedEquals(['r0', 'x']));
      expect([for (final x in a.line.setAside) x.node.isConflicted], [false, false]);
    });

    test('a file with a version set aside is no old file: a box it lacks is deleted', () {
      final v1 = a.saved('1');
      a.take(reread(a.file.replaceNode(para(['u'], rev: 'u', at: -1))));
      a.page = a.page.insertNode(para(['c'], id: 'c', rev: 'c0'));
      a.save();
      expect(aside(a.line), contains('A0'), reason: 'control');
      expect(a.line.merge(a.file, a.page, v1, a.codecs, theirsTime: 9).page.node('c'), isNull);
    });

    test('leaves the list for the page, a record or the line; never there twice', () {
      final x = dropRecord(para(['x'], rev: 'x', at: 7));
      a.put(a.box().withConflict(BoxConflict.other(node: x.toRaw(), at: 5)));
      a.save();
      expect(aside(a.line), isEmpty, reason: 'recorded again');
      dropRecord(x);
      dropRecord(x);
      expect(aside(a.line), ['x']);
      a.put(x);
      a.save();
      expect(aside(a.line), isEmpty, reason: 'on the page');
      a.saved('later');
      expect([for (final p in past(a.line)) p['rev']], contains('x'));
      expect(aside(a.line), isEmpty, reason: 'in the line');
    });

    group('passing', () {
      NotedPage fileWith(BoxRecord b) => reread(a.file.replaceNode(b));

      test('what a file brings that is known nowhere, once, and no merge changes', () {
        final v1 = a.saved('1');
        a.saved('2');
        final file = fileWith(
          para(['t'], rev: 't', at: 7).withConflict(BoxConflict.other(node: para(['x'], rev: 'x').toRaw(), at: 5)),
        );
        final repair = writePage(a.line.repair(file, a.codecs, fileTime: 9)!.page);
        a.clock += minute;
        expect(a.line.passing(file, at: a.clock), isFalse);
        expect(aside(stored(a.line)), ['t', 'x']);
        expect([for (final x in a.line.setAside) x.replacedAt], everyElement(a.clock));
        expect(a.line.passing(file, at: a.clock + 1), isNull, reason: 'known by now');
        expect(a.line.passing(v1, at: a.clock), isNull, reason: 'a file of before');
        expect(a.line.passing(a.file, at: a.clock), isNull);
        expect(writePage(a.line.repair(file, a.codecs, fileTime: 9)!.page), repair);
      });

      test('a new box stays through a save, and goes from the list once it is taken', () {
        a.saved('1');
        final file = reread(a.file.insertNode(para(['n'], id: 'n', rev: 'n')));
        expect(a.line.passing(file, at: a.clock), isFalse);
        a.saved('2');
        expect(aside(stored(a.line)), ['n']);
        a.take(reread(a.file.insertNode(para(['n'], id: 'n', rev: 'n'))));
        expect(aside(a.line), isEmpty);
      });

      test('a box deleted here: nothing of it', () {
        a.page = a.page.insertNode(para(['c'], id: 'c', rev: 'c0'));
        a.save();
        a.page = a.page.removeNode('c');
        a.save();
        expect(a.line.passing(reread(a.file.insertNode(para(['other'], id: 'c', rev: 'c1'))), at: a.clock), isNull);
      });

      test('nothing saved here: nothing', () {
        expect(PageLine().passing(a.file, at: 1), isNull);
      });
    });

    test('30 days, and as many of a box as the line has, counted apart', () {
      for (var i = 0; i < 12; i++) {
        a.saved('$i');
      }
      for (var i = 0; i < 12; i++) {
        dropRecord(para(['x$i'], rev: 'x$i'));
      }
      expect(withBytes(a.line), PageLine.bytesLimit);
      expect(aside(a.line), [for (var i = 4; i < 12; i++) 'x$i']);
      final first = a.line.setAside.first.replacedAt;
      a.line.prune(first + 30 * day);
      expect(aside(a.line).first, 'x4');
      a.line.prune(first + 30 * day + 1);
      expect(aside(a.line).first, 'x5');
    });

    test('1 MB with the line: the ones set aside go first, the oldest of them before', () {
      final big = 'x' * (PageLine.pageBytesLimit ~/ 7); // each version has it twice
      a.saved(big);
      a.put(edited(a.box(), ['short'], rev: 's1'));
      a.save();
      expect(withBytes(a.line), 2, reason: 'control');
      for (var i = 0; i < 3; i++) {
        dropRecord(para([big, '$i'], rev: 'x$i'));
      }
      expect(aside(a.line), ['x1', 'x2']);
      for (final c in ['1', '2', '3']) {
        a.put(edited(a.box(), [big, c], rev: 'b$c'));
        a.save();
      }
      a.saved('end');
      expect(aside(a.line), isEmpty);
      expect([
        for (final x in past(a.line))
          if (x.containsKey('node')) x['rev'],
      ], ['s1', 'b1', 'b2', 'b3'], reason: 'then the oldest of the line');
    });

    test('deleted, sealed or encrypted: gone at once, and told', () {
      final cipher = para(['cipher'], type: 'noted.encrypted', rev: 'k0');
      for (final (name, change) in [
        ('deleted', () => a.page = a.page.removeNode('b')),
        ('sealed', () => a.put(a.box().withSeal(BoxSeal(rev: a.box().rev, at: 1, by: 'user')))),
        ('encrypted', () => a.put(cipher.withLayoutRestored(null, rev: 'k1', baseRev: a.box().rev))),
      ]) {
        a = Device(pageOf([para(['0'], rev: 'r0', at: 0)]))..save();
        dropRecord(para(['secret'], rev: 'x'));
        expect(aside(a.line), ['x'], reason: 'control');
        change();
        a.save();
        expect(a.forgot, isTrue, reason: name);
        expect(a.line.setAside, isEmpty, reason: name);
        expect('${a.line.toJson()}', isNot(contains('secret')), reason: name);
        a.save();
        expect(a.forgot, isFalse, reason: '$name: once');
      }
      // What a sealed box still records is on its page.
      a = Device(pageOf([para(['0'], rev: 'r0').withSeal(BoxSeal(rev: 'r0', at: 1, by: 'user'))]))..save();
      a.put(a.box().withConflict(BoxConflict.other(node: para(['x'], rev: 'x').toRaw(), at: 5)));
      for (var i = 0; i < 2; i++) {
        a.save();
        expect(a.forgot, isFalse);
      }
    });

    test('encrypted elsewhere, not made from ours: no plain text is set aside, and it is told', () {
      a.saved('secret');
      a.take(reread(a.file.replaceNode(para(['cipher'], type: 'noted.encrypted', rev: 'k', at: a.box().editedAt! - 1))));
      expect(linesOf(a.box()), ['cipher'], reason: 'control');
      expect(a.forgot, isTrue);
      expect('${a.line.toJson()}', isNot(contains('secret')));
    });

    test('an encrypted version is set aside as stored', () {
      a = Device(pageOf([para(['c0'], type: 'noted.encrypted', rev: 'r0', at: 0)]))..save();
      final other = dropRecord(para(['c1'], type: 'noted.encrypted', rev: 'x'));
      expect(a.line.setAside.single.node.toRaw(), other.toRaw());
    });

    test('a store without the list reads; a damaged list does not', () {
      dropRecord(para(['x'], rev: 'x'));
      final good = jsonEncode(a.line.toJson());
      Object? changed(void Function(Map<String, Object?> o) f) {
        final o = jsonDecode(good) as Map<String, Object?>;
        f(o);
        return o;
      }

      Map<String, Object?> first(Map<String, Object?> o) =>
          ((o['aside']! as Map)['b']! as List).first as Map<String, Object?>;
      expect(PageLine.tryRead(changed((o) => o.remove('aside')))!.setAside, isEmpty);
      for (final f in <void Function(Map<String, Object?>)>[
        (o) => o['aside'] = <Object?>[],
        (o) => first(o)['hash'] = 'f' * 32,
        (o) => first(o)['rev'] = 'y',
        (o) => first(o).remove('node'),
        (o) => first(o)['replaced'] = 'x',
        (o) => ((o['aside']! as Map)['b']! as List).add(first(o)),
      ]) {
        expect(PageLine.tryRead(changed(f)), isNull);
      }
    });
  });
}
