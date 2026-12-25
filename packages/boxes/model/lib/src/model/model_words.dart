// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/foreign_files.dart' show ImportException;

import 'model_limits.dart';

/// White space, control characters, and those that break a line or turn the
/// reading order.
final RegExp _unshowable = RegExp(r'[\s\u0000-\u001F\u007F-\u009F\u061C\u200E\u200F\u2028-\u202E\u2066-\u2069]+');

/// [name] as a list can show it: one line, in its own reading order, at most
/// [ModelLimits.nameLength] characters. Empty when nothing of it can be shown.
String shownName(String name) {
  const most = ModelLimits.nameLength;
  // Only the start of a very long name is looked at.
  final text = (name.length > 20 * most ? name.substring(0, 20 * most) : name).replaceAll(_unshowable, ' ').trim();
  if (text.length <= most) return text;
  // A character of two units isn't cut in half.
  final half = text.codeUnitAt(most - 1) & 0xFC00 == 0xD800;
  return text.substring(0, half ? most - 1 : most).trimRight();
}

/// 5200000 as "5,200,000".
String grouped(int number) => '$number'.replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (match) => '${match[1]},');

/// Rounded up, so that what is over a cap never reads as the cap.
String _megabytes(int bytes) => '${grouped((bytes / (1024 * 1024)).ceil())} MB';

/// Refuses a file when its [length] is over [most].
void checkFileLength(int length, int most) {
  if (length > most) {
    throw ImportException('is ${_megabytes(length)}. The most this device reads is ${_megabytes(most)}');
  }
}

/// [count] is null when reading stopped at the cap.
ImportException tooManyTriangles(int? count, int most) => _tooMany('triangles', count, most);
ImportException tooManyCorners(int? count, int most) => _tooMany('corners', count, most);
ImportException tooManyParts() => _tooMany('parts', null, ModelLimits.parts);

ImportException _tooMany(String what, int? count, int most) => ImportException(
  'has ${count == null ? 'more than ${grouped(most)}' : grouped(count)} $what. A model holds ${grouped(most)}',
);
