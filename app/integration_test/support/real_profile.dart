// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The integration suite never runs under the user's real roaming folder: it
/// is started by `scripts\run-integration-tests.ps1`, which gives it a scratch
/// `APPDATA` and `LOCALAPPDATA`.
library;

import 'dart:io';

import 'package:noted/main.dart' show samePlace;
import 'package:noted/src/known_folders.dart';

/// Why the suite may not run here, in one line, or null. On Windows it may only
/// when [appData] (`APPDATA`) is unset (the app then uses `HOME`) or is another
/// folder than [roaming], the one Windows itself reports. A roaming folder
/// Windows doesn't give can't be told apart, so that is refused too.
String? realProfileRefusal({required bool windows, required String? appData, required String? roaming}) {
  if (!windows || appData == null || appData.isEmpty) return null;
  if (roaming != null && roaming.isNotEmpty && !samePlace(appData, roaming)) return null;
  return 'The integration tests will not run with the real APPDATA: from app/, run '
      r'powershell -File scripts\run-integration-tests.ps1 <test file>';
}

/// Throws the refusal of [realProfileRefusal] for this process. Each entry
/// point calls it first in `main()`, before any test is declared.
void requireScratchProfile() {
  final why = realProfileRefusal(
    windows: Platform.isWindows,
    appData: Platform.environment['APPDATA'],
    roaming: windowsRoamingAppData(),
  );
  if (why != null) throw StateError(why);
}
