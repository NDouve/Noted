// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_core/noted_core.dart';

import 'support.dart';

void main() {
  const codec = EncryptedCodec();

  group('shape', () {
    test('round-trips through encode and decode', () async {
      final (data, _) = await sealedData(inner: noteInner('x'));
      final text = jsonEncode(codec.encode(data));
      final back = codec.decode(jsonDecode(text), 1);
      expect(jsonEncode(codec.encode(back)), text);
      expect(back.kid, data.kid);
      expect(back.kdf, data.kdf);
      expect(back.wrap, data.wrap);
      expect(back.body, data.body);
    });

    test('unknown keys are kept as written, at the top and inside kdf, wrap and body', () async {
      final (data, _) = await sealedData(inner: noteInner('x'));
      final json = jsonDecode(jsonEncode(codec.encode(data))) as Map<String, Object?>;
      json['future'] = {'a': 1};
      (json['kdf']! as Map)['extra'] = 'k';
      (json['wrap']! as Map)['extra'] = 'w';
      (json['body']! as Map)['extra'] = 'b';
      final back = codec.decode(json, 1);
      final again = jsonDecode(jsonEncode(codec.encode(back))) as Map<String, Object?>;
      expect(again['future'], {'a': 1});
      expect((again['kdf']! as Map)['extra'], 'k');
      expect((again['wrap']! as Map)['extra'], 'w');
      expect((again['body']! as Map)['extra'], 'b');
      // An edit keeps them too.
      final edited = codec.encode(back.withBody(data.body!)) as Map<String, Object?>;
      expect(edited['future'], {'a': 1});
      // Unknown kdf keys never enter the wrap AAD.
      expect(back.kdf.aadString, data.kdf.aadString);
    });

    test('bad shapes throw', () async {
      final (data, _) = await sealedData(inner: noteInner('x'));
      Map<String, Object?> good() => jsonDecode(jsonEncode(codec.encode(data))) as Map<String, Object?>;
      final bad = <Object?>[
        null,
        'text',
        <Object?>[],
        good()..remove('scope'),
        good()..['scope'] = 'elsewhere',
        good()..['scope'] = 'binder:',
        good()..remove('kid'),
        good()..['kid'] = 'short',
        good()..remove('kdf'),
        good()..['kdf'] = <String, Object?>{...(good()['kdf']! as Map<String, Object?>), 'alg': 'scrypt'},
        good()..['kdf'] = <String, Object?>{...(good()['kdf']! as Map<String, Object?>), 'v': 16},
        good()..['kdf'] = <String, Object?>{...(good()['kdf']! as Map<String, Object?>), 'm': '64'},
        good()..['kdf'] = <String, Object?>{...(good()['kdf']! as Map<String, Object?>), 'salt': 7},
        good()..remove('wrap'),
        good()..['wrap'] = <String, Object?>{...(good()['wrap']! as Map<String, Object?>), 'alg': 'aes256gcm'},
        good()..['wrap'] = <String, Object?>{...(good()['wrap']! as Map<String, Object?>), 'n': 'AAAA'},
        good()..['body'] = 'cipher',
        good()..['body'] = <String, Object?>{...(good()['body']! as Map<String, Object?>), 'c': null},
      ];
      for (final b in bad) {
        expect(() => codec.decode(b, 1), throwsFormatException, reason: '$b');
      }
    });

    test('the snapshot is the same fixed text for every box', () async {
      final (a, _) = await sealedData(inner: noteInner('first secret'));
      final (b, _) = await sealedData(inner: noteInner('another'));
      final (c, _) = await sealedData();
      expect(codec.snapshotText(a), 'Encrypted box');
      expect(codec.snapshotText(b), 'Encrypted box');
      expect(codec.snapshotText(c), 'Encrypted box');
    });

    test('no picture is ever stored, and one in its header goes with the next write (invariant 3)', () async {
      final (a, _) = await sealedData(inner: noteInner('x'));
      expect(codec.snapshotPicture(a), isNull);
      final box = encryptedRecord('e', a);
      expect(box.noted.containsKey('picture'), isFalse);
      final fields = box.fields.set('noted', box.noted.set('picture', RawJson.encode('AAAA')).toRaw());
      final odd = BoxRecord.tryRead(fields, fields.toRaw())!;
      expect(odd.picture, 'AAAA');
      expect(commitBox(odd, codec, a).noted.containsKey('picture'), isFalse);
    });

    test('an AI sees a placeholder', () async {
      final (a, _) = await sealedData(inner: noteInner('x'));
      final exposure = codec.aiExposure(a);
      expect(exposure, isA<AiPlaceholder>());
      expect((exposure as AiPlaceholder).label, 'Encrypted box');
    });

    test('empty exactly while there is no body', () async {
      final (fresh, key) = await sealedData();
      expect(codec.isEmpty(fresh), isTrue);
      final (withBody, _) = await sealedData(inner: noteInner(''));
      expect(codec.isEmpty(withBody), isFalse, reason: 'an empty document is still a body');
      key.destroy();
    });

    test('create is refused: a box is made with its keys', () {
      expect(codec.create, throwsUnsupportedError);
    });

    test('the type is the encrypted type the core already skips', () async {
      final (a, _) = await sealedData(inner: noteInner('x'));
      expect(isEncryptedBox(encryptedRecord('e', a)), isTrue);
    });
  });

  group('merge', () {
    // base -> a body edit on one side, a rewrap on the other.
    Future<(EncryptedBoxData, EncryptedBoxData, EncryptedBoxData)> rewrapAndEdit() async {
      final (base, key) = await sealedData(inner: noteInner('base'));
      final edited = base.withBody(sealBodyFor(key, base, 'edited'));
      final (other, _) = await sealedData(scope: 'binder:b1');
      final rewrapped = base.withWrap(scope: 'binder:b1', kdf: other.kdf, wrap: other.wrap);
      return (base, edited, rewrapped);
    }

    test('a rewrap against an edit merges, both directions, without decrypting', () async {
      final (base, edited, rewrapped) = await rewrapAndEdit();
      for (final (mine, theirs) in [(edited, rewrapped), (rewrapped, edited)]) {
        final r = codec.merge(base, mine, theirs);
        expect(r, isA<Merged<EncryptedBoxData>>());
        final m = (r as Merged<EncryptedBoxData>).data;
        expect(m.body, edited.body);
        expect(m.scope, 'binder:b1');
        expect(m.kdf, rewrapped.kdf);
        expect(m.wrap, rewrapped.wrap);
        expect(m.kid, base.kid);
      }
    });

    test('two body edits conflict', () async {
      final (base, key) = await sealedData(inner: noteInner('base'));
      final a = base.withBody(sealBodyFor(key, base, 'a'));
      final b = base.withBody(sealBodyFor(key, base, 'b'));
      expect(codec.merge(base, a, b), isA<Conflicted<EncryptedBoxData>>());
    });

    test('two rewraps conflict', () async {
      final (base, _) = await sealedData(inner: noteInner('base'));
      final (o1, _) = await sealedData(scope: 'binder:b1');
      final (o2, _) = await sealedData(scope: 'binder:b2');
      final a = base.withWrap(scope: 'binder:b1', kdf: o1.kdf, wrap: o1.wrap);
      final b = base.withWrap(scope: 'binder:b2', kdf: o2.kdf, wrap: o2.wrap);
      expect(codec.merge(base, a, b), isA<Conflicted<EncryptedBoxData>>());
    });

    test('a side that changed both its wrap and its body conflicts', () async {
      final (base, edited, rewrapped) = await rewrapAndEdit();
      final both = rewrapped.withBody(edited.body!);
      expect(codec.merge(base, both, edited), isA<Conflicted<EncryptedBoxData>>());
    });

    test('another kid conflicts', () async {
      final (base, edited, _) = await rewrapAndEdit();
      final (stranger, _) = await sealedData(inner: noteInner('x'));
      expect(codec.merge(base, edited, stranger), isA<Conflicted<EncryptedBoxData>>());
    });

    test('an unknown key changed on either side conflicts', () async {
      final (base, edited, rewrapped) = await rewrapAndEdit();
      final odd = codec.decode({...rewrapped.json, 'future': 1}, 1);
      expect(codec.merge(base, edited, odd), isA<Conflicted<EncryptedBoxData>>());
    });
  });
}
