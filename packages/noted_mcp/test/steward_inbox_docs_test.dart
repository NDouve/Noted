// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The steward inbox tools' descriptions and docs/mcp.md say the same thing
// about what the server does (codex round 1, R-15).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_mcp/noted_mcp.dart';

void main() {
  final tools = {for (final t in NotedMcpServer.stewardTools) t.name: t.description ?? ''};
  final doc = File('../../docs/mcp.md').readAsStringSync();
  String row(String start) => doc.split(RegExp(r'\r?\n')).firstWhere((l) => l.startsWith(start));

  test('read_inbox: shared by every steward, newest first, paged', () {
    final t = tools['read_inbox']!;
    expect(t, contains('shared by every steward'));
    expect(t, contains('newest first'));
    expect(tools['read_inbox'], contains('at most 100'));
    final r = row('| `read_inbox');
    expect(r, contains('shared by every steward'));
    expect(r, contains('newest first'));
    expect(r, contains('at most 100'));
    expect(r, contains('before'));
    expect(r, isNot(contains('Its own entries and those addressed to it |')));
  });

  test('request_delete without an inbox box: an Inbox.md entry only while Noted runs; closed, refused', () {
    final t = tools['request_delete']!;
    expect(t, contains('while Noted runs'));
    expect(t, contains('with Noted closed and no inbox box it is refused'));
    final r = row('| `add_inbox_entry`');
    expect(r, contains('only while Noted runs'));
    expect(r, contains('with Noted closed and no inbox box it is refused'));
  });
}
