// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_canvas/noted_canvas.dart' show IncomingFile;

/// What a file became: the in-memory file for a box's module, or why not.
/// Plain data, so it crosses isolates.
final class ConvertedBox {
  const ConvertedBox({this.file, this.error, this.report = const [], this.notice});

  final IncomingFile? file;

  /// Follows the file's name.
  final String? error;

  /// What didn't come over, a line for each kind.
  final List<String> report;

  /// How the file was read, if the user should know.
  final String? notice;
}
