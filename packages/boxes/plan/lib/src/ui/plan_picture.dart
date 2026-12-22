// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../plan_model.dart';
import 'plan_frame.dart';
import 'plan_legend.dart';
import 'plan_look.dart';
import 'plan_painter.dart';
import 'plan_scene.dart';
import 'plan_summary.dart';
import 'plan_viewport.dart';

/// The keys of the two parts of the picture.
const Key planPictureKey = ValueKey('plan-picture');
const Key planLegendKey = ValueKey('plan-legend');

// Around the plan: a pin reaches this far from its point, with the sign beside
// it.
const double _space = 28;

/// The size the picture of a [box] is laid out at. The host makes fewer pixels
/// than the box is wide for a large one; it is laid out smaller then, so a text
/// has the pixels it has on the screen, or is left out for want of room.
Size _layoutSize(Size box) => box.isEmpty ? Size.zero : box * exportRasterSize(box, 1).scale;

// The text size of this device is for its screen, not for a picture.
PlanLook _lookOf(ThemeData theme) => PlanLook.from(theme, onCanvas: false, scaler: TextScaler.noScaling);

PlanLegendView _viewOf(PlanFrame frame) => (
  scale: frame.viewport.scale,
  // Its name can be there without it.
  showsAreas: frame.labels.any(
    (label) => switch (label.shape) {
      RoomShape(:final face) => face?.area != null && label.lines.length > 1,
      _ => false,
    },
  ),
);

/// What an export shows: the whole of a plan's visible layers, and a legend
/// under it. It knows nothing of the plan on the screen.
class PlanPicture extends StatefulWidget {
  const PlanPicture({super.key, required this.data, required this.size});

  final PlanData data;

  /// The size of the box.
  final Size size;

  @override
  State<PlanPicture> createState() => _PlanPictureState();
}

class _PlanPictureState extends State<PlanPicture> {
  late PlanScene _scene = PlanScene(widget.data);
  final PlanTexts _texts = PlanTexts();
  PlanLegend? _legend;

  @override
  void didUpdateWidget(PlanPicture oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.data, widget.data)) _scene = PlanScene(widget.data);
  }

  @override
  void dispose() {
    _legend?.dispose();
    _texts.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final look = _lookOf(Theme.of(context)), size = _layoutSize(widget.size);
    _legend?.dispose();
    final legend = _legend = PlanLegend(widget.data, look, size);
    PlanFrame above(double height) => PlanFrame(
      scene: _scene,
      viewport: PlanViewport.fitted(Size(size.width, size.height - height), _scene.content, leastSpace: _space),
      marks: const PlanMarks(),
      look: look,
      texts: _texts,
    );
    var frame = above(legend.height);
    // A shorter one leaves more to the plan, if it is as short under that.
    final height = legend.heightIn(_viewOf(frame));
    if (height < legend.height) {
      final larger = above(height);
      if (legend.heightIn(_viewOf(larger)) <= height) frame = larger;
    }
    final drawing = frame.viewport.size;
    return FittedBox(
      fit: BoxFit.fill,
      child: SizedBox.fromSize(
        size: size,
        child: Column(
          children: [
            CustomPaint(key: planPictureKey, size: drawing, painter: PlanPainter(frame, showGrid: false)),
            CustomPaint(
              key: planLegendKey,
              size: Size(size.width, size.height - drawing.height),
              painter: PlanLegendPainter(legend, _viewOf(frame)),
            ),
          ],
        ),
      ),
    );
  }
}

/// One sentence with what the picture of [data] in a box of [size] leaves out,
/// or null. It names no page, and nothing the user wrote.
String? planPictureNotice(PlanData data, Size size) {
  final hidden = {
    for (final list in PlanList.values)
      for (final item in data.itemsOf(list))
        if (layerOf(item, list) case final layer? when !data.layer(layer).visible) layer,
  };
  final legend = PlanLegend(data, _lookOf(notedThemeData(Brightness.light)), _layoutSize(size))..dispose();
  final repairs = data.analysis.repairCount;
  final parts = [
    if (hidden.isNotEmpty)
      'hidden ${hidden.length == 1 ? 'layer' : 'layers'} left out: '
          '${[for (final layer in PlanLayer.values)
            if (hidden.contains(layer)) layer.name].join(', ')}',
    // A tracing image that isn't there goes here.
    if (repairs > 0) repairText(repairs),
    if (!data.analysis.isChecked) 'the plan is too large to check for repairs',
    ?switch (legend.content) {
      PlanLegendContent.all => null,
      PlanLegendContent.scale => 'the box is too small for the names of the layers',
      PlanLegendContent.none => 'the box is too small for the scale and the names of the layers',
    },
  ];
  if (parts.isEmpty) return null;
  final sentence = parts.join('; ');
  return '${sentence[0].toUpperCase()}${sentence.substring(1)}.';
}
