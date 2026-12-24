// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

String _hex(List<int> b) => [for (final x in b) x.toRadixString(16).padLeft(2, '0')].join();

void main() {
  test('PBKDF2-HMAC-SHA256 gives the published vectors', () {
    String derive(int n) => _hex(pbkdf2Sha256(utf8.encode('password'), utf8.encode('salt'), n));
    expect(derive(1), '120fb6cffcf8b32c43e7225256c4f837a86548c92ccc35480805987cb70be17b');
    expect(derive(4096), 'c5e478d59288c841aa530db6845c4c8d962893a001ce4e11a4963873aa98134a');
    expect(projectKeyIterations, 600000);
  });

  test('a key matches its own verifier only: not another phrase\'s, salt\'s or binding\'s', () {
    final store = newProjectSalt(), a = newProjectSalt(), b = newProjectSalt();
    expect({store, a, b}, hasLength(3));
    Uint8List key(String phrase, [String? salt]) => deriveProjectKey(phrase, salt ?? store, iterations: 2);
    final hash = projectKeyHash(key('blue otter'), a);
    expect(projectKeyMatches(key('blue otter'), salt: a, hash: hash), isTrue);
    expect(projectKeyMatches(key('Blue otter'), salt: a, hash: hash), isFalse);
    expect(projectKeyMatches(key('blue otter '), salt: a, hash: hash), isFalse);
    expect(projectKeyMatches(key('blue otter', b), salt: a, hash: hash), isFalse);
    expect(projectKeyMatches(key('blue otter'), salt: b, hash: hash), isFalse);
    // Each binding's verifier is its own, so equal phrases don't show.
    expect(projectKeyHash(key('blue otter'), b), isNot(hash));
    // One byte off, at the end or the start, is no match.
    final bytes = base64Url.decode('$hash=');
    for (final i in [0, bytes.length - 1]) {
      final off = Uint8List.fromList(bytes)..[i] ^= 1;
      expect(projectKeyMatches(key('blue otter'), salt: a, hash: base64Url.encode(off).replaceAll('=', '')), isFalse);
    }
  });

  test('a cache id is one connection\'s for one phrase and salt under one secret', () {
    final secret = newProjectCacheSecret(), salt = newProjectSalt();
    expect(secret, hasLength(32));
    String id(String phrase, {Uint8List? under, String? s, String c = 'c1'}) =>
        projectCacheId(under ?? secret, connectionId: c, phrase: phrase, salt: s ?? salt);
    expect(id('blue otter'), id('blue otter'));
    expect({
      id('blue otter'),
      id('Blue otter'),
      id('blue otter', c: 'c2'),
      id('blue otter', s: newProjectSalt()),
      id('blue otter', under: newProjectCacheSecret()),
    }, hasLength(5));
    expect(base64Url.decode(id('blue otter')), hasLength(32));
  });

  test('a malformed salt or verifier never matches, and an error names no value', () {
    final salt = newProjectSalt(), key = deriveProjectKey('otter', salt, iterations: 1);
    final hash = projectKeyHash(key, salt);
    for (final bad in ['', 'x', '$salt$salt', '$salt=', 'not base64!!', salt.substring(1)]) {
      expect(isProjectSalt(bad), isFalse, reason: bad);
      expect(projectKeyMatches(key, salt: bad, hash: hash), isFalse);
      expect(
        () => deriveProjectKey('blue otter', bad, iterations: 1),
        throwsA(isA<FormatException>().having((e) => '$e', 'text', isNot(contains('otter')))),
      );
    }
    for (final bad in ['', 'x', '$hash$hash', hash.substring(2)]) {
      expect(isProjectKeyHash(bad), isFalse);
      expect(projectKeyMatches(key, salt: salt, hash: bad), isFalse);
    }
    expect(isProjectSalt(salt) && isProjectKeyHash(hash), isTrue);
  });
}
