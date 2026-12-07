// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pure Dart: no Flutter imports. The model, merge and text are in
// noted_core (src/format/flow/), so the MCP server reads flow boxes without
// this module; the codec only delegates.

import 'package:noted_core/noted_core.dart';

/// The data side of the flow box (`noted.flow`): items, statuses, groups and
/// links in one model (see [FlowData]).
final class FlowCodec extends BoxCodec<FlowData> {
  const FlowCodec();

  static const String id = 'noted.flow';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  /// The box keeps the size the user gives it and scrolls inside (0005,
  /// 0039).
  @override
  BoxSizing get sizing => BoxSizing.fixed;

  @override
  FlowData create() => FlowData.empty();

  /// Limits are not checked: a box over one (foreign data) opens normally.
  @override
  FlowData decode(Object? json, int storedVersion) => FlowData.fromJson(json);

  @override
  Object? encode(FlowData data) => data.toJson();

  @override
  String snapshotText(FlowData data) => flowSnapshot(data);

  /// The snapshot, then the canonical data in a fenced block.
  @override
  AiExposure aiExposure(FlowData data) => AiText(flowAiText(data));

  /// Merges by object and field; `settings` merges by rule ([flowMerge]).
  @override
  MergeResult<FlowData> merge(FlowData base, FlowData mine, FlowData theirs) =>
      flowMerge(base, mine, theirs);

  /// The box's `settings` (owner and steward settings, 0237), as stored at
  /// the top level of its data.
  @override
  bool get hasBoxSettings => true;

  @override
  Object? boxSettings(FlowData data) => data.top[flowSettingsKey];

  @override
  FlowData? withBoxSettings(FlowData data, Object? settings) => data.withTop({flowSettingsKey: settings});

  /// A steward's write with ops ([applyStewardFlowWrite], shared with the
  /// MCP server); a write without ops (markdown) is not writable here. Null
  /// too when the ops are refused: the caller checks [stewardRefusalFor]
  /// first and reports the reason.
  @override
  FlowData? stewardWrite(FlowData data, StewardWrite write) {
    if (write.ops == null) return null;
    final r = applyStewardFlowWrite(data, write);
    return r is FlowOpsApplied ? r.data : null;
  }
}

/// A flow box's undoable change, kept in page history as ops and their
/// inverse (restore ops carrying the raw objects, unknown keys included).
/// Undo, the UI and import share this one path.
final class FlowEdit implements BoxEdit {
  const FlowEdit(this.ops);

  final List<FlowOp> ops;

  @override
  (Object?, BoxEdit) apply(Object? data) {
    final r = applyFlowOps(data! as FlowData, ops);
    if (r is FlowOpsApplied) return (r.data, FlowEdit(r.inverse));
    // Page history refuses a step over an outside change (0204), so this
    // isn't reached in practice; the data is left as it is.
    return (data, const FlowEdit([]));
  }
}
