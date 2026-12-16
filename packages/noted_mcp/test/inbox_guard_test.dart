// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Invariant 4 for the binder inbox: the MCP server never writes Inbox.md or
// the binder file (the inbox's state lives in the binder file). A source
// guard on top of the behaviour test in steward_inbox_md_test.dart.

void main() {
  final lib = Directory('lib/src');
  final sources = {
    for (final f in lib.listSync().whereType<File>().where((f) => f.path.endsWith('.dart')))
      f.uri.pathSegments.last: f.readAsStringSync(),
  };

  // What may write the inbox or the binder file's member, or name those files.
  const inboxWriters = ['inboxAppend', 'inboxWithout', 'inboxNewFileBytes', 'inboxEntryText', 'withInboxState', 'withoutInboxState'];
  final writeApis = RegExp(
    r'writeAs(Bytes|String)(Sync)?\s*\(|\.open(Sync)?\s*\(|FileMode\.(write|append|writeOnly)|\.rename(Sync)?\s*\(|\.delete(Sync)?\s*\(|\.create(Sync)?\s*\(|\.copy(Sync)?\s*\(|publishExclusive|publishIfUnchanged|\bpublish\s*\(|ClosedWriter|RandomAccessFile',
  );

  test('only inbox_reader.dart names Inbox.md, and it has no write API and no writing function of the core', () {
    expect(sources, contains('inbox_reader.dart'));
    for (final e in sources.entries) {
      final mentionsInbox = e.value.contains('inboxFileName') || e.value.contains("'Inbox.md'");
      if (e.key != 'inbox_reader.dart') {
        expect(mentionsInbox, isFalse, reason: '${e.key} names Inbox.md');
      }
      for (final w in inboxWriters) {
        expect(e.value.contains(w), isFalse, reason: '${e.key} uses $w');
      }
    }
    expect(writeApis.hasMatch(sources['inbox_reader.dart']!), isFalse);
  });

  test('the closed writer never names the binder file, the inbox or the binder file paths', () {
    final w = sources['closed_writer.dart']!;
    for (final name in ['binderFileName', 'binderFilePath', 'inboxFileName', 'Inbox.md', 'inboxState', 'noted-binder']) {
      expect(w.contains(name), isFalse, reason: 'closed_writer.dart names $name');
    }
  });

  test('no file but the closed writer calls a write API on a path built from the binder file or the inbox', () {
    for (final e in sources.entries) {
      if (e.key == 'closed_writer.dart') continue;
      final nearBinder = RegExp(r'(binderFilePath|binderFileName|inboxFileName)[^;]*;[^;]*;?').allMatches(e.value);
      for (final m in nearBinder) {
        expect(writeApis.hasMatch(m.group(0)!), isFalse, reason: '${e.key}: ${m.group(0)}');
      }
    }
  });
}
