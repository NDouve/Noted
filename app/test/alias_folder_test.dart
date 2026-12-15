// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/known_folders.dart';

// Which folder the app keeps its aliases in (0272): the real one only for the
// user's own default data folder. Every path here is made up. The cases run on
// every platform: a Windows-style path is written as the platform's own (no
// drive letter elsewhere) and compared with one kind of separator.

void main() {
  String plat(String win) =>
      Platform.isWindows ? win : win.replaceFirst(RegExp(r'^[A-Za-z]:'), '').replaceAll(r'\', '/');
  String same(String s) => s.replaceAll('/', r'\');
  String? pathOf(Directory? d) => d == null ? null : same(d.path);
  File binders(String win) => File(plat(win));
  String expected(String win) => same(plat(win));
  Map<String, String> env({String roaming = r'C:\Fake\Roaming'}) => {
    'LOCALAPPDATA': plat(r'C:\Fake\Local'),
    'APPDATA': plat(roaming),
  };

  Directory? run({
    required String binders,
    String pagesOverride = '',
    String? Function()? roaming,
    Map<String, String>? environment,
  }) => defaultAiAliasFolder(
    bindersFile: File(plat(binders)),
    env: environment ?? env(),
    os: 'windows',
    pagesOverride: pagesOverride,
    realRoamingFolder: roaming ?? () => plat(r'C:\Fake\Roaming'),
  );

  test('the default data folder uses the real folder', () {
    final d = run(binders: r'C:\Fake\Roaming\Noted\binders.json');
    expect(pathOf(d), expected(r'C:\Fake\Local\Noted\mcp'));
  });

  test('a redirected roaming folder, as Windows reports it, still counts as the default', () {
    final d = run(
      binders: r'D:\Redirected\Noted\binders.json',
      environment: env(roaming: r'D:\Redirected'),
      roaming: () => plat(r'D:\Redirected\'),
    );
    expect(pathOf(d), expected(r'C:\Fake\Local\Noted\mcp'));
  });

  test('a NOTED_PAGES_DIR run keeps its aliases beside its data, even in the default data folder', () {
    final d = run(binders: r'C:\Fake\Roaming\Noted\binders.json', pagesOverride: plat(r'C:\scratch\pages'));
    expect(pathOf(d), expected(r'C:\Fake\Roaming\Noted\aliases'));
  });

  test('an APPDATA-only scratch run keeps its aliases beside its data', () {
    // APPDATA points at a scratch folder; Windows still reports the real one.
    final d = run(binders: r'C:\scratch\Noted\binders.json', environment: env(roaming: r'C:\scratch'));
    expect(pathOf(d), expected(r'C:\scratch\Noted\aliases'));
  });

  test('when Windows does not report the roaming folder there is no folder, not one beside the data', () {
    final d = run(binders: r'C:\Fake\Roaming\Noted\binders.json', roaming: () => null);
    expect(d, isNull);
  });

  test('a failed lookup gives no folder even when the data folder looks like a scratch one', () {
    final d = run(
      binders: r'C:\scratch\Noted\binders.json',
      environment: env(roaming: r'C:\scratch'),
      roaming: () => '',
    );
    expect(d, isNull);
  });

  test(
    'with no injected lookup, a scratch APPDATA run keeps its aliases beside its data',
    skip: Platform.isWindows ? false : 'Windows only',
    () {
      // The real lookup, whatever APPDATA says: under a scratch APPDATA of the
      // test's own, the data folder is not the default one.
      final scratch = Directory.systemTemp.createTempSync('noted_appdata');
      addTearDown(() => scratch.deleteSync(recursive: true));
      final d = defaultAiAliasFolder(
        bindersFile: File('${scratch.path}\\Noted\\binders.json'),
        env: {...Platform.environment, 'APPDATA': scratch.path},
        pagesOverride: '',
      );
      expect(pathOf(d)!.toLowerCase(), same('${scratch.path}\\Noted\\aliases').toLowerCase());
    },
  );

  test('case tells folders apart only where the file system does not', () {
    final insensitive = Platform.isWindows || Platform.isMacOS;
    expect(samePlace(plat(r'C:\Fake\Case'), plat(r'C:\Fake\case')), insensitive);
  });

  test('a data folder whose parent exists and whose own folder does not yet is compared through the parent', () {
    final root = Directory.systemTemp.createTempSync('noted_place');
    addTearDown(() => root.deleteSync(recursive: true));
    final actual = Directory('${root.path}${Platform.pathSeparator}actual')..createSync();
    final link = Link('${root.path}${Platform.pathSeparator}link')..createSync(actual.path);
    // Neither has a Noted folder yet.
    final viaLink = '${link.path}${Platform.pathSeparator}Noted';
    final direct = '${actual.path}${Platform.pathSeparator}Noted';
    expect(Directory(viaLink).existsSync(), isFalse);
    expect(samePlace(viaLink, direct), isTrue);
    expect(samePlace(viaLink, '${actual.path}${Platform.pathSeparator}Other'), isFalse);
  });

  test('a roaming folder reached through a link still counts as the default', () {
    final root = Directory.systemTemp.createTempSync('noted_place');
    addTearDown(() => root.deleteSync(recursive: true));
    final actual = Directory('${root.path}${Platform.pathSeparator}actual')..createSync();
    Directory('${actual.path}${Platform.pathSeparator}Noted').createSync();
    final link = Link('${root.path}${Platform.pathSeparator}link')..createSync(actual.path);
    expect(samePlace(link.path, actual.path), isTrue);
    expect(samePlace('${link.path}${Platform.pathSeparator}Noted', '${actual.path}${Platform.pathSeparator}Noted'), isTrue);
    expect(samePlace(link.path, root.path), isFalse);
    final d = defaultAiAliasFolder(
      bindersFile: File('${actual.path}${Platform.pathSeparator}Noted${Platform.pathSeparator}binders.json'),
      env: {'LOCALAPPDATA': plat(r'C:\Fake\Local'), 'APPDATA': link.path},
      os: 'windows',
      pagesOverride: '',
      realRoamingFolder: () => link.path,
    );
    expect(pathOf(d), expected(r'C:\Fake\Local\Noted\mcp'));
  });

  test('the dialog notice is there whenever the folder is not the real one', () {
    final environment = env();
    final realFolder = defaultAiAliasFolder(
      bindersFile: binders(r'C:\Fake\Roaming\Noted\binders.json'),
      env: environment,
      os: 'windows',
      pagesOverride: '',
      realRoamingFolder: () => plat(r'C:\Fake\Roaming'),
    );
    expect(defaultAiAliasNotice(realFolder, env: environment, os: 'windows'), isNull);
    final beside = run(binders: r'C:\scratch\Noted\binders.json', environment: environment);
    expect(defaultAiAliasNotice(beside, env: environment, os: 'windows'), isNotNull);
    expect(defaultAiAliasNotice(null, env: environment, os: 'windows'), isNull, reason: 'the offer says so itself');
  });

  test('a custom binders file keeps its aliases beside it', () {
    final d = run(binders: r'C:\elsewhere\binders.json');
    expect(pathOf(d), expected(r'C:\elsewhere\aliases'));
  });

  test('elsewhere the default data folder is ~/.noted, and without HOME there is no folder', () {
    final home = plat(r'C:\home\u');
    final d = defaultAiAliasFolder(
      bindersFile: File('$home${Platform.pathSeparator}.noted${Platform.pathSeparator}binders.json'),
      env: {'HOME': home, 'XDG_DATA_HOME': '$home/.xdg'},
      os: 'linux',
      pagesOverride: '',
    );
    expect(pathOf(d), endsWith(same('/.xdg/noted/mcp')));
    final other = defaultAiAliasFolder(
      bindersFile: binders(r'C:\tmp\scratch\binders.json'),
      env: {'HOME': home},
      os: 'linux',
      pagesOverride: '',
    );
    expect(pathOf(other), expected(r'C:\tmp\scratch\aliases'));
    final none = defaultAiAliasFolder(
      bindersFile: binders(r'C:\tmp\scratch\binders.json'),
      env: const {},
      os: 'linux',
      pagesOverride: '',
    );
    expect(none, isNull);
  });

  test(
    'the known-folder call reports the real roaming folder, not APPDATA',
    skip: Platform.isWindows ? false : 'Windows only',
    () {
      final real = windowsRoamingAppData();
      expect(real, isNotNull);
      expect(real, isNotEmpty);
      expect(Directory(real!).isAbsolute, isTrue, reason: real);
      final fromEnv = Platform.environment['APPDATA'];
      if (fromEnv != null && fromEnv.contains('nscratch')) {
        expect(real.toLowerCase(), isNot(fromEnv.toLowerCase()), reason: 'a scratch APPDATA must not be believed');
      }
    },
  );

  test('off Windows the known-folder call finds nothing', skip: Platform.isWindows ? 'Windows has it' : false, () {
    expect(windowsRoamingAppData(), isNull);
  });
}
