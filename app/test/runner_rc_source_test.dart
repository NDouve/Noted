// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Windows names the app support folder %APPDATA%\<CompanyName>\<ProductName>
// after noted.exe's version resource (path_provider_windows), and
// flutter_secure_storage keeps the stored sign-ins and remembered keys there.
// A build with either value changed looks in another folder: the user is signed
// out everywhere and what was remembered is gone.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Runner.rc keeps the CompanyName and ProductName of the stored sign-ins', () {
    final rc = File('windows/runner/Runner.rc').readAsStringSync();
    String? value(String name) =>
        RegExp('^\\s*VALUE "$name", "([^"]*)"', multiLine: true)
            .allMatches(rc)
            .map((m) => m[1])
            .singleOrNull;
    expect(value('CompanyName'), 'org.noted');
    expect(value('ProductName'), 'noted');
  });
}
