// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Hmac, sha256;

import '../model/ids.dart' show randomBytesBase64Url;

// Project keys: the phrase a user binds a binder with for AI connections. The
// phrase itself is never stored. One slow derivation per phrase and store salt
// gives a key, and each bound binder keeps a salt of its own and the HMAC of
// that salt under the key. Pure functions; nothing here unlocks data.

/// The PBKDF2 iterations of [deriveProjectKey].
const int projectKeyIterations = 600000;

const int _saltBytes = 16;
const int _keyBytes = 32;

/// The first 32-byte block of PBKDF2-HMAC-SHA256 (RFC 8018).
Uint8List pbkdf2Sha256(List<int> password, List<int> salt, int iterations) {
  if (iterations < 1) throw ArgumentError.value(iterations, 'iterations');
  final mac = Hmac(sha256, password);
  var u = mac.convert([...salt, 0, 0, 0, 1]).bytes;
  final out = Uint8List.fromList(u);
  for (var i = 1; i < iterations; i++) {
    u = mac.convert(u).bytes;
    for (var k = 0; k < _keyBytes; k++) {
      out[k] ^= u[k];
    }
  }
  return out;
}

/// The key [phrase] gives with the grant store's [salt] ([newProjectSalt]):
/// slow on purpose, so run it in its own isolate. Throws a [FormatException]
/// that names no value if [salt] isn't one.
Uint8List deriveProjectKey(String phrase, String salt, {int iterations = projectKeyIterations}) {
  final s = _decode(salt, _saltBytes);
  if (s == null) throw const FormatException('Not a project key salt.');
  return pbkdf2Sha256(sha256.convert(utf8.encode(phrase)).bytes, s, iterations);
}

/// A new random secret for [projectCacheId]: 32 bytes, kept in memory only.
Uint8List newProjectCacheSecret() => base64Url.decode(base64Url.normalize(randomBytesBase64Url(32)));

/// The name a derived key has in a memory cache: the HMAC-SHA256 of
/// [connectionId], [salt] and [phrase] under [secret] ([newProjectCacheSecret]).
/// So the cache never holds the phrase, and no connection can tell from the time
/// a call takes that another has sent the same phrase.
String projectCacheId(Uint8List secret, {required String connectionId, required String phrase, required String salt}) =>
    base64Url.encode(Hmac(sha256, secret).convert(utf8.encode(jsonEncode([connectionId, salt, phrase]))).bytes);

/// A new random salt, for a grant store or a binding: 16 bytes, base64url.
String newProjectSalt() => randomBytesBase64Url(_saltBytes);

/// Whether [salt] is a salt as [newProjectSalt] makes them.
bool isProjectSalt(String salt) => _decode(salt, _saltBytes) != null;

/// Whether [hash] is a verifier as [projectKeyHash] makes them.
bool isProjectKeyHash(String hash) => _decode(hash, _keyBytes) != null;

/// What a binding stores of [key]: the HMAC-SHA256 of the binding's own [salt]
/// under it, base64url.
String projectKeyHash(Uint8List key, String salt) {
  final s = _decode(salt, _saltBytes);
  if (s == null) throw const FormatException('Not a project key salt.');
  return base64Url.encode(Hmac(sha256, key).convert(s).bytes).replaceAll('=', '');
}

/// Whether [key] is the one [hash] was made from with [salt]. The MAC is worked
/// out and every byte compared whatever the answer; a malformed [salt] or
/// [hash] never matches.
bool projectKeyMatches(Uint8List key, {required String salt, required String hash}) {
  final s = _decode(salt, _saltBytes);
  final h = _decode(hash, _keyBytes);
  final mac = Hmac(sha256, key).convert(s ?? Uint8List(_saltBytes)).bytes;
  final want = h ?? Uint8List(_keyBytes);
  var diff = s == null || h == null ? 1 : 0;
  for (var i = 0; i < _keyBytes; i++) {
    diff |= mac[i] ^ want[i];
  }
  return diff == 0;
}

Uint8List? _decode(String text, int length) {
  try {
    final bytes = base64Url.decode(base64Url.normalize(text));
    return bytes.length == length ? bytes : null;
  } on FormatException {
    return null;
  }
}
