// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

/// The files under [folder], for a test that looks while the app may still be
/// deleting there: a folder that is gone, or goes while it is listed, holds
/// nothing. A recursive `listSync` throws for such a folder, after a check that
/// it exists too. Any other error is thrown.
///
/// [beforeListing] is a seam: called right before each folder is listed.
List<File> filesUnder(Directory folder, {void Function(Directory folder)? beforeListing}) {
  beforeListing?.call(folder);
  final List<FileSystemEntity> found;
  try {
    found = folder.listSync();
  } on PathNotFoundException {
    return [];
  }
  return [
    for (final e in found)
      if (e is Directory) ...filesUnder(e, beforeListing: beforeListing) else if (e is File) e,
  ];
}
