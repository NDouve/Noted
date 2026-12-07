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

  test('request_writer_code and create_ai_box are steward ops, so an older app refuses them', () {
    expect(aiLinkStewardOps, containsAll(['request_writer_code', 'create_ai_box']));
  });
}
