// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/widgets.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../model/slicer_codec.dart';
import '../model/slicer_data.dart';
import 'slicer_tools.dart';
import 'slicer_view.dart';

/// The size of a new Slicer box, in page units.
const Size newSlicerBoxSize = Size(220, 280);

/// The size that holds the two bounds of a range.
const Size rangeSlicerSize = Size(220, 220);

/// The Slicer box module (`noted.slicer`): picks values or a range of one field,
/// which filters the Visuals of the page that read the same source.
final class SlicerModule extends BoxModule<SlicerData> {
  SlicerModule();

  @override
  final BoxCodec<SlicerData> codec = const SlicerCodec();

  /// The Slicer box that is worked in, for the commands.
  final ActiveSlicer active = ActiveSlicer();

  @override
  Size? templateSize(SlicerData data, Size current) {
    final type = data.field?.type;
    return type != null && (type.isNumeric || type.isTemporal)
        ? rangeSlicerSize
        : newSlicerBoxSize;
  }

  @override
  List<Command> commands(CommandHost host) => slicerCommands(this, host);

  @override
  Widget buildEditor(BuildContext context, BoxContext<SlicerData> box) =>
      SlicerBoxView(module: this, box: box, editable: true);

  @override
  Widget buildView(BuildContext context, BoxContext<SlicerData> box) =>
      SlicerBoxView(module: this, box: box, editable: false);
}
