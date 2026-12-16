// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' show Size;

import 'package:noted_core/noted_core.dart';

import 'module_registry.dart';

/// The largest a frame may be made by [fitTemplateBoxes], in page units.
const Size templateFitMaxSize = Size(1600, 1000);

/// [page], a page just made from a template, with each box's frame sized by
/// its module's `templateSize` (Box API 0.23): width and height only, the
/// position kept, each side bounded by [templateFitMaxSize]. A box whose
/// module answers null, is switched off, isn't registered or doesn't decode
/// keeps its frame, and so does every box's data (a resize is geometry; no
/// content or revision changes). Call it only on a page made by
/// `instantiatePage` or `instantiateBinder`, before it is first saved: a box
/// the user placed or resized is never passed through it.
NotedPage fitTemplateBoxes(NotedPage page, ModuleRegistry registry) {
  var out = page;
  for (final node in page.nodes) {
    if (node is! BoxRecord) continue;
    final b = node.bounds;
    final module = registry.moduleFor(node.typeId);
    if (module == null) continue;
    final Object? data;
    switch (registry.codecs.resolve(node)) {
      case LiveBox(data: final d):
        data = d;
      default:
        continue;
    }
    final Size? want;
    try {
      want = module.hostTemplateSize(data, Size(b.width, b.height));
    } on Object {
      continue;
    }
    if (want == null) continue;
    final w = want.width.clamp(1.0, templateFitMaxSize.width);
    final h = want.height.clamp(1.0, templateFitMaxSize.height);
    out = out.replaceNode(node.withBounds(Bounds(b.x, b.y, w, h)));
  }
  return out;
}
