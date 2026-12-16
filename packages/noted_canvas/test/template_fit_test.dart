// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Box API 0.23 `templateSize` and the host's `fitTemplateBoxes`.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

class _Codec extends BoxCodec<String> {
  const _Codec(this.id);
  final String id;
  @override
  String get typeId => id;
  @override
  int get dataVersion => 1;
  @override
  BoxApiVersion get apiVersion => boxApiVersion;
  @override
  BoxSizing get sizing => BoxSizing.fixed;
  @override
  String create() => '';
  @override
  String decode(Object? json, int storedVersion) => json! as String;
  @override
  Object? encode(String data) => data;
  @override
  String snapshotText(String data) => data;
  @override
  AiExposure aiExposure(String data) => AiText(data);
}

class _Module extends BoxModule<String> {
  _Module(this.id, this.size);
  final String id;
  final Size? size;

  @override
  BoxCodec<String> get codec => _Codec(id);
  @override
  Widget buildEditor(BuildContext context, BoxContext<String> box) => const SizedBox();
  @override
  Widget buildView(BuildContext context, BoxContext<String> box) => const SizedBox();
  @override
  Size? templateSize(String data, Size current) => size;
}

BoxRecord _box(String id, String type) => BoxRecord.create(
  id: id,
  typeId: type,
  dataVersion: 1,
  bounds: const Bounds(10, 20, 300, 100),
  data: RawJson.encode('x'),
  snapshotText: 'x',
  rev: 'r1',
);

void main() {
  late ModuleRegistry registry;
  late NotedPage page;

  setUp(() {
    registry = ModuleRegistry()
      ..register(_Module('t.fit', const Size(500, 250)))
      ..register(_Module('t.huge', const Size(9000, 9000)))
      ..register(_Module('t.null', null));
    page = NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0))
        .insertNode(_box('a', 't.fit'))
        .insertNode(_box('b', 't.null'))
        .insertNode(_box('c', 't.huge'))
        .insertNode(_box('d', 't.unregistered'));
  });

  Bounds at(NotedPage p, String id) => (p.node(id)! as BoxRecord).bounds;

  test('a module that answers a size gets it, its position kept', () {
    final out = fitTemplateBoxes(page, registry);
    expect(at(out, 'a'), const Bounds(10, 20, 500, 250));
  });

  test('a module that answers null, and a box of no module, keep their frames', () {
    final out = fitTemplateBoxes(page, registry);
    expect(at(out, 'b'), const Bounds(10, 20, 300, 100));
    expect(at(out, 'd'), const Bounds(10, 20, 300, 100));
  });

  test('the size is bounded', () {
    final b = at(fitTemplateBoxes(page, registry), 'c');
    expect((b.width, b.height), (templateFitMaxSize.width, templateFitMaxSize.height));
  });

  test('only geometry changes: data and revision stay', () {
    final out = fitTemplateBoxes(page, registry);
    final a = out.node('a')! as BoxRecord;
    final before = page.node('a')! as BoxRecord;
    expect(a.rev, before.rev);
    expect(a.data!.text, before.data!.text);
  });
}
