// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';

// Which folder the app keeps its aliases in (0272): the real store only for the
// user's own default data folder. Every path here is made up.

void main() {
  const env = {'LOCALAPPDATA': r'C:\Fake\Local', 'APPDATA': r'C:\Fake\Roaming'};

  String? pathOf(Directory? d) => d?.path.replaceAll('/', r'\');

  test('the default data folder uses the real store', () {
    final d = defaultAiAliasFolder(
      bindersFile: File(r'C:\Fake\Roaming\Noted\binders.json'),
      env: env,
      os: 'windows',
      pagesOverride: '',
      realRoamingFolder: () => r'C:\Fake\Roaming',
    );
    expect(pathOf(d), r'C:\Fake\Local\Noted\mcp');
  });

  test('a redirected roaming folder, as Windows reports it, still counts as the default', () {
    final d = defaultAiAliasFolder(
      bindersFile: File(r'D:\Redirected\Noted\binders.json'),
      env: {...env, 'APPDATA': r'D:\Redirected'},
      os: 'windows',
      pagesOverride: '',
      realRoamingFolder: () => r'D:\Redirected\',
    );
    expect(pathOf(d), r'C:\Fake\Local\Noted\mcp');
  });

  test('a NOTED_PAGES_DIR run keeps its aliases beside its data, even in the default data folder', () {
    final d = defaultAiAliasFolder(
      bindersFile: File(r'C:\Fake\Roaming\Noted\binders.json'),
      env: env,
      os: 'windows',
      pagesOverride: r'C:\scratch\pages',
      realRoamingFolder: () => r'C:\Fake\Roaming',
    );
    expect(pathOf(d), r'C:\Fake\Roaming\Noted\aliases');
  });

  test('an APPDATA-only scratch run keeps its aliases beside its data', () {
    // APPDATA points at a scratch folder; Windows still reports the real one.
    final d = defaultAiAliasFolder(
      bindersFile: File(r'C:\scratch\Noted\binders.json'),
      env: {...env, 'APPDATA': r'C:\scratch'},
      os: 'windows',
      pagesOverride: '',
      realRoamingFolder: () => r'C:\Fake\Roaming',
    );
    expect(pathOf(d), r'C:\scratch\Noted\aliases');
  });

  test('when Windows does not report the roaming folder, the run is not the default', () {
    final d = defaultAiAliasFolder(
      bindersFile: File(r'C:\Fake\Roaming\Noted\binders.json'),
      env: env,
      os: 'windows',
      pagesOverride: '',
      realRoamingFolder: () => null,
    );
    expect(pathOf(d), r'C:\Fake\Roaming\Noted\aliases');
  });

  test('a custom binders file keeps its aliases beside it', () {
    final d = defaultAiAliasFolder(
      bindersFile: File(r'C:\elsewhere\binders.json'),
      env: env,
      os: 'windows',
      pagesOverride: '',
      realRoamingFolder: () => r'C:\Fake\Roaming',
    );
    expect(pathOf(d), r'C:\elsewhere\aliases');
  });

  test(
    'elsewhere the default data folder is ~/.noted',
    skip: Platform.isWindows ? 'paths are Windows paths here' : false,
    () {
      final d = defaultAiAliasFolder(
        bindersFile: File('/home/u/.noted/binders.json'),
        env: {'HOME': '/home/u', 'XDG_DATA_HOME': '/home/u/.xdg'},
        os: 'linux',
        pagesOverride: '',
      );
      expect(
        d?.path.replaceAll(r'\', '/').endsWith('/home/u/.xdg/noted/mcp'),
        isTrue,
        reason: '${d?.path}',
      );
      final other = defaultAiAliasFolder(
        bindersFile: File('/tmp/scratch/binders.json'),
        env: {'HOME': '/home/u'},
        os: 'linux',
        pagesOverride: '',
      );
      expect(
        other?.path.replaceAll(r'\', '/').endsWith('/tmp/scratch/aliases'),
        isTrue,
        reason: '${other?.path}',
      );
    },
  );
}
