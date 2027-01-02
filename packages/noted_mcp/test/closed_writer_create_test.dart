// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show publishExclusive;
import 'package:noted_mcp/noted_mcp.dart';

import 'support/unreadable_file.dart';

// A steward's new page (invariant 4 (3), 0241): created exclusively in a
// listed folder, never over a file, and only while the hold stands.

void main() {
  late Directory root;
  late Directory pages;
  late ClosedWriter writer;

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_mcp_create');
    pages = Directory('${root.path}/pages')..createSync();
    writer = ClosedWriter(dataDir: root, folders: [pages.path]);
  });
  tearDown(() => root.deleteSync(recursive: true));

  const id = '0123456789abcdef';
  List<int> bytes(String s) => utf8.encode(s);
  List<String> names() => [for (final f in pages.listSync()) f.uri.pathSegments.last]..sort();

  test('creates the page file and nothing else', () async {
    expect(await writer.createPage(pages.path, id, bytes('{"x":1}')), PageCreate.done);
    expect(File('${pages.path}/$id.canvas').readAsStringSync(), '{"x":1}');
    expect(names(), ['$id.canvas']);
  });

  test('a taken name is left untouched', () async {
    File('${pages.path}/$id.canvas').writeAsStringSync('theirs');
    expect(await writer.createPage(pages.path, id, bytes('mine')), PageCreate.taken);
    expect(File('${pages.path}/$id.canvas').readAsStringSync(), 'theirs');
    expect(names(), ['$id.canvas']);
  });

  test('a file that takes the name between the check and the publish is left untouched, and nothing of ours stays', () async {
    final racing = ClosedWriter(
      dataDir: root,
      folders: [pages.path],
      publish: (tmp, target) async {
        // A sync client's file arrives after the name was found free.
        File(target).writeAsStringSync('theirs');
        return publishExclusive(tmp, target);
      },
    );
    expect(await racing.createPage(pages.path, id, bytes('mine')), PageCreate.taken);
    expect(File('${pages.path}/$id.canvas').readAsStringSync(), 'theirs');
    expect(names(), ['$id.canvas'], reason: 'no temporary file is left');
  });

  // A publish that landed and lost its answer: it throws, or finds its own page.
  for (final throws in [true, false]) {
    final how = throws ? 'throws' : 'finds its own page there';
    ClosedWriter lost({void Function()? after}) => ClosedWriter(
      dataDir: root,
      folders: [pages.path],
      publish: (tmp, target) async {
        tmp.copySync(target);
        after?.call();
        return throws ? throw const FileSystemException('lost', null, OSError('', 64)) : false;
      },
    )..sharingRetryDelays = const [Duration(milliseconds: 1)];

    test('a publish that lands and then $how: ${throws ? 'in doubt' : 'done'}, one page', () async {
      expect(await lost().createPage(pages.path, id, bytes('mine')), throws ? PageCreate.unconfirmed : PageCreate.done);
      expect(names(), ['$id.canvas']);
    });

    test('a publish that lands, is replaced and then $how: in doubt, never "taken" or "refused"', () async {
      final target = '${pages.path}/$id.canvas';
      final r = await lost(
        after: () => File('$target.theirs')
          ..writeAsStringSync('mine and theirs')
          ..renameSync(target),
      ).createPage(pages.path, id, bytes('mine'));
      expect(r, PageCreate.unconfirmed);
      expect(File(target).readAsStringSync(), 'mine and theirs');
      expect(names(), ['$id.canvas']);
    });

    test('a publish that lands and then $how, and cannot be read: in doubt', () async {
      final target = File('${pages.path}/$id.canvas');
      var landed = false;
      final r = await IOOverrides.runZoned(
        () => lost(after: () => landed = true).createPage(pages.path, id, bytes('mine')),
        createFile: (path) {
          final real = Zone.root.run(() => File(path));
          return landed && path.endsWith('$id.canvas') ? UnreadableFile(real) : real;
        },
      );
      expect(r, PageCreate.unconfirmed);
      expect(target.readAsStringSync(), 'mine');
      expect(names(), ['$id.canvas']);
    });
  }

  test('a publish that throws and left nothing is refused', () async {
    final broken = ClosedWriter(dataDir: root, folders: [pages.path], publish: (_, _) async => throw const FileSystemException('no'));
    expect(await broken.createPage(pages.path, id, bytes('mine')), PageCreate.refused);
    expect(names(), isEmpty);
  });

  test('an unlisted folder or a bad id is refused', () async {
    final other = Directory('${root.path}/other')..createSync();
    expect(await writer.createPage(other.path, id, bytes('x')), PageCreate.refused);
    expect(other.listSync(), isEmpty);
    expect(await writer.createPage(pages.path, '../evil', bytes('x')), PageCreate.refused);
    expect(names(), isEmpty);
  });

  test('the hold ending before the publish writes nothing', () async {
    expect(await writer.createPage(pages.path, id, bytes('x'), mayCommit: () => false), PageCreate.busy);
    expect(names(), isEmpty);
  });
}
