// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// The steward level of a box (the maintainer, 2026-12-07): Read, Write or
// Organize per Organize code in `settings.steward.access`; the legacy
// auto-commit reads as Write; merges take the restrictive level when both
// sides changed it; a loosening needs a confirmation on each machine.

const String _a = 'aaaa0000aaaa0000';
const String _b = 'bbbb0000bbbb0000';

Map<String, Object?> _note(Object? settings) => {
  'document': {
    'type': 'page',
    'children': [
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': 'x'},
          ],
        },
      },
    ],
  },
  'settings': ?settings,
};

void main() {
  group('levels in settings', () {
    test('default read; owner organize; legacy auto-commit write; an access entry wins', () {
      expect(BoxSettings.read({'v': 1})!.stewardLevel(_a), StewardLevel.read);
      expect(
        BoxSettings.read({
          'v': 1,
          'owner': {'kind': 'steward', 'code': _a},
        })!.stewardLevel(_a),
        StewardLevel.organize,
      );
      final legacy = BoxSettings.read({
        'v': 1,
        'steward': {
          'autoCommit': [_a],
        },
      })!;
      expect(legacy.stewardLevel(_a), StewardLevel.write, reason: 'migration: auto-commit is write');
      expect(legacy.stewardLevel(_b), StewardLevel.read);
      final both = BoxSettings.read({
        'v': 1,
        'owner': {'kind': 'steward', 'code': _a},
        'steward': {
          'access': {_a: 'read', _b: 'organize'},
          'autoCommit': [_b],
        },
      })!;
      expect(both.stewardLevel(_a), StewardLevel.read, reason: 'the user lowered the steward\'s own box');
      expect(both.stewardLevel(_b), StewardLevel.organize);
      expect(BoxSettings.read({'v': 1, 'steward': {'access': {_a: 'admin'}}})!.stewardLevel(_a), StewardLevel.read);
    });

    test('setting a level drops the legacy auto-commit entry and keeps every other key', () {
      final s = boxSettingsWithStewardLevel({
        'v': 1,
        'x': 1,
        'steward': {
          'autoCommit': [_a, _b],
          'text': 'h',
        },
      }, _a, StewardLevel.organize);
      final r = BoxSettings.read(s)!;
      expect(r.stewardLevel(_a), StewardLevel.organize);
      expect(r.autoCommit, [_b]);
      expect(r.stewardText, 'h');
      expect(s['x'], 1);
      final back = BoxSettings.read(boxSettingsWithStewardLevel(s, _a, StewardLevel.read))!;
      expect(back.stewardLevel(_a), StewardLevel.read);
      expect(back.stewardAccess.containsKey(_a), isFalse, reason: 'read is the default');
    });

    test('a copy loses every level', () {
      final copy = BoxSettings.read(boxSettingsForCopy({
        'v': 1,
        'steward': {'access': {_a: 'organize'}},
      }));
      expect(copy?.stewardLevel(_a) ?? StewardLevel.read, StewardLevel.read);
    });
  });

  group('merges', () {
    Map<String, Object?> lv(Map<String, String> access) => {
      'v': 1,
      'steward': {'access': access},
    };

    test('one side\'s change is taken; both changed: the more restrictive level; a removal by one side wins over no change', () {
      final base = lv({_a: 'write', _b: 'write'});
      final mine = lv({_a: 'organize', _b: 'read'});
      final theirs = lv({_a: 'write', _b: 'organize'});
      final s = BoxSettings.read(mergeBoxSettings(base, mine, theirs).value)!;
      expect(s.stewardLevel(_a), StewardLevel.organize, reason: 'only mine changed it');
      expect(s.stewardLevel(_b), StewardLevel.read, reason: 'both changed it: restrictive');
      final removed = BoxSettings.read(mergeBoxSettings(base, lv({_b: 'write'}), lv({_a: 'organize', _b: 'write'})).value)!;
      expect(removed.stewardLevel(_a), StewardLevel.read, reason: 'removed on one side, raised on the other: restrictive');
      final swapped = BoxSettings.read(mergeBoxSettings(base, theirs, mine).value)!;
      expect(swapped.stewardLevel(_b), StewardLevel.read);
    });

    test('a legacy auto-commit and an access entry are one setting: both changed, the more restrictive (R-2)', () {
      final base = {
        'v': 1,
        'steward': {
          'autoCommit': [_a],
        },
      };
      final organize = lv({_a: 'organize'});
      const read = {'v': 1};
      for (final (mine, theirs) in [(read, organize), (organize, read)]) {
        final s = BoxSettings.read(mergeBoxSettings(base, mine, theirs).value)!;
        expect(s.stewardLevel(_a), StewardLevel.read);
      }
      // One side changed it: that side wins; an untouched legacy grant stays.
      expect(BoxSettings.read(mergeBoxSettings(base, base, organize).value)!.stewardLevel(_a), StewardLevel.organize);
      expect(BoxSettings.read(mergeBoxSettings(base, read, base).value)!.stewardLevel(_a), StewardLevel.read);
      final other = {
        'v': 1,
        'owner': {'kind': 'steward', 'code': _b},
        'steward': {
          'autoCommit': [_a],
        },
      };
      expect(BoxSettings.read(mergeBoxSettings(base, base, other).value)!.stewardLevel(_a), StewardLevel.write);
      // Two-way: write (legacy) against organize is write.
      expect(BoxSettings.read(mergeBoxSettingsTwoWay(base, organize).value)!.stewardLevel(_a), StewardLevel.write);
    });

    test('an owner\'s implicit Organize against an explicit Read settles to Read, in every merge (R-2)', () {
      Map<String, Object?> owned([String? level, String? text]) => {
        'v': 1,
        'owner': {'kind': 'steward', 'code': _a},
        'steward': {
          'access': ?(level == null ? null : {_a: level}),
          'text': ?text,
        },
      };
      final implicit = owned(null, 'h1');
      final read = owned('read', 'h2');
      for (final (m, t) in [(implicit, read), (read, implicit)]) {
        final two = BoxSettings.read(mergeBoxSettingsTwoWay(m, t).value)!;
        expect(two.ownerCode, _a);
        expect(two.stewardLevel(_a), StewardLevel.read, reason: 'two-way');
        final three = BoxSettings.read(mergeBoxSettings(owned(null, 'h0'), m, t).value)!;
        expect(three.stewardLevel(_a), StewardLevel.read, reason: 'three-way');
      }
      // Write explicit against implicit Organize: Write, kept explicit.
      final write = BoxSettings.read(mergeBoxSettingsTwoWay(owned('write'), owned()).value)!;
      expect(write.stewardLevel(_a), StewardLevel.write);
      // Both implicit: still implicit Organize, nothing stored.
      final same = BoxSettings.read(mergeBoxSettings(owned(null, 'a'), owned(null, 'b'), owned(null, 'c')).value)!;
      expect(same.stewardLevel(_a), StewardLevel.organize);
      expect(same.stewardAccess, isEmpty);
    });

    test('an owner\'s level both sides changed (an explicit Read cleared on one, raised to Write on the other) settles on the effective levels (R-2)', () {
      Map<String, Object?> owned([String? level]) => {
        'v': 1,
        'owner': {'kind': 'steward', 'code': _a},
        'steward': {'access': ?(level == null ? null : {_a: level})},
      };
      // Cleared reads as the owner's implicit Organize; Write is lower.
      final base = owned('read');
      for (final (m, t) in [(owned(), owned('write')), (owned('write'), owned())]) {
        final s = BoxSettings.read(mergeBoxSettings(base, m, t).value)!;
        expect(s.ownerCode, _a);
        expect(s.stewardLevel(_a), StewardLevel.write);
      }
    });

    test('an unchanged unknown level (from a newer build) survives both merges, in the same bytes either way', () {
      Map<String, Object?> v(Object? level, Object? extra) => {
        'v': 1,
        'owner': {'kind': 'steward', 'code': _a},
        'x': ?extra,
        'steward': {'access': {_b: level, _a: 'write'}},
      };
      String enc(Object? o) => RawJson.encode(o).text;
      final base = v('zzz', null);
      final mine = v('zzz', 1), theirs = v('zzz', 2);
      for (final (m, t) in [(mine, theirs), (theirs, mine), (base, mine), (mine, base)]) {
        final three = mergeBoxSettings(base, m, t).value as Map;
        expect(((three['steward']! as Map)['access']! as Map)[_b], 'zzz');
        final two = mergeBoxSettingsTwoWay(m, t).value as Map;
        expect(((two['steward']! as Map)['access']! as Map)[_b], 'zzz');
        expect(enc(three), enc(mergeBoxSettings(base, t, m).value));
        expect(enc(two), enc(mergeBoxSettingsTwoWay(t, m).value));
      }
      // One side changed it: that side's raw value wins, unknown or not.
      final changed = v('yyy', null);
      expect((((mergeBoxSettings(base, base, changed).value as Map)['steward']! as Map)['access']! as Map)[_b], 'yyy');
      expect((((mergeBoxSettings(base, changed, base).value as Map)['steward']! as Map)['access']! as Map)[_b], 'yyy');
    });

    test('a key outside the known set on one side only is kept by the present side, two-way, in both orders', () {
      final plain = {'v': 1, 'steward': {'text': 'h'}, 'access': {'codes': <Object?>[]}};
      final extra = {
        'v': 1,
        'top': {'k': 1},
        'steward': {'text': 'h', 'note': 'n'},
        'access': {'codes': <Object?>[], 'more': 2},
      };
      for (final (m, t) in [(plain, extra), (extra, plain)]) {
        final r = mergeBoxSettingsTwoWay(m, t).value as Map;
        expect(r['top'], {'k': 1});
        expect((r['steward']! as Map)['note'], 'n');
        expect((r['access']! as Map)['more'], 2);
      }
      expect(
        RawJson.encode(mergeBoxSettingsTwoWay(plain, extra).value).text,
        RawJson.encode(mergeBoxSettingsTwoWay(extra, plain).value).text,
      );
    });

    test('two-way: an owner\'s implicit Organize against an explicit Write is Write (review a)', () {
      final owned = {'v': 1, 'owner': {'kind': 'steward', 'code': _a}};
      final write = {...owned, 'steward': {'access': {_a: 'write'}}};
      for (final (m, t) in [(owned, write), (write, owned)]) {
        expect(BoxSettings.read(mergeBoxSettingsTwoWay(m, t).value)!.stewardLevel(_a), StewardLevel.write);
      }
    });

    test('levels of equal rank (read against an unknown string, two unknown strings) merge to the same bytes on both sides (review b)', () {
      for (final (x, y) in [('read', 'zzz'), ('aaa', 'zzz'), ('zzz', 'aaa'), ('read', 'bogus')]) {
        final a = {'v': 1, 'steward': {'access': {_a: x}}};
        final b = {'v': 1, 'steward': {'access': {_a: y}}};
        expect(RawJson.encode(mergeBoxSettingsTwoWay(a, b).value).text, RawJson.encode(mergeBoxSettingsTwoWay(b, a).value).text, reason: '$x $y two-way');
        final base = {'v': 1, 'steward': {'access': {_a: 'organize'}}};
        expect(
          RawJson.encode(mergeBoxSettings(base, a, b).value).text,
          RawJson.encode(mergeBoxSettings(base, b, a).value).text,
          reason: '$x $y three-way',
        );
      }
    });

    test('an unknown level both sides changed never wins over a known one: it reads as read (task 5 review)', () {
      Map<String, Object?> v(Object level) => {'v': 1, 'steward': {'access': {_a: level}}};
      String? stored(Object? merged) => (((merged! as Map)['steward'] as Map?)?['access'] as Map?)?[_a] as String?;
      for (final (b, x, y) in [('read', 'zzz', 'write'), ('write', 'admin', 'read'), ('read', 'zzz', 'organize')]) {
        for (final (m, t) in [(v(x), v(y)), (v(y), v(x))]) {
          final three = mergeBoxSettings(v(b), m, t).value;
          expect(stored(three), isNot(anyOf('zzz', 'admin')), reason: '$b $x $y three-way');
          expect(BoxSettings.read(three)!.stewardLevel(_a), StewardLevel.read, reason: '$b $x $y three-way');
        }
      }
      for (final (m, t) in [(v('zzz'), v('organize')), (v('organize'), v('zzz')), (v('admin'), v('read'))]) {
        final two = mergeBoxSettingsTwoWay(m, t).value;
        expect(stored(two), isNot(anyOf('zzz', 'admin')), reason: 'two-way');
        expect(BoxSettings.read(two)!.stewardLevel(_a), StewardLevel.read, reason: 'two-way');
      }
    });

    test('a different unknown key on each side merges to the same bytes in either order (task 5 review)', () {
      final p = {'v': 1, 'p': 1, 'steward': {'text': 'h', 'sp': 1}, 'access': {'codes': <Object?>[], 'ap': 1}};
      final q = {'v': 1, 'q': 1, 'steward': {'text': 'h', 'sq': 1}, 'access': {'codes': <Object?>[], 'aq': 1}};
      String enc(Object? o) => RawJson.encode(o).text;
      expect(enc(mergeBoxSettingsTwoWay(p, q).value), enc(mergeBoxSettingsTwoWay(q, p).value));
      final base = {'v': 1};
      expect(enc(mergeBoxSettings(base, p, q).value), enc(mergeBoxSettings(base, q, p).value));
    });

    test('two-way: the lower level of each code', () {
      final s = BoxSettings.read(mergeBoxSettingsTwoWay(lv({_a: 'organize', _b: 'write'}), lv({_a: 'write'})).value)!;
      expect(s.stewardLevel(_a), StewardLevel.write);
      expect(s.stewardLevel(_b), StewardLevel.read);
    });
  });

  group('note boxes', () {
    test('read: nothing; write: append, and replace only while the text is the steward\'s own; never pending once confirmed', () {
      Map<String, Object?> at(String level) => _note({
        'v': 1,
        'steward': {'access': {_a: level}},
      });
      expect(stewardEditRefusal(at('read'), _a, StewardWriteMode.append, confirmedHere: StewardLevel.organize), contains('needs Write'));
      expect(stewardEditRefusal(at('write'), _a, StewardWriteMode.append, confirmedHere: StewardLevel.write), isNull);
      expect(stewardEditRefusal(at('write'), _a, StewardWriteMode.replace, confirmedHere: StewardLevel.write), isNotNull, reason: 'not its text');
      expect(stewardEditRefusal(at('organize'), _a, StewardWriteMode.append, confirmedHere: StewardLevel.write), isNull);
      final own = stewardNewNoteData('mine', code: _a);
      expect(stewardEditRefusal(own, _a, StewardWriteMode.replace, confirmedHere: StewardLevel.read), isNull, reason: 'its own box is confirmed');
    });

    test('ownership confirms Organize only while the owner has no explicit level; after one, the confirmed level is the local one (R-3)', () {
      final own = stewardNewNoteData('mine', code: _a);
      expect(BoxSettings.read(settingsOfData(own))!.stewardAccess, isEmpty, reason: 'creation stores no level: the owner implies Organize');
      expect(stewardLevelsFor(settingsOfData(own), _a, StewardLevel.read).confirmed, StewardLevel.organize);
      // Lowered here to Read (confirmed Read), then raised on another computer.
      final raised = boxSettingsWithStewardLevel(boxSettingsWithStewardLevel(settingsOfData(own), _a, StewardLevel.read), _a, StewardLevel.organize);
      expect(BoxSettings.read(raised)!.ownerCode, _a);
      expect(stewardLevelsFor(raised, _a, StewardLevel.read).confirmed, StewardLevel.read);
      final data = {...own, 'settings': raised};
      expect(stewardEditRefusal(data, _a, StewardWriteMode.append, confirmedHere: StewardLevel.read), stewardAutoCommitUnconfirmed);
      expect(stewardMoveRefusal(raised, _a, confirmedHere: StewardLevel.read), stewardAutoCommitUnconfirmed);
      expect(stewardEditRefusal(data, _a, StewardWriteMode.append, confirmedHere: StewardLevel.organize), isNull);
    });

    test('a level loosened elsewhere is pending until confirmed here', () {
      final d = _note({
        'v': 1,
        'steward': {'access': {_a: 'write'}},
      });
      expect(stewardEditRefusal(d, _a, StewardWriteMode.append, confirmedHere: StewardLevel.read), stewardAutoCommitUnconfirmed);
      expect(stewardEditRefusal(d, _a, StewardWriteMode.append, confirmedHere: StewardLevel.write), isNull);
    });

    test('moving a box needs organize', () {
      final s = {
        'v': 1,
        'steward': {'access': {_a: 'write'}},
      };
      expect(stewardMoveRefusal(s, _a, confirmedHere: StewardLevel.organize), contains('needs Organize'));
      final o = {
        'v': 1,
        'steward': {'access': {_a: 'organize'}},
      };
      expect(stewardMoveRefusal(o, _a, confirmedHere: StewardLevel.write), stewardAutoCommitUnconfirmed);
      expect(stewardMoveRefusal(o, _a, confirmedHere: StewardLevel.organize), isNull);
      expect(stewardMoveRefusal(null, _a, confirmedHere: StewardLevel.organize), isNotNull);
    });
  });

  group('confirmation on this machine', () {
    late Directory dir;
    late AiAccessStore store;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('noted_steward_level');
      store = AiAccessStore(File('${dir.path}${Platform.pathSeparator}$aiAccessFileName'));
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('a confirmed level per box; a legacy confirmed auto-commit is write', () {
      store.confirmAutoCommit(_a, page: 'p', box: 'old');
      store.confirmStewardLevel(_a, page: 'p', box: 'b', level: StewardLevel.organize);
      store.confirmStewardLevel(_a, page: 'p', box: 'b', level: StewardLevel.write);
      final a = AiAccessView.parse(store.file.readAsStringSync()).stewardApproval(_a)!;
      expect(a.confirmedLevel('p', 'b'), StewardLevel.write, reason: 'the last confirmation');
      expect(a.confirmedLevel('p', 'old'), StewardLevel.write);
      expect(a.confirmedLevel('p', 'none'), StewardLevel.read);
    });
  });
}
