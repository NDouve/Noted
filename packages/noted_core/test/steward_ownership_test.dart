// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// Boxes belong to the steward, not to a code (task 4b): owner resolution, the
// one write rule, the grouped merge, the confirmation per machine and the
// orphans. The steward S has the id `st`; its codes are A (the first), B and C.

const String _a = 'aaaa0000aaaa0000';
const String _b = 'bbbb0000bbbb0000';
const String _c = 'cccc0000cccc0000';
const String _s = 'st00000000000001';
const String _binder = 'bd00000000000001';

// S with every code held; [live] are the codes not revoked.
StewardRef _ref({Set<String> held = const {_a}, Set<String>? live}) =>
    StewardRef(id: _s, held: held, live: live ?? held);

StewardLevel _level(Object? settings, StewardRef s) => BoxSettings.read(settings)!.levelFor(s);

Map<String, Object?> _oldOwner(String code) => {'kind': 'steward', 'code': code};
Map<String, Object?> _newOwner(String code) => {'kind': 'steward', 'steward': _s, 'code': code};

void main() {
  group('owner resolution', () {
    test('the steward id resolves, and so does a held code (live or tombstoned), the old form too', () {
      final byId = BoxSettings.read({'v': 1, 'owner': {'kind': 'steward', 'steward': _s}})!;
      final byCode = BoxSettings.read({'v': 1, 'owner': _oldOwner(_a)})!;
      final both = BoxSettings.read({'v': 1, 'owner': _newOwner(_a)})!;
      // Rotated: A is tombstoned, B is the live one; both are held.
      final s = _ref(held: {_a, _b}, live: {_b});
      expect(byId.ownedBy(s), isTrue);
      expect(byCode.ownedBy(s), isTrue, reason: 'a tombstoned held code still resolves');
      expect(both.ownedBy(s), isTrue);
      expect(both.ownedBy(const StewardRef(id: 'ot00000000000009', held: {_b}, live: {_b})), isFalse, reason: 'a steward holding neither');
    });

    test('a code the steward never held, a bare revoked id and another steward do not resolve', () {
      final byCode = BoxSettings.read({'v': 1, 'owner': _oldOwner(_c)})!;
      expect(byCode.ownedBy(_ref(held: {_a, _b})), isFalse);
      final other = BoxSettings.read({'v': 1, 'owner': {'kind': 'steward', 'steward': 'ot00000000000009', 'code': _c}})!;
      expect(other.ownedBy(_ref(held: {_a})), isFalse);
      // Only code entries bound to S and the binder are held.
      final data = StewardBoxData.empty()
          .withCode(StewardCode.entry(id: _a, label: 'A', hash: 'h', created: DateTime.utc(2026), binder: _binder, box: _s))
          .withCode(StewardCode.entry(id: _b, label: 'B', hash: 'h', created: DateTime.utc(2026), binder: 'other00000000001', box: _s))
          .withRevoked([_a, _c]);
      final ref = stewardRefOf(data, stewardId: _s, binderId: _binder);
      expect(ref.held, {_a}, reason: 'a code bound to another binder is not held; a bare revoked id is not a code');
      expect(ref.live, isEmpty);
    });

    test('no write: resolving never changes the settings', () {
      final settings = {'v': 1, 'owner': _oldOwner(_a)};
      final before = jsonEncode(settings);
      BoxSettings.read(settings)!.ownedBy(_ref(held: {_a, _b}, live: {_b}));
      expect(jsonEncode(settings), before);
    });

    test('a new steward box has the steward owner with the creating code', () {
      final d = stewardNewAiData(_a, stewardId: _s);
      expect((d['settings']! as Map)['owner'], _newOwner(_a));
      expect((stewardNewAiData(_a)['settings']! as Map)['owner'], _oldOwner(_a));
      final note = stewardNewNoteData('x', code: _a, stewardId: _s);
      expect((note['settings']! as Map)['owner'], _newOwner(_a));
      final flow = stewardNewFlowData(const [], code: _a, stewardId: _s) as FlowOpsApplied;
      expect(((flow.data.top[flowSettingsKey]! as Map)['owner']), _newOwner(_a));
    });
  });

  group('levels', () {
    test('reading takes the lowest entry under the steward id and its held codes; none: owner organize, auto-commit write, read', () {
      final s = _ref(held: {_a, _b});
      expect(_level({'v': 1, 'owner': _newOwner(_a)}, s), StewardLevel.organize);
      expect(
        _level({'v': 1, 'steward': {'autoCommit': [_b]}}, s),
        StewardLevel.write,
      );
      expect(_level({'v': 1}, s), StewardLevel.read);
      expect(
        _level({'v': 1, 'owner': _newOwner(_a), 'steward': {'access': {_s: 'organize', _a: 'write'}}}, s),
        StewardLevel.write,
        reason: 'the lowest',
      );
      expect(
        _level({'v': 1, 'owner': _newOwner(_a), 'steward': {'access': {_b: 'write', 'zzzz000000000000': 'read'}}}, s),
        StewardLevel.write,
        reason: 'a key that is not the steward\'s does not count',
      );
    });

    test('the write rule sets one value under every key, tombstoned codes too, and takes the steward\'s codes out of auto-commit', () {
      final s = _ref(held: {_a, _b}, live: {_b});
      final out = boxSettingsWithStewardLevelFor({
        'v': 1,
        'owner': _oldOwner(_a),
        'steward': {
          'autoCommit': [_a, _c],
          'access': {_a: 'organize', 'zz00000000000000': 'write'},
        },
      }, s, StewardLevel.write);
      final st = (out['steward']! as Map).cast<String, Object?>();
      expect(st['access'], {_s: 'write', _a: 'write', _b: 'write', 'zz00000000000000': 'write'});
      expect(st['autoCommit'], [_c], reason: 'only the steward\'s codes leave the list');
    });

    test('A to B, lower, B to C, raise: Organize (R-1)', () {
      // Created with A; rotated to B (A tombstoned); the user lowers; rotated to C; the user raises.
      var settings = <String, Object?>{'v': 1, 'owner': _newOwner(_a)};
      var s = _ref(held: {_a, _b}, live: {_b});
      settings = boxSettingsWithStewardLevelFor(settings, s, StewardLevel.write);
      expect(_level(settings, s), StewardLevel.write);
      s = _ref(held: {_a, _b, _c}, live: {_c});
      settings = boxSettingsWithStewardLevelFor(settings, s, StewardLevel.organize);
      expect(_level(settings, s), StewardLevel.organize, reason: 'B\'s old Write must not win by lowest');
      expect((settings['steward']! as Map)['access'], {_s: 'organize', _a: 'organize', _b: 'organize', _c: 'organize'});
    });

    test('an older reader that sees code keys only gets the new value, and no auto-commit entry to fall back to', () {
      final s = _ref(held: {_a, _b}, live: {_b});
      final lowered = boxSettingsWithStewardLevelFor({
        'v': 1,
        'owner': _oldOwner(_a),
        'steward': {'autoCommit': [_a]},
      }, s, StewardLevel.read);
      final old = BoxSettings.read(lowered)!;
      expect(old.stewardLevel(_a), StewardLevel.read);
      expect(old.stewardLevel(_b), StewardLevel.read);
      expect(old.autoCommit, isEmpty);
    });

    test('Read in a box the steward does not own removes nothing and creates nothing', () {
      final s = _ref(held: {_a, _b}, live: {_b});
      expect(boxSettingsWithStewardLevelFor({'v': 1}, s, StewardLevel.read), {'v': 1});
      final out = boxSettingsWithStewardLevelFor({
        'v': 1,
        'steward': {'access': {_a: 'write'}},
      }, s, StewardLevel.read);
      expect((out['steward']! as Map)['access'], {_a: 'read'}, reason: 'the entry is set to read, never removed');
    });

    test('the default level goes in by the write rule and leaves a box with a level, a code in auto-commit or an owner alone', () {
      final s = _ref(held: {_a, _b}, live: {_b});
      final out = boxSettingsWithDefaultLevelFor({'v': 1}, s, StewardLevel.write)!;
      expect(_level(out, s), StewardLevel.write);
      expect(boxSettingsWithDefaultLevelFor({'v': 1, 'owner': _oldOwner(_a)}, s, StewardLevel.write), isNull);
      expect(boxSettingsWithDefaultLevelFor({'v': 1, 'steward': {'access': {_s: 'read'}}}, s, StewardLevel.write), isNull);
      expect(boxSettingsWithDefaultLevelFor({'v': 1, 'steward': {'autoCommit': [_a]}}, s, StewardLevel.write), isNull);
    });

    test('a steward of one code cannot raise a level above what another holds on an AI box', () {
      final s = _ref(held: {_a, _b}, live: {_b});
      expect(
        stewardLevelFor('noted.ai', {'v': 1, 'owner': _oldOwner(_a), 'steward': {'access': {_s: 'write'}}}, _b, steward: s),
        StewardLevel.read,
        reason: 'write means nothing on an AI box',
      );
      expect(stewardLevelFor('noted.ai', {'v': 1, 'owner': _oldOwner(_a)}, _b, steward: s), StewardLevel.organize);
      expect(stewardLevelFor('noted.ai', {'v': 1, 'owner': _oldOwner(_c)}, _b, steward: s), StewardLevel.read);
    });
  });

  group('merge', () {
    StewardLevel merged(Object? base, Object? mine, Object? theirs, StewardRef s) {
      final r = mergeBoxSettings(base, mine, theirs);
      expect(r.ok, isTrue);
      return _level(r.value, s);
    }

    final s = _ref(held: {_a, _b}, live: {_b});

    for (final owner in [_oldOwner(_a), _newOwner(_a), {'kind': 'steward', 'steward': _s}]) {
      final key = owner['code'] == null ? _s : _a;
      test('an old-form Read against an implied Organize stays Read, three-way, both orders (${jsonEncode(owner)})', () {
        final base = {'v': 1, 'owner': owner};
        final lowered = {
          'v': 1,
          'owner': owner,
          'steward': {'access': {key: 'read'}},
        };
        // The other side changed something else that doesn't touch the level.
        final other = {'v': 1, 'owner': owner, 'steward': {'text': 'h'}};
        expect(merged(base, lowered, other, s), StewardLevel.read);
        expect(merged(base, other, lowered, s), StewardLevel.read);
      });

      test('and in conflict settlement (no base), both orders (${jsonEncode(owner)})', () {
        final lowered = {
          'v': 1,
          'owner': owner,
          'steward': {'access': {key: 'read'}},
        };
        final other = {'v': 1, 'owner': owner, 'steward': {'text': 'h'}};
        for (final r in [mergeBoxSettingsTwoWay(lowered, other), mergeBoxSettingsTwoWay(other, lowered)]) {
          expect(_level(r.value, s), StewardLevel.read);
        }
      });
    }

    test('mixed owner forms: one side old, the other new, the group is every key of both', () {
      final base = {'v': 1, 'owner': _oldOwner(_a)};
      final mine = {
        'v': 1,
        'owner': _newOwner(_a),
        'steward': {'access': {_s: 'write', _a: 'write'}},
      };
      final theirs = {'v': 1, 'owner': _oldOwner(_a), 'steward': {'text': 't'}};
      expect(merged(base, mine, theirs, s), StewardLevel.write);
      expect(merged(base, theirs, mine, s), StewardLevel.write);
    });

    test('a reassign racing a steward write that changes steward.text keeps the explicit Organize', () {
      final base = {'v': 1, 'owner': _oldOwner(_c), 'steward': {'text': 'one'}};
      final reassigned = boxSettingsReassigned(base, s, _b);
      final wrote = {'v': 1, 'owner': _oldOwner(_c), 'steward': {'text': 'two'}};
      for (final r in [mergeBoxSettings(base, reassigned, wrote), mergeBoxSettings(base, wrote, reassigned)]) {
        final st = BoxSettings.read(r.value)!;
        expect(st.stewardAccess.values, everyElement(StewardLevel.organize));
        expect(st.stewardAccess.keys, containsAll([_s, _b]), reason: 'explicit, so another machine asks to confirm it');
        expect(st.stewardText, isNull, reason: 'the text is the steward\'s before it');
      }
    });

    test('the grouped merge writes the result under every key any side stored, also when it equals the implied level', () {
      final base = {'v': 1, 'owner': _newOwner(_a)};
      final mine = {
        'v': 1,
        'owner': _newOwner(_a),
        'steward': {'access': {_s: 'organize', _a: 'organize'}},
      };
      final r = mergeBoxSettings(base, mine, {'v': 1, 'owner': _newOwner(_a), 'steward': {'text': 'x'}});
      expect(BoxSettings.read(r.value)!.stewardAccess, {_s: StewardLevel.organize, _a: StewardLevel.organize});
    });

    test('after a lowering with a tombstoned code in auto-commit and in access, an older merge stays Read', () {
      // The new build lowered under every key and took the held codes out of auto-commit.
      final before = <String, Object?>{
        'v': 1,
        'steward': {'autoCommit': [_a], 'access': {_a: 'write'}},
      };
      final lowered = boxSettingsWithStewardLevelFor(before, s, StewardLevel.read);
      // A stale copy still holds Write for A; the merge with it keeps Read.
      expect(merged(before, lowered, before, s), StewardLevel.read);
      expect(merged(before, before, lowered, s), StewardLevel.read);
    });

    test('a user-owned note (no group): Write under S and A, Replace A to B, lower, an older merge keeps Read', () {
      final before = <String, Object?>{
        'v': 1,
        'steward': {'access': {_s: 'write', _a: 'write'}},
      };
      final lowered = boxSettingsWithStewardLevelFor(before, s, StewardLevel.read);
      expect(_level(lowered, s), StewardLevel.read);
      expect(merged(before, lowered, before, s), StewardLevel.read, reason: 'A\'s Write must not come back');
      expect(merged(before, before, lowered, s), StewardLevel.read);
    });

    test('both sides changed the group: the lower', () {
      final base = {'v': 1, 'owner': _newOwner(_a)};
      final w = {'v': 1, 'owner': _newOwner(_a), 'steward': {'access': {_s: 'write', _a: 'write'}}};
      final r = {'v': 1, 'owner': _newOwner(_a), 'steward': {'access': {_s: 'read', _a: 'read'}}};
      expect(merged(base, w, r, s), StewardLevel.read);
      expect(merged(base, r, w, s), StewardLevel.read);
    });
  });

  group('reassign', () {
    test('the owner becomes the steward with its lowest live code and Organize is explicit under every key', () {
      final s = _ref(held: {_a, _b}, live: {_b});
      final out = boxSettingsReassigned({'v': 1, 'owner': _oldOwner(_c), 'steward': {'text': 'h'}}, s, _b);
      expect(out['owner'], _newOwner(_b));
      expect((out['steward']! as Map)['access'], {_s: 'organize', _b: 'organize'});
      expect(out['steward']! as Map, isNot(contains('text')), reason: 'written by the steward before it');
      expect(BoxSettings.read(out)!.ownedBy(s), isTrue);
    });
  });

  group('ownership scan', () {
    BoxRecord box(String type, Map<String, Object?> data, {int version = 1}) =>
        BoxRecord.create(
          id: 'b1',
          typeId: type,
          dataVersion: version,
          bounds: const Bounds(0, 0, 10, 10),
          data: RawJson.encode(data),
          snapshotText: '',
          rev: 'r',
        );
    final s = _ref(held: {_a}, live: {_a});

    test('resolves, orphan, user-owned and unreadable settings are told apart; other types never', () {
      expect(stewardOwnershipOf(box('noted.note', {'settings': {'v': 1, 'owner': _oldOwner(_a)}}), s), StewardOwnership.resolves);
      expect(stewardOwnershipOf(box('noted.note', {'settings': {'v': 1, 'owner': _oldOwner(_c)}}), s), StewardOwnership.orphan);
      expect(stewardOwnershipOf(box('noted.note', {'settings': {'v': 1}}), s), StewardOwnership.none);
      expect(
        stewardOwnershipOf(box('noted.note', {'settings': {'v': 2, 'owner': _oldOwner(_c)}}), s),
        StewardOwnership.orphanUnreadable,
      );
      expect(stewardOwnershipOf(box('noted.drawing', {'settings': {'v': 1, 'owner': _oldOwner(_c)}}), s), StewardOwnership.none);
      expect(stewardOwnershipOf(box('noted.note', {'settings': {'v': 1, 'owner': _oldOwner(_c)}}, version: 2), s), StewardOwnership.none);
    });

    test('a type that is not available is left unread: unchecked, whatever its payload says', () {
      final orphan = box('noted.note', {'settings': {'v': 1, 'owner': _oldOwner(_c)}});
      final asked = <String>[];
      bool no(BoxRecord b) {
        asked.add(b.typeId);
        return false;
      }

      expect(stewardOwnershipOf(orphan, s, available: no), StewardOwnership.unchecked);
      expect(asked, ['noted.note']);
      // Malformed data would read as none if it were decoded.
      const bad = RawJson.trusted('{not json');
      final broken = BoxRecord.create(
        id: 'b2',
        typeId: 'noted.note',
        dataVersion: 1,
        bounds: const Bounds(0, 0, 10, 10),
        data: bad,
        snapshotText: '',
        rev: 'r',
      );
      expect(stewardOwnershipOf(broken, s, available: no), StewardOwnership.unchecked);
      expect(stewardOwnershipOf(broken, s), StewardOwnership.none);
      // Other types and encrypted boxes are never asked about.
      asked.clear();
      expect(stewardOwnershipOf(box('noted.drawing', {}), s, available: no), StewardOwnership.none);
      expect(asked, isEmpty);
      expect(stewardOwnershipOf(orphan, s, available: (_) => true), StewardOwnership.orphan);
    });
  });

  group('confirmation', () {
    Map<String, Object?> approval(String code, List<(String, String, String)> rows) => {
      'code': code,
      'binder': _binder,
      'box': _s,
      'approved': '2026-01-02T00:00:00.000Z',
      'levelsConfirmed': [
        for (final (p, b, l) in rows) {'page': p, 'box': b, 'level': l},
      ],
    };

    test('the steward\'s entry supersedes the per-code rows; without one the lowest of the rows naming the box carries', () {
      final s = _ref(held: {_a, _b}, live: {_b});
      final json = {
        'stewardApprovals': [
          approval(_a, [('p1', 'bx', 'organize'), ('p1', 'by', 'write')]),
          approval(_b, [('p1', 'bx', 'write')]),
        ],
      };
      StewardLevel at(String box, Map<String, Object?> j) => stewardConfirmedLevelOf(j, s, binderId: _binder, page: 'p1', box: box);
      expect(at('bx', json), StewardLevel.write, reason: 'two rows that disagree: the lower');
      expect(at('by', json), StewardLevel.write);
      expect(at('bz', json), StewardLevel.read);
      final withEntry = {
        ...json,
        'stewardLevelsConfirmed': [
          {'binder': _binder, 'steward': _s, 'page': 'p1', 'box': 'bx', 'level': 'read'},
        ],
      };
      expect(at('bx', withEntry), StewardLevel.read, reason: 'the entry supersedes the rows');
      expect(at('by', withEntry), StewardLevel.write);
    });

    test('another steward\'s or another binder\'s entry does not count', () {
      final s = _ref(held: {_a});
      final json = {
        'stewardLevelsConfirmed': [
          {'binder': 'other00000000001', 'steward': _s, 'page': 'p1', 'box': 'bx', 'level': 'organize'},
          {'binder': _binder, 'steward': 'ot00000000000009', 'page': 'p1', 'box': 'bx', 'level': 'organize'},
        ],
      };
      expect(stewardConfirmedLevelOf(json, s, binderId: _binder, page: 'p1', box: 'bx'), StewardLevel.read);
    });
  });

  group('the steward ends and is replaced', () {
    test('ending keeps the rules, tombstones, closed writes and inbox, takes a fresh id and drops migratedFrom', () {
      final old = StewardSettings.fresh(_s)
          .withCode(StewardCode.entry(id: _a, label: 'A', hash: 'h', created: DateTime.utc(2026), binder: _binder, box: _s))
          .withRevoked([_a])
          .withInbox('pg', 'ib')
          .withMigratedFrom(StewardMigratedFrom({'box': _s, 'rulesHash': 'x', 'closedWrites': false, 'retired': false}));
      expect(old.hasLiveCode(_binder), isFalse);
      final next = old.endedFor('st00000000000002');
      expect(next.id, 'st00000000000002');
      expect(next.migratedFrom, isNull);
      expect(next.data.revoked, {_a});
      expect(next.inbox, (page: 'pg', box: 'ib'));
      expect(next.heldCodes(_binder), isEmpty, reason: 'the old codes are bound to the old id');
    });
  });
}
