// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A flow box made from a template fits its frame to its content (the
// Roadmap's columns, the Flowchart's items), through the module's
// `templateSize` and the host's `fitTemplateBoxes`.

import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_graph_fixtures.dart';

FlowData roadmap5() => FlowData(
  top: const {'view': 'roadmap'},
  statuses: FlowData.defaultStatuses(),
  items: [
    for (var i = 0; i < 5; i++) ...[
      FlowItem({'id': 'p$i', 'title': 'Phase $i', 'status': 'todo', 'order': 'a$i'}),
      FlowItem({'id': 's$i', 'title': 'Step $i', 'status': 'todo', 'parent': 'p$i', 'order': 'a'}),
    ],
  ],
);

FlowData vertical4() => chain(4).withTop({'direction': 'tb'});

BoxRecord boxOf(FlowData d, {String id = 'f'}) => BoxRecord.create(
  id: id,
  typeId: 'noted.flow',
  dataVersion: 1,
  bounds: const Bounds(40, 60, 1152, 400),
  data: RawJson.encode(const FlowCodec().encode(d)),
  snapshotText: '',
  rev: 'r1',
);

void main() {
  final module = FlowModule();

  test('a 5-column Roadmap: the frame holds every column and "Add phase"', () {
    final d = roadmap5();
    final l = layoutRoadmap(d);
    final s = module.templateSize(d, const Size(1152, 400))!;
    expect(s.width, greaterThanOrEqualTo(l.contentWidth));
    expect(s.height, greaterThanOrEqualTo(flowHeaderHeight + l.contentHeight));
    expect(s.height, lessThan(flowHeaderHeight + l.contentHeight + 40), reason: 'no large empty area');
  });

  test('a 4-step vertical Flowchart: the frame holds every item', () {
    final d = vertical4();
    final l = layoutFlowchart(d);
    expect(l.direction, FlowDirection.tb);
    final s = module.templateSize(d, const Size(1152, 400))!;
    expect(s.height, greaterThanOrEqualTo(flowHeaderHeight + l.bounds.height));
    expect(s.width, greaterThanOrEqualTo(l.bounds.width));
    expect(s.width, lessThan(600), reason: 'no empty two thirds');
  });

  test('a Timeline or Org chart keeps its frame; a tiny chart is not below the minimum', () {
    expect(module.templateSize(sampleFlowForTimeline(), const Size(1152, 400)), isNull);
    final s = module.templateSize(chain(1), const Size(1152, 400))!;
    expect(s.width, greaterThanOrEqualTo(FlowModule.minTemplateSize.width));
    expect(s.height, greaterThanOrEqualTo(FlowModule.minTemplateSize.height));
  });

  test('fitTemplateBoxes sizes the flow boxes of a page, position kept', () {
    final registry = ModuleRegistry()..register(module);
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    page = page.insertNode(boxOf(roadmap5(), id: 'r')).insertNode(boxOf(vertical4(), id: 'v'));
    final out = fitTemplateBoxes(page, registry);
    final r = out.node('r')! as BoxRecord;
    final v = out.node('v')! as BoxRecord;
    final lr = layoutRoadmap(roadmap5());
    final lv = layoutFlowchart(vertical4());
    expect(r.bounds.width, greaterThanOrEqualTo(lr.contentWidth));
    expect(r.bounds.height, greaterThanOrEqualTo(flowHeaderHeight + lr.contentHeight));
    expect(v.bounds.height, greaterThanOrEqualTo(flowHeaderHeight + lv.bounds.height));
    expect((r.bounds.x, r.bounds.y), (40, 60));
    expect(r.rev, 'r1');
  });
}

FlowData sampleFlowForTimeline() => fflow([fitem('a'), fitem('b')], const [], top: const {'view': 'timeline'});
