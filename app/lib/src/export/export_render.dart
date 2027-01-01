// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../app_theme.dart';

/// A box's picture, the [size] its view was laid out at, whether some of the
/// box is outside it ([isCut]), and whether its text is too small to read
/// ([isTiny]).
typedef BoxPicture = ({Uint8List png, Size size, bool isCut, bool isTiny});

/// The fewest pixels a page unit takes in a picture with text one can read:
/// a note's text is then about ten pixels high.
const double _readableScale = 2 / 3;

/// The host's PNG of a box's read-only view (design: rendering): [module]'s
/// `hostBuild` with a read-only [BoxBinding] (commit and requestBounds do
/// nothing, no find, no insertFilesBeside; the files come from [attachments]),
/// `offscreen` set so a module keeps it out of its live-editor registry, in
/// the paper theme (light, its main grounds white). The view is built from [data],
/// the record the page's controller holds, never from the live screen.
///
/// It is drawn in an overlay entry placed out of view (not `Offstage`, which
/// paints nothing), left for a frame or two and some time for fonts and
/// images, then rasterised at [pixelRatio], scaled down to the export caps.
/// The entry is removed afterwards. Null if the overlay is not there or the
/// view could not be rasterised.
///
/// With [grow] the view is laid out larger than [size], up to [exportMaxSide] a
/// side, until nothing in it scrolls: a table wider than its box is in the
/// picture whole.
Future<BoxPicture?> renderBoxPng({
  required BuildContext context,
  required BoxModule<Object?> module,
  required Object? data,
  required String boxId,
  required Size size,
  required AttachmentStore? attachments,
  bool grow = false,
  double pixelRatio = 2,
  Duration settle = const Duration(milliseconds: 120),
}) async {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null || size.width <= 0 || size.height <= 0) return null;
  final key = GlobalKey();
  var laidOut = size;
  final entry = OverlayEntry(
    maintainState: true,
    builder: (context) => Positioned(
      // Out of view, to the left of the window; it is still laid out and painted.
      left: -laidOut.width - 200,
      top: 0,
      width: laidOut.width,
      height: laidOut.height,
      child: ExcludeSemantics(
        child: IgnorePointer(
          child: ExcludeFocus(
            child: Theme(
              data: buildNotedPaperTheme(),
              child: RepaintBoundary(
                key: key,
                // White paper inside the boundary, so it is in the picture.
                child: ColoredBox(
                  color: Colors.white,
                  child: Material(
                    type: MaterialType.transparency,
                    child: Builder(
                      builder: (context) => module.hostBuild(
                        context,
                        BoxBinding(
                          boxId: boxId,
                          data: data,
                          bounds: Offset.zero & laidOut,
                          readOnly: true,
                          autoHeight: false,
                          autofocus: false,
                          commit: (_) {},
                          requestBounds: (_) {},
                          attachments: attachments,
                          offscreen: true,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  overlay.insert(entry);
  try {
    await _frames(2);
    await Future<void>.delayed(settle);
    await _frames(1);
    var over = Offset.zero;
    if (grow) {
      // One side at a time: a wider view may be shorter.
      for (var pass = 0; pass < 4; pass++) {
        over = _scrolledAway(key.currentContext);
        final wide = _grown(laidOut.width, over.dx);
        final next = wide > laidOut.width
            ? Size(wide, laidOut.height)
            : Size(wide, _grown(laidOut.height, over.dy));
        if (next == laidOut) break;
        laidOut = next;
        entry.markNeedsBuild();
        await _frames(2);
      }
      over = _scrolledAway(key.currentContext);
    }
    final boundary = key.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) return null;
    final scale = exportRasterSize(laidOut, pixelRatio).scale;
    final image = await boundary.toImage(pixelRatio: scale);
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      if (bytes == null) return null;
      return (
        png: bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
        size: laidOut,
        isCut: over != Offset.zero,
        isTiny: scale < _readableScale,
      );
    } finally {
      image.dispose();
    }
  } finally {
    entry.remove();
    entry.dispose();
  }
}

/// A side of [length] with [over] more, up to [exportMaxSide]; one that is
/// longer already stays.
double _grown(double length, double over) =>
    over <= 0 ? length : math.max(length, math.min(length + over, exportMaxSide.toDouble()).ceilToDouble());

/// How far the views under [context] scroll across and down: what a picture of
/// them leaves out. One that the user can't scroll isn't counted.
Offset _scrolledAway(BuildContext? context) {
  var across = 0.0, down = 0.0;
  void visit(Element e) {
    if (e is StatefulElement && e.state is ScrollableState) {
      final p = (e.state as ScrollableState).position;
      if (p.hasContentDimensions && p.physics.allowUserScrolling) {
        final over = p.maxScrollExtent - p.minScrollExtent;
        // Less than a pixel is rounding.
        if (over >= 1) {
          p.axis == Axis.horizontal ? across = math.max(across, over) : down = math.max(down, over);
        }
      }
    }
    e.visitChildElements(visit);
  }

  context?.visitChildElements(visit);
  return Offset(across, down);
}

/// Waits for [n] frames to have been drawn.
Future<void> _frames(int n) async {
  for (var i = 0; i < n; i++) {
    final done = Completer<void>();
    SchedulerBinding.instance.addPostFrameCallback((_) => done.complete());
    SchedulerBinding.instance.scheduleFrame();
    await done.future;
  }
}
