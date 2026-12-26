// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../plan_model.dart';
import 'plan_frame.dart';
import 'plan_legend.dart';
import 'plan_look.dart';
import 'plan_painter.dart';
import 'plan_scene.dart';
import 'plan_strokes.dart' show PlanPattern;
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
Size _layoutSize(Size box) => box * exportRasterSize(box, 1).scale;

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
  patterned: {
    // A wall's line is the structure's, whatever its size.
    if (frame.shapes.any((shape) => shape is WallShape || (shape is UnusableShape && shape.points.length > 1)))
      PlanLayer.structure,
    for (final shape in frame.shapes.whereType<SymbolShape>())
      if (frame.patternOf(shape) == PlanPattern.of(shape.symbol.layer)) shape.symbol.layer,
  },
);

/// Where everything is in the picture of a plan in a box of a size, for the
/// picture itself and for what is said with it.
final class PlanPictureLayout {
  PlanPictureLayout(this.scene, Size box, PlanLook look, PlanTexts texts) : size = _layoutSize(box) {
    legend = PlanLegend(scene.data, look, size, layers: {for (final shape in scene.shapes) ?shape.layer});
    PlanFrame above(double height) => PlanFrame(
      scene: scene,
      viewport: PlanViewport.fitted(Size(size.width, size.height - height), scene.content, leastSpace: _space),
      marks: const PlanMarks(),
      look: look,
      texts: texts,
    );
    var frame = above(legend.height);
    // A shorter one leaves more to the plan, if it is as short under that.
    final height = legend.heightIn(_viewOf(frame));
    if (height < legend.height) {
      final larger = above(height);
      if (legend.heightIn(_viewOf(larger)) <= height) frame = larger;
    }
    this.frame = frame;
  }

  final PlanScene scene;
  final Size size;
  late final PlanLegend legend;
  late final PlanFrame frame;

  PlanLegendView get view => _viewOf(frame);

  void dispose() => legend.dispose();
}

/// What an export shows: the whole of a plan's visible layers, and a legend
/// under it. It knows nothing of the plan on the screen.
class PlanPicture extends StatefulWidget {
  const PlanPicture({super.key, required this.data, required this.size, this.picture});

  final PlanData data;

  /// The size of the box.
  final Size size;

  /// The picture of the tracing image, there while this is made. It is kept
  /// as long as this needs it.
  final ui.Image? picture;

  @override
  State<PlanPicture> createState() => _PlanPictureState();
}

class _PlanPictureState extends State<PlanPicture> {
  late PlanScene _scene = PlanScene(widget.data, isPicture: true);
  final PlanTexts _texts = PlanTexts();
  PlanPictureLayout? _layout;

  // The export may be over, and its picture freed, before this is gone.
  ui.Image? _picture;

  @override
  void initState() {
    super.initState();
    _picture = widget.picture?.clone();
  }

  @override
  void didUpdateWidget(PlanPicture oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.data, widget.data)) _scene = PlanScene(widget.data, isPicture: true);
  }

  @override
  void dispose() {
    _layout?.dispose();
    _picture?.dispose();
    _texts.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _layout?.dispose();
    final layout = _layout = PlanPictureLayout(_scene, widget.size, _lookOf(Theme.of(context)), _texts);
    final size = layout.size, drawing = layout.frame.viewport.size;
    return FittedBox(
      fit: BoxFit.fill,
      child: SizedBox.fromSize(
        size: size,
        child: Column(
          children: [
            CustomPaint(
              key: planPictureKey,
              size: drawing,
              painter: PlanPainter(layout.frame, showGrid: false, picture: _picture),
            ),
            CustomPaint(
              key: planLegendKey,
              size: Size(size.width, size.height - drawing.height),
              painter: PlanLegendPainter(layout.legend, layout.view),
            ),
          ],
        ),
      ),
    );
  }
}

/// One sentence with what the picture of [data] in a box of [size] leaves out,
/// or null; with [isImageMissing] its tracing image has no picture. It names no
/// page, and nothing the user wrote.
String? planPictureNotice(PlanData data, Size size, {bool isImageMissing = false}) {
  final hidden = {
    for (final list in PlanList.values)
      for (final item in data.itemsOf(list))
        if (layerOf(item, list) case final layer? when !data.layer(layer).visible) layer,
  };
  final texts = PlanTexts(), scene = PlanScene(data, isPicture: true);
  final layout = PlanPictureLayout(scene, size, _lookOf(notedThemeData(Brightness.light)), texts)..dispose();
  texts.dispose();
  // It is no item that can be mended here.
  final isUnreadable = data.analysis.problems.any((problem) => problem.kind == PlanProblemKind.unreadableImage);
  final repairs = data.analysis.repairCount - (isUnreadable ? 1 : 0), lost = scene.namesLeftOut;
  final content = layout.legend.content, labels = layout.frame.hiddenLabels;
  final noRoom = [
    if (content == PlanLegendContent.none) 'scale',
    if (content != PlanLegendContent.all && scene.shapes.any((shape) => shape.layer != null)) 'layer names',
    if (labels > 0) countOf(labels, 'label'),
  ];
  final isImageHidden = data.image?.isVisible == false;
  final parts = [
    if (hidden.isEmpty && isImageHidden) 'hidden tracing image left out',
    if (hidden.isNotEmpty)
      'hidden ${hidden.length == 1 && !isImageHidden ? 'layer' : 'layers'} left out: '
          '${[for (final layer in PlanLayer.values)
            if (hidden.contains(layer)) layer.name, if (isImageHidden) 'tracing image'].join(', ')}',
    if (isImageMissing || isUnreadable) 'the tracing image isn\'t there',
    if (repairs > 0) repairText(repairs),
    if (lost > 0) '${countOf(lost, 'room name')} left out: not in a closed room',
    if (!data.analysis.isChecked) 'the plan is too large to check for repairs',
    if (noRoom.isNotEmpty) '${noRoom.join(', ')} left out: the box is too small',
  ];
  if (parts.isEmpty) return null;
  final sentence = parts.join('; ');
  return '${sentence[0].toUpperCase()}${sentence.substring(1)}.';
}
