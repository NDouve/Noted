// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_mcp/noted_mcp.dart';

// A steward's new page (invariant 4 (3), 0239): created exclusively in a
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
