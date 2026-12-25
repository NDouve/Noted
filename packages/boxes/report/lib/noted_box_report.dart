// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The Visual and Slicer boxes: charts and filters over tables. Their data and
/// their query engine are in `report_model.dart` and `report_data.dart`.
library;

export 'report_data.dart';
export 'report_model.dart';
export 'src/source/page_report.dart' show PageReport;
export 'src/source/slicer_reader.dart';
export 'src/source/snapshot_keeper.dart' show SnapshotKeeper;
export 'src/source/source_label.dart';
export 'src/source/source_reader.dart' show SourceFields, SourceReader;
export 'src/source/visual_reader.dart';
export 'src/source/visual_state.dart' hide formulaPending, stateOfRefusal;
export 'src/slicer/slicer_module.dart';
export 'src/slicer/slicer_tools.dart' show SlicerCommandIds;
export 'src/visual/visual_module.dart';
export 'src/visual/visual_tools.dart' show VisualCommandIds;
