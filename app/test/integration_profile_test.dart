// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The integration suite stays out of the user's settings: it refuses the real
// APPDATA, every entry point asks before anything else, and nothing in it sets
// up what only the app's `main()` does (that writes outside the test's folder).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../integration_test/support/real_profile.dart';

/// What the suite may not call: each reaches the user's own profile.
final _profileCalls = RegExp(
  r'\b(installLinkLog\(\s*\)|buildAppNotebook\(|openWhenOwned\(|appInstallId\.load\(|app\.main\(|'
  r'EncryptedAccessService\(|SecureTokenStore\(|MicrosoftAccount\.create\(|KeychainCleaner\()',
);

final _mainStart = RegExp(r'(?:Future<void>|void) main\(\)\s*(async\s*)?\{\s*');

void main() {
  group('realProfileRefusal', () {
    // A folder that exists stands for the one Windows reports.
    final sep = Platform.pathSeparator;
    late String real;
    setUpAll(
      () => real = Directory.systemTemp.createTempSync('noted_roaming_').path,
    );
    tearDownAll(() => Directory(real).deleteSync(recursive: true));
    String? ask(String? appData, {String? roaming, bool windows = true}) =>
        realProfileRefusal(
          windows: windows,
          appData: appData,
          roaming: roaming ?? real,
        );

    test(
      'refuses the real roaming folder in one line that names the script',
      () {
        for (final appData in [real, '$real$sep', real.replaceAll(r'\', '/')]) {
          final why = ask(appData);
          expect(
            why,
            contains(r'scripts\run-integration-tests.ps1'),
            reason: appData,
          );
          expect(why, isNot(contains('\n')));
        }
      },
    );

    test('refuses when Windows does not say where the roaming folder is', () {
      expect(ask(real, roaming: ''), isNotNull);
      expect(
        realProfileRefusal(windows: true, appData: real, roaming: null),
        isNotNull,
      );
    });

    test('lets a scratch APPDATA, no APPDATA and other systems run', () {
      expect(ask('$real${sep}scratch'), isNull);
      expect(ask(Directory(real).parent.path), isNull);
      expect(ask(null), isNull);
      expect(ask(''), isNull);
      expect(ask(real, windows: false), isNull);
    });
  });

  // integration_test/android runs on the emulator, never on Windows.
  final files = [
    for (final f in Directory(
      'integration_test',
    ).listSync(recursive: true).whereType<File>())
      if (f.path.endsWith('.dart') &&
          !f.path.replaceAll(r'\', '/').contains('/android/'))
        f,
  ];

  test('every entry point of the integration suite asks first', () {
    final entries = [
      for (final f in files)
        // The driver of a profile run is not the app and declares no test.
        if (_mainStart.hasMatch(f.readAsStringSync()) &&
            !f.path.endsWith('perf_driver.dart'))
          f,
    ];
    expect(entries.length, greaterThanOrEqualTo(4));
    for (final f in entries) {
      final source = f.readAsStringSync();
      final body = source.substring(_mainStart.firstMatch(source)!.end);
      expect(
        body.startsWith('requireScratchProfile();'),
        isTrue,
        reason: f.path,
      );
    }
  });

  test('the integration suite sets up nothing that only main() does', () {
    expect(_profileCalls.hasMatch('installLinkLog();'), isTrue);
    expect(_profileCalls.hasMatch('installLinkLog(log);'), isFalse);
    expect(_profileCalls.hasMatch('buildAppNotebook(settings: s)'), isTrue);
    expect(_profileCalls.hasMatch('await startAiLink(nb, dir)'), isFalse);
    for (final f in files) {
      final code = f
          .readAsStringSync()
          .split('\n')
          .where((l) => !l.trimLeft().startsWith('//'))
          .join('\n');
      expect(_profileCalls.firstMatch(code)?[0], isNull, reason: f.path);
    }
  });
}
