// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/known_folders.dart';
import 'package:noted_core/noted_core.dart';

// Which folder the app keeps its aliases in (0272): the real one only for the
// user's own default data folder. Every path here is made up. The cases run on
// every platform, each as its own: Windows has the roaming-folder model, the
// others `$HOME/.noted`. A Windows-style path is written as the platform's own
// (no drive letter elsewhere) and compared with one kind of separator.

void main() {
  String plat(String win) =>
      Platform.isWindows ? win : win.replaceFirst(RegExp(r'^[A-Za-z]:'), '').replaceAll(r'\', '/');
  String same(String s) => s.replaceAll('/', r'\');
  String? pathOf(Directory? d) => d == null ? null : same(d.path);
  File binders(String win) => File(plat(win));
  String expected(String win) => same(plat(win));
  final osName = Platform.operatingSystem;
  // The environment of this platform's made-up user.
  Map<String, String> env({String roaming = r'C:\Fake\Roaming'}) => Platform.isWindows
      ? {'LOCALAPPDATA': plat(r'C:\Fake\Local'), 'APPDATA': plat(roaming)}
      : {'HOME': '/Fake/Home'};
  // Where this platform's default data folder is, and its real alias folder.
  final defaultBinders = Platform.isWindows ? r'C:\Fake\Roaming\Noted\binders.json' : '/Fake/Home/.noted/binders.json';
  String realOf(Map<String, String> e) => same(aiAliasDirectoryPath(e, osName)!);
  String beside(String binders) => '${same(File(plat(binders)).parent.path)}\\aliases';

  Directory? run({
    required String binders,
    String pagesOverride = '',
    String? Function()? roaming,
    Map<String, String>? environment,
  }) => defaultAiAliasFolder(
    bindersFile: File(plat(binders)),
    env: environment ?? env(),
    os: osName,
    pagesOverride: pagesOverride,
    realRoamingFolder: roaming ?? () => plat(r'C:\Fake\Roaming'),
  );

  test('the default data folder uses the real folder', () {
    final d = run(binders: defaultBinders);
    expect(pathOf(d), realOf(env()));
  });

  test('a redirected roaming folder, as Windows reports it, still counts as the default', skip: Platform.isWindows ? false : 'Windows only', () {
    final d = run(
      binders: r'D:\Redirected\Noted\binders.json',
      environment: env(roaming: r'D:\Redirected'),
      roaming: () => plat(r'D:\Redirected\'),
    );
    expect(pathOf(d), expected(r'C:\Fake\Local\Noted\mcp'));
  });

  test('a NOTED_PAGES_DIR run keeps its aliases beside its data, even in the default data folder', () {
    final d = run(binders: defaultBinders, pagesOverride: plat(r'C:\scratch\pages'));
    expect(pathOf(d), beside(defaultBinders));
  });

  test('an APPDATA-only scratch run keeps its aliases beside its data', () {
    // APPDATA points at a scratch folder; Windows still reports the real one.
    final d = run(binders: r'C:\scratch\Noted\binders.json', environment: env(roaming: r'C:\scratch'));
    expect(pathOf(d), beside(r'C:\scratch\Noted\binders.json'));
  });

  test('when Windows does not report the roaming folder there is no folder, not one beside the data', () {
    // Windows gives no roaming folder; elsewhere there is no HOME.
    final d = run(binders: defaultBinders, roaming: () => null, environment: Platform.isWindows ? null : const {});
    expect(d, isNull);
  });

  test('a failed lookup gives no folder even when the data folder looks like a scratch one', () {
    final d = run(
      binders: r'C:\scratch\Noted\binders.json',
      environment: Platform.isWindows ? env(roaming: r'C:\scratch') : const {'HOME': ''},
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
    // Windows reports the roaming folder as the link; elsewhere HOME is the link.
    final e = Platform.isWindows ? {'LOCALAPPDATA': plat(r'C:\Fake\Local'), 'APPDATA': link.path} : {'HOME': link.path};
    final data = Platform.isWindows ? 'Noted' : '.noted';
    final d = defaultAiAliasFolder(
      bindersFile: File('${actual.path}${Platform.pathSeparator}$data${Platform.pathSeparator}binders.json'),
      env: e,
      os: osName,
      pagesOverride: '',
      realRoamingFolder: () => link.path,
    );
    expect(pathOf(d), realOf(e));
  });

  test('the dialog notice is there whenever the folder is not the real one', () {
    final environment = env();
    final realFolder = run(binders: defaultBinders, environment: environment);
    expect(defaultAiAliasNotice(realFolder, env: environment, os: osName), isNull);
    final elsewhere = run(binders: r'C:\scratch\Noted\binders.json', environment: environment);
    expect(defaultAiAliasNotice(elsewhere, env: environment, os: osName), isNotNull);
    expect(defaultAiAliasNotice(null, env: environment, os: osName), isNull, reason: 'the offer says so itself');
  });

  test('a custom binders file keeps its aliases beside it', () {
    final d = run(binders: r'C:\elsewhere\binders.json');
    expect(pathOf(d), beside(r'C:\elsewhere\binders.json'));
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
