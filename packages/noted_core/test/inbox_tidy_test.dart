// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// The pure half of the inbox's copies and clean-up (design
// lane-binder-files-inbox, T1 to T3).

Uint8List bytesOf(String s) => Uint8List.fromList(utf8.encode(s));
InboxFile parse(String s) => InboxFile.parse(bytesOf(s));
String entry(String time, String body, {String eol = '\n'}) => '## $time · W$eol$eol$body$eol';
String hashOf(String e) => inboxEntryHash(utf8.encode(e));
String file(Iterable<String> entries, {String eol = '\n'}) => '$inboxHeaderLine$eol$eol${entries.join(eol)}';

void main() {
  group('T1 the plan', () {
    InboxTidyPlan? plan(String main, List<String> copies, {Set<String> due = const {}, Set<String> withheld = const {}}) =>
        planInboxTidy(main: bytesOf(main), copies: [for (final c in copies) bytesOf(c)], due: due, withheld: withheld);

    final a = entry('2026-01-01T00:00:00Z', 'a'), b = entry('2026-01-02T00:00:00Z', 'b'), c = entry('2026-01-03T00:00:00Z', 'c');

    test('two identical entries in one file stay two; one in both files is one; the order is main, then the copies', () {
      final p = plan(file([a]), [file([a, b, b]), file([b, c])])!;
      final read = InboxFile.parse(p.bytes);
      expect([for (final e in read.entries) e.hash], [hashOf(a), hashOf(b), hashOf(b), hashOf(c)]);
      expect(p.added, 3);
    });

    test('nothing to do gives the same bytes', () {
      final p = plan(file([a, b]), [file([b])])!;
      expect(p.changes, isFalse);
      expect(p.bytes, bytesOf(file([a, b])));
    });

    test('a due entry goes; one a copy holds twice stays, and is two; a withheld one is not added', () {
      final due = {hashOf(a)};
      expect(InboxFile.parse(plan(file([a, b]), [file([a])], due: due)!.bytes).counts, {hashOf(b): 1});
      expect(InboxFile.parse(plan(file([a, b]), [file([a, a])], due: due)!.bytes).counts, {hashOf(a): 2, hashOf(b): 1});
      expect(plan(file([b]), [file([a])], withheld: due)!.changes, isFalse);
      expect(InboxFile.parse(plan(file([b]), [file([a, a])], withheld: due)!.bytes).counts, {hashOf(a): 2, hashOf(b): 1});
    });

    test('a file that is not the inbox, is from a newer Noted or would pass 16 MB gives no plan', () {
      expect(plan('no header\n', [file([a])]), isNull);
      expect(plan(file([a]), ['no header\n']), isNull);
      expect(plan('<!-- noted-inbox 2: x -->\n', [file([a])]), isNull);
      final big = entry('2026-01-04T00:00:00Z', 'x' * (inboxFileMaxBytes - 1000));
      expect(plan(file([big]), [file([entry('2026-01-05T00:00:00Z', 'y' * 2000)])]), isNull);
    });

    test('seeded: the largest count of any file, less the due; main keeps its bytes and order; what was is accounted for', () {
      final rnd = Random(20261225);
      final bodies = ['a', 'b\n\nmore', '- c\n- d', '\\## 2026-01-01 · not one', 'e é 漢', '```\n# x\n```'];
      for (var round = 0; round < 1500; round++) {
        String make({required bool pseudo}) {
          final eol = const ['\n', '\r\n', '\r'][rnd.nextInt(3)];
          final out = StringBuffer(rnd.nextInt(6) == 0 ? '\uFEFF' : '')..write('$inboxHeaderLine$eol');
          if (pseudo && rnd.nextInt(5) == 0) out.write('loose text$eol');
          for (var n = rnd.nextInt(7); n > 0; n--) {
            final i = rnd.nextInt(bodies.length);
            out.write('## 2026-01-0${i + 1}T10:00:00Z · W$eol$eol${bodies[i].replaceAll('\n', eol)}$eol${rnd.nextBool() ? eol : ''}');
          }
          final s = out.toString();
          return rnd.nextInt(4) == 0 ? s.trimRight() : s;
        }

        final main = make(pseudo: true);
        final copies = [for (var n = rnd.nextInt(4); n > 0; n--) make(pseudo: false)];
        final before = parse(main), others = [for (final c in copies) parse(c)];
        final all = {...before.counts.keys, for (final o in others) ...o.counts.keys};
        final pseudo = {for (final e in before.entries) if (e.pseudo) e.hash};
        final due = {for (final h in all) if (!pseudo.contains(h) && rnd.nextInt(3) == 0) h};
        final p = plan(main, copies, due: due, withheld: due)!;
        final after = InboxFile.parse(p.bytes);
        for (final h in all) {
          final most = [before.counts[h] ?? 0, for (final o in others) o.counts[h] ?? 0].reduce(max);
          expect(after.counts[h] ?? 0, due.contains(h) && most == 1 ? 0 : most, reason: 'round $round: $h');
        }
        expect(after.counts.keys.toSet().difference(all), isEmpty);
        // Main's own bytes, less whole entries, are a prefix of the result.
        final kept = BytesBuilder();
        var from = 0;
        for (final e in before.entries) {
          if (!p.removed.contains(e.hash)) continue;
          kept.add(bytesOf(main).sublist(from, e.start));
          from = e.end;
        }
        kept.add(bytesOf(main).sublist(from));
        expect(p.bytes.sublist(0, kept.length), kept.toBytes(), reason: 'round $round');
        expect(inboxHolds(now: after, destroyed: before, due: p.removed), isTrue);
        for (final o in others) {
          expect(inboxHolds(now: after, destroyed: o, due: due), isTrue);
        }
      }
    });

    test('holds: an occurrence short, loose text gone or an unreadable file is a no', () {
      expect(inboxHolds(now: parse(file([a])), destroyed: parse(file([a, a])), due: const {}), isFalse);
      expect(inboxHolds(now: parse(file([a, a])), destroyed: parse(file([a, a])), due: const {}), isTrue);
      expect(inboxHolds(now: parse(file([])), destroyed: parse(file([a])), due: {hashOf(a)}), isTrue);
      expect(inboxHolds(now: parse(file([a])), destroyed: parse('$inboxHeaderLine\nloose\n\n$a'), due: const {}), isFalse);
      expect(inboxHolds(now: parse('gone\n'), destroyed: parse(file([])), due: const {}), isFalse);
      expect(inboxHolds(now: parse(file([])), destroyed: parse('gone\n'), due: const {}), isFalse);
    });
  });

  group('T2 copies', () {
    test('names by kind', () {
      const names = {
        'Inbox-conflict-9c1d07ab.md': InboxCopyKind.explicit,
        'Inbox-recovered-9c1d07ab.md': InboxCopyKind.explicit,
        'Inbox-icloud-9c1d07ab9c1d07ab.md': InboxCopyKind.explicit,
        'Inbox-NOTED-MCP-9c1d07ab9c1d07ab.md': InboxCopyKind.explicit,
        'Inbox (conflicted copy 2026-04-10 093612).md': InboxCopyKind.explicit,
        'Inbox (conflicted copy of Ann 2026-04-10 093612).md': InboxCopyKind.explicit,
        'Inbox_conflict-20260410-093612.md': InboxCopyKind.explicit,
        'Inbox-DESKTOP-7Q2.md': InboxCopyKind.likely,
        'Inbox-DESKTOP-7Q2-2.md': InboxCopyKind.likely,
        'Inbox (1).md': InboxCopyKind.likely,
        'Inbox 2.md': InboxCopyKind.likely,
        'Inbox-PC (1).md': InboxCopyKind.likely,
        'Inbox-conflict-9c1d07ab (1).md': InboxCopyKind.likely,
        'Inbox-conflict-9c1d07ab-old.md': InboxCopyKind.other,
        'Inbox 2025.md': InboxCopyKind.other,
        'Inbox (100).md': InboxCopyKind.other,
        'Inbox-2025.md': InboxCopyKind.other,
        'Inbox-Archive.md': InboxCopyKind.other,
        'Inbox-backup.md': InboxCopyKind.other,
        'Inbox-conflict-notes.md': InboxCopyKind.other,
        'Inbox.md': null,
        'inbox-PC.md': null,
        'My Inbox (1).md': null,
        'Inbox-PC.txt': null,
        'Inbox archive.md': null,
        'Inbox.md.12-ab-cd.cas-old': null,
      };
      expect({for (final n in names.keys) n: inboxCopyKindOf(n)}, names);
    });

    test('a long name of many parts is judged at once', () {
      final clock = Stopwatch()..start();
      expect(inboxCopyKindOf('Inbox${'-A' * 60}-x.md'), InboxCopyKind.other);
      expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
    });

    final a = entry('2026-01-01T00:00:00Z', 'a'), b = entry('2026-01-02T00:00:00Z', 'b');
    InboxCopyVerdict judge(String copy, {InboxCopyKind kind = InboxCopyKind.likely, String? main, InboxState state = InboxState.empty, bool mixed = false}) => judgeInboxCopy(
      kind: kind,
      copy: parse(copy),
      main: main == null ? null : parse(main),
      state: state,
      mixedFolder: mixed,
    );

    test('a likely copy needs a shared entry, in the inbox or in the records; an explicit one does not', () {
      expect(judge(file([b]), main: file([a])), InboxCopyVerdict.foreign);
      expect(judge(file([a, b]), main: file([a])), InboxCopyVerdict.mergeable);
      expect(judge(file([b]), main: file([a]), state: InboxState(entries: {hashOf(b): const InboxRecord(dismissedN: 1)})), InboxCopyVerdict.mergeable);
      expect(judge(file([b]), main: file([a]), kind: InboxCopyKind.explicit), InboxCopyVerdict.mergeable);
      expect(judge(file([]), main: file([a])), InboxCopyVerdict.mergeable);
      expect(judge(file([a]), main: file([a]), mixed: true), InboxCopyVerdict.foreign);
      expect(judge(file([a]), main: file([a]), mixed: true, kind: InboxCopyKind.explicit), InboxCopyVerdict.foreign);
      expect(judge(file([a]), main: file([a]), kind: InboxCopyKind.other), InboxCopyVerdict.other);
    });

    test('headerless, newer, not UTF-8, oversized, loose text', () {
      expect(judge(a, main: file([a])), InboxCopyVerdict.headerless);
      expect(judge('<!-- noted-inbox x -->\n$a', main: file([a])), InboxCopyVerdict.headerless);
      expect(judge('<!-- noted-inbox 2: x -->\n$a', main: file([a])), InboxCopyVerdict.newer);
      expect(judge('$inboxHeaderLine\nloose\n\n$a', main: file([a])), InboxCopyVerdict.looseText);
      expect(judge('$inboxHeaderLine\nloose\n\n$a', main: '$inboxHeaderLine\nloose\n\n$a'), InboxCopyVerdict.mergeable);
      InboxCopyVerdict raw(List<int> bytes) =>
          judgeInboxCopy(kind: InboxCopyKind.explicit, copy: InboxFile.parse(bytes), main: parse(file([a])), state: InboxState.empty, mixedFolder: false);
      expect(raw([...bytesOf(file([a])), 0xFF]), InboxCopyVerdict.notUtf8);
      expect(raw(Uint8List(inboxFileMaxBytes + 1)), InboxCopyVerdict.tooLarge);
    });

    test('the missing count leaves out what is there and what is withheld', () {
      expect(inboxMissingCount(main: parse(file([a])), copy: parse(file([a, a, b])), withheld: const {}), 2);
      expect(inboxMissingCount(main: parse(file([a])), copy: parse(file([a, a, b])), withheld: {hashOf(a), hashOf(b)}), 1);
      expect(inboxMissingCount(main: null, copy: parse(file([a, b])), withheld: const {}), 2);
    });
  });

  group('T3 due', () {
    final now = DateTime.utc(2026, 6, 30, 12);
    String ago(Duration d) => now.subtract(d).toIso8601String();
    const month = Duration(days: 30), second = Duration(seconds: 1);
    final old = entry('2026-01-01T00:00:00Z', 'a');

    bool due(Map<String, Object?> record, {String? e, int times = 1, DateTime? box, int format = 1}) {
      final text = e ?? old;
      final h = parse(file([text])).entries.single.hash;
      return inboxDue(
        destroyed: parse(file([for (var i = 0; i < times; i++) text])),
        state: InboxState.read({
          'format': format,
          'entries': {h: record},
        }),
        now: now,
        filedBoxAt: (_, _) => box,
      ).contains(h);
    }

    test('dismissed once, thirty days ago to the second', () {
      expect(due({'dismissedN': 1, 'dismissedAt': ago(month)}), isTrue);
      expect(due({'dismissedN': 1, 'dismissedAt': ago(month - second)}), isFalse);
      expect(due({'dismissedN': 1, 'dismissedAt': ago(month)}, format: 2), isFalse);
    });

    test('a date that names no moment, or a future one, is not due', () {
      for (final at in ['', 'yesterday', '2026-01-02T00:00:00', '2026-01-02', ago(-month)]) {
        expect(due({'dismissedN': 1, 'dismissedAt': at}), isFalse, reason: at);
      }
      expect(due({'dismissedN': 1}), isFalse);
    });

    test('a count above one, or an entry that is there twice, is never due', () {
      final at = ago(month * 3);
      expect(due({'dismissedN': 2, 'dismissedAt': at}), isFalse);
      expect(due({'dismissedN': 1, 'dismissedAt': at}, times: 2), isFalse);
      expect(due({'dismissedN': 2, 'dismissedAt': at}, times: 2), isFalse);
      expect(due({'filedN': 2, 'filedAt': at}, box: now.subtract(month * 2)), isFalse);
    });

    test('an entry whose heading is younger, or that has none, is not due', () {
      final at = ago(month * 3);
      expect(due({'dismissedN': 1, 'dismissedAt': at}, e: entry(ago(month - second), 'x')), isFalse);
      expect(due({'dismissedN': 1, 'dismissedAt': at}, e: entry(ago(month), 'x')), isTrue);
      expect(due({'dismissedN': 1, 'dismissedAt': at}, e: 'no heading\n'), isFalse);
    });

    test('a filed entry needs its box, and thirty days since the box was last written', () {
      final at = ago(month * 3);
      expect(due({'filedN': 1, 'filedAt': at}), isFalse);
      expect(due({'filedN': 1, 'filedAt': at}, box: now.subtract(month)), isTrue);
      // Filed again after its box went: the record keeps the first date.
      expect(due({'filedN': 1, 'filedAt': at}, box: now.subtract(month - second)), isFalse);
      expect(due({'filedN': 1, 'filedAt': ago(second)}, box: now.subtract(month * 2)), isFalse);
      expect(due({'filedN': 1, 'filedAt': at, 'dismissedN': 1, 'dismissedAt': ago(month)}), isTrue);
    });

    test('an entry with no record, or a record that does not read, is not due', () {
      expect(inboxDue(destroyed: parse(file([old])), state: InboxState.empty, now: now, filedBoxAt: (_, _) => null), isEmpty);
      expect(due({'dismissedN': '1', 'dismissedAt': ago(month * 2)}), isFalse);
    });
  });
}
