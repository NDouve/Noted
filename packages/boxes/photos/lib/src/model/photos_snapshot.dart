// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'json_value.dart';
import 'photo_mark.dart';
import 'photo_measure.dart';
import 'photos_data.dart';
import 'photos_limits.dart';
import 'photos_text.dart';
import 'photos_tracks.dart';

/// The most UTF-8 bytes of a snapshot.
const int photosSnapshotBytes = 16 * 1024;

/// The box as plain text, the same for the same data. It has no file names, ids
/// or places on a photo.
String photosSnapshot(PhotosData data) {
  final shown = data.shown, unit = data.unit;
  final dates = [for (final photo in shown.photos) ?photo.date?.day];
  final lines = _Lines()..add('Photo comparison');
  lines.add(
    [
      counted(data.photos.length, 'photo'),
      if (dates.isNotEmpty) dates.first == dates.last ? dates.first : '${dates.first} to ${dates.last}',
      if (dates.length < shown.photos.length) '${groupedCount(shown.photos.length - dates.length)} without a date',
    ].join(', '),
  );

  lines.list(9000, shown.photos, (photo) {
    final marks = shown.marksOf(photo);
    final caption = oneLine(photo.caption, PhotosLimits.captionLength);
    final entry = _Lines()..add('- ${_dateText(photo)}${caption.isEmpty ? '' : ': $caption'}');
    if (marks.isNotEmpty) {
      entry.add(
        '  Marks: ${[for (final kind in MarkKind.values)
          if (marks.where((mark) => mark.kind == kind).length case final count when count > 0) counted(count, kind.name)].join(', ')}',
      );
    }
    entry.list(
      1200,
      [
        for (final mark in marks)
          if (mark.label.trim().isNotEmpty || mark.kind.isMeasured) mark,
      ],
      (mark) {
        final label = oneLine(mark.label, PhotosLimits.labelLength);
        final name = mark.kind == MarkKind.pin ? 'pin ${mark.number}' : mark.kind.name;
        return [
          '  - $name${label.isEmpty ? '' : ': $label'}',
          if (mark.kind.isMeasured) _lengthText(photo.lengthOf(mark), data),
        ].join(', ');
      },
      indent: '  ',
    );
    return entry.toString();
  });

  final table = trackTable(data);
  if (table.isNotEmpty) {
    lines.add('Followed marks:');
    lines.list(
      5500,
      [
        for (final (:track, :rows) in table)
          if (rows.isEmpty) (track, null) else for (final row in rows) (track, row),
      ],
      (entry) {
        final (track, row) = entry;
        final name = oneLine(track.name, PhotosLimits.nameLength);
        if (row == null) return '- $name: —';
        final caption = oneLine(row.photo.caption, PhotosLimits.captionLength);
        final change = row.change == null ? '—' : unit.change(row.change!);
        return '- $name: ${row.photo.date?.text ?? noDateText}${caption.isEmpty ? '' : ', $caption'}, '
            '${_lengthText(row.length, data)}, ${row.isFirst ? 'the first' : 'change $change'}';
      },
    );
  }

  if (data.photos.any((photo) => photo.scale != null)) lines.add(scaleSentence);
  final more = shown.morePhotos + shown.moreMarks + shown.moreTracks;
  if (more > 0) lines.add(PhotosShown.moreText(more));
  if (data.unusable.isNotEmpty) lines.add('${counted(data.unusable.length, 'item')} can\'t be shown');
  return lines.toString();
}

String _dateText(Photo photo) =>
    photo.date == null ? noDateText : '${photo.date!.text} (${photo.isDateFromPhoto ? 'from the photo' : 'typed'})';

String _lengthText(PhotoLength length, PhotosData data) =>
    length.isScaled ? length.text(data.unit) : '${length.text(data.unit)} ($noScaleText)';

final class _Lines {
  final StringBuffer _text = StringBuffer();
  int _bytes = 0;

  void add(String line) {
    if (_text.isNotEmpty) _text.write('\n');
    _text.write(line);
    _bytes += utf8Bytes(line) + 1;
  }

  /// Adds the text of each of [items], as many as fit in [share] bytes. None is
  /// made after the first that doesn't.
  void list<T>(int share, List<T> items, String Function(T item) textOf, {String indent = ''}) {
    final most = _bytes + share;
    // '… and 20,000 more', its indent and its line end.
    const rest = 24;
    for (final (index, item) in items.indexed) {
      final text = textOf(item);
      if (_bytes + utf8Bytes(text) + 1 > most - (index == items.length - 1 ? 0 : rest)) {
        add('$indent… and ${groupedCount(items.length - index)} more');
        return;
      }
      add(text);
    }
  }

  @override
  String toString() => _text.toString();
}
