// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'support/memory_inbox_store.dart';

// Filing to a binder's inbox: the entry's bytes against the real parser, and
// what a retry of a filing does (PM rulings 13 and 14 of run 2026-12-24-01).

const _folder = 'folder-1';
final _now = DateTime.utc(2026, 12, 24, 10);

InboxRequest _request({
  String text = 'Buy a tent.',
  String? title,
  String entryId = 'e1',
  String connection = 'c1',
  String label = 'Claude',
  String binder = 'b1',
  String folder = _folder,
  bool adopted = false,
}) => InboxRequest(
  connectionId: connection,
  binderId: binder,
  folderId: folder,
  revision: '1',
  entryId: entryId,
  label: label,
  text: text,
  title: title,
  adopted: adopted,
);

List<int> _utf(String s) => utf8.encode(s);

void main() {
  late MemoryInboxStore store;

  String file([MemoryInboxStore? s]) => utf8.decode((s ?? store).files[_folder]!.bytes, allowMalformed: true);
  List<InboxEntry> entries({bool adopted = false}) => InboxFile.parse(store.files[_folder]!.bytes, adopted: adopted).entries;
  int copies(String text) => text.allMatches(file()).length;

  setUp(() => store = MemoryInboxStore()..put(_folder, inboxNewFileBytes()));

  group('the entry', () {
    test('is the heading, a blank line, the title as a heading of its own, and the text', () async {
      expect(await store.append(_request(title: 'Shopping')), InboxOutcome.filed);
      expect(file(), '$inboxHeaderLine\n## 2026-12-24T10:00:00.000Z · Claude\n\n### Shopping\n\nBuy a tent.\n');
      expect(entries().single.writer, 'Claude');
      expect(entries().single.time, _now);
    });

    final lines = [
      '## 2026-12-24',
      '## 2026-12-24T10:00:00Z',
      '## 2026-12-24 10:00 · Mallory',
      '## 2026-12-24T10:00:00.000Z · Claude  ',
      '## 2026-12-24T10:00:00+01:00 | x',
    ];
    for (final (name, eol) in [('LF', '\n'), ('CRLF', '\r\n'), ('CR', '\r')]) {
      test('a line of the text that reads as an entry heading is escaped, with $name line ends: one call, one entry', () async {
        final text = ['first', ...lines, '```', ...lines, '```', 'last'].join(eol);
        for (final before in [
          '$inboxHeaderLine$eol',
          '$inboxHeaderLine$eol## 2026-01-01 · A${eol}old',
          '\uFEFF$inboxHeaderLine$eol${eol}loose text',
        ]) {
          store = MemoryInboxStore()..put(_folder, _utf(before));
          final had = entries();
          expect(await store.append(_request(text: text)), InboxOutcome.filed);
          final now = entries();
          expect(now, hasLength(had.length + 1));
          expect([for (final e in now.take(had.length)) e.hash], [for (final e in had) e.hash]);
          expect(now.last.writer, 'Claude');
          for (final l in lines) {
            expect('\\$l'.allMatches(now.last.body), hasLength(greaterThanOrEqualTo(2)));
          }
          expect(store.files[_folder]!.bytes.take(_utf(before).length), _utf(before), reason: 'every byte before it is kept');
        }
      });
    }

    test('a text that starts or ends with blank lines, or is itself a heading, is one entry', () async {
      for (final text in ['\n\n\nmiddle\n\n\n', '## 2026-12-24', '\n## 2026-12-24\n', '   x', 'x\r']) {
        store = MemoryInboxStore()..put(_folder, inboxNewFileBytes());
        expect(await store.append(_request(text: text)), InboxOutcome.filed, reason: jsonEncode(text));
        expect(entries(), hasLength(1), reason: jsonEncode(text));
        expect(await store.append(_request(text: 'after', entryId: 'e2')), InboxOutcome.filed);
        expect(entries(), hasLength(2), reason: jsonEncode(text));
      }
    });

    test('the text can\'t become a header line or invalid text: control characters and half characters are refused', () {
      for (final bad in [
        '',
        '  \n ',
        'a\u0000b',
        'a\u0007',
        'a\u000Bb',
        'a\u000Cb',
        'a\u001Bb',
        'a\u007Fb',
        'a\u0085b',
        'a\uD800b',
        '\uDC00',
      ]) {
        expect(inboxTextProblem(bad, null), isNotNull, reason: jsonEncode(bad));
        expect(inboxEntryBytes(time: _now, label: 'x', text: bad), isNull);
      }
      for (final bad in ['a\nb', 'a\rb', 'a\tb', 'a\u2028b', 'a\u2029b', 'a\u0085b', 'a\u0000b', '\uD800']) {
        expect(inboxTextProblem('ok', bad), isNotNull, reason: jsonEncode(bad));
        expect(
          inboxEntryBytes(time: _now, label: bad, text: 'ok'),
          isNull,
          reason: 'a label with a line break',
        );
      }
      expect(inboxTextProblem('tab\tand\r\nlines 😀', 'A title 😀'), isNull);
    });

    test('a text is too large when the entry is, with its heading, escapes and line ends', () {
      final longest = DateTime.utc(2026, 12, 24, 10, 0, 0, 0, 1); // microseconds are written out
      for (final (unit, title) in [('x', null), ('x', 'A title 😀'), ('é', null), ('a\n', null), ('## 2026-12-24\n', 'T'), ('a\r\n', null)]) {
        // The most units that pass, and one more.
        var fits = 0, over = inboxEntryMaxBytes + 1;
        while (over - fits > 1) {
          final n = (fits + over) >> 1;
          inboxTextProblem(unit * n, title, label: 'Claude') == null ? fits = n : over = n;
        }
        Uint8List? entry(int n) => inboxEntryBytes(time: longest, label: 'Claude', text: unit * n, title: title, eol: '\r\n');
        expect(entry(fits), isNotNull, reason: jsonEncode([unit, title]));
        expect(entry(over), isNull, reason: jsonEncode([unit, title]));
        expect(inboxTextProblem(unit * over, title, label: 'Claude'), contains('too large'));
      }
    });
  });

  group('the file', () {
    test('without a final newline gets one first, in its own line ends', () async {
      store.put(_folder, _utf('$inboxHeaderLine\r\n## 2026-01-01 · A\r\n\r\nold'));
      expect(await store.append(_request()), InboxOutcome.filed);
      expect(file(), endsWith('old\r\n## 2026-12-24T10:00:00.000Z · Claude\r\n\r\nBuy a tent.\r\n'));
    });

    test('that isn\'t an inbox, isn\'t UTF-8, is newer or is missing is left alone: not filed', () async {
      for (final bytes in [
        _utf('my notes\n'),
        <int>[],
        [..._utf('$inboxHeaderLine\n'), 0xFF],
        _utf(inboxHeaderLine.replaceFirst('noted-inbox 1', 'noted-inbox 2')),
      ]) {
        store = MemoryInboxStore()..put(_folder, bytes);
        expect(await store.append(_request()), InboxOutcome.notFiled);
        expect(store.files[_folder]!.bytes, bytes);
      }
      expect(await MemoryInboxStore().append(_request()), InboxOutcome.notFiled);
    });

    test('without a header line takes filing only when the user adopted it', () async {
      for (final text in ['my notes\n', '', '\uFEFF', '\uFEFFmy notes']) {
        store = MemoryInboxStore()..put(_folder, _utf(text));
        expect(await store.append(_request()), InboxOutcome.notFiled, reason: jsonEncode(text));
        expect(await store.append(_request(adopted: true)), InboxOutcome.filed, reason: jsonEncode(text));
        expect(entries(adopted: true).last.writer, 'Claude', reason: jsonEncode(text));
      }
    });

    test('that already has our heading line gets a later time', () async {
      store.put(_folder, _utf('$inboxHeaderLine\n## 2026-12-24T10:00:00.000Z · Claude\n\nBuy a tent.\n'));
      expect(await store.append(_request()), InboxOutcome.filed);
      expect(file(), contains('## 2026-12-24T10:00:00.001Z · Claude\n'));
      expect(entries(), hasLength(2));
    });
  });

  group('a retry', () {
    test('of an entry that was filed answers already filed, and adds nothing', () async {
      expect(await store.append(_request()), InboxOutcome.filed);
      expect(await store.append(_request()), InboxOutcome.alreadyFiled);
      expect(copies('Buy a tent.'), 1);
    });

    test('after the user cleared the filed entry answers already filed, and doesn\'t bring it back', () async {
      await store.append(_request());
      store.put(_folder, _utf('$inboxHeaderLine\n'));
      expect(await store.append(_request()), InboxOutcome.alreadyFiled);
      expect(entries(), isEmpty);
    });

    test('after a lost reply finds the entry, also in a new process and in a file saved with other line ends', () async {
      store.loseReply = true;
      expect(await store.append(_request(text: 'Buy a tent.\n\nAnd pegs.')), InboxOutcome.unknown);
      store.put(_folder, _utf(file().replaceAll('\n', '\r\n')));
      store = store.restarted(clock: () => _now.add(const Duration(days: 1)));
      expect(await store.append(_request(text: 'Buy a tent.\n\nAnd pegs.')), InboxOutcome.alreadyFiled);
      expect(copies('Buy a tent.'), 1);
      expect(store.writes, 0);
    });

    test('after another writer added a blank line and an entry: already filed, and one copy of ours', () async {
      store.loseReply = true;
      expect(await store.append(_request()), InboxOutcome.unknown);
      store.put(_folder, _utf('${file()}\n## 2026-12-24T10:05:00Z · Other\n\nTheirs.\n'));
      expect(await store.append(_request()), InboxOutcome.alreadyFiled);
      expect(copies('Buy a tent.'), 1);
      expect(entries(), hasLength(2));
    });

    test('after another writer added text under our entry: already filed', () async {
      store.loseReply = true;
      await store.append(_request());
      store.put(_folder, _utf('${file()}\nA loose line.\n'));
      expect(await store.append(_request()), InboxOutcome.alreadyFiled);
      expect(copies('Buy a tent.'), 1);
    });

    test('after a stop before the write sends the same bytes again', () async {
      store.stopBeforeWrite = true;
      await expectLater(store.append(_request()), throwsStateError);
      final kept = store.receipts.values.single.entry;
      store = store.restarted(clock: () => _now.add(const Duration(hours: 1)));
      expect(await store.append(_request()), InboxOutcome.filed);
      expect(file(), endsWith(utf8.decode(kept)));
      expect(copies('Buy a tent.'), 1);
    });

    test('after a stop, when the file has changed, is unknown now and on every later retry, and writes nothing', () async {
      store.stopBeforeWrite = true;
      await expectLater(store.append(_request()), throwsStateError);
      for (var n = 1; n < 4; n++) {
        store.put(_folder, _utf('${file()}## 2026-12-24T10:0$n:00Z · Other\n\nTheirs $n.\n'));
        store = store.restarted();
        expect(await store.append(_request()), InboxOutcome.unknown);
        expect(copies('Buy a tent.'), 0);
      }
    });

    for (final (what, change) in [
      ('edited', (String s) => s.replaceFirst('Buy a tent.', 'Bought a tent.')),
      ('cleared', (String s) => '$inboxHeaderLine\n'),
    ]) {
      test('after a lost reply, when the user has $what the entry, is unknown and doesn\'t file it again', () async {
        store.loseReply = true;
        expect(await store.append(_request()), InboxOutcome.unknown);
        store.put(_folder, _utf(change(file())));
        final after = file();
        for (var n = 0; n < 3; n++) {
          expect(await store.append(_request()), InboxOutcome.unknown);
        }
        expect(file(), after);
      });
    }

    for (final restart in [false, true]) {
      test('after a lost reply, when the inbox was removed and made again${restart ? ', and a restart' : ''}, is unknown and writes nothing', () async {
        store.loseReply = true;
        expect(await store.append(_request()), InboxOutcome.unknown);
        store.files.remove(_folder);
        if (restart) store = store.restarted();
        store.put(_folder, inboxNewFileBytes());
        for (var n = 0; n < 3; n++) {
          expect(await store.append(_request()), InboxOutcome.unknown);
        }
        expect(entries(), isEmpty);
      });
    }

    test('whose own write is refused doesn\'t take that as proof that the first one was', () async {
      store.stopBeforeWrite = true;
      await expectLater(store.append(_request()), throwsStateError);
      // The first write was still on its way: it lands, and the user edits the entry.
      store.beforeWrite = (_) {
        store.beforeWrite = null;
        store.put(_folder, _utf('${file()}## 2026-12-24T10:00:00.000Z · Claude\n\nBought a tent.\n'));
      };
      expect(await store.append(_request()), InboxOutcome.unknown);
      expect(await store.append(_request()), InboxOutcome.unknown);
      expect(copies('Buy a tent.'), 0);
      expect(entries(), hasLength(1));
    });

    test('of a filing whose every write was refused files it on the newer file', () async {
      store.beforeWrite = (_) => store.put(_folder, _utf('${file()}x\n'));
      expect(await store.append(_request()), InboxOutcome.notFiled);
      store = store.restarted()..unreadable = true;
      expect(await store.append(_request()), InboxOutcome.notFiled, reason: 'it is certain that it isn\'t there');
      store.unreadable = false;
      expect(await store.append(_request()), InboxOutcome.filed);
      expect(copies('Buy a tent.'), 1);
    });

    for (final other in ['Buy teabags', 'Buy tea\nand cake', 'Buy tea']) {
      test('doesn\'t take another filing for its own: ${jsonEncode(other)}', () async {
        store.stopBeforeWrite = true;
        await expectLater(store.append(_request(text: 'Buy tea')), throwsStateError);
        expect(await store.append(_request(text: other, entryId: 'e2', connection: 'c2')), InboxOutcome.filed);
        expect(utf8.decode(store.receipts['c1\ne1']!.entry), startsWith('## 2026-12-24T10:00:00.000Z · Claude\n'));
        expect(entries().single.heading.trimRight(), '## 2026-12-24T10:00:00.001Z · Claude', reason: 'the pending heading is taken');
        expect(await store.append(_request(text: 'Buy tea')), InboxOutcome.unknown);
        expect(entries(), hasLength(1));
      });
    }

    test('matches an entry on whole lines only', () async {
      for (final (after, outcome) in [
        ('Buy tea', InboxOutcome.alreadyFiled),
        ('Buy tea\n', InboxOutcome.alreadyFiled),
        ('Buy tea\nand cake\n', InboxOutcome.alreadyFiled),
        ('Buy teabags\n', InboxOutcome.unknown),
        ('Buy tea and cake\n', InboxOutcome.unknown),
      ]) {
        store = MemoryInboxStore()..put(_folder, inboxNewFileBytes());
        store.stopBeforeWrite = true;
        await expectLater(store.append(_request(text: 'Buy tea')), throwsStateError);
        store.put(_folder, _utf('$inboxHeaderLine\n## 2026-12-24T10:00:00.000Z · Claude\n\n$after'));
        expect(await store.append(_request(text: 'Buy tea')), outcome, reason: jsonEncode(after));
      }
    });

    test('while the file can\'t be read is unknown, never not filed', () async {
      store.loseReply = true;
      await store.append(_request());
      store.unreadable = true;
      expect(await store.append(_request()), InboxOutcome.unknown);
      store.unreadable = false;
      store.put(_folder, [...store.files[_folder]!.bytes, 0xFF]);
      expect(await store.append(_request()), InboxOutcome.unknown);
    });

    test('for another folder or binder is refused, whether the first one landed or not, and writes nothing there', () async {
      const copy = 'folder-2';
      for (final landed in [true, false]) {
        store = MemoryInboxStore()
          ..put(_folder, inboxNewFileBytes())
          ..put(copy, inboxNewFileBytes());
        store.stopBeforeWrite = !landed;
        await store.append(_request()).catchError((Object _) => InboxOutcome.unknown);
        expect(await store.append(_request(folder: copy)), InboxOutcome.notFiled);
        expect(await store.append(_request(binder: 'b2')), InboxOutcome.notFiled);
        expect(store.files[copy]!.bytes, inboxNewFileBytes());
        expect(await store.append(_request()), landed ? InboxOutcome.alreadyFiled : InboxOutcome.filed);
      }
    });

    test('with another text or title is refused; another connection\'s same id is another entry', () async {
      await store.append(_request(title: 'A'));
      expect(await store.append(_request(title: 'A', text: 'Other.')), InboxOutcome.notFiled);
      expect(await store.append(_request(title: 'B')), InboxOutcome.notFiled);
      expect(await store.append(_request()), InboxOutcome.notFiled);
      expect(entries(), hasLength(1));
      expect(await store.append(_request(title: 'A', connection: 'c2')), InboxOutcome.filed);
      expect(entries(), hasLength(2));
    });
  });

  test('a file that changes between the read and the write is read again, and nobody\'s entry is lost', () async {
    var n = 0;
    store.beforeWrite = (_) {
      if (n++ < 2) store.put(_folder, _utf('${file()}## 2026-12-24T10:0$n:00Z · Other\n\nTheirs $n.\n'));
    };
    expect(await store.append(_request()), InboxOutcome.filed);
    expect(entries(), hasLength(3));
    expect([copies('Theirs 1.'), copies('Theirs 2.'), copies('Buy a tent.')], [1, 1, 1]);
    // One that never holds still is not filed, and nothing of ours is in it.
    store.beforeWrite = (_) => store.put(_folder, _utf('${file()}x\n'));
    expect(await store.append(_request(text: 'Never.', entryId: 'e2')), InboxOutcome.notFiled);
    expect(copies('Never.'), 0);
  });

  test('the same filing sent twice at once lands once; two filings at one moment both land', () async {
    final both = await Future.wait([store.append(_request()), store.append(_request())]);
    expect(both, [InboxOutcome.filed, InboxOutcome.alreadyFiled]);
    expect(copies('Buy a tent.'), 1);
    expect(
      await Future.wait([store.append(_request(entryId: 'e2')), store.append(_request(entryId: 'e3'))]),
      everyElement(InboxOutcome.filed),
    );
    expect({for (final e in entries()) e.heading}, hasLength(3), reason: 'no two entries have the same heading line');
  });

  test('a connector without a store files nothing and says so', () async {
    expect(await const NoInboxStore().append(_request()), InboxOutcome.notFiled);
    expect([for (final o in InboxOutcome.values) o.wire], ['filed', 'already_filed', 'not_filed', 'unknown']);
  });

  test('an entry is the bytes it says, whole', () {
    final bytes = inboxEntryBytes(time: _now, label: ' Claude ', title: '  ', text: 'x', eol: '\r\n')!;
    expect(bytes, isA<Uint8List>());
    expect(utf8.decode(bytes), '## 2026-12-24T10:00:00.000Z · Claude\r\n\r\nx\r\n');
  });
}
