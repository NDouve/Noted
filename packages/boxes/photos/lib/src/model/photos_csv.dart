// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' show flowCsvGuard;

import 'photo_measure.dart';
import 'photos_data.dart';
import 'photos_limits.dart';
import 'photos_text.dart';
import 'photos_tracks.dart';

/// The table of followed marks as a CSV file (RFC 4180, CRLF, to be written in
/// UTF-8; it starts with a byte order mark). A name without a mark has a row of
/// its own. It holds no file name and no place on a photo.
String photosCsv(PhotosData data) {
  final text = StringBuffer('\ufeffMark,Date,Date from,Caption,Length,Unit,Change\r\n');
  void row(List<String> cells) => text.write('${cells.map(_quoted).join(',')}\r\n');
  for (final (:track, :rows) in trackTable(data)) {
    final name = flowCsvGuard(oneLine(track.name, PhotosLimits.nameLength));
    if (rows.isEmpty) row([name, '', '', '', '', '', '']);
    for (final TrackRow(:photo, :length, :change) in rows) {
      row([
        name,
        photo.date?.json.replaceFirst('T', ' ') ?? noDateText,
        photo.date == null
            ? ''
            : photo.isDateFromPhoto
            ? 'photo'
            : 'typed',
        flowCsvGuard(oneLine(photo.caption, PhotosLimits.captionLength)),
        length.number(data.unit),
        length.isScaled ? data.unit.id : noScaleText,
        change == null ? '' : data.unit.number(change),
      ]);
    }
  }
  return text.toString();
}

/// Some programs split a file at `;` or tab, whatever its name says.
String _quoted(String cell) => cell.contains(RegExp('[,;"\t\r\n]')) ? '"${cell.replaceAll('"', '""')}"' : cell;
