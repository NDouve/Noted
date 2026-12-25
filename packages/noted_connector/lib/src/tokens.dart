// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show Hmac, sha256;
// ignore: implementation_imports
import 'package:noted_core/src/model/ids.dart' show newId, randomBytesBase64Url;

// The random values this server gives out, and what it keeps of them: a hash,
// never the value.

/// A new random value of 256 bits, base64url: an owner key, a token, a code.
String newToken() => randomBytesBase64Url(32);

/// What is stored of a random value: its SHA-256, in hex.
String hashOf(String value) => sha256.convert(utf8.encode(value)).toString();

/// The SHA-256 of [bytes], in hex.
String hashOfBytes(List<int> bytes) => sha256.convert(bytes).toString();

/// The HMAC-SHA256 of [text] under [key], base64url.
String macOf(String key, String text) => _b64(Hmac(sha256, utf8.encode(key)).convert(utf8.encode(text)).bytes);

/// The PKCE S256 challenge of [verifier] (RFC 7636).
String challengeOf(String verifier) => _b64(sha256.convert(ascii.encode(verifier)).bytes);

/// The refresh and access tokens that follow [refresh]. They depend on nothing
/// else, so a client that lost the answer and asks again gets the same two.
({String refresh, String access}) tokensAfter(String refresh) =>
    (refresh: macOf(refresh, 'noted-connector refresh v1'), access: macOf(refresh, 'noted-connector access v1'));

/// Whether [a] and [b] are the same, comparing every character whatever the
/// answer.
bool sameText(String a, String b) {
  final x = Uint8List.fromList(utf8.encode(a)), y = Uint8List.fromList(utf8.encode(b));
  var diff = x.length ^ y.length;
  for (var i = 0; i < x.length && i < y.length; i++) {
    diff |= x[i] ^ y[i];
  }
  return diff == 0;
}

String _b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

/// A new connection's id. It is no secret: the access log holds it.
String newConnectionId() => newId();
