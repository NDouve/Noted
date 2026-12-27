// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'photo_mark.dart';
import 'photo_measure.dart';
import 'photos_data.dart';

/// A followed mark on one photo.
final class TrackRow {
  const TrackRow(this.photo, this.mark, this.length, this.change, {required this.isFirst});

  final Photo photo;
  final PhotoMark mark;
  final PhotoLength length;

  /// The change since the first in meters: show `—` when it is null, because
  /// one of the two has no scale or this photo has no date.
  final double? change;

  /// Whether it is the first: the earliest dated photo with the mark.
  final bool isFirst;
}

/// A followed mark with its rows, a photo each, in shown order. Without rows
/// show `—`.
typedef TrackLengths = ({PhotoTrack track, List<TrackRow> rows});

/// The table of the followed marks, of what [data] shows.
List<TrackLengths> trackTable(PhotosData data) {
  final shown = data.shown;
  final found = <String, List<(Photo, PhotoMark)>>{for (final track in shown.tracks) track.id: []};
  for (final photo in shown.photos) {
    for (final mark in shown.marksOf(photo)) {
      final rows = found[mark.trackId];
      // At most one on a photo: the first, when stored data has more.
      if (rows == null || rows.isNotEmpty && identical(rows.last.$1, photo)) continue;
      rows.add((photo, mark));
    }
  }
  return List.unmodifiable([for (final track in shown.tracks) (track: track, rows: _rowsOf(found[track.id]!))]);
}

List<TrackRow> _rowsOf(List<(Photo, PhotoMark)> marks) {
  // The undated are last.
  final first = marks.isEmpty || marks.first.$1.date == null ? null : marks.first;
  final start = first?.$1.lengthOf(first.$2).meters;
  return List.unmodifiable([
    for (final (photo, mark) in marks)
      () {
        final length = photo.lengthOf(mark), meters = length.meters;
        final change = photo.date == null || start == null || meters == null ? null : meters - start;
        return TrackRow(photo, mark, length, change, isFirst: identical(photo, first?.$1));
      }(),
  ]);
}
