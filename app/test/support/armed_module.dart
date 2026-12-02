// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The note module under its own type id (`test.armed`), whose codec's
// `dataVersion` throws while [ArmedCodec.armed] is set: `CodecRegistry.resolve`
// reads it outside its decode guard, so a merge that resolves a box of this
// type throws.

import 'package:flutter/widgets.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class ArmedCodec extends BoxCodec<Object?> {
  ArmedCodec(this.inner);
  final BoxCodec<Object?> inner;
  static bool armed = false;

  @override
  String get typeId => 'test.armed';
  @override
  int get dataVersion {
    if (armed) throw StateError('armed codec');
    return inner.dataVersion;
  }

  @override
  BoxApiVersion get apiVersion => inner.apiVersion;
  @override
  BoxSizing get sizing => inner.sizing;
  @override
  Object? create() => inner.create();
  @override
  Object? decode(Object? json, int storedVersion) =>
      inner.decode(json, storedVersion);
  @override
  Object? encode(Object? data) => inner.encode(data);
  @override
  String snapshotText(Object? data) => inner.snapshotText(data);
  @override
  AiExposure aiExposure(Object? data) => inner.aiExposure(data);
}

class ArmedModule extends BoxModule<Object?> {
  ArmedModule(BoxModule<Object?> inner)
    : inner = inner,
      codec = ArmedCodec(inner.codec);
  final BoxModule<Object?> inner;
  @override
  final BoxCodec<Object?> codec;
  @override
  BoxFrameStyle get frameStyle => inner.frameStyle;
  @override
  Widget buildEditor(BuildContext context, BoxContext<Object?> box) =>
      inner.buildEditor(context, box);
  @override
  Widget buildView(BuildContext context, BoxContext<Object?> box) =>
      inner.buildView(context, box);
}
