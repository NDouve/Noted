// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// The data of an AI box a steward creates (run 2026-12-07-02).

const _code = '00000000000000a1';

void main() {
  test('stewardNewAiData: one empty paragraph, the code as owner, nothing else', () {
    final d = stewardNewAiData(_code);
    expect(d.keys.toSet(), {'document', 'settings'}, reason: 'no legacy "owner" key');
    final doc = d['document']! as Map;
    expect(doc['type'], 'page');
    expect((doc['children']! as List), hasLength(1));
    final settings = d['settings']! as Map;
    expect(settings, {
      'v': boxSettingsVersion,
      'owner': {'kind': 'steward', 'code': _code},
    }, reason: 'no steward.text, no access');
    final s = BoxSettings.read(settings)!;
    expect(s.ownerCode, _code);
    expect(s.stewardLevel(_code), StewardLevel.organize, reason: 'the owner has Organize, with no stored level');
    expect(s.stewardLevel('00000000000000b2'), StewardLevel.read);
    expect(jsonDecode(jsonEncode(d)), d, reason: 'plain JSON');
  });

  test('a steward may not write the content of an AI box', () {
    expect(isStewardWritable('noted.ai', 1), isFalse);
  });

  test('an AI box owner may move it, and nothing else is given by owning it', () {
    final settings = stewardNewAiData(_code)['settings'];
    expect(stewardMoveRefusal(settings, _code, confirmedHere: StewardLevel.read), isNull);
    expect(stewardMoveRefusal(settings, '00000000000000b2', confirmedHere: StewardLevel.organize), isNotNull);
  });

  group('stewardLevelFor (part C)', () {
    const other = '00000000000000b2';
    Map<String, Object?> settings(String level, {String owner = _code}) => {
      'v': boxSettingsVersion,
      'owner': {'kind': 'steward', 'code': owner},
      'steward': {
        'access': {_code: level},
      },
    };

    test('on an AI box a stored write counts as Read, for the owner', () {
      expect(stewardLevelFor(aiBoxTypeId, settings('write'), _code), StewardLevel.read);
      expect(stewardLevelFor('noted.note', settings('write'), _code), StewardLevel.write, reason: 'other types keep Write');
    });

    test('on an AI box a code that does not own it is capped at Read, whatever is stored', () {
      for (final level in ['read', 'write', 'organize']) {
        expect(stewardLevelFor(aiBoxTypeId, settings(level, owner: other), _code), StewardLevel.read, reason: level);
      }
      expect(stewardLevelFor('noted.note', settings('organize', owner: other), _code), StewardLevel.organize);
    });

    test('the owner keeps Organize (implied or stored) and Read; none or an unknown version is Read', () {
      expect(stewardLevelFor(aiBoxTypeId, stewardNewAiData(_code)['settings'], _code), StewardLevel.organize);
      expect(stewardLevelFor(aiBoxTypeId, settings('organize'), _code), StewardLevel.organize);
      expect(stewardLevelFor(aiBoxTypeId, settings('read'), _code), StewardLevel.read);
      expect(stewardLevelFor(aiBoxTypeId, null, _code), StewardLevel.read);
      expect(stewardLevelFor(aiBoxTypeId, {'v': 99}, _code), StewardLevel.read);
    });

    test('the move check and the confirmation use it: a stored write or foreign organize is neither movable nor a B8 question', () {
      for (final s in [settings('write'), settings('organize', owner: other)]) {
        final why = stewardMoveRefusal(s, _code, confirmedHere: StewardLevel.organize, typeId: aiBoxTypeId);
        expect(why, contains('needs Organize'));
        expect(why, isNot(stewardAutoCommitUnconfirmed));
      }
      // Without the type the stored foreign organize would stand (a note box).
      expect(stewardMoveRefusal(settings('organize', owner: other), _code, confirmedHere: StewardLevel.organize), isNull);
    });

    test('a merge where one side removed the owner\'s entry (Organize) and the other kept read stores no entry', () {
      Map<String, Object?> owned(Map<String, String> access) => {
        'v': boxSettingsVersion,
        'owner': {'kind': 'steward', 'code': _code},
        if (access.isNotEmpty) 'steward': {'access': access},
      };
      final base = owned({_code: 'read'});
      final removed = owned({});
      // The other side changed something else, so the merge is a real one.
      final other = owned({_code: 'read', '00000000000000b2': 'write'});
      for (final merged in [mergeBoxSettings(base, removed, other), mergeBoxSettings(base, other, removed)]) {
        final s = BoxSettings.read(merged.value)!;
        expect(s.stewardAccess.containsKey(_code), isFalse, reason: 'implied Organize, not a stored organize');
        expect(s.stewardLevel(_code), StewardLevel.organize);
      }
      final stored = BoxSettings.read(mergeBoxSettings(base, owned({_code: 'organize'}), other).value)!;
      expect(stored.stewardAccess[_code], StewardLevel.organize, reason: 'a side that stored organize keeps it');
    });

    test('boxSettingsWithStewardLevel: Organize removes the owner\'s entry only with ownerOrganizeImplied', () {
      final read = boxSettingsWithStewardLevel(stewardNewAiData(_code)['settings'], _code, StewardLevel.read);
      expect(BoxSettings.read(read)!.stewardAccess, {_code: StewardLevel.read});
      final back = boxSettingsWithStewardLevel(read, _code, StewardLevel.organize, ownerOrganizeImplied: true);
      expect(BoxSettings.read(back)!.stewardAccess, isEmpty);
      expect((back['steward']), isNull);
      expect(BoxSettings.read(back)!.stewardLevel(_code), StewardLevel.organize);
      final stored = boxSettingsWithStewardLevel(read, _code, StewardLevel.organize);
      expect(BoxSettings.read(stored)!.stewardAccess, {_code: StewardLevel.organize}, reason: 'other types keep storing it');
    });
  });

  test('request_writer_code and create_ai_box are steward ops, so an older app refuses them', () {
    expect(aiLinkStewardOps, containsAll(['request_writer_code', 'create_ai_box']));
  });
}
