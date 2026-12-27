// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The data of the Visual and Slicer boxes: codecs, edits, snapshots and CSV,
/// without Flutter.
library;

export 'src/model/report_box.dart';
export 'src/model/report_source.dart';
export 'src/model/result_csv.dart';
export 'src/model/shown_value.dart';
export 'src/model/slicer_codec.dart';
export 'src/model/slicer_commands.dart';
export 'src/model/slicer_data.dart' hide slicerSnapshot;
export 'src/model/visual_codec.dart';
export 'src/model/visual_commands.dart';
export 'src/model/visual_data.dart';
export 'src/model/visual_query.dart';
export 'src/model/visual_snapshot.dart';
