// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

InboxState read(Object? json) => InboxState.read(json);

void main() {
  test('reads leniently: wrong types read as absent, unknown keys are kept', () {
    final s = read({
      'format': 1,
      'created': '2026-12-15T10:00:00Z',
      'identified': {'at': '2026-12-15T10:00:00Z', 'by': 'header'},
      'future': {'x': 1},
      'entries': {
        'a': {'status': 'filed', 'at': 't', 'n': 2, 'filed': [{'page': 'p', 'box': 'b'}, 7], 'extra': true},
        'b': 'junk',
        'c': {'status': 'weird', 'n': -3},
      },
      'pending': {'a:dev': {'text': 'x', 'n': 1, 'at': 't'}, 'b:dev': {'n': 1}},
    });
    expect(s.identifiedBy, 'header');
    expect(s.entries.keys, ['a', 'c']);
    expect(s.entries['a']!.filed, [const InboxTarget('p', 'b')]);
    expect(s.entries['a']!.n, 2);
    expect(s.entries['c']!.status, 'weird', reason: 'an unknown status is kept as written');
    expect(s.entries['c']!.knownStatus, isNull);
    expect(s.entries['c']!.held, 0, reason: 'and holds nothing: the entry reads as open');
    expect(s.pending.keys, ['a:dev']);
    final back = jsonDecode(jsonEncode(s.toJson())) as Map;
    expect(back['future'], {'x': 1});
    expect((back['entries'] as Map)['a']['extra'], true);
    expect(read(null), same(InboxState.empty));
    expect(read([1]), same(InboxState.empty));
  });

  test('a read and write back keeps every unknown key and value, nested (0050)', () {
    final json = {
      'format': 1,
      'created': 'c',
      'identified': {'at': 't', 'by': 'future-way', 'why': {'x': [1, 2]}},
      'zzz': {'deep': {'er': [true, null]}},
      'entries': {
        'a': {
          'status': 'archived',
          'at': 't',
          'n': 2,
          'filed': [
            {'page': 'p', 'box': 'b', 'note': {'k': 'v'}},
          ],
          'filing': {'page': 'p', 'box': 'b', 'by': 'robot', 'tries': 3},
          'future': [1, {'a': 2}],
        },
        'bad': 'junk',
      },
      'pending': {'a:d': {'text': 't', 'n': 1, 'at': 't', 'more': {'x': 1}}, 'b:d': 7},
    };
    final s = read(json);
    expect(s.identifiedBy, 'future-way');
    expect(s.adopted, isFalse);
    expect(s.entries['a']!.knownStatus, isNull);
    expect(jsonDecode(jsonEncode(s.toJson())), jsonDecode(jsonEncode(json)));
    // The merge keeps them too.
    final merged = InboxState.union([s, read({'entries': {'z': {'status': 'dismissed', 'n': 1}}})]);
    final out = jsonDecode(jsonEncode(merged.toJson())) as Map;
    expect(out['zzz'], {'deep': {'er': [true, null]}});
    expect(out['identified'], {'at': 't', 'by': 'future-way', 'why': {'x': [1, 2]}});
    expect((out['entries'] as Map)['bad'], 'junk');
    expect((out['pending'] as Map)['b:d'], 7);
    expect(((out['entries'] as Map)['a'] as Map)['future'], [1, {'a': 2}]);
    expect((((out['entries'] as Map)['a'] as Map)['filed'] as List).single, {'page': 'p', 'box': 'b', 'note': {'k': 'v'}});
    expect(((out['entries'] as Map)['a'] as Map)['status'], 'archived');
    expect((((out['entries'] as Map)['a'] as Map)['filing'] as Map)['tries'], 3);
  });

  test('unfiled across copies (R-1): filed, cleaned up, a copy from before still holds it: not open', () {
    final s = read({'entries': {'h': {'status': 'filed', 'at': 't', 'n': 1, 'removed': 1}}});
    expect(inboxUnfiledOccurrences(s, 'h', 0, [1]), 0);
    expect(inboxUnfiledOccurrences(s, 'h', 0, [2]), 1, reason: 'one more than the removed one');
    final kept = read({'entries': {'h': {'status': 'filed', 'at': 't', 'n': 1}}});
    expect(inboxUnfiledOccurrences(kept, 'h', 1, [1]), 0);
    expect(inboxUnfiledOccurrences(kept, 'h', 2, [2]), 1);
    expect(inboxUnfiledOccurrences(kept, 'h', 1, [3]), 2, reason: 'a copy holding more than Inbox.md and removed');
    expect(inboxUnfiledOccurrences(InboxState.empty, 'h', 0, [1]), 1);
    // Filed once, a copy holds it and Inbox.md doesn't (D would append it): not open.
    expect(inboxUnfiledOccurrences(kept, 'h', 0, [1]), 0);
    // Cleaned up since: not open either.
    expect(inboxUnfiledOccurrences(s, 'h', 0, [1]), 0);
    // One in Inbox.md filed; the copy holds two: one is open.
    expect(inboxUnfiledOccurrences(kept, 'h', 1, [2]), 1);
  });

  test('an unreadable value never overrides a readable record or pending append of its key', () {
    final good = read({
      'entries': {'h': {'status': 'filed', 'at': 't', 'n': 1}},
      'pending': {'h:d': {'text': 'x', 'n': 1}},
    });
    final broken = read({
      'entries': {'h': 'junk', 'k': 'junk-only'},
      'pending': {'h:d': 7},
    });
    for (final u in [InboxState.union([good, broken]), InboxState.union([broken, good])]) {
      final j = jsonDecode(jsonEncode(u.toJson())) as Map;
      expect((j['entries'] as Map)['h'], {'status': 'filed', 'at': 't', 'n': 1});
      expect((j['entries'] as Map)['k'], 'junk-only', reason: 'alone, it is kept');
      expect((j['pending'] as Map)['h:d'], {'text': 'x', 'n': 1});
    }
  });

  test('an identified object with unknown keys only is written back', () {
    final json = {'format': 1, 'identified': {'future': true}, 'entries': <String, Object?>{}};
    expect(jsonDecode(jsonEncode(read(json).toJson())), json);
  });

  test('a newer format is read-only', () {
    expect(read({'format': 2}).newerFormat, isTrue);
    expect(read({'format': 1}).newerFormat, isFalse);
  });

  test('union: filed beats dismissed beats a filing alone, then earlier at, then smaller JSON; n and removed the larger', () {
    InboxRecord rec(Map<String, Object?> m) => InboxRecord.tryRead(m)!;
    final filed = rec({'status': 'filed', 'at': '2026-02', 'n': 1, 'filed': [{'page': 'p1', 'box': 'b1'}]});
    final dismissed = rec({'status': 'dismissed', 'at': '2026-01', 'n': 3, 'removed': 2});
    final filing = rec({'filing': {'page': 'p2', 'box': 'b2', 'by': 'user'}});
    final m = dismissed.merge(filed);
    expect(m.status, 'filed');
    expect(m.at, '2026-02');
    expect(m.n, 3);
    expect(m.removed, 2);
    expect(filed.merge(dismissed), m, reason: 'commutative');
    // A filing in another page stays; one already filed there is dropped.
    expect(filed.merge(filing).filing!.page, 'p2');
    final sameTarget = rec({'filing': {'page': 'p1', 'box': 'b1', 'by': 'user'}});
    expect(filed.merge(sameTarget).filing, isNull);
    // Two filed on different pages: both targets.
    final other = rec({'status': 'filed', 'at': '2026-03', 'filed': [{'page': 'p3', 'box': 'b3'}]});
    expect(filed.merge(other).filed.map((t) => t.page).toSet(), {'p1', 'p3'});
    expect(filed.merge(other).at, '2026-02', reason: 'earlier at wins');
    expect(other.merge(filed), filed.merge(other));
  });

  test('state union merges records and pending by key', () {
    final a = read({
      'created': '2026-02',
      'entries': {'x': {'status': 'dismissed', 'at': '1', 'n': 1}},
      'pending': {'x:d1': {'text': 't', 'n': 1, 'at': '5'}},
    });
    final b = read({
      'created': '2026-01',
      'entries': {'x': {'status': 'filed', 'at': '2', 'n': 2}, 'y': {'status': 'dismissed', 'at': '3'}},
      'pending': {'x:d1': {'text': 't', 'n': 2, 'at': '4'}, 'x:d2': {'text': 'u'}},
    });
    final u = InboxState.union([a, b]);
    expect(u.created, '2026-01');
    expect(u.entries['x']!.status, 'filed');
    expect(u.entries['x']!.n, 2);
    expect(u.entries.keys.toSet(), {'x', 'y'});
    expect(u.pending['x:d1']!.n, 2);
    expect(u.pending['x:d1']!.at, '4');
    expect(u.pending.keys.toSet(), {'x:d1', 'x:d2'});
    expect(InboxState.union([b, a]).toJson(), u.toJson());
  });

  test('unfiled occurrences: max(0, count - (n - removed))', () {
    final s = read({'entries': {'h': {'status': 'filed', 'at': 't', 'n': 1, 'removed': 0}, 'g': {'status': 'dismissed', 'n': 2, 'removed': 2}}});
    expect(s.unfiled('h', 2), 1, reason: 'one more occurrence');
    expect(s.unfiled('h', 1), 0);
    expect(s.unfiled('g', 1), 1, reason: 'both taken out, a new one is unfiled');
    expect(s.unfiled('zz', 3), 3);
  });

  group('targets equal by (page, box) merge their unknown keys (design R-5)', () {
    Map<String, Object?> rec(List<Map<String, Object?>> filed, {String at = 't'}) => {
      'entries': {'h': {'status': 'filed', 'at': at, 'n': 1, 'filed': filed}},
    };

    Map<String, Object?> back(InboxState s) => jsonDecode(jsonEncode(s.toJson())) as Map<String, Object?>;

    test('a union keeps both sides keys; on a key both hold, the winning record wins', () {
      final a = read(rec([{'page': 'p', 'box': 'b', 'x': 1, 'both': 'a'}], at: '1'));
      final b = read(rec([{'page': 'p', 'box': 'b', 'y': 2, 'both': 'b'}], at: '2'));
      for (final u in [a.merge(b), b.merge(a)]) {
        final filed = ((back(u)['entries'] as Map)['h'] as Map)['filed'] as List;
        expect(filed, [{'page': 'p', 'box': 'b', 'x': 1, 'y': 2, 'both': 'a'}], reason: 'the earlier at wins');
      }
    });

    test('duplicates inside one record merge their keys, the smaller canonical JSON on a clash', () {
      final s = read(rec([{'page': 'p', 'box': 'b', 'x': 1, 'both': 'z'}, {'page': 'p', 'box': 'b', 'y': 2, 'both': 'a'}]));
      final filed = ((back(s)['entries'] as Map)['h'] as Map)['filed'] as List;
      expect(filed, [{'page': 'p', 'box': 'b', 'x': 1, 'y': 2, 'both': 'a'}]);
    });
  });

  group('cleaning and filing counts', () {
    test('filing.c and filing.r and a cleaning record are read, merged per device and written back', () {
      final a = read({
        'entries': {'h': {'at': 't', 'n': 0, 'filing': {'page': 'p', 'box': 'b', 'by': 'user', 'c': 2, 'r': 1, 'future': 1}}},
        'cleaning': {
          'd1': {'from': 'aa', 'to': 'bb', 'k': {'h': 1}, 'removedTo': {'h': 1}, 'at': '1', 'future': true},
          'd2': {'from': 'cc', 'to': 'dd', 'k': {'h': 1}, 'removedTo': {'h': 3}, 'at': '1'},
        },
      });
      final f = a.entries['h']!.filing!;
      expect((f.c, f.r), (2, 1));
      expect(a.cleaning.keys, ['d1', 'd2']);
      expect(a.cleaning['d1']!.removedTo, {'h': 1});
      final b = read({
        'cleaning': {'d2': {'from': 'cc', 'to': 'ee', 'k': {'h': 1}, 'removedTo': {'h': 3}, 'at': '2'}},
      });
      final u = a.merge(b);
      expect(u.cleaning['d2']!.to, 'dd', reason: 'the earlier at, as for records');
      final json = jsonDecode(jsonEncode(u.toJson())) as Map;
      expect(((json['cleaning'] as Map)['d1'] as Map)['future'], true);
      expect((((json['entries'] as Map)['h'] as Map)['filing'] as Map)['c'], 2);
      expect(read(json).toJson(), json);
    });

    test('covers: every pending key, record count, status, target, filing, cleaning and identified', () {
      final base = read({
        'identified': {'at': 't', 'by': 'header'},
        'entries': {'h': {'status': 'dismissed', 'at': 't', 'n': 1}},
        'pending': {'h:d': {'text': 'x', 'n': 1, 'at': 't'}},
      });
      expect(base.covers(base), isTrue);
      expect(base.covers(InboxState.empty), isTrue);
      expect(InboxState.empty.covers(base), isFalse);
      expect(base.covers(read({'pending': {'g:d': {'text': 'y', 'n': 1}}})), isFalse, reason: 'a pending key it lacks');
      expect(base.covers(read({'pending': {'h:d': {'text': 'x', 'n': 2}}})), isFalse, reason: 'a lower n');
      expect(base.covers(read({'entries': {'h': {'status': 'dismissed', 'n': 2, 'at': 't'}}})), isFalse);
      expect(base.covers(read({'entries': {'h': {'status': 'filed', 'n': 1, 'at': 't'}}})), isFalse, reason: 'a higher status');
      expect(base.covers(read({'entries': {'h': {'at': 't', 'filing': {'page': 'p', 'box': 'b'}}}})), isFalse);
      expect(base.covers(read({'cleaning': {'d': {'from': 'a', 'to': 'b', 'at': 't'}}})), isFalse);
      expect(base.covers(read({'entries': {'h': {'status': 'dismissed', 'at': 't', 'n': 1, 'removed': 1}}})), isFalse);
    });
  });

  test('missing occurrences of a copy: count in copy - (count in Inbox.md + removed)', () {
    final s = read({'entries': {'h': {'status': 'filed', 'n': 1, 'removed': 1}}});
    expect(inboxMissingOccurrences({'h': 2, 'k': 1}, {'h': 0, 'k': 1}, s), {'h': 1});
    expect(inboxMissingOccurrences({'h': 1}, {}, s), isEmpty);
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
  });
}
