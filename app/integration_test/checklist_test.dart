// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The automated hands-on checklist. Run from `app/`:
//
//     powershell -File scripts\run-integration-tests.ps1 integration_test\checklist_test.dart
//
// See docs/testing/checklist-coverage.md. All suites are in this one entry
// point so that the app is built and started once.

import 'package:integration_test/integration_test.dart';

import 'suites/ai_suite.dart';
import 'suites/canvas_suite.dart';
import 'suites/folders_binders_suite.dart';
import 'suites/import_suite.dart';
import 'suites/notes_suite.dart';
import 'suites/page_tree_suite.dart';
import 'suites/search_suite.dart';
import 'suites/shell_suite.dart';
import 'suites/templates_suite.dart';
import 'support/real_profile.dart';
import 'support/semantics_guard.dart';

void main() {
  requireScratchProfile();
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // A Windows accessibility client connecting mid-test must not fail it; see
  // support/semantics_guard.dart.
  ignorePlatformSemantics();
  pageTreeSuite();
  foldersBindersSuite();
  notesSuite();
  templatesSuite();
  canvasSuite();
  searchSuite();
  shellSuite();
  aiSuite();
  importSuite();
}
