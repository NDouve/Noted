// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A closed write that fails between moving the page aside and publishing: the
// page is back under its name, or the answer doesn't say that nothing changed.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart'
    show publishExclusive, windowsPath;
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show codeOf, idWriter, token, writeStore;
import 'fixture.dart';

/// A file whose first read fails, as one another program holds.
class _HeldOnce implements File {
  _HeldOnce(this._file);

  final File _file;
  static bool failed = false;

  @override
  String get path => _file.path;

  // Asked for on Windows, by the move that puts the page back.
  @override
  File get absolute => _file.absolute;

  @override
  Future<Uint8List> readAsBytes() {
    if (failed) return _file.readAsBytes();
    failed = true;
    return Future.error(
      FileSystemException('held', path, const OSError('', 32)),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName}');
}

// Runs [body] with the first read of an aside failing.
Future<T> _asideHeld<T>(Future<T> Function() body) {
  _HeldOnce.failed = false;
  return IOOverrides.runZoned(
    body,
    createFile: (path) {
      final file = Zone.root.run(() => File(path));
      return path.contains('-NOTED-MCP-') && path.endsWith('.canvas')
          ? _HeldOnce(file)
          : file;
    },
  );
}

void main() {
  late Directory root, data, folder;
  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_aside');
    data = writeFixture(root);
    folder = Directory('${root.path}/p')..createSync();
  });
  tearDown(() => root.deleteSync(recursive: true));

  final old = utf8.encode('old'), fresh = utf8.encode('new');
  Map<String, String> files() => {
    for (final f in folder.listSync().whereType<File>())
      f.uri.pathSegments.last: f.readAsStringSync(),
  };

  // The page's own publishes go to [page]; the temporary names always work.
  ClosedWriter writerWith(
    Future<bool> Function(File tmp, String target) page,
  ) => ClosedWriter(
    dataDir: data,
    folders: [folder.path],
    publish: (tmp, target) => target.endsWith('.tmp')
        ? publishExclusive(tmp, target)
        : page(tmp, target),
  );

  test('the held aside has a Windows path, so the page can be put back there', () async {
    final aside = '${folder.path}/x-NOTED-MCP-1.canvas';
    expect(await _asideHeld(() async => windowsPath(aside)), endsWith('x-NOTED-MCP-1.canvas'));
  });

  for (final entry in ['e1', null]) {
    test(
      'write_box, the aside can\'t be read (entry_id $entry): nothing was changed, and the page is where it was',
      () async {
        writeStore(
          data,
          [
            codeOf(
              idWriter,
              AiCodeTarget.box('aiA', page: Ids.aiOpen),
              role: 'writer',
            ),
          ],
          {
            'aiA': {'closedWrites': true, 'writerPermission': 'append'},
          },
        );
        final page = File('${data.path}/pages/${Ids.aiOpen}.canvas');
        final before = page.readAsStringSync();
        List<String> own() => [
          for (final f in page.parent.listSync())
            if (f.path.contains(Ids.aiOpen)) f.uri.pathSegments.last,
        ];
        Future<ClosedWriteResult> append() =>
            ClosedAccess(data, app: 'T').write(
              token: token(idWriter),
              boxId: 'aiA',
              mode: AiLinkMode.append,
              content: 'wombat entry',
              entryId: entry,
            );

        final r = await _asideHeld(append);

        expect(_HeldOnce.failed, isTrue, reason: 'the aside was read');
        expect((r.response! as AiLinkError).code, AiLinkCode.saveFailed);
        expect(own(), ['${Ids.aiOpen}.canvas']);
        expect(page.readAsStringSync(), before);

        expect((await append()).response, isNot(isA<AiLinkError>()));
        final box = readPage(page.readAsStringSync()).node('aiA')! as BoxRecord;
        expect('wombat entry'.allMatches(box.snapshotText), hasLength(1));
      },
    );
  }

  test('the aside can\'t be read and nothing can be put back: the answer leaves it open, the bytes stay', () async {
    final page = File('${folder.path}/x.canvas')..writeAsStringSync('old');
    final w = writerWith((_, _) => throw const FileSystemException('no'));
    expect(
      await _asideHeld(
        () => w.replacePage(page.path, expected: old, text: fresh),
      ),
      PageReplace.unconfirmed,
    );
    expect(files().values, [
      'old',
    ], reason: 'only the aside, no temporary file');
  });

  test(
    'the aside can\'t be read and another file came meanwhile: busy, both stay',
    () async {
      final page = File('${folder.path}/x.canvas')..writeAsStringSync('old');
      final w = writerWith((tmp, target) {
        File(target).writeAsStringSync('from sync');
        return publishExclusive(tmp, target);
      });
      expect(
        await _asideHeld(
          () => w.replacePage(page.path, expected: old, text: fresh),
        ),
        PageReplace.busy,
      );
      expect(files().values, unorderedEquals(['old', 'from sync']));
      expect(page.readAsStringSync(), 'from sync');
    },
  );

  test(
    'neither the publish nor the put back works: the answer leaves it open',
    () async {
      final page = File('${folder.path}/x.canvas')..writeAsStringSync('old');
      final w = writerWith((_, _) => throw const FileSystemException('no'));
      expect(
        await w.replacePage(page.path, expected: old, text: fresh),
        PageReplace.unconfirmed,
      );
      expect(files().values, ['old']);
    },
  );

  test('the page changed right before the move and can\'t be put back: the answer leaves it open', () async {
    final page = File('${folder.path}/x.canvas')..writeAsStringSync('old');
    final w = writerWith((_, _) => throw const FileSystemException('no'))
      ..beforeAside = () async => page.writeAsStringSync('from sync');
    expect(
      await w.replacePage(page.path, expected: old, text: fresh),
      PageReplace.unconfirmed,
    );
    expect(files().values, ['from sync']);
  });

  group('the page is held while it is put back (Windows)', () {
    late File page;
    late int tries;
    setUp(() {
      page = File('${folder.path}/x.canvas')..writeAsStringSync('old');
      tries = 0;
    });

    // The write fails after the move aside, so the page is put back:
    // [onTry] is asked at each try of that.
    Future<PageReplace> replace(void Function(int attempt) onTry) {
      final w = writerWith((tmp, target) {
        onTry(++tries);
        return publishExclusive(tmp, target);
      });
      w.beforePublish = () async => throw StateError('failed');
      w.sharingRetryDelays = List.filled(4, Duration.zero);
      w.sharingAsWindows = true;
      return w.replacePage(page.path, expected: old, text: fresh);
    }

    Never held(int code) =>
        throw FileSystemException('held', page.path, OSError('', code));

    for (final code in [5, 32, 33]) {
      test('errno $code that ends: the page is back, nothing was changed', () async {
        final r = await replace((n) => n < 5 ? held(code) : null);
        expect(files(), {'x.canvas': 'old'});
        expect(r, PageReplace.refused);
        expect(tries, 5);
      });

      test('errno $code that doesn\'t end: five tries, the answer leaves it open, the bytes stay', () async {
        final r = await replace((_) => held(code));
        expect(tries, 5);
        expect(r, PageReplace.unconfirmed);
        expect(files().keys.single, contains('-NOTED-MCP-'));
        expect(files().values, ['old']);
      });
    }

    test('a page that appears between two tries stays, and so does the aside: busy', () async {
      final r = await replace((n) {
        if (n == 1) held(32);
        if (n == 2) page.writeAsStringSync('from sync');
      });
      expect(tries, 2);
      expect(r, PageReplace.busy);
      expect(page.readAsStringSync(), 'from sync');
      expect(files().values, unorderedEquals(['old', 'from sync']));
    });

    // A regression guard (it passes without the change).
    test('another error is not tried again', () async {
      expect(await replace((_) => held(112)), PageReplace.unconfirmed);
      expect(tries, 1);
    });
  });
}
