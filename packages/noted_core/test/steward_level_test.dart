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
