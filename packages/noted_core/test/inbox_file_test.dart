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

    test('out-of-range clock and offset components are not headings (R-5)', () {
      const lines = [
        '## 2026-12-15T24:00:00Z · hour',
        '## 2026-12-15T10:60:00Z · minute',
        '## 2026-12-15T10:00:60Z · second',
        '## 2026-12-15T10:00:00+24 · offset',
        '## 2026-12-15T10:00:00-2400 · offset',
        '## 2026-12-15T10:00:00+01:60 · offset',
        '## 2026-12-15T25:90:00Z · draft',
        '## 2026-12-15 10:60 · short',
      ];
      for (final l in lines) {
        expect(isInboxHeading(l), isFalse, reason: l);
        final text = file('## 2026-12-15T10:00:00Z · A\n\nbody\n$l\nmore\n');
        final f = InboxFile.parse(b(text));
        expect(f.entries, hasLength(1), reason: l);
        expect(f.entries.single.body, contains(l));
        final bytes = b('## 2026-12-15T10:00:00Z · A\n\nbody\n$l\nmore\n');
        expect(f.entries.single.hash, inboxEntryHash(bytes), reason: l);
      }
    });

    test('valid boundary clock times and offsets are headings; UTC is converted', () {
      expect(isInboxHeading('## 2026-12-15T23:59:59Z'), isTrue);
      expect(isInboxHeading('## 2026-12-15T00:00'), isTrue);
      expect(isInboxHeading('## 2026-12-15T23:59:59.999+23:59 · x'), isTrue);
      expect(isInboxHeading('## 2026-12-15 10:00:00-2359'), isTrue);
      final f = InboxFile.parse(b(file('## 2026-12-15T23:30:00-02:00 · late\n\nx\n')));
      expect(f.entries.single.time, DateTime.utc(2026, 12, 16, 1, 30));
    });

    test('an entry hashed before the heading fix keeps its hash after it (R-5)', () {
      const bytes = '## 2026-12-15T10:00:00+02:00 · A\n\nhi\n';
      final f = InboxFile.parse(b(file('$bytes\n')));
      expect(f.entries.single.hash, inboxEntryHash(b(bytes)));
      // The value computed (sha256sum of the normalized bytes) before the change.
      expect(f.entries.single.hash, '4c4446c1e7341fb460404598381d4eef');
    });

    test('text before the first entry is one pseudo-entry', () {
      final f = InboxFile.parse(b('$inboxHeaderLine\n\nsomething\n\n## 2026-12-15T10:00:00Z · A\n\nhi\n'));
      expect(f.entries, hasLength(2));
      expect(f.entries.first.pseudo, isTrue);
      expect(f.entries.first.heading, inboxNoHeadingTitle);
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

    test('oversized and NUL entries are plain, never dropped', () {
      final big = 'x' * (inboxEntryMaxBytes + 1);
      final f = InboxFile.parse([
        ...b(file('## 2026-12-15T10:00:00Z · big\n\n$big\n\n')),
        ...b('## 2026-12-15T11:00:00Z · nul\n\na'),
        0,
        ...b('b\n\n## 2026-12-15T13:00:00Z · ok\n\nfine\n'),
      ]);
      expect(f.problem, isNull);
      expect(f.entries.map((e) => e.plain), [true, true, false]);
      expect(f.entries[1].body, isNot(contains('\u0000')));
      expect(f.entries.every((e) => e.validUtf8), isTrue);
    });

    test('invalid UTF-8 anywhere is the file-level refusal: no entries (0294)', () {
      final head = b('$inboxHeaderLine\n\n');
      final entry = b('## 2026-12-15T10:00:00Z · A\n\nhi\n\n');
      final cases = <String, List<int>>{
        'header': [...b('<!-- noted-inbox 1: x'), 0xFF, ...b(' -->\n\n'), ...entry],
        'preamble': [...head, ...b('junk '), 0xFF, ...b('\n\n'), ...entry],
        'heading': [...head, ...b('## 2026-12-15T10:00:00Z · A'), 0xFF, ...b('\n\nhi\n')],
        'body': [...head, ...b('## 2026-12-15T10:00:00Z · A\n\nh'), 0xFF, 0xFE, ...b('i\n')],
        'trailing': [...head, ...entry, ...b('## 2026-12-15T11:00:00Z · B\n\nok\n\n'), 0xC3],
      };
      for (final e in cases.entries) {
        for (final adopted in [false, true]) {
          final f = InboxFile.parse(e.value, adopted: adopted);
          expect(f.problem, InboxFileProblem.notUtf8, reason: '${e.key} adopted=$adopted');
          expect(f.problemText, "Inbox.md isn't UTF-8");
          expect(f.entries, isEmpty, reason: e.key);
        }
      }
      // An adopted headerless file is refused the same way.
      final adopted = InboxFile.parse([...entry, 0xFF], adopted: true);
      expect(adopted.problem, InboxFileProblem.notUtf8);
      expect(adopted.entries, isEmpty);
    });

    test('D-6: an unadopted headerless file with an invalid byte is notUtf8, not offered for adoption', () {
      final f = InboxFile.parse([...b('just some notes\n'), 0xFF]);
      expect(f.problem, InboxFileProblem.notUtf8);
      expect(f.problemText, "Inbox.md isn't UTF-8");
      expect(f.entries, isEmpty);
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

  group('bodies and the new file', () {
    test('an image becomes its alt text and its address, with only the address linked; fenced code is left as written', () {
      expect(inboxBodyWithoutImages('a ![cat](http://x/c.png) b'), 'a cat ([http://x/c.png](http://x/c.png)) b');
      expect(inboxBodyWithoutImages('![](http://x/c.png "t")'), '[http://x/c.png](http://x/c.png)');
      expect(inboxBodyWithoutImages('```\n![a](b)\n```\n![a](b)'), '```\n![a](b)\n```\na ([b](b))');
      expect(inboxBodyWithoutImages('no image [link](u)'), 'no image [link](u)');
    });


    test('a new file is the header and a newline; it parses as the inbox', () {
      final f = InboxFile.parse(inboxNewFileBytes());
      expect(f.hasHeader, isTrue);
      expect(f.entries, isEmpty);
    });
  });

  test('the box id File to page makes is derived from the entry and the page', () {
    const h = '0123456789abcdef0123456789abcdef';
    expect(inboxFileBoxId(h, 'p1'), matches(RegExp(r'^[0-9a-f]{16}$')));
    expect(inboxFileBoxId(h, 'p1'), inboxFileBoxId(h, 'p1'));
    expect(inboxFileBoxId(h, 'p1'), isNot(inboxFileBoxId(h, 'p2')));
    expect(inboxFileBoxId(h, 'p1'), isNot(inboxFileBoxId('f${h.substring(1)}', 'p1')));
  });
}
