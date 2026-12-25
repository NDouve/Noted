// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

import 'encrypted_codec.dart';

/// Why a seal couldn't be opened. Carries no data, so it can't leak any into a
/// log.
enum SealFailure {
  /// The key is wrong or the bytes were changed (the tag didn't match).
  authentication,

  /// The stored or decrypted bytes don't have the expected shape.
  format,
}

/// A seal couldn't be opened ([failure]). Its message holds no data.
final class SealException implements Exception {
  const SealException(this.failure);

  final SealFailure failure;

  @override
  String toString() => 'SealException(${failure.name})';
}

/// How often keys were derived and seals opened, for tests that check that an
/// action costs one derivation or no decryption at all.
final class SealCounters {
  int derivations = 0;
  int decryptions = 0;

  void reset() {
    derivations = 0;
    decryptions = 0;
  }
}

/// The counters of this process (tests only read them).
final SealCounters debugSealCounters = SealCounters();

const DartXchacha20 _cipher = DartXchacha20.poly1305Aead();
final Random _random = Random.secure();

/// The length of the data key and of the KEK, in bytes.
const int keyLength = 32;

/// The body plaintext is padded to a multiple of this many bytes.
const int padBlock = 256;

/// [n] random bytes from the platform's secure generator.
Uint8List randomBytes(int n) {
  final out = Uint8List(n);
  for (var i = 0; i < n; i++) {
    out[i] = _random.nextInt(256);
  }
  return out;
}

/// A new key id: 16 random bytes, base64url.
String newKid() => b64(randomBytes(16));

/// A new scope salt: 16 random bytes.
Uint8List newSalt() => randomBytes(16);

/// A new data key (0029: one per box). Destroying it overwrites its bytes.
SecretKeyData newDataKey() => SecretKeyData(randomBytes(keyLength), overwriteWhenDestroyed: true);

/// The wrap AAD (design N11): known fields only, in a fixed order.
String wrapAad(String scope, String kid, KdfParams kdf) =>
    'noted.encrypted/1/wrap|$scope|$kid|${kdf.aadString}';

/// The body AAD.
String bodyAad(String kid) => 'noted.encrypted/1/body|$kid';

/// The secure-storage key of a remembered KEK of [scope] with [kdf]:
/// `noted.enc.kek.<b64url sha256(scope|salt|kdf AAD string)>`.
String rememberKeyName(String scope, KdfParams kdf) {
  final digest = const DartSha256().hashSync(utf8.encode('$scope|${kdf.salt}|${kdf.aadString}'));
  return 'noted.enc.kek.${b64(digest.bytes)}';
}

/// The SHA-256 of [text] (base64url): how the app tells, on desktop, that the
/// clipboard still holds its secure copy without keeping the text.
String textDigest(String text) => b64(const DartSha256().hashSync(utf8.encode(text)).bytes);

SealedField _seal(SecretKeyData key, List<int> clear, String aad) {
  final box = _cipher.encryptSync(clear, secretKey: key, aad: utf8.encode(aad));
  return SealedField.create(
    nonce: box.nonce,
    cipherTextAndTag: [...box.cipherText, ...box.mac.bytes],
  );
}

// [field] as the cipher takes it, with [aad]. Throws a [SealException] when its
// shape is wrong.
({SecretBox box, List<int> aad}) _parts(SealedField field, String aad) {
  final List<int> all;
  final List<int> nonce;
  try {
    all = field.cipherTextBytes;
    nonce = field.nonceBytes;
  } on FormatException {
    throw const SealException(SealFailure.format);
  }
  if (all.length < 16 || nonce.length != 24) throw const SealException(SealFailure.format);
  return (
    box: SecretBox(
      all.sublist(0, all.length - 16),
      nonce: nonce,
      mac: Mac(all.sublist(all.length - 16)),
    ),
    aad: utf8.encode(aad),
  );
}

// The body of the box [kid], for opening it and for checking its tag alike.
({SecretBox box, List<int> aad}) _bodyParts(SealedField body, String kid) => _parts(body, bodyAad(kid));

List<int> _open(SecretKeyData key, ({SecretBox box, List<int> aad}) parts) {
  debugSealCounters.decryptions++;
  try {
    return _cipher.decryptSync(parts.box, secretKey: key, aad: parts.aad);
  } on Object {
    throw const SealException(SealFailure.authentication);
  }
}

/// [dataKey] wrapped with [kek] for the box [kid] of [scope] with [kdf].
SealedField wrapDataKey(
  SecretKeyData kek,
  List<int> dataKey, {
  required String scope,
  required String kid,
  required KdfParams kdf,
}) => _seal(kek, dataKey, wrapAad(scope, kid, kdf));

/// The data key of [data], unwrapped with [kek]. Throws a [SealException]
/// for a wrong KEK or changed bytes.
SecretKeyData unwrapDataKey(SecretKeyData kek, EncryptedBoxData data) {
  final bytes = _open(kek, _parts(data.wrap, wrapAad(data.scope, data.kid, data.kdf)));
  if (bytes.length != keyLength) throw const SealException(SealFailure.format);
  final own = Uint8List.fromList(bytes);
  if (bytes is Uint8List) bytes.fillRange(0, bytes.length, 0);
  return SecretKeyData(own, overwriteWhenDestroyed: true);
}

