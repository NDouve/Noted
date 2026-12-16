// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A page or binder made from a template has each box fitted to its module's
// templateSize before its first write (Box API 0.23), and a managed page is
// reflowed so the stored layout and heights agree. A node Noted doesn't own is
// written back as read.

import 'dart:io';
import 'dart:ui' show Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_canvas/noted_canvas.dart' show templateFitMaxSize;
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

const _foreign = '{ "id":"t",  "type":"text", "x":100.0,"y":150.0,"width":100,"height":50,"text":"hi" }';

FlowData _roadmap() => FlowData(
  top: const {'view': 'roadmap'},
  statuses: FlowData.defaultStatuses(),
  items: [
    for (var i = 0; i < 5; i++) ...[
      FlowItem({'id': 'p$i', 'title': 'Phase $i', 'status': 'todo', 'order': 'a$i'}),
      FlowItem({'id': 's$i', 'title': 'Step $i', 'status': 'todo', 'parent': 'p$i', 'order': 'a'}),
    ],
  ],
);

BoxRecord _flow(String id, Bounds bounds, {RawJson? layout}) {
  final box = BoxRecord.create(
    id: id,
    typeId: flowTypeId,
    dataVersion: 1,
    bounds: bounds,
    data: RawJson.encode(const FlowCodec().encode(_roadmap())),
    snapshotText: '',
    rev: 'r1',
  );
  return layout == null ? box : box.withRawLayout(layout);
}

BoxRecord _note(String id, Bounds bounds, RawJson layout) => BoxRecord.create(
  id: id,
  typeId: 'noted.note',
  dataVersion: 1,
  bounds: bounds,
  data: RawJson.encode(const {}),
  snapshotText: '',
  rev: 'r2',
).withRawLayout(layout);

