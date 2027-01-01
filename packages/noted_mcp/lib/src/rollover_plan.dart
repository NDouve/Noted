// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:noted_core/noted_core_read.dart';

import 'closed_writer.dart';
import 'library.dart';

/// What a closed rollover_box works on (task 8).
final class RolloverPlan {
  RolloverPlan({
    required this.library,
    required this.live,
    required this.archive,
    required this.boxId,
    required this.reason,
    required this.rolloverId,
    required this.copyId,
  });

  /// The library loaded last for this rollover.
  NotedLibrary library;

  final LibraryPage live;
  final LibraryPage archive;
  final String boxId;
  final String reason;

  /// The fresh id of this invocation (`seal.rollover`), and the new archive
  /// box's id.
  final String rolloverId;
  final String copyId;

  /// Whether nothing above [page], a header just read of a page in the binder,
  /// turns [typeId] off by the files as they are now ([typeAllowedAbove]).
  /// [library] says which files there are.
  bool allowedOnDisk(PageMeta page, String typeId) {
    final binder = live.location.path;
    return ClosedWriter.typeAllowedAboveFileSync(
      page,
      typeId,
      filesOf: (id) => [
        for (final p in library.pages)
          if (p.id == id && p.location.binder != null && p.location.path == binder && !library.isAmbiguous(id)) ?p.path,
      ],
      binderFile: NotedLibrary.binderFilePath(binder),
    );
  }
}

/// The computer's name, as the app stamps it on an edit.
String? computerName() {
  String? name;
  try {
    name = Platform.localHostname;
  } on Object {
    name = null;
  }
  if (name == null || name.isEmpty) name = Platform.environment['COMPUTERNAME'];
  return name == null || name.isEmpty ? null : name;
}
