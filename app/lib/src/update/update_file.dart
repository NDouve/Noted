// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The signed file that names an update, and the only code that decides whether
// one may be installed. No Flutter import: app/tool/update_sign.dart runs the
// same check when a release is made.
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'update_keys.dart';

const String updateFileName = 'noted-update.json';
const String updateSignatureName = 'noted-update.json.sig';

const int maxUpdateFileBytes = 8 * 1024;
const int maxUpdateSignatureBytes = 256;
const int maxSetupBytes = 400 * 1024 * 1024;

/// Signed in front of the file's bytes, so a signature made for anything else
/// never counts here.
const String _domain = 'noted-update-v1\n';

/// Why an update file was refused.
enum UpdateRefusal {
  tooBig,
  noSignature,
  noKeys,
  wrongSignature,
  unreadable,
  otherApp,
  otherRelease,
  notNewer,
}

class UpdateRefused implements Exception {
  const UpdateRefused(this.why);

  final UpdateRefusal why;

  @override
  String toString() => 'UpdateRefused(${why.name})';
}

/// A version as `0.1.0` and its build number, which only ever rises.
class UpdateVersion {
  const UpdateVersion(this.name, this.build);

  /// Null unless [name] is three plain numbers and [build] a positive one.
  static UpdateVersion? parse(String? name, String? build) {
    if (name == null || build == null) return null;
    if (!_name.hasMatch(name) || !_number.hasMatch(build)) return null;
    final number = int.parse(build);
    return number == 0 ? null : UpdateVersion(name, number);
  }

  /// The version in a release's tag, `v0.1.0-build2`; null for any other tag.
  static UpdateVersion? fromTag(String tag) {
    final m = RegExp(r'^v([0-9.]+)-build([0-9]+)$').firstMatch(tag);
    return m == null ? null : parse(m[1], m[2]);
  }

  // At most five digits each: Windows keeps them in 16 bits.
  static final _name = RegExp(r'^(0|[1-9][0-9]{0,4})(\.(0|[1-9][0-9]{0,4})){2}$');
  static final _number = RegExp(r'^(0|[1-9][0-9]{0,4})$');

  final String name;
  final int build;

  String get tag => 'v$name-build$build';
  String get setupName => 'Noted-setup-$name-build$build.exe';

  /// Whether this may replace [installed]: a higher build number, and not a
  /// lower version.
  bool replaces(UpdateVersion installed) {
    if (build <= installed.build) return false;
    final mine = name.split('.').map(int.parse).toList();
    final theirs = installed.name.split('.').map(int.parse).toList();
    for (var i = 0; i < 3; i++) {
      if (mine[i] != theirs[i]) return mine[i] > theirs[i];
    }
    return true;
  }

  @override
  String toString() => '$name (build $build)';
}

/// An update whose signature and every field were checked.
class UpdateFile {
  const UpdateFile._(this.version, this.commit, this.made, this.size, this.sha256);

  final UpdateVersion version;
  final String commit;
  final DateTime made;

  /// The setup's exact size and SHA-256 (64 lower-case hex digits).
  final int size;
  final String sha256;

  String get setupName => version.setupName;
}

/// The bytes of an update file for [version].
Uint8List encodeUpdateFile({
  required UpdateVersion version,
  required String commit,
  required DateTime made,
  required int size,
  required String sha256,
}) => utf8.encode(
  '${const JsonEncoder.withIndent(' ').convert({
    'format': 1,
    'app': 'noted',
    'platform': 'windows-x64',
    'version': version.name,
    'build': version.build,
    'commit': commit,
    'made': '${made.toUtc().toIso8601String().split('.').first}Z',
    'file': {'name': version.setupName, 'size': size, 'sha256': sha256},
  })}\n',
);

/// What is signed for [file].
Uint8List updateSignedBytes(List<int> file) => Uint8List.fromList([...ascii.encode(_domain), ...file]);

/// A public key from its base64 text; null for a placeholder, anything that is
/// not 32 bytes, and 32 zero bytes (a point signatures can be forged for).
SimplePublicKey? parseUpdateKey(String text) {
  final List<int> bytes;
  try {
    bytes = base64.decode(text);
  } on FormatException {
    return null;
  }
  if (bytes.length != 32 || bytes.every((b) => b == 0)) return null;
  return SimplePublicKey(bytes, type: KeyPairType.ed25519);
}

/// The keys compiled into this build that are real ones.
List<SimplePublicKey> updateKeys([List<String> texts = const [updateKeyInUse, updateKeySpare]]) => [
  for (final t in texts) ?parseUpdateKey(t),
];

/// Checks [file] and [signature] (the bytes of the `.sig` file), in this order:
/// sizes, the signature, the fields, the release it was found in ([tag]), and
/// that it replaces [installed]. Nothing in the file is read before its
/// signature holds. Throws an [UpdateRefused].
Future<UpdateFile> checkUpdate({
  required List<int> file,
  required List<int> signature,
  required String tag,
  required UpdateVersion installed,
  required List<SimplePublicKey> keys,
}) async {
  if (file.length > maxUpdateFileBytes || signature.length > maxUpdateSignatureBytes) {
    throw const UpdateRefused(UpdateRefusal.tooBig);
  }
  if (keys.isEmpty) throw const UpdateRefused(UpdateRefusal.noKeys);
  final List<int> signed;
  try {
    signed = base64.decode(ascii.decode(signature).trimRight());
  } on FormatException {
    throw const UpdateRefused(UpdateRefusal.noSignature);
  }
  if (signed.length != 64) throw const UpdateRefused(UpdateRefusal.noSignature);
  final bytes = updateSignedBytes(file);
  var good = false;
  for (final key in keys) {
    if (await Ed25519().verify(bytes, signature: Signature(signed, publicKey: key))) good = true;
  }
  if (!good) throw const UpdateRefused(UpdateRefusal.wrongSignature);

  final read = _read(file);
  if (UpdateVersion.fromTag(tag)?.tag != read.version.tag) {
    throw const UpdateRefused(UpdateRefusal.otherRelease);
  }
  if (!read.version.replaces(installed)) throw const UpdateRefused(UpdateRefusal.notNewer);
  return read;
}

UpdateFile _read(List<int> bytes) {
  const unreadable = UpdateRefused(UpdateRefusal.unreadable);
  final Object? json;
  try {
    json = jsonDecode(utf8.decode(bytes));
  } on FormatException {
    throw unreadable;
  }
  if (json is! Map<String, dynamic>) throw unreadable;
  if (json['app'] != 'noted' || json['platform'] != 'windows-x64') {
    throw const UpdateRefused(UpdateRefusal.otherApp);
  }
  final file = json['file'];
  if (json['format'] != 1 || file is! Map<String, dynamic>) throw unreadable;
  final (name, build, commit, made) = (json['version'], json['build'], json['commit'], json['made']);
  final (setup, size, sha256) = (file['name'], file['size'], file['sha256']);
  final version = name is String && build is int ? UpdateVersion.parse(name, '$build') : null;
  final when = made is String && RegExp(r'^[0-9T:-]{19}Z$').hasMatch(made) ? DateTime.tryParse(made) : null;
  if (version == null ||
      when == null ||
      commit is! String ||
      !RegExp(r'^[0-9a-f]{40}$').hasMatch(commit) ||
      setup != version.setupName ||
      size is! int ||
      size < 1 ||
      size > maxSetupBytes ||
      sha256 is! String ||
      !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha256)) {
    throw unreadable;
  }
  return UpdateFile._(version, commit, when, size, sha256);
}