void main() {
  late Directory root;
  late Notebook nb;
  final want = FlowModule().templateSize(_roadmap(), const Size(300, 100))!;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_template_fit');
    nb = Notebook(
      PageStore(await Directory('${root.path}/pages').create()),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/app/binders.json'),
    );
    await nb.load();
  });

  tearDown(() async {
    await nb.flush();
    nb.dispose();
    await deleteTestFolder(root);
  });

  NotedPage pageWith(List<CanvasNode> nodes, {bool managed = false}) {
    var p = NotedPage.create(PageMeta.create(id: newId(), title: 'T', order: 0));
    if (managed) p = p.withMeta(p.meta.withManaged(true));
    for (final n in nodes) {
      p = p.insertNode(n);
    }
    return p;
  }

  Future<NotedPage> madeFrom(NotedPage page) async {
    final id = await nb.createPageFromTemplate(NotedTemplate.forPage(name: 'T', page: page));
    await nb.flush();
    return readPage(File(PageStore(Directory('${root.path}/pages')).pathFor(id)).readAsStringSync());
  }

  test('a flow box smaller than its templateSize gets the fitted height', () async {
    final made = await madeFrom(pageWith([_flow('f', const Bounds(40, 60, 300, 100))]));
    final f = made.nodes.whereType<BoxRecord>().single;
    expect(f.bounds.height, want.height);
    expect(f.bounds.width, want.width.clamp(1, templateFitMaxSize.width));
    expect((f.bounds.x, f.bounds.y), (40, 60));
  });

  test('a managed template page is reflowed before its first write', () async {
    final full = BoxLayout(area: LayoutArea.full, order: 'a0000').toRaw();
    final next = BoxLayout(area: LayoutArea.full, order: 'a0001').toRaw();
    final made = await madeFrom(
      pageWith([
        _flow('f', const Bounds(0, 0, 1152, 100), layout: full),
        _note('n', const Bounds(0, 124, 1152, 100), next),
      ], managed: true),
    );
    final boxes = made.nodes.whereType<BoxRecord>().toList();
    final f = boxes.firstWhere((b) => b.typeId == flowTypeId);
    final n = boxes.firstWhere((b) => b.typeId == 'noted.note');
    expect(f.bounds.height, want.height);
    expect(f.layout, isNotNull);
    expect(n.bounds.y, greaterThanOrEqualTo(f.bounds.bottom + layoutRowGap));
    expect(identical(reflowManaged(made), made), isTrue, reason: 'nothing left to move');
  });

  test('a foreign node in a template page is as instantiation alone leaves it', () async {
    final text = ForeignNode.read(RawJson.trusted(_foreign), fallbackId: 't');
    final template = NotedTemplate.forPage(
      name: 'T',
      page: pageWith([_flow('f', const Bounds(40, 60, 300, 100)), text]),
    );
    final alone = template.instantiatePage(order: 0).nodes.whereType<ForeignNode>().single;
    final id = await nb.createPageFromTemplate(template);
    await nb.flush();
    final made = readPage(File(PageStore(Directory('${root.path}/pages')).pathFor(id)).readAsStringSync());
    final t = made.nodes.whereType<ForeignNode>().single; // a new page's nodes get new ids
    expect(t.raw.text, alone.raw.text.replaceFirst(alone.id, t.id), reason: 'only the id differs');
    expect(t.bounds, alone.bounds);
    expect(made.nodes.whereType<BoxRecord>().single.bounds.height, want.height, reason: 'the box was fitted');
  });

  test('a box type the page header disallows keeps its frame and bytes', () async {
    var page = pageWith([_flow('f', const Bounds(40, 60, 300, 100))]);
    page = page.withMeta(page.meta.withBoxType(flowTypeId, false));
    final template = NotedTemplate.forPage(name: 'T', page: page);
    final alone = template.instantiatePage(order: 0).nodes.whereType<BoxRecord>().single;
    final made = await madeFrom(page);
    final f = made.nodes.whereType<BoxRecord>().single;
    expect(f.bounds, const Bounds(40, 60, 300, 100));
    // Instantiation mints a new id and revision; nothing else differs.
    expect(
      f.toRaw().text,
      alone.toRaw().text.replaceFirst(alone.id, f.id).replaceFirst(alone.rev!, f.rev!),
    );
  });

  test('a managed page of a binder made from a template is reflowed before its first write', () async {
    final full = BoxLayout(area: LayoutArea.full, order: 'a0000').toRaw();
    final next = BoxLayout(area: LayoutArea.full, order: 'a0001').toRaw();
    final tpl = NotedTemplate.forBinder(
      name: 'B',
      binder: Binder.create(title: 'B', color: binderPalette.first),
      pages: [
        pageWith([
          _flow('f', const Bounds(0, 0, 1152, 100), layout: full),
          _note('n', const Bounds(0, 124, 1152, 100), next),
        ], managed: true),
      ],
    );
    final target = await Directory('${root.path}/binders/Managed').create(recursive: true);
    await nb.createBinderFromTemplate(tpl, target.path, openCover: false);
    await nb.flush();
    final store = PageStore(target);
    final ext = store.pathFor('x').substring(store.pathFor('x').lastIndexOf('.'));
    final page = readPage(
      target.listSync().whereType<File>().singleWhere((f) => f.path.endsWith(ext)).readAsStringSync(),
    );
    final boxes = page.nodes.whereType<BoxRecord>().toList();
    final f = boxes.firstWhere((b) => b.typeId == flowTypeId);
    final n = boxes.firstWhere((b) => b.typeId == 'noted.note');
    expect(f.bounds.height, want.height);
    expect(n.bounds.y, greaterThanOrEqualTo(f.bounds.bottom + layoutRowGap));
  });

  test('a binder made from a template fits every page', () async {
    final tpl = NotedTemplate.forBinder(
      name: 'B',
      binder: Binder.create(title: 'B', color: binderPalette.first),
      pages: [
        pageWith([_flow('f1', const Bounds(40, 60, 300, 100))]),
        pageWith([_flow('f2', const Bounds(10, 10, 200, 80))]),
      ],
    );
    final target = await Directory('${root.path}/binders/Made').create(recursive: true);
    await nb.createBinderFromTemplate(tpl, target.path, openCover: false);
    await nb.flush();
    final store = PageStore(target);
    final ext = store.pathFor('x').substring(store.pathFor('x').lastIndexOf('.'));
    final pages = [
      for (final f in target.listSync().whereType<File>())
        if (f.path.endsWith(ext)) readPage(f.readAsStringSync()),
    ];
    expect(pages, hasLength(2));
    for (final p in pages) {
      expect(p.nodes.whereType<BoxRecord>().single.bounds.height, want.height);
    }
  });
}
