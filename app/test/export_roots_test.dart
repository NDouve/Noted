// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The folders an export never writes into: every storage location and binder
// folder, the recovery folder, the cache, the app data folder and the rest.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/export/export_roots.dart';
import 'package:noted/src/export/export_targets.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/working_copies.dart';
import 'support/notebook_folder.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  test('every storage folder, binder folder and Noted-owned folder is refused, and what is below it', () async {
    final dir = Directory.systemTemp.createTempSync('noted_export_roots');
    final sep = Platform.pathSeparator;
    String at(String name) => '${dir.path}$sep$name';
    final outside = Directory(at('Documents'))..createSync();
    final nb = Notebook(
      PageStore(Directory(at('pages'))..createSync()),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File(at('app${sep}binders.json')),
      recoveryDirectory: Directory(at('app${sep}recovery')),
      cacheDirectory: Directory(at('app${sep}cache')),
      templatesDirectory: Directory(at('app${sep}templates')),
    );
    addTearDown(() => deleteTestFolder(dir, notebooks: [nb]));
    await nb.loadChecked();
    final binder = await nb.addBinder((Directory(at('Work'))..createSync()).path);
    final settings = AppSettings(File(at('app${sep}settings.json')));

    final roots = exportRefusedRoots(nb, settings: settings);
    final check = ExportTargetCheck(roots: () => roots);

    // Each storage location and each folder Noted keeps data in.
    for (final folder in [
      at('pages'), // the storage location
      binder.path, // a binder folder
      '${binder.path}${sep}templates', // its templates
      at('pages${sep}abc.assets'), // a page's attachments
      at('app'), // app data: binders.json, settings.json, ai-access.json, folder-access.json, the MCP log
      at('app${sep}recovery'),
      at('app${sep}cache'),
      at('app${sep}templates'),
      at('app${sep}deleted-attachments'),
    ]) {
      expect(check.refuses('$folder${sep}export.txt'), isTrue, reason: folder);
    }
    expect(check.refuses(at('app${sep}settings.json')), isTrue);
    expect(check.refuses(at('app${sep}binders.json')), isTrue);
    expect(check.refuses(at('app${sep}ai-access.json')), isTrue);
    // A folder of the user's own.
    expect(check.refuses('${outside.path}${sep}export.txt'), isFalse);

    // Noted's folder in the user's local app data, with `mcp` inside it.
    final local = Platform.isWindows ? Platform.environment['LOCALAPPDATA'] : null;
    if (local != null) {
      expect(check.refuses('$local${sep}Noted${sep}mcp${sep}x.txt'), isTrue);
      expect(check.refuses('$local${sep}Noted${sep}x.txt'), isTrue);
    }
  });

  test('the folder of the working copies in use is refused, wherever it is', () async {
    final dir = Directory.systemTemp.createTempSync('noted_export_roots3');
    final sep = Platform.pathSeparator;
    final copies = Directory('${dir.path}${sep}home$sep.local${sep}share${sep}Noted${sep}open')
      ..createSync(recursive: true);
    final nb = Notebook(
      PageStore(Directory('${dir.path}/data/pages')..createSync(recursive: true)),
      buildModules(),
      bindersFile: File('${dir.path}/data/app/binders.json'),
      workingCopies: WorkingCopies(copies, legacyRoot: Directory('${dir.path}/legacy')),
    );
    addTearDown(() => deleteTestFolder(dir, notebooks: [nb]));
    // An empty XDG value is no folder: the copies then use the home folder.
    final roots = exportRefusedRoots(
      nb,
      environment: {'HOME': '${dir.path}${sep}home', 'XDG_DATA_HOME': ''},
      platform: 'linux',
    );
    final check = ExportTargetCheck(roots: () => roots);
    expect(check.refuses('${copies.path}${sep}x.txt'), isTrue);
    expect(check.refuses('${dir.path}${sep}home${sep}x.txt'), isFalse);
  });

  test('an XDG value that is empty or not absolute is not set: the folder under home is refused', () async {
    final dir = Directory.systemTemp.createTempSync('noted_export_roots4');
    final nb = Notebook(PageStore(Directory('${dir.path}/pages')..createSync()), buildModules());
    addTearDown(() => deleteTestFolder(dir, notebooks: [nb]));
    final sep = Platform.pathSeparator;
    final home = '${dir.path}/home';
    for (final value in ['', 'relative/folder']) {
      final roots = exportRefusedRoots(
        nb,
        environment: {'HOME': home, 'XDG_DATA_HOME': value, 'XDG_CONFIG_HOME': value, 'XDG_CACHE_HOME': value},
        platform: 'linux',
      );
      for (final below in ['.local/share', '.config', '.cache']) {
        expect(roots, contains('$home/$below${sep}Noted'), reason: '"$value" $below');
      }
    }
    final set = '${dir.path}/xdg';
    final roots = exportRefusedRoots(nb, environment: {'HOME': home, 'XDG_DATA_HOME': set}, platform: 'linux');
    expect(roots, contains('$set${sep}Noted'));
    expect(roots, isNot(contains('$home/.local/share${sep}Noted')));
  });

  test("both spellings of Noted's data folder are refused on Linux, with what is inside", () async {
    final dir = Directory.systemTemp.createTempSync('noted_export_roots5');
    // The notebook's own folders lie beside the made-up ones, not above them.
    final nb = Notebook(
      PageStore(Directory('${dir.path}/data/pages')..createSync(recursive: true)),
      buildModules(),
      bindersFile: File('${dir.path}/data/app/binders.json'),
    );
    addTearDown(() => deleteTestFolder(dir, notebooks: [nb]));
    final home = '${dir.path}/home';
    final data = '${dir.path}/xdg';
    // Made-up folders only: none of them is created.
    for (final (value, share) in [(null, '$home/.local/share'), (data, data)]) {
      final roots = exportRefusedRoots(nb, environment: {'HOME': home, 'XDG_DATA_HOME': ?value}, platform: 'linux');
      final check = ExportTargetCheck(roots: () => roots, caseInsensitive: false, resolve: (path) => path);
      for (final folder in ['$share/Noted', '$share/noted']) {
        expect(check.refuses('$folder/x.txt'), isTrue, reason: folder);
        expect(check.refuses('$folder/inside/x.txt'), isTrue, reason: folder);
      }
      expect(check.refuses('$share/noted-notes/x.txt'), isFalse, reason: share);
    }
  });

  test('the .noted folder in the home folder is refused on Linux and macOS', () async {
    final dir = Directory.systemTemp.createTempSync('noted_export_roots2');
    final nb = Notebook(PageStore(Directory('${dir.path}/pages')..createSync()), buildModules());
    addTearDown(() => deleteTestFolder(dir, notebooks: [nb]));
    for (final os in ['linux', 'macos']) {
      final roots = exportRefusedRoots(nb, environment: {'HOME': '${dir.path}/home'}, platform: os);
      expect(roots, contains('${dir.path}/home${Platform.pathSeparator}.noted'), reason: os);
    }
    final windows = exportRefusedRoots(nb, environment: {'HOME': '${dir.path}/home'}, platform: 'windows');
    expect(windows, isNot(contains('${dir.path}/home${Platform.pathSeparator}.noted')));
  });
}