/// Whether [kek] unwraps [reference]'s data key: the passphrase it came from
/// is the scope's. The unwrapped key is destroyed at once.
bool kekOpens(SecretKeyData kek, ScopeReference reference) {
  try {
    final bytes = _open(kek, _parts(reference.wrap, wrapAad(reference.scope, reference.kid, reference.kdf)));
    if (bytes is Uint8List) bytes.fillRange(0, bytes.length, 0);
    return bytes.length == keyLength;
  } on SealException {
    return false;
  }
}

/// [plain] with a 4-byte big-endian length in front, zero-padded to the next
/// multiple of [padBlock].
Uint8List pad(List<int> plain) {
  final total = 4 + plain.length;
  final size = (total + padBlock - 1) ~/ padBlock * padBlock;
  final out = Uint8List(size);
  ByteData.sublistView(out).setUint32(0, plain.length);
  out.setRange(4, total, plain);
  return out;
}

/// The plaintext inside [padded] ([pad]'s output). Throws a [SealException]
/// for any other shape.
Uint8List unpad(List<int> padded) {
  if (padded.length < 4) throw const SealException(SealFailure.format);
  final bytes = padded is Uint8List ? padded : Uint8List.fromList(padded);
  final length = ByteData.sublistView(bytes).getUint32(0);
  if (4 + length > bytes.length) throw const SealException(SealFailure.format);
  return Uint8List.fromList(bytes.sublist(4, 4 + length));
}

/// The body plaintext: `{"type":<type>,"dataVersion":<n>,"data":<dataJson>}`,
/// where [dataJson] is already JSON text (the inner codec's encode output).
String bodyPlaintext(String type, int dataVersion, String dataJson) =>
    '{"type":${jsonEncode(type)},"dataVersion":$dataVersion,"data":$dataJson}';

/// [plaintext] (see [bodyPlaintext]) sealed with [dataKey] for the box [kid],
/// with a fresh nonce.
SealedField sealBody(SecretKeyData dataKey, String plaintext, String kid) {
  final padded = pad(utf8.encode(plaintext));
  try {
    return _seal(dataKey, padded, bodyAad(kid));
  } finally {
    padded.fillRange(0, padded.length, 0);
  }
}

/// The decrypted body of the box [kid]: a map with a string `type` and an
/// integer `dataVersion`. Throws a [SealException] for a wrong key, changed
/// bytes or another shape.
Map<String, Object?> openBody(SecretKeyData dataKey, SealedField body, String kid) {
  final padded = _open(dataKey, _bodyParts(body, kid));
  Uint8List? plain;
  try {
    plain = unpad(padded);
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(plain));
    } on FormatException {
      throw const SealException(SealFailure.format);
    }
    if (json is! Map<String, Object?> || json['type'] is! String || json['dataVersion'] is! int) {
      throw const SealException(SealFailure.format);
    }
    return json;
  } finally {
    if (padded is Uint8List) padded.fillRange(0, padded.length, 0);
    final p = plain;
    if (p != null) p.fillRange(0, p.length, 0);
  }
}

/// Whether [body] is what [dataKey] sealed for the box [kid]: its tag matches.
/// Computed over the ciphertext; nothing is decrypted (invariant 3).
bool bodyAuthentic(SecretKeyData dataKey, SealedField body, String kid) {
  final ({SecretBox box, List<int> aad}) parts;
  try {
    parts = _bodyParts(body, kid);
  } on SealException {
    return false;
  }
  final algorithm = _cipher.macAlgorithm as DartChacha20Poly1305AeadMacAlgorithm;
  final mac = algorithm.calculateMacSync(
    parts.box.cipherText,
    secretKeyData: dataKey,
    nonce: parts.box.nonce,
    aad: parts.aad,
  );
  return mac == parts.box.mac;
}

/// What a key derivation needs, in a form that can be sent to another
/// isolate.
final class DeriveRequest {
  const DeriveRequest({
    required this.passphrase,
    required this.salt,
    required this.memory,
    required this.iterations,
    required this.parallelism,
  });

  DeriveRequest.of(String passphrase, KdfParams kdf)
    : passphrase = utf8.encode(passphrase),
      salt = kdf.saltBytes,
      memory = kdf.memory,
      iterations = kdf.iterations,
      parallelism = kdf.parallelism;

  final List<int> passphrase;
  final List<int> salt;
  final int memory;
  final int iterations;
  final int parallelism;
}

/// The 32-byte KEK: Argon2id(passphrase, salt, m, t, p). Pure Dart; the
/// module runs it off the UI isolate where it can.
Future<List<int>> deriveKekBytes(DeriveRequest r) async {
  final algorithm = DartArgon2id(
    parallelism: r.parallelism,
    memory: r.memory,
    iterations: r.iterations,
    hashLength: keyLength,
  );
  final key = await algorithm.deriveKey(secretKey: SecretKeyData(r.passphrase), nonce: r.salt);
  return key.extractBytes();
}

/// Whether the system clipboard can hold [text] whole: no U+0000 (it ends a
/// Windows clipboard text) and no lone surrogate (it becomes U+FFFD on the
/// platform channel).
bool textHeldWhole(String text) {
  final units = text.codeUnits;
  for (var i = 0; i < units.length; i++) {
    final u = units[i];
    if (u == 0) return false;
    if (u >= 0xD800 && u <= 0xDBFF) {
      if (i + 1 >= units.length || units[i + 1] < 0xDC00 || units[i + 1] > 0xDFFF) return false;
      i++;
    } else if (u >= 0xDC00 && u <= 0xDFFF) {
      return false;
    }
  }
  return true;
}
