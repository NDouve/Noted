// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

InboxState read(Object? json) => InboxState.read(json);

InboxRecord rec(Map<String, Object?> m) => InboxRecord.tryRead(m)!;

Object? roundTrip(InboxState s) => jsonDecode(jsonEncode(s.toJson()));

void main() {
  test('reads leniently; a wrong-typed record is kept as written and never rewritten from a guess; unknown keys are kept', () {
    final s = read({
      'format': 1,
      'created': '2026-12-15T10:00:00Z',
      'identified': {'at': '2026-12-15T10:00:00Z', 'by': 'header'},
      'future': {'x': 1},
      'entries': {
        'a': {'filedN': 2, 'filedAt': 't', 'filed': [{'page': 'p', 'box': 'b'}], 'extra': true},
        'b': 'junk',
        'c': {'dismissedN': -3, 'filedN': 'x'},
        'd': {'filed': [{'page': 'p', 'box': 'b'}, 7], 'filedN': 1},
      },
    });
    expect(s.identifiedBy, 'header');
    expect(s.entries.keys, ['a']);
    expect(s.entries['a']!.filed, [const InboxTarget('p', 'b')]);
    expect(s.entries['a']!.filedN, 2);
    final back = roundTrip(s) as Map;
    expect(back['future'], {'x': 1});
    expect((back['entries'] as Map)['a']['extra'], true);
    expect((back['entries'] as Map)['b'], 'junk');
    expect((back['entries'] as Map)['c'], {'dismissedN': -3, 'filedN': 'x'});
    expect((back['entries'] as Map)['d'], {'filed': [{'page': 'p', 'box': 'b'}, 7], 'filedN': 1});
    expect(read(null), same(InboxState.empty));
    expect(read([1]), same(InboxState.empty));
  });

  test('wellTyped: a wrong-typed entries, identified, created or format is not well typed; a good or empty one is, and so is a bad record', () {
    expect(InboxState.wellTyped({'format': 1, 'entries': {}}), isTrue);
    expect(InboxState.wellTyped({}), isTrue);
    expect(InboxState.wellTyped({'entries': 'x'}), isFalse);
    expect(InboxState.wellTyped({'entries': [1]}), isFalse);
    expect(InboxState.wellTyped({'identified': 'header'}), isFalse);
    expect(InboxState.wellTyped({'identified': {'by': 3}}), isFalse);
    expect(InboxState.wellTyped({'created': 5}), isFalse);
    expect(InboxState.wellTyped({'format': 'one'}), isFalse);
    expect(InboxState.wellTyped({'entries': {'a': {'filedN': 'x'}}}), isTrue, reason: 'a bad record is per key (unreadable), not a refusal of every write');
    expect(InboxState.wellTyped({'entries': {'a': {'filedN': 1}}}), isTrue);
  });

  test('unknown keys pass through, including route, deferUntil, pending, cleaning and filing (0050)', () {
    final json = {
      'format': 1,
      'created': 'c',
      'identified': {'at': 't', 'by': 'future-way', 'why': {'x': [1, 2]}},
      'zzz': {'deep': {'er': [true, null]}},
      'pending': {'a:d': {'text': 't', 'n': 1, 'at': 't'}},
      'cleaning': {'d': {'from': 'a', 'to': 'b', 'k': {'a': 1}}},
      'entries': {
        'a': {
          'filedN': 2,
          'filedAt': 't',
          'filed': [
            {'page': 'p', 'box': 'b', 'note': {'k': 'v'}},
          ],
          'filing': {'page': 'p', 'box': 'b', 'by': 'user'},
          'route': {'page': 'q'},
          'deferUntil': '2027-01-01T00:00:00Z',
          'status': 'archived',
          'future': [1, {'a': 2}],
        },
        'bad': 'junk',
      },
    };
    final s = read(json);
    expect(s.identifiedBy, 'future-way');
    expect(s.adopted, isFalse);
    expect(roundTrip(s), jsonDecode(jsonEncode(json)));
    // The merge keeps them too.
    final merged = InboxState.union([s, read({'entries': {'z': {'dismissedN': 1}}})]);
    final out = jsonDecode(jsonEncode(merged.toJson())) as Map;
    expect(out['zzz'], {'deep': {'er': [true, null]}});
    expect(out['pending'], {'a:d': {'text': 't', 'n': 1, 'at': 't'}});
    expect(out['cleaning'], isNotNull);
    expect(out['identified'], {'at': 't', 'by': 'future-way', 'why': {'x': [1, 2]}});
    final a = (out['entries'] as Map)['a'] as Map;
    expect(a['route'], {'page': 'q'});
    expect(a['deferUntil'], '2027-01-01T00:00:00Z');
    expect(a['filing'], {'page': 'p', 'box': 'b', 'by': 'user'});
    expect((a['filed'] as List).single, {'page': 'p', 'box': 'b', 'note': {'k': 'v'}});
    expect((out['entries'] as Map)['bad'], 'junk');
  });

  test('per-disposition merge: a copy dismissed 1, the main file filed 2 and the box gone gives one open occurrence', () {
    final main = rec({'filedN': 2, 'filedAt': '2', 'filed': [{'page': 'p', 'box': 'b'}]});
    final copy = rec({'dismissedN': 1, 'dismissedAt': '1'});
    final merged = main.merge(copy);
    expect(merged.filedN, 2);
    expect(merged.dismissedN, 1);
    expect(copy.merge(main), merged, reason: 'commutative');
    // Two occurrences in Inbox.md; the filed box is gone: only the dismissal covers.
    expect(inboxCovered(merged, 2, false), 1);
    expect(2 - inboxCovered(merged, 2, false), 1, reason: 'one open occurrence');
    // With the box held, the filing covers both.
    expect(inboxCovered(merged, 2, true), 2);
  });

  test('merge: each count the maximum, each At the earlier, filed the union, unknown keys the union', () {
    final a = rec({
      'filedN': 1,
      'filedAt': '2026-02',
      'filed': [{'page': 'p1', 'box': 'b1', 'x': 1, 'both': 'z'}],
      'dismissedN': 3,
      'dismissedAt': '2026-05',
      'route': 1,
    });
    final b = rec({
      'filedN': 2,
      'filedAt': '2026-01',
      'filed': [{'page': 'p1', 'box': 'b1', 'y': 2, 'both': 'a'}, {'page': 'p3', 'box': 'b3'}],
      'dismissedN': 1,
      'dismissedAt': '2026-06',
      'deferUntil': 2,
    });
    final m = a.merge(b);
    expect((m.filedN, m.dismissedN), (2, 3));
    expect((m.filedAt, m.dismissedAt), ('2026-01', '2026-05'));
    expect(m.filed.map((t) => t.page), ['p1', 'p3']);
    expect(m.filed.first.extra, {'x': 1, 'y': 2, 'both': 'a'}, reason: 'the smaller canonical JSON on a clash');
    expect(m.extra, {'route': 1, 'deferUntil': 2});
    expect(b.merge(a), m);
  });

  test('state union merges records by key; a stale copy cannot lower a count', () {
    final a = read({
      'created': '2026-02',
      'entries': {'x': {'dismissedN': 2, 'dismissedAt': '1'}},
    });
    final b = read({
      'created': '2026-01',
      'entries': {'x': {'dismissedN': 1, 'filedN': 2, 'filedAt': '2'}, 'y': {'dismissedN': 1}},
    });
    final u = InboxState.union([a, b]);
    expect(u.created, '2026-01');
    expect(u.entries['x']!.dismissedN, 2);
    expect(u.entries['x']!.filedN, 2);
    expect(u.entries.keys.toSet(), {'x', 'y'});
    expect(InboxState.union([b, a]).toJson(), u.toJson());
  });

  test('inboxCovered: dismissed always, filed only while held, never more than the count', () {
    final r = rec({'filedN': 3, 'dismissedN': 1});
    expect(inboxCovered(null, 2, true), 0);
    expect(inboxCovered(r, 5, true), 3);
    expect(inboxCovered(r, 5, false), 1);
    expect(inboxCovered(r, 2, true), 2);
    expect(inboxCovered(r, 0, true), 0);
    expect(inboxCovered(rec({'dismissedN': 4}), 2, false), 2);
  });

  test('an unreadable value never overrides a readable record of its key', () {
    final good = read({'entries': {'h': {'filedN': 1, 'filedAt': 't'}}});
    final broken = read({'entries': {'h': 'junk', 'k': 'junk-only'}});
    for (final u in [InboxState.union([good, broken]), InboxState.union([broken, good])]) {
      final j = jsonDecode(jsonEncode(u.toJson())) as Map;
      expect((j['entries'] as Map)['h'], {'filedN': 1, 'filedAt': 't'});
      expect((j['entries'] as Map)['k'], 'junk-only', reason: 'alone, it is kept');
    }
  });

  test('an identified object with unknown keys only is written back', () {
    final json = {'format': 1, 'identified': {'future': true}, 'entries': <String, Object?>{}};
    expect(roundTrip(read(json)), json);
  });

  test('a newer format is read-only', () {
    expect(read({'format': 2}).newerFormat, isTrue);
    expect(read({'format': 1}).newerFormat, isFalse);
  });

  test('File and Dismiss writes: max of the counts, first At kept, targets added', () {
    var r = const InboxRecord();
    r = r.withFiled(2, 't1', const InboxTarget('p', 'b'));
    expect((r.filedN, r.filedAt), (2, 't1'));
    r = r.withFiled(1, 't2', const InboxTarget('q', 'c'));
    expect((r.filedN, r.filedAt), (2, 't1'));
    expect(r.filed.map((t) => t.page), ['p', 'q']);
    r = r.withDismissed(3, 't3').withDismissed(1, 't4');
    expect((r.dismissedN, r.dismissedAt), (3, 't3'));
    expect(r.filedN, 2);
  });

  group('targets equal by (page, box) merge their unknown keys', () {
    Map<String, Object?> doc(List<Map<String, Object?>> filed) => {
      'entries': {'h': {'filedN': 1, 'filed': filed}},
    };

    test('duplicates inside one record merge their keys, the smaller canonical JSON on a clash', () {
      final s = read(doc([{'page': 'p', 'box': 'b', 'x': 1, 'both': 'z'}, {'page': 'p', 'box': 'b', 'y': 2, 'both': 'a'}]));
      final filed = (((roundTrip(s) as Map)['entries'] as Map)['h'] as Map)['filed'] as List;
      expect(filed, [{'page': 'p', 'box': 'b', 'x': 1, 'y': 2, 'both': 'a'}]);
    });
  });

  test('binder file member: set, read, remove; other members keep their bytes', () {
    final binder = Binder.create(title: 'T', color: '#FF2E8B57');
    expect(binder.hasInboxState, isFalse);
    final withState = binder.withInboxState(read({'identified': {'at': 't', 'by': 'adopted'}}));
    expect(withState.inboxState.adopted, isTrue);
    expect(Binder.parse(withState.write()).inboxState.identifiedAt, 't');
    expect(withState.withoutInboxState().write(), binder.write());
    final bad = Binder.tryRead(binder.fields.set(inboxStateKey, const RawJson.trusted('"junk"')))!;
    expect(bad.inboxState, same(InboxState.empty));
    expect(bad.inboxStateUnreadable, isTrue);
    expect(withState.inboxStateUnreadable, isFalse);
    expect(binder.inboxStateUnreadable, isFalse);
  });

  group('a write changes only the touched entry; every other value keeps its bytes (0050)', () {
    const member =
        '{"format":1,"weight":1.50,"label":"\\u0061","entries":{'
        '"a":{"filed":[{"page":"p","box":{"id":"b"}}],"x":1.0},'
        '"c":{"dismissedN":1,"future":2.50,"filed":[{"page":"q","box":"k","note":3.0}]}}}';
    Binder binderWith(String m) => Binder.parse('{"format":1,"binderId":"0123456789abcdef","title":"T","ai":"open","inboxState":$m}');
    String raw(Binder b) => b.fields[inboxStateKey]!.text;

    test('R-1: a target with a wrongly typed box makes its record unreadable; an unrelated dismissal leaves it exactly', () {
      final b = binderWith(member);
      expect(b.inboxState.entries.keys, ['c'], reason: 'a is unreadable');
      expect(b.inboxState.unreadable.keys, ['a']);
      final after = b.inboxState.copyWith(entries: {...b.inboxState.entries, 'z': const InboxRecord(dismissedN: 1, dismissedAt: 't')});
      final text = raw(b.withInboxStateChange(after));
      expect(text, contains('"a":{"filed":[{"page":"p","box":{"id":"b"}}],"x":1.0}'));
      expect(text, contains('"z":{"dismissedN":1,"dismissedAt":"t"}'));
    });

    test('R-2: unknown top-level values and untouched records keep their spelling', () {
      final b = binderWith(member);
      final c = b.inboxState.entries['c']!;
      final after = b.inboxState.copyWith(entries: {...b.inboxState.entries, 'c': c.withDismissed(2, 't')});
      final text = raw(b.withInboxStateChange(after));
      expect(text, contains('"weight":1.50'));
      expect(text, contains(r'"label":"\u0061"'));
      expect(text, contains('"a":{"filed":[{"page":"p","box":{"id":"b"}}],"x":1.0}'));
      expect(text, contains('"future":2.50'), reason: 'an unknown field of the touched record too');
      expect(text, contains('{"page":"q","box":"k","note":3.0}'), reason: 'an existing filed target keeps its bytes');
      expect(text, contains('"dismissedN":2'));
    });

    test('a new filed target is appended beside the existing raw ones', () {
      final b = binderWith(member);
      final c = b.inboxState.entries['c']!;
      final after = b.inboxState.copyWith(entries: {...b.inboxState.entries, 'c': c.withFiled(1, 't', const InboxTarget('r', 'm'))});
      final text = raw(b.withInboxStateChange(after));
      expect(text, contains('{"page":"q","box":"k","note":3.0},{"page":"r","box":"m"}'));
    });

    test('a member that is absent gets format, created and identified', () {
      final b = Binder.parse('{"format":1,"binderId":"0123456789abcdef","title":"T","ai":"open"}');
      final after = InboxState.empty.copyWith(created: 'c', identifiedAt: 'i', identifiedBy: 'header');
      final decoded = jsonDecode(raw(b.withInboxStateChange(after))) as Map;
      expect(decoded, {'format': 1, 'created': 'c', 'identified': {'at': 'i', 'by': 'header'}, 'entries': {}});
    });
  });

  group('identification in a union (Codex R-7)', () {
    InboxState ident(String by, String at) => InboxState.empty.copyWith(identifiedBy: by, identifiedAt: at);

    test('an explicit adoption wins over an earlier identification, in either order', () {
      final adopted = ident('adopted', '2026-12-10T00:00:00Z');
      final header = ident('header', '2026-12-01T00:00:00Z');
      for (final u in [adopted.merge(header), header.merge(adopted), InboxState.union([header, adopted]), InboxState.union([adopted, header])]) {
        expect(u.identifiedBy, 'adopted');
        expect(u.identifiedAt, '2026-12-10T00:00:00Z');
        expect(u.adopted, isTrue);
      }
    });

    test('two adoptions, or two header identifications, still take the earlier', () {
      expect(ident('adopted', 'b').merge(ident('adopted', 'a')).identifiedAt, 'a');
      expect(ident('header', 'b').merge(ident('header', 'a')).identifiedAt, 'a');
    });
  });

  group('duplicate keys make the member unreadable (a splice and a read would disagree)', () {
    Binder withMember(String m) => Binder.parse('{"format":1,"binderId":"0123456789abcdef","title":"T","ai":"open","inboxState":$m}');

    test('in the member, in entries, and in a record', () {
      for (final m in [
        '{"format":1,"entries":{},"entries":{}}',
        '{"format":1,"entries":{"h":{"dismissedN":1},"h":{"dismissedN":1}}}',
        '{"format":1,"entries":{"h":{"dismissedN":1,"dismissedN":2}}}',
        '{"format":1,"identified":{"by":"header","by":"header"}}',
        '{"format":1,"identified":{"at":"a","at":"b"},"entries":{}}',
      ]) {
        expect(withMember(m).inboxStateUnreadable, isTrue, reason: m);
      }
    });

    test('distinct keys are fine', () {
      expect(withMember('{"format":1,"entries":{"h":{"dismissedN":1},"g":{"dismissedN":1}}}').inboxStateUnreadable, isFalse);
    });
  });
}
