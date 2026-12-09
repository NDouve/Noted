// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart';

/// A box of type `test.plain` with [data], placed at [bounds].
BoxRecord plainBox(String id, {Bounds? at, String data = 'x', String? rev, String typeId = 'test.plain'}) => BoxRecord.create(
  id: id,
  typeId: typeId,
  dataVersion: 1,
  bounds: at ?? const Bounds(0, 0, 100, 50),
  data: RawJson.encode(data),
  snapshotText: 'snap:$data',
  rev: rev ?? 'r-$id',
);

/// A layout box in [area]: x and width follow the area, [y] and [height] as given.
BoxRecord layoutBox(
  String id,
  String order, {
  LayoutArea area = LayoutArea.main,
  double y = 0,
  double height = 80,
  bool pinned = false,
  String typeId = 'test.plain',
  String data = 'x',
}) {
  final b = plainBox(id, at: Bounds(area.x, y, area.width, height), data: data, typeId: typeId);
  return b.withRawLayout(BoxLayout(area: area, order: order, pinned: pinned).toRaw());
}

/// A held box (no layout) at [at].
BoxRecord heldBox(String id, Bounds at) => plainBox(id, at: at);

NotedPage managedPage(List<CanvasNode> nodes) {
  var p = NotedPage.create(PageMeta.create(id: 'p', title: 'T', order: 0)).withMeta(
    PageMeta.create(id: 'p', title: 'T', order: 0).withManaged(true),
  );
  for (final n in nodes) {
    p = p.insertNode(n);
  }
  return p;
}

Bounds boundsOf(NotedPage p, String id) => (p.node(id)! as BoxRecord).bounds;

bool nearBounds(Bounds a, Bounds b, {double gap = 24}) =>
    a.x < b.right + gap && b.x < a.right + gap && a.y < b.bottom + gap && b.y < a.bottom + gap;
