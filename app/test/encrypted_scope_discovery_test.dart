// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Scope discovery (the pages of a passphrase scope read for the key
// parameters a new box joins) respects the box types a page allows (0111,
// 0166): a page that doesn't allow encrypted boxes is unsupported data there
// and is not decoded, whatever the restart.

import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/encrypted_access_service.dart' show appEncryptedAccess;
import 'package:noted/src/notebook.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

BoxRecord _encryptedBox(String id, {required int salt, String scope = appScope}) {
  const codec = EncryptedCodec();
  final data = EncryptedBoxData.create(
    scope: scope,
    kdf: KdfParams.create(salt: List.filled(16, salt), memory: 47104, iterations: 1),
    kid: b64(List.filled(16, salt)),
    wrap: SealedField.create(nonce: List.filled(24, salt), cipherTextAndTag: List.filled(48, salt)),
  );
  return BoxRecord.create(
    id: id,
    typeId: codec.typeId,
    dataVersion: codec.dataVersion,
    bounds: const Bounds(100, 100, 360, 120),
    data: RawJson.encode(codec.encode(data)),
    snapshotText: codec.snapshotText(data),
    rev: 'r-$id',
  );
}

void main() {
  late Directory root;
  late Notebook nb;
  late String pageA;
  late String pageB;

  Notebook open() => buildAppNotebook(
    pagesDirectory: Directory('${root.path}/pages')..createSync(recursive: true),
    bindersFile: File('${root.path}/binders.json'),
  );

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('noted_scope_discovery');
    nb = open();
    await nb.load();
    pageA = nb.currentId!;
    nb.current!.insertBox(_encryptedBox('ea', salt: 1));
    pageB = await nb.createPage();
    await nb.flush();
    nb.dispose();
    // The restart: a fresh notebook, service and references.
    nb = open();
    await nb.load();
  });

  tearDown(() async {
    await nb.flush();
    nb.dispose();
    appEncryptedAccess = null;
    await deleteTestFolder(root);
  });

  Future<List<ScopeReference>> discovered() async =>
      (await ScopeReferences().resolve(appScope, appEncryptedAccess!)).candidates;

  test('an allowed page\'s encrypted box is a candidate', () async {
    expect(pageB, isNot(pageA));
    expect(await discovered(), hasLength(1));
  });

  test('a page that disallows encrypted boxes is not decoded', () async {
    await nb.setBoxType(pageA, encryptedBoxTypeId, false);
    expect(await discovered(), isEmpty);
  });

  test('a page that inherits the restriction from its parent is not decoded', () async {
    final parent = await nb.createPage();
    final child = await nb.createPage(parentId: parent);
    nb.current!.insertBox(_encryptedBox('ec', salt: 2));
    await nb.flush();
    expect(await discovered(), hasLength(2));
    await nb.setBoxType(parent, encryptedBoxTypeId, false);
    expect(nb.disallowedBoxTypesFor(child), contains(encryptedBoxTypeId));
    final left = await discovered();
    expect(left, hasLength(1));
    expect(left.single.kid, b64(List.filled(16, 1)));
  });

  test('allowing the type again brings the page back', () async {
    await nb.setBoxType(pageA, encryptedBoxTypeId, false);
    await nb.setBoxType(pageA, encryptedBoxTypeId, null);
    expect(await discovered(), hasLength(1));
  });

  test('a binder that disallows encrypted boxes: its pages are not decoded, at once', () async {
    final section = await nb.createBinder(name: 'Work');
    final scope = binderScope(section.binder!.id);
    // One long-lived instance, as the module has: the second read must filter
    // what the first one kept.
    final refs = ScopeReferences();
    await nb.createPage(binderPath: section.path);
    expect(nb.binderOfPage(nb.currentId!), section.path);
    nb.current!.insertBox(_encryptedBox('eb', salt: 3, scope: scope));
    await nb.flush();
    expect((await refs.resolve(scope, appEncryptedAccess!)).candidates, hasLength(1));
    // Not flushed: the setting is queued, and is already in force.
    await nb.setBinderBoxType(section.path, encryptedBoxTypeId, false);
    expect(nb.disallowedBoxTypesFor(nb.currentId!), contains(encryptedBoxTypeId));
    expect((await refs.resolve(scope, appEncryptedAccess!)).candidates, isEmpty);
    await nb.setBinderBoxType(section.path, encryptedBoxTypeId, null);
    expect((await refs.resolve(scope, appEncryptedAccess!)).candidates, hasLength(1));
  });
}
