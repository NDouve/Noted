// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/update/update_file.dart';
import 'package:noted/src/update/update_keys.dart';

void main() {
  const installed = UpdateVersion('0.1.0', 4);
  const next = UpdateVersion('0.1.0', 5);
  final commit = 'a' * 40;
  final hash = 'b' * 64;
  late SimpleKeyPair inUse, spare, other;
  late List<SimplePublicKey> keys;

  setUpAll(() async {
    inUse = await Ed25519().newKeyPair();
    spare = await Ed25519().newKeyPair();
    other = await Ed25519().newKeyPair();
    keys = [await inUse.extractPublicKey(), await spare.extractPublicKey()];
  });

  List<int> file([UpdateVersion version = next]) => encodeUpdateFile(
    version: version,
    commit: commit,
    made: DateTime.utc(2026, 12, 31, 6),
    size: 1000,
    sha256: hash,
  );
  List<int> changed(void Function(Map<String, dynamic> json) change) {
    final json = jsonDecode(utf8.decode(file())) as Map<String, dynamic>;
    change(json);
    return utf8.encode(jsonEncode(json));
  }

  Future<List<int>> sign(List<int> file, [SimpleKeyPair? key]) async {
    final s = await Ed25519().sign(updateSignedBytes(file), keyPair: key ?? inUse);
    return ascii.encode('${base64.encode(s.bytes)}\n');
  }

  Future<UpdateFile> check(List<int> file, List<int> signature, {String? tag, UpdateVersion from = installed}) =>
      checkUpdate(file: file, signature: signature, tag: tag ?? next.tag, installed: from, keys: keys);
  Matcher refused(UpdateRefusal why) => throwsA(isA<UpdateRefused>().having((e) => e.why, 'why', why));

  test('a file signed with the key in use is accepted, with its fields', () async {
    final update = await check(file(), await sign(file()));
    expect(update.version.tag, 'v0.1.0-build5');
    expect(update.setupName, 'Noted-setup-0.1.0-build5.exe');
    expect((update.size, update.sha256, update.commit), (1000, hash, commit));
    expect(update.made, DateTime.utc(2026, 12, 31, 6));
  });

  test('the spare key is accepted', () async {
    expect((await check(file(), await sign(file(), spare))).version.build, 5);
  });

  test('every changed byte is refused', () async {
    final signature = await sign(file());
    for (var i = 0; i < file().length; i += 7) {
      final bytes = [...file()];
      bytes[i] ^= 1;
      await expectLater(check(bytes, signature), refused(UpdateRefusal.wrongSignature), reason: 'byte $i');
    }
  });

  test('another key, and a signature over the file without its prefix, are refused', () async {
    await expectLater(check(file(), await sign(file(), other)), refused(UpdateRefusal.wrongSignature));
    final bare = await Ed25519().sign(file(), keyPair: inUse);
    await expectLater(
      check(file(), ascii.encode(base64.encode(bare.bytes))),
      refused(UpdateRefusal.wrongSignature),
    );
  });

  test('a missing, cut short or unreadable signature is refused', () async {
    final whole = await sign(file());
    for (final bad in [<int>[], whole.sublist(0, 40), ascii.encode('not base64!'), [0xff, 0xfe]]) {
      await expectLater(check(file(), bad), refused(UpdateRefusal.noSignature));
    }
  });

  test('an equal, older or lower version is refused', () async {
    for (final (v, from) in const [
      (UpdateVersion('0.1.0', 4), installed),
      (UpdateVersion('0.1.0', 3), installed),
      (UpdateVersion('0.2.0', 4), installed),
      (UpdateVersion('0.0.9', 5), installed),
      (UpdateVersion('0.9.0', 6), UpdateVersion('0.10.0', 5)),
    ]) {
      await expectLater(
        check(file(v), await sign(file(v)), tag: v.tag, from: from),
        refused(UpdateRefusal.notNewer),
        reason: '$v over $from',
      );
    }
    const later = UpdateVersion('0.10.0', 6);
    expect(later.replaces(const UpdateVersion('0.9.0', 5)), isTrue);
  });

  test('a file for another app, system or release is refused', () async {
    for (final f in [changed((j) => j['app'] = 'other'), changed((j) => j['platform'] = 'macos')]) {
      await expectLater(check(f, await sign(f)), refused(UpdateRefusal.otherApp));
    }
    for (final tag in ['v0.1.0-build6', 'v0.1.1-build5', 'nightly', '']) {
      await expectLater(check(file(), await sign(file()), tag: tag), refused(UpdateRefusal.otherRelease));
    }
  });

  test('a signed file with a wrong field is refused', () async {
    Map<String, dynamic> inner(Map<String, dynamic> j) => j['file'] as Map<String, dynamic>;
    final wrong = <String, void Function(Map<String, dynamic>)>{
      'format': (j) => j['format'] = 2,
      'version': (j) => j['version'] = '0.1',
      'build as text': (j) => j['build'] = '5',
      'build zero': (j) => j['build'] = 0,
      'commit': (j) => j['commit'] = 'abc',
      'made': (j) => j['made'] = 'yesterday',
      'no file': (j) => j.remove('file'),
      'name with a path': (j) => inner(j)['name'] = r'..\Noted-setup-0.1.0-build5.exe',
      'size zero': (j) => inner(j)['size'] = 0,
      'size too big': (j) => inner(j)['size'] = maxSetupBytes + 1,
      'sha256': (j) => inner(j)['sha256'] = 'B' * 64,
    };
    for (final MapEntry(:key, :value) in wrong.entries) {
      final f = changed(value);
      await expectLater(check(f, await sign(f)), refused(UpdateRefusal.unreadable), reason: key);
    }
    final list = utf8.encode('[]');
    await expectLater(check(list, await sign(list)), refused(UpdateRefusal.unreadable));
  });

  test('an oversized file or signature is refused before anything is read', () async {
    await expectLater(check(List.filled(maxUpdateFileBytes + 1, 32), const []), refused(UpdateRefusal.tooBig));
    await expectLater(check(file(), List.filled(maxUpdateSignatureBytes + 1, 65)), refused(UpdateRefusal.tooBig));
  });

  test('a placeholder, a short key and the zero key are no keys', () async {
    expect(updateKeys(['PLACEHOLDER', '', base64.encode(List.filled(31, 1)), base64.encode(List.filled(32, 0))]), isEmpty);
    final signature = await sign(file());
    await expectLater(
      checkUpdate(file: file(), signature: signature, tag: next.tag, installed: installed, keys: const []),
      refused(UpdateRefusal.noKeys),
    );
  });

  test('the keys in this build are both placeholders or two different real ones', () {
    if (updateKeyInUse == 'PLACEHOLDER' && updateKeySpare == 'PLACEHOLDER') return;
    expect(updateKeys(), hasLength(2));
    expect(updateKeyInUse, isNot(updateKeySpare));
  });

  test('versions and tags in any other form are not read', () {
    for (final tag in ['0.1.0-build1', 'v0.1.0', 'v0.1.0-build0', 'v0.1.0-build01', 'v0.1.0-build70000000', 'v1.2-build1', 'v0.1.0-build1 ']) {
      expect(UpdateVersion.fromTag(tag), isNull, reason: tag);
    }
  });
}
