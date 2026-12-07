// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:math';

import 'package:noted_core/noted_core.dart';

FlowItem item(String id, {String? title, String status = 'todo', String order = 'm', Map<String, Object?> more = const {}}) =>
    FlowItem({'id': id, 'title': title ?? 'Item $id', 'status': status, 'order': order, ...more});

FlowLink link(String id, String from, String to, {String kind = 'depends', Map<String, Object?> more = const {}}) =>
    FlowLink({'id': id, 'from': from, 'to': to, 'kind': kind, ...more});

FlowGroup group(String id, String name, {String order = 'm'}) => FlowGroup({'id': id, 'name': name, 'order': order});

/// A flow with the default statuses and [items], [links] and [groups].
FlowData flow({
  List<FlowItem> items = const [],
  List<FlowLink> links = const [],
  List<FlowGroup> groups = const [],
  Map<String, Object?> top = const {'view': 'timeline', 'zoom': 'week'},
}) => FlowData(top: top, statuses: FlowData.defaultStatuses(), items: items, links: links, groups: groups);

/// The canonical bytes of [d].
String bytesOf(FlowData d) => jsonEncode(d.toJson());

/// Applies [ops], failing the test on an error.
FlowOpsApplied apply(FlowData d, List<FlowOp> ops) {
  final r = applyFlowOps(d, ops);
  if (r is FlowOpError) throw StateError(r.message);
  return r as FlowOpsApplied;
}

/// A generated flow with unknown keys at every level, parents, lanes and
/// links, from [seed].
FlowData generated(int seed, {int items = 12}) {
  final r = Random(seed);
  String pick(List<String> l) => l[r.nextInt(l.length)];
  final statuses = [
    for (final s in FlowData.defaultStatuses()) s.withFields({'x-s': r.nextInt(5)}) as FlowStatus,
  ];
  final groups = [
    for (var g = 0; g < 3; g++) FlowGroup({'id': 'g$g', 'name': 'Lane $g', 'order': 'a${g + 1}', 'x-g': 'v$g'}),
  ];
  final list = <FlowItem>[];
  for (var i = 0; i < items; i++) {
    final f = <String, Object?>{
      'id': 'i$i',
      'title': 'Task $i',
      'status': pick(['todo', 'doing', 'blocked', 'done', 'mystery']),
      'order': 'c${i + 1}'.replaceAll('0', '5'),
      if (r.nextBool()) 'owner': 'Owner ${r.nextInt(3)}',
      if (r.nextBool()) 'start': '2026-12-0${1 + r.nextInt(4)}',
      if (r.nextBool()) 'end': '2026-12-1${r.nextInt(9)}',
      if (r.nextBool()) 'progress': r.nextInt(101),
      if (i > 0 && r.nextBool()) 'parent': 'i${r.nextInt(i)}',
      if (r.nextBool()) 'group': 'g${r.nextInt(3)}',
      if (r.nextBool()) 'notes': 'Note $i\nline two',
      'x-item': {'nested': [i, 'v'], 'k': true},
    };
    list.add(FlowItem(f));
  }
  final links = <FlowLink>[
    for (var l = 0; l < items ~/ 2; l++)
      FlowLink({
        'id': 'l$l',
        'from': 'i${r.nextInt(items)}',
        'to': 'i${r.nextInt(items)}',
        'kind': pick(['depends', 'leads', 'reports', 'label', 'odd']),
        'x-link': l,
      }),
  ];
  return FlowData(
    top: {'view': 'timeline', 'zoom': 'week', 'x-top': {'a': 1}},
    statuses: statuses,
    groups: groups,
    items: list,
    links: links,
  );
}
