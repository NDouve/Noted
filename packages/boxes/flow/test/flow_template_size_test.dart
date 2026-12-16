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

  test('a tracker is taller by its controls row and checks strip', () {
    final plain = roadmap5();
    final tracker = plain.withTop({'tracker': {'v': 1}});
    expect(tracker.isTracker, isTrue);
    final p = module.templateSize(plain, const Size(1152, 400))!;
    final t = module.templateSize(tracker, const Size(1152, 400))!;
    expect(t.height - p.height, flowTrackerBarHeight + flowTrackerStripHeight);
  });

  test('content over the bound is clamped by the host', () {
    final many = FlowData(
      top: const {'view': 'roadmap'},
      statuses: FlowData.defaultStatuses(),
      items: [for (var i = 0; i < 9; i++) FlowItem({'id': 'p$i', 'title': 'P$i', 'status': 'todo', 'order': 'a$i'})],
    );
    expect(module.templateSize(many, const Size(1152, 400))!.width, greaterThan(templateFitMaxSize.width));
    final registry = ModuleRegistry()..register(module);
    final out = fitTemplateBoxes(NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(boxOf(many, id: 'm')), registry);
    expect((out.node('m')! as BoxRecord).bounds.width, templateFitMaxSize.width);
  });

  test('a laid-out flow box on a managed page gets the content height; reflow keeps it and moves the next box below', () {
    final registry = ModuleRegistry()..register(module);
    final full = BoxLayout(area: LayoutArea.full, order: 'a0000').toRaw();
    final next = BoxLayout(area: LayoutArea.full, order: 'a0001').toRaw();
    final flow = boxOf(roadmap5(), id: 'f').withRawLayout(full).withBounds(const Bounds(0, 0, 1152, 400));
    final note = BoxRecord.create(
      id: 'n',
      typeId: 'noted.note',
      dataVersion: 1,
      bounds: const Bounds(0, 424, 1152, 100),
      data: RawJson.encode(const {}),
      snapshotText: '',
      rev: 'r2',
    ).withRawLayout(next);
    var page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0));
    page = page.withMeta(page.meta.withManaged(true)).insertNode(flow).insertNode(note);
    final fitted = fitTemplateBoxes(page, registry);
    final f = fitted.node('f')! as BoxRecord;
    final lr = layoutRoadmap(roadmap5());
    expect(f.bounds.x, 0);
    expect(f.bounds.width, 1152);
    expect(f.bounds.height, flowHeaderHeight + lr.contentHeight + 8);
    expect(f.layout, isNotNull);
    expect(layoutMismatch(f, f.layout!), isFalse);
    final flowed = reflowManaged(fitted);
    final f2 = flowed.node('f')! as BoxRecord;
    final n2 = flowed.node('n')! as BoxRecord;
    expect(f2.layout, isNotNull);
    expect(f2.bounds.height, f.bounds.height);
    expect(n2.bounds.y, greaterThanOrEqualTo(f2.bounds.bottom + layoutRowGap));
  });
}

FlowData sampleFlowForTimeline() => fflow([fitem('a'), fitem('b')], const [], top: const {'view': 'timeline'});
