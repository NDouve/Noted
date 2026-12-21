// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:noted/src/working_copies.dart';

/// The working copies of a store under test, in [root] and never in the real
/// app data or system temp folder. [settle] runs between the two looks of a
/// check instead of the wait.
WorkingCopies testCopies(Directory root, {Future<void> Function()? settle}) => WorkingCopies(
  Directory('${root.path}/device/Noted/open'),
  legacyRoot: Directory('${root.path}/legacy'),
  settle: settle ?? () async {},
);
