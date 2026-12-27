// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'model_limits.dart';
import 'model_mesh.dart';
import 'model_read_meter.dart';
import 'stl_reader.dart';
import 'three_mf_reader.dart';

/// Reads a model file of [format]. Throws an `ImportException` for a file it
/// refuses, whose reason follows the file's name. It takes seconds for a large
/// file, so it belongs in an isolate.
ModelMesh readModel(Uint8List bytes, ModelFormat format, ModelLimits limits, {ModelReadMeter? meter}) =>
    switch (format) {
      ModelFormat.stl => readStl(bytes, limits, meter: meter),
      ModelFormat.threeMf => readThreeMf(bytes, limits, meter: meter),
    };
