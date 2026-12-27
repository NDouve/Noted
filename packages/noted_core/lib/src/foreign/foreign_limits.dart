// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What a zip from elsewhere may hold and unpack to.
base class ZipLimits {
  const ZipLimits({required this.entryBytes, required this.archiveBytes, this.entries = 2000});

  /// The most a zip entry may inflate to, and all entries read of one zip.
  final int entryBytes;
  final int archiveBytes;

  /// The most entries a zip may list.
  final int entries;
}

/// A source the import refuses, or part of one it can't read. [reason]
/// follows the file's name: `"<name>" <reason>`.
final class ImportException implements Exception {
  const ImportException(this.reason);

  final String reason;

  @override
  String toString() => 'ImportException: $reason';
}
