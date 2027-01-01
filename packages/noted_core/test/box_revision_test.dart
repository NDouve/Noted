// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

// Content revisions and the link fields that carry them (run 2026-12-13-01,
// task 7).
void main() {
  Map<String, Object?> doc(String text) => {
    'document': {
      'type': 'page',
      'children': [
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': text},
            ],
          },
        },
      ],
    },
  };

  group('boxContentRevision', () {
    test('is 16 lowercase hex characters, the same for the same content and different for different content', () {
      final a = boxContentRevision(doc('one'));
      expect(a, matches(RegExp(r'^[0-9a-f]{16}$')));
      expect(boxContentRevision(doc('one')), a);
      expect(boxContentRevision(doc('two')), isNot(a));
    });

    test('does not depend on key order', () {
      expect(boxContentRevision({'a': 1, 'b': 2, 'owner': 'x'}), boxContentRevision({'owner': 'x', 'b': 2, 'a': 1}));
    });

    test('leaves out the top-level settings, and nothing else', () {
      final plain = doc('one');
      final withSettings = {
        ...plain,
        'settings': {'v': 1, 'access': {}},
      };
      expect(boxContentRevision(withSettings), boxContentRevision(plain));
      // A nested key called settings is content.
      expect(
        boxContentRevision({'document': {'settings': 1}}),
        isNot(boxContentRevision({'document': <String, Object?>{}})),
      );
      expect(boxContentRevision({...plain, 'owner': 'x'}), isNot(boxContentRevision(plain)));
    });

    test('is one fixed value for content with a double, non-ASCII text and nested keys (regression guard)', () {
      // The first 16 hex characters of the SHA-256 (computed outside Dart, by
      // sha256sum) of the UTF-8 text {"n":[1,2.0],"z":{"a":"héllo €","b":1.5}}:
      // a change of the canonical form (key order, number or text encoding)
      // changes every revision an AI holds, so it must be a deliberate one.
      expect(
        boxContentRevision({
          'z': {'b': 1.5, 'a': 'héllo €'},
          'n': [1, 2.0],
        }),
        '17037a6f345d0e6f',
      );
    });

    test('is the first 16 characters of the SHA-256 of the canonical JSON', () {
      expect(boxContentRevision({'b': 1, 'a': [1, 2]}), aiKeyHash('{"a":[1,2],"b":1}').substring(0, 16));
    });
  });

  group('the link fields of task 7', () {
    test('a write_box request carries expect_revision, and leaves it out when there is none', () {
      const withRev = AiLinkWriteBox(
        code: 'c',
        session: 's',
        box: 'b',
        mode: AiLinkMode.replace,
        content: 'x',
        expectRevision: '0123456789abcdef',
      );
      final back = AiLinkRequest.parse(withRev.encode()) as AiLinkWriteBox;
      expect(back.expectRevision, '0123456789abcdef');
      expect(jsonDecode(withRev.encode()), containsPair('expect_revision', '0123456789abcdef'));
      const without = AiLinkWriteBox(code: 'c', session: 's', box: 'b', mode: AiLinkMode.replace, content: 'x');
      expect(jsonDecode(without.encode()), isNot(contains('expect_revision')));
      expect((AiLinkRequest.parse(without.encode()) as AiLinkWriteBox).expectRevision, isNull);
    });

    test('an expect_revision that is not text, or too long, is malformed', () {
      Object? line(Object? v) => jsonEncode({
        'noted': 'ai-link/3',
        'op': 'write_box',
        'code': 'c',
        'session': 's',
        'box': 'b',
        'mode': 'replace',
        'content': 'x',
        'expect_revision': v,
      });
      expect(AiLinkRequest.parse('${line(3)}'), isA<AiLinkMalformed>());
      expect(AiLinkRequest.parse('${line('a' * 65)}'), isA<AiLinkMalformed>());
      expect(AiLinkRequest.parse('${line(null)}'), isA<AiLinkWriteBox>());
    });

    test('a written answer carries the revision, absent when there is none', () {
      final line = const AiLinkWritten(box: 'b', revision: 'abcdef0123456789').encode();
      final back = AiLinkResponse.decode(line) as AiLinkWritten;
      expect(back.revision, 'abcdef0123456789');
      expect(const AiLinkWritten(box: 'b').encode(), '{"ok":true,"box":"b"}');
      expect((AiLinkResponse.decode('{"ok":true,"box":"b"}') as AiLinkWritten).revision, isNull);
    });

    test('stale and not_supported are codes on the wire', () {
      expect(AiLinkCode.fromWire('stale'), AiLinkCode.stale);
      expect(AiLinkCode.fromWire('not_supported'), AiLinkCode.notSupported);
      final back = AiLinkResponse.decode(AiLinkResponse.error(AiLinkCode.stale).encode()) as AiLinkError;
      expect(back.code, AiLinkCode.stale);
    });

    test('the stale text names the revision, and the revision can be read back from it', () {
      final text = aiStaleText('abcdef0123456789');
      expect(text, contains('abcdef0123456789'));
      expect(aiStaleRevisionIn(text), 'abcdef0123456789');
      expect(aiStaleText(null), aiStaleUnsavedText);
      expect(aiStaleRevisionIn(aiStaleUnsavedText), isNull);
      expect(aiStaleRevisionIn('(now revision NOTHEX)'), isNull);
    });

    test('the proof line lists features when it has any, and an older line has none', () {
      final secret = List<int>.generate(32, (i) => i);
      final c = aiLinkBase64(List<int>.filled(32, 9));
      final line = aiLinkProofLine(secret, c, 5123, features: aiLinkFeatures);
      expect(readAiLinkFeatures(line), {aiLinkFeatureRevision, aiLinkFeatureEntry, aiLinkFeatureAlias, aiLinkFeatureGrants, aiLinkFeatureCorrect, aiLinkFeatureRevisionAppend});
      expect(readAiLinkProof(line), isNotNull, reason: 'the proof still reads');
      final plain = aiLinkProofLine(secret, c, 5123);
      expect(plain, isNot(contains('features')));
      expect(readAiLinkFeatures(plain), isEmpty);
      expect(readAiLinkFeatures('not json'), isEmpty);
      expect(readAiLinkFeatures('{"features":"revision1"}'), isEmpty);
      expect(readAiLinkFeatures('{"features":["revision1",3]}'), {'revision1'});
    });
  });
}
