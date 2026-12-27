// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'user_move.dart';

/// Where [folder] is while a test has it out of reach, as on a drive that was taken
/// out. A folder that gets another name beside its old place is followed by Noted
/// (a binder's), so this is never beside it.
Directory outOfReach(Directory folder) =>
    Directory('${folder.parent.path}/out of reach/${folder.uri.pathSegments.lastWhere((s) => s.isNotEmpty)}');

/// Puts [folder] there.
Future<void> takeOut(Directory folder) {
  final to = outOfReach(folder)..parent.createSync(recursive: true);
  return userMove(folder, to.path);
}

/// Puts [folder] back in its place.
Future<void> putBack(Directory folder) => userMove(outOfReach(folder), folder.path);
