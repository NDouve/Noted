// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The page this device last had open is shown at the next start, from
// `settings.json`; without it the start is as it was.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugDatalessPaths, debugMarkDataless;

import 'support/notebook_folder.dart';

void main() {
  late Directory dir;
  late File settingsFile;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_last_page');
    settingsFile = File('${dir.path}/app/settings.json');
  });
  tearDown(() => deleteTestFolder(dir));

  /// The app started on the profile in [dir].
  Future<Notebook> start([void Function(Notebook nb)? before]) async {
    final nb = Notebook(
      PageStore(Directory('${dir.path}/pages')..createSync()),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${dir.path}/app/binders.json'),
      settings: AppSettings(settingsFile, profileMarker: File('${dir.path}/app/binders.json')),
    );
    before?.call(nb);
    await nb.loadChecked();
    expect(nb.loadError, isNull);
    return nb;
  }

  Future<void> stop(Notebook nb) async {
    await settleNotebooks(under: dir);
    nb.dispose();
  }

  Future<(Notebook, String)> binderOnly(Notebook nb, String name) async {
    final folder = await Directory('${dir.path}/$name').create();
    final b = await nb.addBinder(folder.path);
    return (nb, await nb.createPage(binderPath: b.path));
  }

  int loosePages() => Directory('${dir.path}/pages').listSync().whereType<File>().length;

  test('the page last open is open again', () async {
    var nb = await start();
    final first = nb.currentId!;
    final second = await nb.createPage();
    await nb.createPage();
    await nb.open(second);
    await stop(nb);

    nb = await start();
    expect(nb.currentId, second);
    // And again, with no page chosen in between.
    await stop(nb);
    nb = await start();
    expect(nb.currentId, second);
    await nb.open(first);
    await stop(nb);
    nb = await start();
    expect(nb.currentId, first);
    await stop(nb);
  });

  test('a page in a binder is open again, and no empty page is made when no page is outside one', () async {
    var nb = await start();
    final loose = nb.currentId!;
    final (_, inBinder) = await binderOnly(nb, 'work');
    await nb.open(inBinder);
    await nb.delete(loose);
    await nb.discardPendingDelete();
    await stop(nb);
    expect(loosePages(), 0);

    nb = await start();
    expect(nb.currentId, inBinder);
    await stop(nb);
    expect(loosePages(), 0);
  });

  test('its binder is away: another page there is, no empty one, and it is open again once the binder is back', () async {
    var nb = await start();
    final loose = nb.currentId!;
    final (_, other) = await binderOnly(nb, 'home');
    final (_, last) = await binderOnly(nb, 'work');
    await nb.open(last);
    await nb.delete(loose);
    await nb.discardPendingDelete();
    await stop(nb);

    // Not beside where it was: there the binder would follow its renamed folder.
    await Directory('${dir.path}/elsewhere').create();
    await Directory('${dir.path}/work').rename('${dir.path}/elsewhere/away');
    nb = await start();
    expect(nb.currentId, other);
    await stop(nb);
    expect(loosePages(), 0);

    await Directory('${dir.path}/elsewhere/away').rename('${dir.path}/work');
    nb = await start();
    expect(nb.currentId, last);
    await stop(nb);
  });

  test('its binder is away: a page elsewhere whose file is no longer downloaded is not tried', () async {
    var nb = await start();
    final loose = nb.currentId!;
    final (_, waiting) = await binderOnly(nb, 'cloud');
    final waitingFile = Directory('${dir.path}/cloud').listSync(recursive: true).firstWhere((f) => f.path.contains(waiting)).path;
    final (_, here) = await binderOnly(nb, 'home');
    final (_, last) = await binderOnly(nb, 'work');
    await nb.open(last);
    await nb.delete(loose);
    await nb.discardPendingDelete();
    await stop(nb);
    await Directory('${dir.path}/work').rename('${dir.path}/away');
    addTearDown(() => debugDatalessPaths = null);

    // Its file goes to the cloud after the page was listed.
    final read = <String>[];
    nb = await start((nb) {
      nb.binderHook = (point, _) async {
        if (point == 'load-first-page') debugMarkDataless(waitingFile);
      };
      nb.syncHook = (point, path) async {
        if (point == 'open-read') read.add(File(path).uri.pathSegments.last);
      };
    });
    expect(nb.currentId, here);
    expect(read, ['$here${PageStore.extension}']);
    await stop(nb);
    expect(loosePages(), 0);
  });

  test('a page that is gone, or whose file is damaged, gives the first page', () async {
    var nb = await start();
    final first = nb.currentId!;
    final gone = await nb.createPage();
    final damaged = await nb.createPage();
    await nb.open(gone);
    await stop(nb);
    final file = File(nb.store.pathFor(gone));
    final text = await file.readAsString();
    await file.delete();
    nb = await start();
    expect(nb.currentId, first);

    await nb.open(damaged);
    await stop(nb);
    await file.writeAsString(text);
    await File(nb.store.pathFor(damaged)).writeAsString('{"nodes": [');
    nb = await start();
    expect(nb.currentId, first);
    await stop(nb);
  });

  test('a start writes no settings, and settings that could not be read are never written over', () async {
    var nb = await start();
    final second = await nb.createPage();
    await nb.open(second);
    await stop(nb);
    final before = await settingsFile.readAsString();
    expect(before, contains('"lastPage":"$second"'));
    final stamp = DateTime(2020);
    await settingsFile.setLastModified(stamp);
    nb = await start();
    await stop(nb);
    expect(await settingsFile.lastModified(), stamp);

    await settingsFile.writeAsString('{"theme": "li');
    nb = await start();
    expect(nb.currentId, isNotNull);
    await nb.open(second);
    await stop(nb);
    expect(await settingsFile.readAsString(), '{"theme": "li');
  });

  test('a value that is no page id is nothing, and other keys are kept', () async {
    await settingsFile.create(recursive: true);
    await settingsFile.writeAsString('{"format":1,"theme":"dark","lastPage":7,"future":{"a":1}}');
    final s = AppSettings(settingsFile);
    expect(s.lastPage, isNull);
    s.lastPage = 'p1';
    final read = AppSettings(settingsFile);
    expect(read.lastPage, 'p1');
    expect(read.theme, ThemeSetting.dark);
    expect(await settingsFile.readAsString(), contains('"future":{"a":1}'));
  });
}
