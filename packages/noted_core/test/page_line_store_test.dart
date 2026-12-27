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
}
