// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/widgets.dart' show Rect;
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

const String secretText = 'FLOW-SECRET-4410';

/// Three items, one a child, a lane, a depends link.
FlowData sampleFlow() => FlowData(
  top: const {'view': 'timeline', 'zoom': 'day'},
  statuses: FlowData.defaultStatuses(),
  groups: [FlowGroup(const {'id': 'g', 'name': 'Build', 'order': 'a'})],
  items: [
    FlowItem(const {
      'id': 'a',
      'title': 'Design',
      'status': 'doing',
      'start': '2026-12-01',
      'end': '2026-12-05',
      'group': 'g',
      'order': 'a',
      'x-keep': [1, 2],
    }),
    FlowItem(const {'id': 'b', 'title': 'Build', 'status': 'todo', 'start': '2026-12-08', 'end': '2026-12-10', 'group': 'g', 'order': 'b'}),
    FlowItem(const {'id': 'c', 'title': 'Review', 'status': 'todo', 'parent': 'b', 'start': '2026-12-11', 'order': 'c'}),
  ],
  links: [FlowLink(const {'id': 'l', 'from': 'a', 'to': 'b', 'kind': 'depends'})],
);

/// The flow codec, counting decodes and merges. (FlowCodec is final, so this
/// delegates.)
final class CountingFlowCodec extends BoxCodec<FlowData> {
  final FlowCodec _c = const FlowCodec();
  int decodes = 0;
  int merges = 0;

  @override
  String get typeId => _c.typeId;
  @override
  int get dataVersion => _c.dataVersion;
  @override
  BoxApiVersion get apiVersion => _c.apiVersion;
  @override
  BoxSizing get sizing => _c.sizing;
  @override
  FlowData create() => _c.create();
  @override
  FlowData decode(Object? json, int storedVersion) {
    decodes++;
    return _c.decode(json, storedVersion);
  }

  @override
  Object? encode(FlowData data) => _c.encode(data);
  @override
  String snapshotText(FlowData data) => _c.snapshotText(data);
  @override
  AiExposure aiExposure(FlowData data) => _c.aiExposure(data);
  @override
  MergeResult<FlowData> merge(FlowData base, FlowData mine, FlowData theirs) {
    merges++;
    return _c.merge(base, mine, theirs);
  }
}

/// A box context for a flow box outside a canvas: commits are recorded.
final class FakeFlowBox implements BoxContext<FlowData> {
  FakeFlowBox(this.data, {this.readOnly = false, this.offscreen = false});

  @override
  FlowData data;
  final List<FlowData> commits = [];
  final ValueNotifier<BoxFind?> findValue = ValueNotifier(null);

  @override
  String get boxId => 'f000000000000001';
  @override
  Rect get bounds => const Rect.fromLTWH(0, 0, 900, 400);
  @override
  final bool readOnly;
  @override
  bool get autoHeight => false;
  @override
  bool get autofocus => false;
  @override
  void commit(FlowData data) {
    this.data = data;
    commits.add(data);
  }

  @override
  ValueListenable<BoxFind?> get find => findValue;
  @override
  void requestBounds(Rect bounds) {}
  @override
  AttachmentStore? get attachments => null;
  @override
  void insertFilesBeside(List<IncomingFile> files) {}
  @override
  final bool offscreen;
}
