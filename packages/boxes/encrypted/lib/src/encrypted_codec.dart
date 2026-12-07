// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter/foundation.dart' show kDebugMode, visibleForTesting;

import 'package:noted_core/noted_core.dart';

/// The type id of the encrypted box (0009).
const String encryptedBoxTypeId = 'noted.encrypted';

/// The snapshot of every encrypted box: the same fixed text, so it says
/// nothing about the content.
const String encryptedSnapshot = 'Encrypted box';

/// The scope of a box on a standalone page: the app-wide passphrase (0029).
const String appScope = 'app';

/// The scope of a box created in the binder [binderId]: that binder's
/// passphrase (0029).
String binderScope(String binderId) => 'binder:$binderId';

/// Whether [scope] is a scope this build knows the shape of.
bool isValidScope(String scope) =>
    scope == appScope || (scope.startsWith('binder:') && scope.length > 'binder:'.length);

/// The cipher named in `wrap` and `body`.
const String cipherName = 'xchacha20poly1305';

/// Base64url without padding, as the data format stores bytes.
String b64(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

/// Bytes from [text], base64url with or without padding. Throws a
/// [FormatException] if it isn't.
List<int> unb64(String text) => base64Url.decode(base64Url.normalize(text));

/// Tests only: accepts parameters below the floor (fast fixtures). The
/// ceiling still applies. Ignored in release and profile builds.
@visibleForTesting
bool debugAllowWeakKdf = false;

/// The key derivation of a scope: Argon2id with its parameters and salt
/// (`kdf`). Keys this build doesn't know are kept as written and never enter
/// any associated data.
final class KdfParams {
  const KdfParams._(this.json, this.memory, this.iterations, this.parallelism, this.salt);

  /// New parameters with [salt] (16 random bytes) and the given cost.
  factory KdfParams.create({
    required List<int> salt,
    int memory = defaultMemory,
    int iterations = defaultIterations,
    int parallelism = 1,
  }) {
    final s = b64(salt);
    return KdfParams._(
      {'alg': 'argon2id', 'v': version, 'm': memory, 't': iterations, 'p': parallelism, 'salt': s},
      memory,
      iterations,
      parallelism,
      s,
    );
  }

  /// Reads a stored `kdf` object. Throws a [FormatException] for any other
  /// shape.
  factory KdfParams.read(Object? json) {
    if (json is! Map<String, Object?>) throw const FormatException('kdf is not an object');
    final m = json['m'], t = json['t'], p = json['p'], salt = json['salt'];
    if (json['alg'] != 'argon2id' || json['v'] != version) {
      throw const FormatException('unknown kdf');
    }
    if (m is! int || t is! int || p is! int || m < 8 * p || t < 1 || p < 1) {
      throw const FormatException('bad kdf parameters');
    }
    if (salt is! String || unb64(salt).length < 8) throw const FormatException('bad salt');
    return KdfParams._(Map<String, Object?>.of(json), m, t, p, salt);
  }

  /// The Argon2id version this build reads and writes (0x13).
  static const int version = 19;

  /// The default memory cost in KiB (design N12).
  static const int defaultMemory = 65536;

  /// The default number of passes.
  static const int defaultIterations = 3;

  /// The stored object, unknown keys included.
  final Map<String, Object?> json;

  /// Memory in KiB (`m`).
  final int memory;

  /// Passes (`t`).
  final int iterations;

  /// Lanes (`p`).
  final int parallelism;

  /// The salt as stored (base64url).
  final String salt;

  List<int> get saltBytes => unb64(salt);

  /// Whether this build derives a key with these parameters (review N3). The
  /// floor is the design's (m 47104 KiB with 1 pass, or m 19456 KiB with 2);
  /// the ceiling keeps a synced box from exhausting memory or time: 1 GiB,
  /// 10 passes, 8 lanes. A box outside them is never derived for: it shows
  /// that it can't be opened on this device.
  bool get withinBounds {
    if (memory > maxMemory || iterations > maxIterations || parallelism > maxParallelism) return false;
    if (kDebugMode && debugAllowWeakKdf) return true;
    return (memory >= 47104 && iterations >= 1) || (memory >= 19456 && iterations >= 2);
  }

  /// The ceiling on memory, in KiB (1 GiB).
  static const int maxMemory = 1048576;
  static const int maxIterations = 10;
  static const int maxParallelism = 8;

  /// The known fields in a fixed order, decimal integers:
  /// `argon2id|19|<m>|<t>|<p>|<salt as stored>`. Part of the wrap AAD and the
  /// key of a cached or remembered KEK.
  String get aadString => 'argon2id|$version|$memory|$iterations|$parallelism|$salt';

  /// Same parameters and salt (unknown keys aside).
  @override
  bool operator ==(Object other) => other is KdfParams && other.aadString == aadString;

  @override
  int get hashCode => aadString.hashCode;
}

/// One XChaCha20-Poly1305 result as stored (`wrap` or `body`): the 24-byte
/// nonce and the ciphertext followed by its 16-byte tag. Unknown keys are kept
/// as written.
final class SealedField {
  const SealedField._(this.json, this.nonce, this.cipherText);

  factory SealedField.create({required List<int> nonce, required List<int> cipherTextAndTag}) {
    final n = b64(nonce);
    final c = b64(cipherTextAndTag);
    return SealedField._({'alg': cipherName, 'n': n, 'c': c}, n, c);
  }

  /// Reads a stored `wrap` or `body` object. Throws a [FormatException] for
  /// any other shape.
  factory SealedField.read(Object? json) {
    if (json is! Map<String, Object?>) throw const FormatException('not an object');
    final n = json['n'], c = json['c'];
    if (json['alg'] != cipherName || n is! String || c is! String) {
      throw const FormatException('unknown cipher');
    }
    if (unb64(n).length != 24 || unb64(c).length < 16) throw const FormatException('bad sealed field');
    return SealedField._(Map<String, Object?>.of(json), n, c);
  }

  final Map<String, Object?> json;

  /// The nonce as stored (base64url).
  final String nonce;

  /// The ciphertext and tag as stored (base64url).
  final String cipherText;

  List<int> get nonceBytes => unb64(nonce);

  List<int> get cipherTextBytes => unb64(cipherText);

  @override
  bool operator ==(Object other) =>
      other is SealedField && other.nonce == nonce && other.cipherText == cipherText;

  @override
  int get hashCode => Object.hash(nonce, cipherText);
}

/// What another box of a scope needs to join it: its `kdf` (salt and cost),
/// and the `kid` and `wrap` that prove a passphrase is the scope's.
final class ScopeReference {
  const ScopeReference({required this.scope, required this.kdf, required this.kid, required this.wrap});

  final String scope;
  final KdfParams kdf;
  final String kid;
  final SealedField wrap;
}

/// An encrypted box's data (`dataVersion` 1). It has no plaintext field:
/// nothing that holds one of these can hold the box's content.
///
/// `{"scope", "kdf", "kid", "wrap", "body"?}`; `body` is absent until the
/// first edit. Unknown top-level keys are kept as written.
final class EncryptedBoxData {
  const EncryptedBoxData._(this.json, this.scope, this.kdf, this.kid, this.wrap, this.body);

  /// A new box of [scope]: no body yet.
  factory EncryptedBoxData.create({
    required String scope,
    required KdfParams kdf,
    required String kid,
    required SealedField wrap,
  }) => EncryptedBoxData._(
    {'scope': scope, 'kdf': kdf.json, 'kid': kid, 'wrap': wrap.json},
    scope,
    kdf,
    kid,
    wrap,
    null,
  );

  /// Reads stored data. Throws a [FormatException] for any other shape.
  factory EncryptedBoxData.read(Object? json) {
    if (json is! Map<String, Object?>) throw const FormatException('not an encrypted box');
    final scope = json['scope'];
    final kid = json['kid'];
    if (scope is! String || !isValidScope(scope)) throw const FormatException('bad scope');
    if (kid is! String || unb64(kid).length != 16) throw const FormatException('bad kid');
    final body = json['body'];
    return EncryptedBoxData._(
      Map<String, Object?>.of(json),
      scope,
      KdfParams.read(json['kdf']),
      kid,
      SealedField.read(json['wrap']),
      body == null ? null : SealedField.read(body),
    );
  }

  /// The stored map, unknown keys included.
  final Map<String, Object?> json;

  final String scope;
  final KdfParams kdf;

  /// The box's key id: 16 random bytes, base64url. Shared with the copies
  /// that "Place both" makes, which share the data key.
  final String kid;

  /// The data key, wrapped with the scope's KEK.
  final SealedField wrap;

  /// The content, or null for a box that was never edited.
  final SealedField? body;

  ScopeReference get reference => ScopeReference(scope: scope, kdf: kdf, kid: kid, wrap: wrap);

  /// The same box with [body]; every other key as it was.
  EncryptedBoxData withBody(SealedField body) =>
      EncryptedBoxData._({...json, 'body': body.json}, scope, kdf, kid, wrap, body);

  /// The same box rewrapped for [scope]: only `scope`, `kdf` and `wrap`
  /// change.
  EncryptedBoxData withWrap({required String scope, required KdfParams kdf, required SealedField wrap}) =>
      EncryptedBoxData._(
        {...json, 'scope': scope, 'kdf': kdf.json, 'wrap': wrap.json},
        scope,
        kdf,
        kid,
        wrap,
        body,
      );
}

/// The data side of the encrypted box. It does no cryptography: it reads and
/// writes the stored shape and merges by comparing ciphertext.
final class EncryptedCodec extends BoxCodec<EncryptedBoxData> {
  const EncryptedCodec();

  @override
  String get typeId => encryptedBoxTypeId;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  @override
  BoxSizing get sizing => BoxSizing.growsWithContent;

  /// An encrypted box is made with its keys (`insertEncryptedBox`), never
  /// from nothing.
  @override
  EncryptedBoxData create() => throw UnsupportedError('An encrypted box is created with its keys.');

  @override
  EncryptedBoxData decode(Object? json, int storedVersion) => EncryptedBoxData.read(json);

  @override
  Object? encode(EncryptedBoxData data) => data.json;

  @override
  String snapshotText(EncryptedBoxData data) => encryptedSnapshot;

  /// Empty only while there is no body: the box was just created and never
  /// edited, so a stray new box is removed on focus loss.
  @override
  bool isEmpty(EncryptedBoxData data) => data.body == null;

  @override
  AiExposure aiExposure(EncryptedBoxData data) => const AiPlaceholder(encryptedSnapshot);

  /// Without decrypting: when one side changed only `scope`, `kdf` and `wrap`
  /// (a rewrap) and the other only `body`, with the same `kid` and nothing
  /// else changed, the result has the body of the one and the wrap of the
  /// other. Anything else is a conflict.
  @override
  MergeResult<EncryptedBoxData> merge(
    EncryptedBoxData base,
    EncryptedBoxData mine,
    EncryptedBoxData theirs,
  ) {
    if (base.kid != mine.kid || base.kid != theirs.kid) return const Conflicted();
    if (_rest(mine) != _rest(base) || _rest(theirs) != _rest(base)) return const Conflicted();
    final mineWrap = _wrapPart(mine) != _wrapPart(base);
    final mineBody = _bodyPart(mine) != _bodyPart(base);
    final theirWrap = _wrapPart(theirs) != _wrapPart(base);
    final theirBody = _bodyPart(theirs) != _bodyPart(base);
    if (mineWrap && !mineBody && theirBody && !theirWrap) {
      return Merged(_combine(wrapFrom: mine, bodyFrom: theirs));
    }
    if (theirWrap && !theirBody && mineBody && !mineWrap) {
      return Merged(_combine(wrapFrom: theirs, bodyFrom: mine));
    }
    return const Conflicted();
  }

  static EncryptedBoxData _combine({required EncryptedBoxData wrapFrom, required EncryptedBoxData bodyFrom}) =>
      bodyFrom.withWrap(scope: wrapFrom.scope, kdf: wrapFrom.kdf, wrap: wrapFrom.wrap);

  static String _wrapPart(EncryptedBoxData d) =>
      _canonical({'scope': d.json['scope'], 'kdf': d.json['kdf'], 'wrap': d.json['wrap']});

  static String _bodyPart(EncryptedBoxData d) => _canonical(d.json['body']);

  static String _rest(EncryptedBoxData d) => _canonical({
    for (final e in d.json.entries)
      if (!const {'scope', 'kdf', 'wrap', 'body'}.contains(e.key)) e.key: e.value,
  });
}

// JSON with object keys sorted, so equal content compares equal whatever
// the key order.
String _canonical(Object? v) => jsonEncode(_sorted(v));

Object? _sorted(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((k) => '$k').toList()..sort();
    return {for (final k in keys) k: _sorted(v[k])};
  }
  if (v is List) return [for (final x in v) _sorted(x)];
  return v;
}
