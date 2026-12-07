// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'flow_data.dart';
import 'flow_tree.dart';

/// Whether a phase's leaves are all done.
enum FlowPhaseState { done, unfinished }

/// One column of the Roadmap view: a top-level item (a phase) and the rest
/// of its subtree. Computed from the data on every build, never stored.
final class FlowPhase {
  const FlowPhase({
    required this.item,
    required this.loop,
    required this.rows,
    required this.leaves,
    required this.done,
    required this.byStatus,
    required this.state,
    required this.current,
  });

  /// The phase: a root of [flowTree].
  final FlowItem item;

  /// The phase is a root only because its `parent` chain loops.
  final bool loop;

  /// The phase's descendants in [flowTree] order, with their depth (1 for a
  /// child of the phase).
  final List<FlowTreeRow> rows;

  /// How many items count: the descendants without children, or the phase
  /// itself when it has none.
  final int leaves;

  /// How many of those have a status with `done: true`.
  final int done;

  /// The counted items by the status they are shown with
  /// ([FlowData.statusOf]), in status order.
  final Map<String, int> byStatus;

  final FlowPhaseState state;

  /// The first column in order whose state is unfinished.
  final bool current;

  /// "4 of 7 done".
  String get doneText => '$done of $leaves done';
}

/// The Roadmap's columns: the roots of [flowTreeRows] ordered by `order`,
/// then id, across lanes. Each counts its leaves; the phase's own status
/// counts only when it has no children. An unknown status id is not done.
/// The first open column is current; when every column is done, none is.
List<FlowPhase> flowRollup(FlowData data) {
  final rows = flowTreeRows(data);
  final groups = <(FlowTreeRow, List<FlowTreeRow>)>[];
  for (final r in rows) {
    if (r.depth == 0) {
      groups.add((r, <FlowTreeRow>[]));
    } else if (groups.isNotEmpty) {
      groups.last.$2.add(r);
    }
  }
  groups.sort((a, b) {
    final c = a.$1.item.order.compareTo(b.$1.item.order);
    return c != 0 ? c : a.$1.item.id.compareTo(b.$1.item.id);
  });
  bool isDone(FlowItem i) => data.statusesById[i.status]?.done ?? false;
  final out = <FlowPhase>[];
  var currentFound = false;
  for (final (root, kids) in groups) {
    final counted = <FlowItem>[
      if (kids.isEmpty) root.item,
      for (var i = 0; i < kids.length; i++)
        if (i + 1 >= kids.length || kids[i + 1].depth <= kids[i].depth) kids[i].item,
    ];
    final byStatus = <String, int>{for (final s in data.statuses) s.id: 0};
    var done = 0;
    for (final i in counted) {
      if (isDone(i)) done++;
      final s = data.statusOf(i);
      if (s != null) byStatus[s.id] = byStatus[s.id]! + 1;
    }
    final state = done == counted.length ? FlowPhaseState.done : FlowPhaseState.unfinished;
    final current = !currentFound && state == FlowPhaseState.unfinished;
    if (current) currentFound = true;
    out.add(
      FlowPhase(
        item: root.item,
        loop: root.loop,
        rows: List.unmodifiable(kids),
        leaves: counted.length,
        done: done,
        byStatus: Map.unmodifiable(byStatus),
        state: state,
        current: current,
      ),
    );
  }
  return out;
}
