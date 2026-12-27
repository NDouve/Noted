// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_encrypted/src/seal.dart';

import 'support.dart';

void main() {
  const codec = EncryptedCodec();

  test('a wrong passphrase fails to unwrap', () async {
    final (data, _) = await sealedData(passphrase: 'right passphrase', inner: noteInner('x'));
    final wrong = await fakeKek('wrong passphrase', data.kdf);
    expect(() => unwrapDataKey(wrong, data), throwsA(isA<SealException>()));
    final right = await fakeKek('right passphrase', data.kdf);
    expect(unwrapDataKey(right, data).bytes, hasLength(32));
  });

  group('a changed byte fails', () {
    late EncryptedBoxData data;
    late SecretKeyData dataKey;
    late SecretKeyData kek;

    setUp(() async {
      final made = await sealedData(passphrase: 'pass phrase 1', inner: noteInner('secret text'));
      data = made.$1;
      dataKey = made.$2;
      kek = await fakeKek('pass phrase 1', data.kdf);
    });

    // [b64text] with its byte at [index] flipped.
    String flip(String b64text, int index) {
      final bytes = unb64(b64text);
      bytes[index] ^= 0x01;
      return b64(bytes);
    }

    Map<String, Object?> json() => jsonDecode(jsonEncode(codec.encode(data))) as Map<String, Object?>;

    test('in body', () {
      final j = json();
      final body = j['body']! as Map<String, Object?>;
      body['c'] = flip(body['c']! as String, 3);
      final d = codec.decode(j, 1);
      final key = unwrapDataKey(kek, d);
      expect(() => openBody(key, d.body!, d.kid), throwsA(isA<SealException>()));
    });

    test('in the body tag', () {
      final j = json();
      final body = j['body']! as Map<String, Object?>;
      final c = body['c']! as String;
      body['c'] = flip(c, unb64(c).length - 1);
      final d = codec.decode(j, 1);
      expect(() => openBody(unwrapDataKey(kek, d), d.body!, d.kid), throwsA(isA<SealException>()));
    });

    test('in wrap', () {
      final j = json();
      final wrap = j['wrap']! as Map<String, Object?>;
      wrap['c'] = flip(wrap['c']! as String, 0);
      expect(() => unwrapDataKey(kek, codec.decode(j, 1)), throwsA(isA<SealException>()));
    });

    test('in scope', () {
      final j = json()..['scope'] = 'binder:other';
      expect(() => unwrapDataKey(kek, codec.decode(j, 1)), throwsA(isA<SealException>()));
    });

    test('in kid', () {
      final j = json()..['kid'] = flip(data.kid, 2);
      expect(() => unwrapDataKey(kek, codec.decode(j, 1)), throwsA(isA<SealException>()));
    });

    test('in kdf', () {
      for (final change in <Map<String, Object?>>[
        {'m': data.kdf.memory + 8},
        {'t': data.kdf.iterations + 1},
        {'salt': flip(data.kdf.salt, 0)},
      ]) {
        final j = json();
        j['kdf'] = <String, Object?>{...(j['kdf']! as Map<String, Object?>), ...change};
        // The same KEK (as if derived with the old parameters) fails: the
        // parameters are bound to the wrap.
        expect(() => unwrapDataKey(kek, codec.decode(j, 1)), throwsA(isA<SealException>()), reason: '$change');
      }
    });

    test('a body moved to another box (another kid) fails', () async {
      final (other, _) = await sealedData(passphrase: 'pass phrase 1', kdf: data.kdf, inner: noteInner('y'));
      expect(openBody(dataKey, data.body!, data.kid)['type'], 'noted.note');
      expect(() => openBody(dataKey, data.body!, other.kid), throwsA(isA<SealException>()));
    });
  });

  test('the wrap AAD is exact for a fixed vector', () {
    final kdf = KdfParams.read({
      'alg': 'argon2id',
      'v': 19,
      'm': 65536,
      't': 3,
      'p': 1,
      'salt': 'AAECAwQFBgcICQoLDA0ODw',
      'later': 'never in the AAD',
    });
    expect(
      wrapAad('binder:0123456789abcdef', 'EBESExQVFhcYGRobHB0eHw', kdf),
      'noted.encrypted/1/wrap|binder:0123456789abcdef|EBESExQVFhcYGRobHB0eHw|argon2id|19|65536|3|1|AAECAwQFBgcICQoLDA0ODw',
    );
    expect(bodyAad('EBESExQVFhcYGRobHB0eHw'), 'noted.encrypted/1/body|EBESExQVFhcYGRobHB0eHw');
  });

  test('padding: a 4-byte length, zeros to the next 256 bytes', () {
    expect(pad([]).length, 256);
    expect(pad(List.filled(252, 1)).length, 256);
    expect(pad(List.filled(253, 1)).length, 512);
    expect(pad(List.filled(1000, 1)).length, 1024);
    final p = pad(utf8.encode('abc'));
    expect(p.sublist(0, 4), [0, 0, 0, 3]);
    expect(p.sublist(7).every((b) => b == 0), isTrue);
    expect(utf8.decode(unpad(p)), 'abc');
    expect(() => unpad([0, 0, 1, 0, 1]), throwsA(isA<SealException>()));
  });

  test('ciphertext length shows only the size bucket', () async {
    final key = newDataKey();
    final short = sealBody(key, noteInner('a'), newKid());
    final longer = sealBody(key, noteInner('a much longer line of text'), newKid());
    expect(unb64(short.cipherText).length, 256 + 16);
    expect(unb64(longer.cipherText).length, 256 + 16);
  });

  test('10,000 seals give distinct nonces', () {
    final key = newDataKey();
    final kid = newKid();
    final seen = <String>{};
    for (var i = 0; i < 10000; i++) {
      seen.add(sealBody(key, 'x', kid).nonce);
    }
    expect(seen, hasLength(10000));
  });

  test('a sealed body opens to its plaintext', () async {
    final (data, key) = await sealedData(inner: noteInner('round trip'));
    final inner = openBody(key, data.body!, data.kid);
    expect(inner['type'], 'noted.note');
    expect(inner['dataVersion'], 1);
    expect(jsonEncode(inner['data']), jsonEncode(noteDoc('round trip')));
  });

  // RFC 9106 section 5.3. Run on the VM and with `--platform chrome` (dart2js
  // 64-bit arithmetic), design N12.
  test('Argon2id matches the RFC 9106 known answer', () async {
    final algorithm = DartArgon2id(parallelism: 4, memory: 32, iterations: 3, hashLength: 32);
    final key = await algorithm.deriveKey(
      secretKey: SecretKey(List<int>.filled(32, 1)),
      nonce: List<int>.filled(16, 2),
      optionalSecret: List<int>.filled(8, 3),
      associatedData: List<int>.filled(12, 4),
    );
    final hex = (await key.extractBytes()).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    expect(hex, '0d640df58d78766c08c037a34a8b53c9d01ef0452d75b65eb52520e96b01e659');
  });

  group('the checked-in fixture (shared with noted_mcp)', () {
    // The fixture was written by a separate Python implementation of the
    // format (not checked in); this test shows only that this module opens it.
    test('the checked-in fixture opens with its passphrase through the real Argon2id', () async {
      final f = readFixture();
      final data = codec.decode(f['data'], 1);
      final kek = SecretKeyData(await deriveKekBytes(DeriveRequest.of(f['passphrase']! as String, data.kdf)));
      final inner = openBody(unwrapDataKey(kek, data), data.body!, data.kid);
      expect(inner['type'], 'noted.note');
      expect(jsonEncode(inner['data']), contains(f['marker']! as String));
    });

    test('a fresh seal has the same shape', () async {
      final f = readFixture();
      final fixture = (f['data']! as Map).cast<String, Object?>();
      final (fresh, _) = await sealedData(inner: noteInner(f['marker']! as String));
      final json = jsonDecode(jsonEncode(codec.encode(fresh))) as Map<String, Object?>;
      Set<String> keys(Object? m) => (m! as Map).keys.cast<String>().toSet();
      expect(keys(json), keys(fixture));
      for (final k in ['kdf', 'wrap', 'body']) {
        expect(keys(json[k]), keys(fixture[k]), reason: k);
      }
      int len(Object? m, String k) => unb64((m! as Map)[k]! as String).length;
      expect(unb64(json['kid']! as String).length, unb64(fixture['kid']! as String).length);
      expect(len(json['kdf'], 'salt'), len(fixture['kdf'], 'salt'));
      expect(len(json['wrap'], 'n'), len(fixture['wrap'], 'n'));
      expect(len(json['wrap'], 'c'), len(fixture['wrap'], 'c'));
      expect(len(json['body'], 'n'), len(fixture['body'], 'n'));
      expect(len(json['body'], 'c'), len(fixture['body'], 'c'));
    });
  });

  // The check settles conflicts and an open shows the body: they must agree.
  test('the body tag check answers as an open does, and decrypts nothing', () {
    final key = newDataKey();
    final kid = newKid();
    final body = sealBody(key, bodyPlaintext('noted.note', 1, '{"document":{}}'), kid);
    SealedField flipped(String name, int at) {
      final bytes = List<int>.of(unb64(body.json[name]! as String));
      bytes[at < 0 ? bytes.length + at : at] ^= 1;
      return SealedField.read({...body.json, name: b64(bytes)});
    }

    final cases = <String, (SecretKeyData, SealedField, String, bool)>{
      'good': (key, body, kid, true),
      'the tag': (key, flipped('c', -1), kid, false),
      'the ciphertext': (key, flipped('c', 0), kid, false),
      'the nonce, its first part': (key, flipped('n', 0), kid, false),
      'the nonce, its last part': (key, flipped('n', -1), kid, false),
      'the associated data': (key, body, newKid(), false),
      'another data key': (newDataKey(), body, kid, false),
    };
    for (final MapEntry(key: name, value: (k, b, id, good)) in cases.entries) {
      debugSealCounters.reset();
      expect(bodyAuthentic(k, b, id), good, reason: name);
      expect(debugSealCounters.decryptions, 0, reason: name);
      var opens = true;
      try {
        openBody(k, b, id);
      } on SealException {
        opens = false;
      }
      expect(opens, good, reason: 'an open: $name');
    }
  });

  test('the remembered-KEK key name hides the scope', () {
    final kdf = KdfParams.create(salt: List<int>.filled(16, 7));
    final name = rememberKeyName('binder:secret-binder', kdf);
    expect(name, startsWith('noted.enc.kek.'));
    expect(name, isNot(contains('secret')));
    expect(rememberKeyName('binder:secret-binder', kdf), name);
    expect(rememberKeyName(appScope, kdf), isNot(name));
  });

  test('the module derives with Argon2id: the same KEK as the library directly', () async {
    final kdf = KdfParams.create(salt: List<int>.filled(16, 9), memory: 64, iterations: 1);
    final viaModule = await deriveKekBytes(DeriveRequest.of('pass', kdf));
    final direct = await const DartArgon2id(parallelism: 1, memory: 64, iterations: 1, hashLength: 32)
        .deriveKey(secretKey: SecretKey(utf8.encode('pass')), nonce: List<int>.filled(16, 9));
    expect(viaModule, await direct.extractBytes());
  });
}
