// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/foreign_files.dart' show ImportException;

import 'model_limits.dart';

/// White space, control characters, and those that break a line or turn the
/// reading order.
final RegExp _unshowable = RegExp(r'[\s\u0000-\u001F\u007F-\u009F\u061C\u200E\u200F\u2028-\u202E\u2066-\u2069]+');

/// Only characters that take no room or show nothing: they are kept within a
/// name, where some join letters, but don't make one.
final RegExp _nothingToSee = RegExp(
  r'^[\s\u00AD\u034F\u115F\u1160\u17B4\u17B5\u180B-\u180F\u200B-\u200D\u2060-\u2065\u206A-\u206F\u2800'
  r'\u3164\uFE00-\uFE0F\uFEFF\uFFA0\uFFF0-\uFFFB\u{1D173}-\u{1D17A}\u{E0000}-\u{E0FFF}]*$',
  unicode: true,
);

/// [name] as a list can show it: one line, in its own reading order, at most
/// [ModelLimits.nameLength] characters. Empty when nothing of it can be seen.
String shownName(String name) {
  const most = ModelLimits.nameLength;
  // Only the start of a very long name is looked at.
  final text = (name.length > 20 * most ? name.substring(0, 20 * most) : name).replaceAll(_unshowable, ' ').trim();
  if (_nothingToSee.hasMatch(text)) return '';
  if (text.length <= most) return text;
  // A character of two units isn't cut in half.
  final half = text.codeUnitAt(most - 1) & 0xFC00 == 0xD800;
  return text.substring(0, half ? most - 1 : most).trimRight();
}

/// Where a path begins: a drive, a share, a `file:` address, a home or relative
/// folder, or a folder from the root. "1/4 inch" and "A/B plate" have none.
final RegExp _pathStart = RegExp(
  r'''(?:^|[^a-z])(?:[a-z]:[\\/]|\\\\[^\\]+\\|/(?:Users|home)/)|(?:^|[\s"'=(])(?:\\\\|file:|~[\\/]|\.\.?[\\/])|^\s*[\\/]|\s/[^\s/]+/''',
  caseSensitive: false,
);

/// A name with two folders in it that ends as a model or drawing file does. No
/// part of it runs past a separator, so a name of any length is gone through
/// once.
final RegExp _fileInFolder = RegExp(
  r'[\\/][^\\/]*[\\/][^\\/]*\.(?:stl|3mf|step|stp|f3d|scad|obj|amf|iges|igs|sldprt|fcstd)\s*$',
  caseSensitive: false,
);

/// A number or a thread size, as the pieces of "1/4 x 1/2" and "M3/M4" are, with
/// or without its inch mark. A year is none: "2024/projects" is a folder.
final RegExp _measure = RegExp(
  r'^\s*(?:\d{1,3}(?:\s*(?:"|in))?\s*x\s*)?(?:m|#)?\d{1,3}(?:[.,]\d{1,3})?(?:[ -]\d{1,3})?(?:\s*(?:"|in))?\s*$',
  caseSensitive: false,
);

/// [shownName] of a part called [name] in its file. Of a path only the last
/// segment is kept, so that no folder of anyone's device goes into a page.
String shownPartName(String name) {
  final segments = name.trimRight().split(_separator);
  final isPath =
      _pathStart.hasMatch(name) ||
      _fileInFolder.hasMatch(name) && !segments.take(segments.length - 1).every(_measure.hasMatch);
  // A path that ends in a separator names a folder.
  return shownName(isPath ? segments.last : name);
}

final RegExp _separator = RegExp(r'[\\/]');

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

/// Whether [refusal] is of a file that holds more than a cap allows, and not of
/// one that can't be read.
bool isOverCap(ImportException refusal) => _overCap.hasMatch(refusal.reason);

final RegExp _overCap = RegExp(r'^has (more than )?\d');

/// [count] is null when reading stopped at the cap.
ImportException tooManyTriangles(int? count, int most) => _tooMany('triangles', count, most);
ImportException tooManyCorners(int? count, int most) => _tooMany('corners', count, most);
ImportException tooManyParts() => _tooMany('parts', null, ModelLimits.parts);

ImportException _tooMany(String what, int? count, int most) => ImportException(
  'has ${count == null ? 'more than ${grouped(most)}' : grouped(count)} $what. A model holds ${grouped(most)}',
);
