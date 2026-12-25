// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// The space between a new box and the one it is put beside.
const double boxGap = 24;

/// Adds an empty box of [codec] where the user asked for it, or else in the
/// middle of the view and beside what it would cover there. It is selected and
/// brought into view. With a [leastWidth] it is as wide as fits the view, up to
/// [size].
void insertInFreePlace<T>(CommandHost host, BoxCodec<T> codec, Size size, {double? leastWidth}) {
  final canvas = host.controller;
  if (canvas.readOnly) return;
  final point = host.invocation?.anchor, centre = point ?? host.viewCentre;
  final view = _viewWidth(host);
  final width = leastWidth == null || view == null
      ? size.width
      : (view - 2 * boxGap).clamp(leastWidth, size.width).toDouble();
  final taken = canvas.page.nodes.map((node) => node.bounds).nonNulls.toList();
  var at = Rect.fromLTWH(40, 40, width, size.height);
  if (centre != null) {
    at = Rect.fromCenter(center: centre, width: width, height: size.height);
  } else {
    final selected = canvas.selectedId == null ? null : canvas.page.node(canvas.selectedId!)?.bounds;
    final beside = selected ?? (taken.isEmpty ? null : taken.reduce((a, b) => a.union(b)));
    if (beside != null) at = Rect.fromLTWH(beside.x, beside.bottom + 16, width, size.height);
  }
  if (point == null) at = freePlace(at, [for (final bounds in taken) bounds.rect]);
  final box = createBox(codec, Bounds(at.left, at.top, at.width, at.height), device: canvas.deviceName);
  canvas.insertBox(box, autofocus: true);
  if (host is! PageCanvasState) return;
  // Once the canvas knows how far the page reaches now.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (host.mounted && identical(host.controller, canvas) && canvas.page.node(box.id) != null) {
      host.find.onReveal?.call(box.id);
    }
  });
}

/// The width of the view in page units. Zoomed in it counts as at 100%, since a
/// box that is brought into view zooms out.
double? _viewWidth(CommandHost host) {
  if (host is! PageCanvasState || host.controller.focusViewId != null) return null;
  final view = host.view, centre = host.viewCentre;
  if (view == null || centre == null) return null;
  return view.toScreen(centre).dx * 2 / math.min(view.scale, 1);
}

/// [wanted], or a place of its size beside what it covers of [taken]: at the
/// right, else below, else as far to the right as it takes.
Rect freePlace(Rect wanted, List<Rect> taken) {
  List<Rect> under(Rect place) => [
    for (final rect in taken)
      if (rect.overlaps(place)) rect,
  ];
  final covered = under(wanted);
  if (covered.isEmpty) return wanted;
  final all = covered.reduce((a, b) => a.expandToInclude(b));
  final below = Offset(all.left, all.bottom + boxGap) & wanted.size;
  var right = Offset(all.right + boxGap, all.top) & wanted.size;
  if (under(right).isNotEmpty && under(below).isEmpty) return below;
  for (var hit = under(right); hit.isNotEmpty; hit = under(right)) {
    right = Offset(hit.map((rect) => rect.right).reduce(math.max) + boxGap, all.top) & wanted.size;
  }
  return right;
}
