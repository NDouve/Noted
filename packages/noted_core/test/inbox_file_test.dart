// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

List<int> b(String s) => utf8.encode(s);

String file(String body) => '$inboxHeaderLine\n\n$body';

void main() {
  group('identification', () {
    test('a header makes the file the inbox; a tolerant prefix and a higher version are read-only', () {
      final f = InboxFile.parse(b(file('## 2026-12-15T10:00:00Z · A\n\nhi\n')));
      expect(f.problem, isNull);
      expect(f.hasHeader, isTrue);
      expect(f.entries, hasLength(1));
      expect(f.newerVersion, isFalse);
      final newer = InboxFile.parse(b('<!-- noted-inbox 2: later -->\n\n## 2026-12-15 · A\n\nhi\n'));
      expect(newer.newerVersion, isTrue);
      expect(newer.entries, hasLength(1));
    });

    test('a headerless file is not the inbox unless adopted', () {
      final bytes = b('## 2026-12-15T10:00:00Z · A\n\nhi\n');
      final f = InboxFile.parse(bytes);
      expect(f.problem, InboxFileProblem.notIdentified);
      expect(f.entries, isEmpty);
      final adopted = InboxFile.parse(bytes, adopted: true);
      expect(adopted.problem, isNull);
      expect(adopted.entries, hasLength(1));
    });

    test('name kinds: Inbox.md, copy shapes, everything else', () {
      expect(inboxNameKind('Inbox.md'), InboxNameKind.inbox);
      for (final n in ['Inbox (1).md', 'Inbox-LAPTOP.md', 'Inbox-conflict-ab12cd34.md', 'Inbox-recovered-ab12cd34.md', 'Inbox-2025.md', 'Inbox 2.md']) {
        expect(inboxNameKind(n), InboxNameKind.copyShaped, reason: n);
      }
      for (final n in ['inbox.md', 'Notes.md', 'Inbox.txt', 'Inbox.md.tmp', 'Inboxes.md', 'Inbox.canvas']) {
        expect(inboxNameKind(n), InboxNameKind.other, reason: n);
      }
    });
  });

  group('entries', () {
    test('headings: date, date-time, zones, separators; others are body text', () {
      final f = InboxFile.parse(
        b(
          file(
            '## 2026-12-15\n\na\n\n'
            '## 2026-12-15T10:00:00+02:00 - B\n\nb\n\n'
            '## 2026-12-15 10:00 | C\n\nc\n\n'
            '## 2026-12-15T10:00:00Z · D · more\n\nd\n\n'
            '## 2026-02-31 · bad date\n## Notes\n## 2026-12-15x\n',
          ),
        ),
      );
      expect(f.entries.map((e) => e.writer), [null, 'B', 'C', 'D · more']);
      expect(f.entries[1].time, DateTime.utc(2026, 12, 15, 8));
      expect(f.entries[0].time, DateTime.utc(2026, 12, 15));
      // The last three lines are text of the last entry.
      expect(f.entries.last.body, contains('## 2026-02-31 · bad date'));
    });

    test('text before the first entry is one pseudo-entry', () {
      final f = InboxFile.parse(b('$inboxHeaderLine\n\nsomething\n\n## 2026-12-15T10:00:00Z · A\n\nhi\n'));
      expect(f.entries, hasLength(2));
      expect(f.entries.first.pseudo, isTrue);
      expect(f.entries.first.heading, inboxNoHeadingTitle);
      expect(f.entries.first.removable, isFalse);
      expect(f.entries.first.body.trim(), 'something');
      final none = InboxFile.parse(b('$inboxHeaderLine\n\n   \n\n## 2026-12-15T10:00:00Z · A\n\nhi\n'));
      expect(none.entries.single.pseudo, isFalse);
    });

    test('hash ignores line endings and trailing whitespace; identical entries count', () {
      final lf = InboxFile.parse(b(file('## 2026-12-15T10:00:00Z · A\n\nhi\n')));
      final crlf = InboxFile.parse(b('$inboxHeaderLine\r\n\r\n## 2026-12-15T10:00:00Z · A\r\n\r\nhi  \r\n\r\n'));
      final cr = InboxFile.parse(b('$inboxHeaderLine\r\r## 2026-12-15T10:00:00Z · A\r\rhi\r'));
      expect(crlf.entries.single.hash, lf.entries.single.hash);
      expect(cr.entries.single.hash, lf.entries.single.hash);
      expect(lf.entries.single.hash, matches(RegExp(r'^[0-9a-f]{32}$')));
      final twice = InboxFile.parse(b(file('## 2026-12-15T10:00:00Z · A\n\nhi\n\n## 2026-12-15T10:00:00Z · A\n\nhi\n\n## 2026-12-15T10:00:00Z · A\n\nedited\n')));
      expect(twice.entries, hasLength(3));
      expect(twice.counts[lf.entries.single.hash], 2);
      expect(twice.counts.length, 2);
    });

    test('a BOM is stripped for parsing and kept in the byte ranges', () {
      final bytes = [0xEF, 0xBB, 0xBF, ...b(file('## 2026-12-15T10:00:00Z · A\n\nhi\n'))];
      final f = InboxFile.parse(bytes);
      expect(f.hasHeader, isTrue);
      expect(f.entries, hasLength(1));
      expect(utf8.decode(bytes.sublist(f.entries.single.start, f.entries.single.end)), startsWith('## 2026'));
    });

    test('oversized, NUL and invalid UTF-8 entries are plain, never dropped', () {
      final big = 'x' * (inboxEntryMaxBytes + 1);
      final f = InboxFile.parse([
        ...b(file('## 2026-12-15T10:00:00Z · big\n\n$big\n\n')),
        ...b('## 2026-12-15T11:00:00Z · nul\n\na'),
        0,
        ...b('b\n\n## 2026-12-15T12:00:00Z · bad\n\n'),
        0xFF,
        0xFE,
        ...b('\n\n## 2026-12-15T13:00:00Z · ok\n\nfine\n'),
      ]);
      expect(f.problem, isNull);
      expect(f.entries.map((e) => e.plain), [true, true, true, false]);
      expect(f.entries[1].body, isNot(contains('\u0000')));
      expect(f.entries[2].validUtf8, isFalse);
      expect(f.entries[2].removable, isFalse);
      expect(f.entries[3].removable, isTrue);
    });

    test('bytes outside entries that are not UTF-8: no entries, the reader says so', () {
      final f = InboxFile.parse([...b('$inboxHeaderLine\n\njunk '), 0xFF, ...b('\n\n## 2026-12-15T10:00:00Z · A\n\nhi\n')]);
      expect(f.problem, InboxFileProblem.notUtf8);
      expect(f.problemText, "Inbox.md isn't UTF-8");
      expect(f.entries, isEmpty);
    });

    test('an invalid byte inside the header is not UTF-8 outside entries, whatever follows', () {
      final f = InboxFile.parse([...b('<!-- noted-inbox 1: x'), 0xFF, ...b(' -->\n\n## 2026-12-15T10:00:00Z · A\n\nhi\n')]);
      expect(f.problem, InboxFileProblem.notUtf8);
      expect(f.entries, isEmpty);
    });

    test('over 16 MB is not parsed', () {
      final f = InboxFile.parse(Uint8List(inboxFileMaxBytes + 1));
      expect(f.problem, InboxFileProblem.tooLarge);
      expect(f.problemText, 'Inbox.md is too large to show (17 MB)');
    });

    test('a file with only a header, or empty text, has no entries', () {
      expect(InboxFile.parse(b('$inboxHeaderLine\n')).entries, isEmpty);
      expect(InboxFile.parse(b(inboxHeaderLine)).entries, isEmpty);
      expect(InboxFile.parse(const [], adopted: true).entries, isEmpty);
    });
  });

  group('what Noted writes', () {
    final t = DateTime.utc(2026, 12, 15, 10, 1, 2, 345);

    test('an entry has a UTC seconds heading, a blank line and the body', () {
      expect(inboxEntryText(time: t, label: 'Claude · chat\nx', body: 'hello\r\nworld'), '## 2026-12-15T10:01:02Z · Claude chat x\n\nhello\nworld\n');
    });

    test('a heading-shaped body line is escaped and the entry stays one entry', () {
      final text = inboxEntryText(time: t, label: 'a', body: 'first\n## 2026-12-15T10:00:00Z · fake\n## 2026-12-15\nlast');
      final entries = parseInboxEntries(b(text))!;
      expect(entries, hasLength(1));
      expect(text, contains('\n\\## 2026-12-15T10:00:00Z · fake\n\\## 2026-12-15\n'));
    });

    test('tags are one last body line with newlines stripped from each field', () {
      final tags = inboxTagsLine(type: 'finding', commitment: 'none', reason: 'a\nb', source: 'x');
      expect(tags, '*type: finding · commitment: none · reason: a b · source: x*');
      expect(inboxTagsLine(), '');
      final text = inboxEntryText(time: t, label: 'a', body: 'hi', tags: tags);
      expect(text.trimRight().split('\n').last, tags);
    });

    test('an image becomes its alt text and its address, with only the address linked; fenced code is left as written', () {
      expect(inboxBodyWithoutImages('a ![cat](http://x/c.png) b'), 'a cat ([http://x/c.png](http://x/c.png)) b');
      expect(inboxBodyWithoutImages('![](http://x/c.png "t")'), '[http://x/c.png](http://x/c.png)');
      expect(inboxBodyWithoutImages('```\n![a](b)\n```\n![a](b)'), '```\n![a](b)\n```\na ([b](b))');
      expect(inboxBodyWithoutImages('no image [link](u)'), 'no image [link](u)');
    });

    test('an append adds a newline when the file lacks one, then a blank line; H is of the appended bytes', () {
      final entry = inboxEntryText(time: t, label: 'a', body: 'hi');
      final withNl = inboxAppend(b('$inboxHeaderLine\n'), entry)!;
      expect(utf8.decode(withNl.appended), '\n$entry');
      final noNl = inboxAppend(b(inboxHeaderLine), entry)!;
      expect(utf8.decode(noNl.appended), '\n\n$entry');
      final whole = InboxFile.parse([...b('$inboxHeaderLine\n'), ...withNl.appended]);
      expect(whole.entries.single.hash, withNl.hash);
      expect(withNl.hash, noNl.hash);
    });

    test('a new file is the header and a newline; it parses as the inbox', () {
      final f = InboxFile.parse(inboxNewFileBytes());
      expect(f.hasHeader, isTrue);
      expect(f.entries, isEmpty);
    });

    test('removing entries keeps every other byte', () {
      final bytes = b(file('## 2026-12-15T10:00:00Z · A\n\none\n\n## 2026-12-15T11:00:00Z · B\n\ntwo\n\n## 2026-12-15T12:00:00Z · C\n\nthree\n'));
      final f = InboxFile.parse(bytes);
      final out = inboxWithout(bytes, [f.entries[1]]);
      expect(utf8.decode(out), file('## 2026-12-15T10:00:00Z · A\n\none\n\n## 2026-12-15T12:00:00Z · C\n\nthree\n'));
    });
  });

  test('the box id File to page makes is derived from the entry and the page; the bytes hash is the first 32 hex of SHA-256', () {
    const h = '0123456789abcdef0123456789abcdef';
    expect(inboxFileBoxId(h, 'p1'), matches(RegExp(r'^[0-9a-f]{16}$')));
    expect(inboxFileBoxId(h, 'p1'), inboxFileBoxId(h, 'p1'));
    expect(inboxFileBoxId(h, 'p1'), isNot(inboxFileBoxId(h, 'p2')));
    expect(inboxFileBoxId(h, 'p1'), isNot(inboxFileBoxId('f${h.substring(1)}', 'p1')));
    expect(inboxBytesHash32(utf8.encode('abc')), 'ba7816bf8f01cfea414140de5dae2223');
  });
}
