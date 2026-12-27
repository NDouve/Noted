// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// An older page file restored on a WebDAV server (0315), through the real sync
// and the fake server. The folder is pull-only here: the page is what the server
// has, and Noted writes nothing over it, here or there.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/kept_versions.dart' show versionsDirectoryBeside;
import 'package:noted/src/notebook.dart';
import 'package:noted/src/onedrive_sync.dart' show ChosenRoot;
import 'package:noted/src/webdav_sync.dart';
import 'package:noted_auth/noted_auth.dart';
import 'package:noted_core/noted_core.dart';

import '../../packages/noted_sync/test/fake_webdav.dart';
import 'support/real_io.dart';
import 'support/versions_world.dart';
import 'support/webdav_world.dart' show loopbackClient;

void main() {
  // The binding refuses every real request; these tests make them.
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => HttpOverrides.global = null);

  for (final open in [true, false]) {
    test(
      'restored on the server, the page ${open ? 'open' : 'closed'}: shown as it is, and nothing is written',
      () async {
        final top = versionsFolder();
        // The page as another device saved it, twice.
        final other = VersionsDevice(top);
        await other.start();
        await other.newPage();
        final old = await other.save('OLD');
        final newer = await other.save('NEW');
        await other.quit();

        final fake = await FakeWebDav.start();
        addTearDown(fake.close);
        final remote = 'Noted/${other.page}.canvas';
        fake.addFile(remote, utf8.encode(old));
        Directory folder(String name) => Directory('${top.path}${Platform.pathSeparator}$name')..createSync();
        final time = FakeTime();
        final working = folder('webdav');
        final recovery = folder('recovery');
        final nb = Notebook(
          PageStore(folder('pages')),
          buildModules(),
          saveDelay: Duration.zero,
          bindersFile: File('${top.path}/app/binders.json'),
          recoveryDirectory: recovery,
          versionsDirectory: versionsDirectoryBeside(recovery),
          readOnlyRoots: [working.path],
          readOnlyRootNames: {working.path: 'WebDAV'},
          watchFiles: false,
          folderCheckInterval: Duration.zero,
        );
        nb
          ..now = time.now
          ..versionsTimer = time.timer
          ..versionsClock = () => time.ms;
        await nb.load();
        final sync = WebDavSync.create(
          notebook: nb,
          workingRoot: working,
          support: folder('support'),
          keychainReady: () async => true,
          store: MemoryTokenStore(),
          clientFactory: loopbackClient,
        );
        await sync.start();
        final login = await sync.checkLogin(
          address: fake.urlOf('').toString(),
          user: FakeWebDav.user,
          password: fake.password,
        );
        final chosen = (await login.source.listFolders()).single;
        expect(
          await sync.connect(login, ChosenRoot(driveId: webDavPickerDriveId, itemId: chosen.id, path: 'Noted')),
          isNull,
        );
        login.close();

        File file() => File('${sync.workingCopy!.path}${Platform.pathSeparator}${other.page}.canvas');
        Future<void> pulled(String text) async {
          await sync.checkNow();
          await realIoUntil(
            () => !sync.checking && file().existsSync() && file().readAsStringSync() == text,
            'the pull',
          );
        }

        await pulled(old);
        if (open) await nb.open(other.page);
        fake.replaceFile(remote, utf8.encode(newer));
        await pulled(newer);
        fake.replaceFile(remote, utf8.encode(old));
        await pulled(old);
        for (var i = 0; i < 3; i++) {
          await time.pass(const Duration(minutes: 1), () => realIoPause(20));
          await nb.checkFolders();
        }
        await realIoUntil(() => !(nb.inFlightForTest ?? '').contains('older versions'), 'the versions');
        expect(file().readAsStringSync(), old);
        if (!open) await nb.open(other.page);
        expect(nb.current!.readOnly, isTrue);
        expect(textsOf(nb.current!.page, other.box), ['OLD']);
        await sync.checkNow();
        await realIoUntil(() => !sync.checking, 'the sync');
        expect({
          for (final r in fake.requests) r.method,
        }, everyElement(isIn(const {'GET', 'HEAD', 'OPTIONS', 'PROPFIND'})));
        sync.dispose();
        nb.dispose();
      },
    );
  }
}
