// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';

import 'active_photos.dart';
import 'photo_pane.dart';
import 'photos_look.dart';

/// Draws over [pane] what is selected, what is under way and where the keys
/// have the tool. A move of the pointer draws this alone.
final class PhotosOverlayPainter extends CustomPainter {
  PhotosOverlayPainter(this.box, this.pane, this.texts) : super(repaint: box.input);

  final ActivePhotos box;
  final PhotoPane pane;

  /// The laid out words of the previews, whose lengths change all the time.
  final PhotoTexts texts;

  /// How often one was drawn, for the tests that count work.
  @visibleForTesting
  static int paints = 0;

  @override
  void paint(Canvas canvas, Size size) {
    paints++;
    final input = box.input, look = pane.look, previews = input.previews;
    canvas
      ..save()
      ..clipRect(Offset.zero & size);
    for (final laid in pane.laid) {
      final id = laid.mark!.id;
      if (box.selection.contains(id)) {
        laid.paint(canvas, look, halo: look.accent);
      } else if (id == input.hovered) {
        laid.paint(canvas, look, halo: look.accent.withValues(alpha: 0.5));
      }
    }
    for (final shape in previews) {
      LaidMark(pane, shape, texts: texts).paint(canvas, look);
    }
    if (!input.isBusy) {
      for (final at in input.handles.values) {
        final radius = box.isTouch ? 9.0 : 5.0;
        canvas
          ..drawCircle(at, radius + 1.5, Paint()..color = look.accent)
          ..drawCircle(at, radius, Paint()..color = look.surface);
      }
    }
    if (input.crosshair case final point?) paintCrosshair(canvas, look, pane.toScreen(point));
    canvas.restore();
  }

  // It is made anew when what the box tells of has changed.
  @override
  bool shouldRepaint(PhotosOverlayPainter oldDelegate) => true;

  @override
  bool? hitTest(Offset position) => null;
}

/// Where the keys have the tool.
void paintCrosshair(Canvas canvas, PhotosLook look, Offset at) {
  for (final (color, width) in [(look.surface, 5.0), (look.accent, 2.0)]) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = width;
    canvas
      ..drawLine(at - const Offset(12, 0), at + const Offset(12, 0), paint)
      ..drawLine(at - const Offset(0, 12), at + const Offset(0, 12), paint);
  }
}
