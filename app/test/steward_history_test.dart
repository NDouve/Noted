// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/steward_history.dart';

// The kept texts of a correction, as files.

const Map<String, Object?> document = {
  'type': 'page',
  'children': [
    {
      'type': 'paragraph',
      'data': {
        'delta': [
          {'insert': 'zinnia \u{1F33C}'},
        ],
      },
    },
  ],
};

void main() {
  late Directory root;
  late Directory folder;
  late DateTime now;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_history');
    folder = Directory('${root.path}/steward-history');
    now = DateTime.utc(2026, 12, 1, 12);
  });
  tearDown(() => root.delete(recursive: true));

  StewardHistoryFiles open({Future<void> Function(String step, File f)? hook}) => StewardHistoryFiles(folder, clock: () => now, hook: hook);

  Future<String?> keep(StewardHistory h, {String page = 'p', String box = 'b', String before = 'aaaaaaaaaaaaaaaa'}) =>
      h.keep(binderId: 'w', pageId: page, boxId: box, beforeRevision: before, afterRevision: 'bbbbbbbbbbbbbbbb', document: document, by: 'Mine');

  List<String> names() => folder.existsSync() ? [for (final f in folder.listSync()) f.uri.pathSegments.last] : const [];

  test('kept whole, listed the latest first, and read after a restart', () async {
    final h = open();
    expect(await h.listFor('p', 'b'), isEmpty);
    expect(names(), isEmpty);
    final first = await keep(h);
    now = now.add(const Duration(minutes: 1));
    final second = await keep(h);
    await keep(h, box: 'other');
    for (final store in [h, open()]) {
      final list = await store.listFor('p', 'b');
      expect([for (final e in list) e.id], [second, first]);
      expect(list.first.by, 'Mine');
      expect(list.first.at, now);
      expect(await store.read(first!), document);
    }
    final j = jsonDecode(File('${folder.path}/$first.json').readAsStringSync()) as Map;
    expect(j['format'], 1);
    expect(names(), everyElement(matches(RegExp(r'^[0-9a-f]{16}\.json$'))));
  });

  for (final (name, step, spoil) in <(String, String, void Function(File f))>[
    ('the write fails', 'written', (f) => throw const FileSystemException('full')),
    ('cut short', 'written', (f) => f.writeAsBytesSync(f.readAsBytesSync().sublist(0, 30))),
    ('the temporary file is gone', 'written', (f) => f.deleteSync()),
    ('the record is cut short', 'published', (f) => f.writeAsBytesSync(f.readAsBytesSync().sublist(0, 30))),
    ('reads back gone', 'published', (f) => f.deleteSync()),
  ]) {
    test('not kept: $name', () async {
      final h = open(
        hook: (s, f) async {
          if (s == step) spoil(f);
        },
      );
      expect(await keep(h), isNull);
      expect(await h.listFor('p', 'b'), isEmpty);
      expect(names(), isEmpty);
      expect(await open().listFor('p', 'b'), isEmpty);
    });
  }

  for (final (name, step, fails) in [
    ('the temporary file', 'written', false),
    ('the record', 'published', false),
    ('the temporary file, and the step fails', 'written', true),
    ('the record, and the step fails', 'published', true),
  ]) {
    test('another program put its own bytes in place of $name: not kept, and they stay (R-17)', () async {
      File? theirs;
      final h = open(
        hook: (s, f) async {
          if (s != step) return;
          (theirs = f).writeAsStringSync('theirs');
          if (fails) throw const FileSystemException('full');
        },
      );
      expect(await keep(h), isNull);
      expect(theirs!.existsSync() ? theirs!.readAsStringSync() : null, 'theirs');
      expect(await h.listFor('p', 'b'), isEmpty);
    });
  }

  test('not kept: the folder cannot be made', () async {
    File(folder.path).writeAsStringSync('in the way');
    expect(await keep(open()), isNull);
  });

  test('a failure logs no text', () async {
    final printed = <String>[];
    final print = debugPrint;
    debugPrint = (m, {wrapWidth}) => printed.add(m ?? '');
    addTearDown(() => debugPrint = print);
    await keep(open(hook: (_, f) async => throw FormatException('zinnia', f.readAsStringSync())));
    expect(printed, isNotEmpty);
    expect(printed.join(), isNot(contains('zinnia')));
  });

  test('30 days: not shown from then on, and deleted by expire', () async {
    final h = open();
    final id = await keep(h);
    now = now.add(stewardHistoryKept - const Duration(seconds: 1));
    await h.expire();
    expect(await h.listFor('p', 'b'), hasLength(1));
    now = now.add(const Duration(seconds: 1));
    expect(await h.listFor('p', 'b'), isEmpty);
    expect(await h.read(id!), isNull);
    expect(names(), hasLength(1));
    await open().expire();
    expect(names(), isEmpty);
  });

  test('a damaged record and one of a newer format are left alone and not shown', () async {
    final h = open();
    final good = await keep(h);
    final body = jsonDecode(File('${folder.path}/$good.json').readAsStringSync()) as Map<String, Object?>;
    final others = {
      '00000000000000a1.json': '{"format":1,"pageId":"p"',
      '00000000000000a2.json': jsonEncode({...body, 'format': 2}),
      '00000000000000a3.json': jsonEncode({...body, 'document': 'x'}),
      '00000000000000a4.json': jsonEncode({...body, 'at': 7}),
      'notes.txt': 'mine',
    };
    others.forEach((n, t) => File('${folder.path}/$n').writeAsStringSync(t));
    final again = open();
    expect([for (final e in await again.listFor('p', 'b')) e.id], [good]);
    for (final n in others.keys) {
      expect(await again.read(n.split('.').first), isNull);
    }
    await again.forget('p', 'b');
    now = now.add(const Duration(days: 365));
    await again.expire();
    expect(names()..sort(), others.keys.toList()..sort());
    others.forEach((n, t) => expect(File('${folder.path}/$n').readAsStringSync(), t));
  });

  test('a record whose file changed since it was read is not deleted', () async {
    final h = open();
    final id = await keep(h);
    File('${folder.path}/$id.json').writeAsStringSync('{"format":2}');
    await h.forget('p', 'b');
    expect(names(), ['$id.json']);
    expect(await h.listFor('p', 'b'), isEmpty);
  });

  test('forget: one record, or all of that box and no other', () async {
    final h = open();
    final one = await keep(h);
    final two = await keep(h);
    final page = await keep(h, page: 'q');
    final box = await keep(h, box: 'c');
    await h.forget('p', 'c', id: one);
    expect(names(), hasLength(4));
    await h.forget('p', 'b', id: one);
    expect([for (final e in await h.listFor('p', 'b')) e.id], [two]);
    await h.forget('p', 'b');
    expect(names()..sort(), ['$page.json', '$box.json']..sort());
  });

  test('a temporary file a stop left is dropped at the next start', () async {
    folder.createSync();
    File('${folder.path}/00000000000000a1.json.tmp').writeAsStringSync('zinnia');
    expect(await open().listFor('p', 'b'), isEmpty);
    expect(names(), isEmpty);
  });
}
