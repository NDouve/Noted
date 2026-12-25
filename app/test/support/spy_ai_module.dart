// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/widgets.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// The AI codec with a count of its decodes: a test asserts that a box of a
/// disallowed type is never decoded.
class SpyAiCodec extends BoxCodec<AiBoxData> {
  static const _real = AiCodec();
  var decodes = 0;

  /// While true, taking a box's settings out fails: a module's own error.
  var failSettings = false;

  @override
  String get typeId => _real.typeId;
  @override
  int get dataVersion => _real.dataVersion;
  @override
  BoxApiVersion get apiVersion => _real.apiVersion;
  @override
  BoxSizing get sizing => _real.sizing;
  @override
  AiBoxData create() => _real.create();
  @override
  AiBoxData decode(Object? json, int storedVersion) {
    decodes++;
    return _real.decode(json, storedVersion);
  }

  @override
  Object? encode(AiBoxData data) => _real.encode(data);
  @override
  String snapshotText(AiBoxData data) => _real.snapshotText(data);
  @override
  bool isEmpty(AiBoxData data) => _real.isEmpty(data);
  @override
  AiExposure aiExposure(AiBoxData data) => _real.aiExposure(data);
  @override
  String? aiOwner(AiBoxData data) => _real.aiOwner(data);
  @override
  AiBoxData? aiWrite(AiBoxData data, AiWrite write) => _real.aiWrite(data, write);
  @override
  Object? boxSettings(AiBoxData data) => _real.boxSettings(data);
  @override
  bool get hasBoxSettings => _real.hasBoxSettings;
  @override
  AiBoxData? withBoxSettings(AiBoxData data, Object? settings) =>
      failSettings ? throw StateError('settings') : _real.withBoxSettings(data, settings);
  @override
  MergeResult<AiBoxData> merge(AiBoxData base, AiBoxData mine, AiBoxData theirs) => _real.merge(base, mine, theirs);
  @override
  Set<BoxPermission> get permissions => _real.permissions;
}

class SpyAiModule extends BoxModule<AiBoxData> {
  const SpyAiModule(this.spy);
  final SpyAiCodec spy;

  @override
  BoxCodec<AiBoxData> get codec => spy;
  @override
  Widget buildEditor(BuildContext context, BoxContext<AiBoxData> box) => const SizedBox();
  @override
  Widget buildView(BuildContext context, BoxContext<AiBoxData> box) => const SizedBox();
}
