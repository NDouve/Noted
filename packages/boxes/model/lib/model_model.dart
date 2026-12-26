// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The pure Dart part of the Model box: its data, and the readers of its files.
library;

export 'src/model/model_camera.dart';
export 'src/model/model_codec.dart';
export 'src/model/model_commands.dart';
export 'src/model/model_data.dart' hide isFileRef;
export 'src/model/model_data_limits.dart' show ModelDataLimits, ModelRefusalReason;
export 'src/model/model_edit.dart';
export 'src/model/model_file_unit.dart';
export 'src/model/model_geometry.dart';
export 'src/model/model_items.dart' hide pointJson, readEntry, readPoint;
export 'src/model/model_lighter.dart';
export 'src/model/model_limits.dart';
export 'src/model/model_mesh.dart';
export 'src/model/model_pick.dart';
export 'src/model/model_png.dart';
export 'src/model/model_raster.dart';
export 'src/model/model_read_meter.dart';
export 'src/model/model_reader.dart';
export 'src/model/model_snapshot.dart' show snapshotBytes;
export 'src/model/model_units.dart';
export 'src/model/model_words.dart' show checkFileLength, isOverCap, shownName, tooManyTriangles;
export 'src/model/stl_reader.dart';
export 'src/model/three_mf_reader.dart';
