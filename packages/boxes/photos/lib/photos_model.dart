// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The Photo comparison box's data, edits and measures, without Flutter.
///
/// `PhotosData` is what a box holds, `PhotosCommands` makes the next one, and
/// `PhotosCodec` reads and writes it.
library;

export 'src/model/photo_align.dart' hide readAlign;
export 'src/model/photo_date.dart' hide readPhotoDateFrom;
export 'src/model/photo_mark.dart' hide readMark;
export 'src/model/photo_measure.dart' hide readScale;
export 'src/model/photo_point.dart' hide readPoint, roundTo;
export 'src/model/photo_thin.dart';
export 'src/model/photos_codec.dart';
export 'src/model/photos_commands.dart';
export 'src/model/photos_csv.dart';
export 'src/model/photos_data.dart' hide PhotosChanges;
export 'src/model/photos_edit.dart';
export 'src/model/photos_limits.dart';
export 'src/model/photos_snapshot.dart';
export 'src/model/photos_text.dart' show oneLine;
export 'src/model/photos_tracks.dart';
export 'src/model/photos_units.dart';
