// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../data/delimited_table.dart' show DelimitedTable;
import 'json_value.dart';

/// Where a Visual or a Slicer reads its rows. The forms are in `VisualCodec`.
sealed class ReportSource {
  const ReportSource(this.json);

  final Map<String, Object?> json;
}

/// Rows and columns of a sheet, counted from 0, the edges included.
typedef SheetArea = ({int top, int left, int bottom, int right});

/// A sheet of a Sheet box on the page, or a range of it.
final class SheetRef extends ReportSource {
  SheetRef({required String box, required String sheet, SheetArea? range, bool header = false})
    : this._(
        Map.unmodifiable({
          'kind': 'sheet',
          'box': box,
          'sheet': sheet,
          if (range != null)
            'range': Map<String, Object?>.unmodifiable({
              'top': range.top,
              'left': range.left,
              'bottom': range.bottom,
              'right': range.right,
            }),
          'header': header,
        }),
        box,
        sheet,
        range,
        header,
      );

  const SheetRef._(super.json, this.box, this.sheet, this.range, this.header);

  /// The ids of the box and of the sheet in it.
  final String box;
  final String sheet;
  final SheetArea? range;
  final bool header;

  /// The same sheet, read in another way. Keys this version doesn't know stay,
  /// those of the range for as long as there is one.
  SheetRef having({required SheetArea? range, required bool header}) => SheetRef._(
    changedJson(json, {
      'range': range == null
          ? null
          : changedJson(mapAt(json, 'range') ?? const {}, {
              'top': range.top,
              'left': range.left,
              'bottom': range.bottom,
              'right': range.right,
            }),
      'header': header,
    }),
    box,
    sheet,
    range,
    header,
  );
}

/// A CSV or JSON file the box owns.
final class FileRef extends ReportSource {
  /// [file] is the attachment form of 0098, as `AttachmentRef.toJson` gives it.
  /// Without [delimiter] it is still to be found.
  FileRef({required Map<String, Object?> file, required bool isCsv, String? delimiter, bool header = true})
    : this._(
        Map.unmodifiable({
          'kind': 'file',
          'format': isCsv ? 'csv' : 'json',
          'delimiter': ?delimiter,
          'header': header,
          'file': freezeJson(file),
        }),
        isCsv,
        delimiter,
        header,
        freezeJsonMap(file),
      );

  const FileRef._(super.json, this.isCsv, this.delimiter, this.header, this.file);

  final bool isCsv;
  final String? delimiter;

  /// Whether the first row of a CSV file names the columns.
  final bool header;
  final Map<String, Object?> file;

  String get hash => file['hash']! as String;

  /// The name the user sees.
  String get name => file['name'] as String? ?? '';

  /// The same file, read in another way. Keys this version doesn't know stay.
  FileRef having({String? delimiter, bool? header}) => FileRef._(
    changedJson(json, {'delimiter': ?delimiter, 'header': ?header}),
    isCsv,
    delimiter ?? this.delimiter,
    header ?? this.header,
    file,
  );

  /// The same file where [place] has it, under the name it has there. [place] is
  /// as `AttachmentRef.toJson` gives it. Keys this version doesn't know stay.
  FileRef keptAs(Map<String, Object?> place) {
    final next = changedJson(file, {'file': null, 'data': null, ...freezeJsonMap(place)});
    return FileRef._(changedJson(json, {'file': next}), isCsv, delimiter, header, next);
  }
}

/// A file by its content only: a Slicer reads it through a Visual that has it.
final class FileHashRef extends ReportSource {
  FileHashRef(String hash) : this._(Map.unmodifiable({'kind': 'file', 'hash': hash}), hash);

  const FileHashRef._(super.json, this.hash);

  final String hash;
}

/// Whether a Slicer on [a] filters a Visual on [b]: equal box, sheet, range and
/// header, or equal file content.
bool sameSource(ReportSource? a, ReportSource? b) {
  if (a is SheetRef && b is SheetRef) {
    return a.box == b.box && a.sheet == b.sheet && a.range == b.range && a.header == b.header;
  }
  final hash = _hashOf(a);
  return hash != null && hash == _hashOf(b);
}

String? _hashOf(ReportSource? source) => switch (source) {
  FileRef(:final hash) || FileHashRef(:final hash) => hash,
  _ => null,
};

/// The source in [json]; [isNewer] when it is of a kind only a newer version
/// knows. [ownsFile] is whether the box has the file itself. Throws a
/// [FormatException] for a source that can't be read.
({ReportSource? source, bool isNewer}) readSource(Map<String, Object?>? json, {required bool ownsFile}) {
  if (json == null) return (source: null, isNewer: false);
  final header = flagAt(json, 'header') ?? false;
  switch (textAt(json, 'kind')) {
    case 'sheet':
      final range = mapAt(json, 'range');
      return (
        source: SheetRef._(
          json,
          idAt(json, 'box') ?? badData('A sheet source needs its box.'),
          idAt(json, 'sheet') ?? badData('A sheet source needs its sheet.'),
          range == null ? null : _readArea(range),
          header,
        ),
        isNewer: false,
      );
    case 'file' when !ownsFile:
      final hash = idAt(json, 'hash') ?? badData('A file source needs its hash.');
      return (source: FileHashRef._(json, hash), isNewer: false);
    case 'file':
      final file = mapAt(json, 'file') ?? badData('A file source needs its file.');
      if (idAt(file, 'hash') == null) badData('A file needs its hash.');
      textAt(file, 'name');
      final format = textAt(json, 'format') ?? badData('A file source needs its format.');
      final delimiter = textAt(json, 'delimiter');
      final isKnown = format == 'json' || format == 'csv';
      if (!isKnown || (delimiter != null && !DelimitedTable.delimiters.contains(delimiter))) {
        return (source: null, isNewer: true);
      }
      return (source: FileRef._(json, format == 'csv', delimiter, header, file), isNewer: false);
    case null:
      badData('A source needs its kind.');
    case _:
      return (source: null, isNewer: true);
  }
}

SheetArea _readArea(Map<String, Object?> json) {
  int at(String key, int most) => countAt(json, key, most: most - 1) ?? badData('A range needs its four edges.');
  final area = (
    top: at('top', _rows),
    left: at('left', _columns),
    bottom: at('bottom', _rows),
    right: at('right', _columns),
  );
  if (area.top > area.bottom || area.left > area.right) badData('A range ends before it starts.');
  return area;
}

/// The size of a sheet.
const int _rows = 1048576;
const int _columns = 16384;
