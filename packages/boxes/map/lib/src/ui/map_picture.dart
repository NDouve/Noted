// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

import '../../map_model.dart';
import 'map_painting.dart';

/// The most work of one frame, in vertices.
const int mapSlice = 20000;

/// How much of the view is drawn past each side of it.
const double _marginShare = 0.25;

/// The most pixels of a picture's side.
const double _mostPixels = 4096;

/// Zoom levels past which an old picture says nothing about a view.
const double _farZoom = 8;

/// What a picture shows, apart from where.
typedef _Content = ({List<MapSceneLayer> layers, MapLook look, double ratio, double width, double height});

bool _isSame(_Content a, _Content b) =>
    a.ratio == b.ratio &&
    a.width == b.width &&
    a.height == b.height &&
    a.look == b.look &&
    listEquals(a.layers, b.layers);

/// Whether the picture made for [of] still holds all of [view] with room to
/// spare: the same zoom, and moved by less than half the margin.
bool _covers(MapCamera of, MapCamera view) =>
    of.zoom == view.zoom &&
    of.width == view.width &&
    of.height == view.height &&
    ((view.centerX - of.centerX) * view.scale).abs() <= view.width * _marginShare / 2 &&
    ((view.centerY - of.centerY) * view.scale).abs() <= view.height * _marginShare / 2;

/// Whether a picture for [of] would show too little of [view] to be finished.
bool _isFar(MapCamera of, MapCamera view) =>
    (of.zoom - view.zoom).abs() >= 2 ||
    ((view.centerX - of.centerX) * view.scale).abs() > view.width * (1 + _marginShare) ||
    ((view.centerY - of.centerY) * view.scale).abs() > view.height * (1 + _marginShare);

/// The picture of a map's layers on the screen. It is drawn around the view, in
/// slices of a bounded size, one a frame. Until a new one is whole, the last one
/// is painted, moved and scaled to where the view is now. No frame is asked for
/// when there is nothing to draw.
///
/// It tells its listeners when a picture is whole, never from [show].
final class MapPicture extends ChangeNotifier {
  MapPicture({this.slice = mapSlice});

  final int slice;

  _Run? _run;
  _Run? _shown;
  MapCamera? _wanted;
  double _ratio = 1;
  int? _callback;
  bool _isDisposed = false;

  /// Pictures begun and finished, and the vertices of the last slice, for the
  /// tests that count work.
  int started = 0;
  int finished = 0;
  int lastSliceVertices = 0;
  int slices = 0;

  bool get isDrawing => _run != null;
  bool get hasPicture => _shown?.image != null;

  /// The camera the painted picture was drawn for.
  MapCamera? get shownCamera => _shown?.camera;

  /// Whether a label was left out of the painted picture for want of room.
  bool get isLabelLeftOut => _shown?.labels.isLeftOut ?? false;
  List<MapLabel> get labels => _shown?.labels.placed ?? const [];

  /// Changes with every picture, also when there is none any more.
  int version = 0;

  /// Asks for [layers] as [camera] sees them. A view the picture still covers
  /// draws nothing. A picture being drawn is given up for other layers, another
  /// size or look, or a view far from it; otherwise it is finished first, so a
  /// view that keeps moving still gets pictures.
  void show(MapCamera camera, List<MapSceneLayer> layers, MapLook look, {double pixelRatio = 1}) {
    if (_isDisposed) return;
    if (camera.isEmpty || layers.isEmpty || !(pixelRatio > 0 && pixelRatio.isFinite)) {
      clear();
      return;
    }
    _wanted = camera;
    _ratio = pixelRatio;
    final _Content content = (
      layers: List.unmodifiable(layers),
      look: look,
      ratio: pixelRatio,
      width: camera.width,
      height: camera.height,
    );
    final run = _run;
    if (run != null) {
      if (!_isSame(run.content, content) || _isFar(run.camera, camera)) _start(camera, content);
      return;
    }
    final shown = _shown;
    if (shown != null && _isSame(shown.content, content) && _covers(shown.camera, camera)) return;
    _start(camera, content);
  }

  /// Drops the picture and what it holds of the layers.
  void clear() {
    if (_run == null && _shown == null) return;
    _cancel();
    _shown?.dispose();
    _shown = null;
    version++;
  }

  void _start(MapCamera camera, _Content content) {
    _cancel();
    started++;
    _run = _Run(camera, content);
    _schedule();
  }

  void _schedule() => _callback ??= SchedulerBinding.instance.scheduleFrameCallback(_frame);

  void _cancel() {
    if (_callback case final id?) SchedulerBinding.instance.cancelFrameCallbackWithId(id);
    _callback = null;
    _run?.dispose();
    _run = null;
  }

  void _frame(Duration _) {
    _callback = null;
    final run = _run;
    if (run == null || _isDisposed) return;
    final before = run.draw.vertices;
    final isDone = run.step(slice);
    slices++;
    lastSliceVertices = run.draw.vertices - before;
    if (!isDone) {
      _schedule();
      return;
    }
    _run = null;
    _shown?.dispose();
    _shown = run;
    finished++;
    version++;
    final wanted = _wanted!;
    if (!_covers(run.camera, wanted)) _start(wanted, run.content);
    notifyListeners();
  }

  /// Paints the last whole picture where its map is in [camera]'s view.
  void paint(Canvas canvas, MapCamera camera) => _shown?.paintAt(canvas, camera);

  @override
  void dispose() {
    _isDisposed = true;
    _cancel();
    _shown?.dispose();
    _shown = null;
    super.dispose();
  }
}

/// An image of the view and a margin around it, drawn a slice at a time.
abstract class _Raster {
  _Raster(this.camera, double asked) : marginX = camera.width * _marginShare, marginY = camera.height * _marginShare {
    final width = camera.width + 2 * marginX, height = camera.height + 2 * marginY;
    ratio = math.min(asked, _mostPixels / math.max(width, height));
    pixelWidth = math.max(1, (width * ratio).ceil());
    pixelHeight = math.max(1, (height * ratio).ceil());
  }

  final MapCamera camera;
  final double marginX;
  final double marginY;
  late final double ratio;
  late final int pixelWidth;
  late final int pixelHeight;

  /// What is drawn so far. Each slice is put on the one before, so a frame
  /// rasterizes the paths finished in its slice. A path holds about
  /// [mapPathMost] points at most: a longer line is stroked in pieces, and a
  /// larger area outlined so and filled a group of rings at a time. Two cases
  /// aren't bounded. An outline with its holes goes in one path whatever their
  /// number, or the whole area where the groups aren't worked out. And the fill
  /// also holds two points for each place its edge crosses the drawn area's
  /// border, so a ring that crosses it very often is rasterized whole in one
  /// frame.
  ui.Image? image;

  /// Puts what [draw] paints, in the view's coordinates, on the image.
  void compose(void Function(Canvas canvas) draw) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, pixelWidth.toDouble(), pixelHeight.toDouble()));
    final before = image;
    if (before != null) canvas.drawImage(before, Offset.zero, Paint());
    canvas
      ..scale(ratio)
      ..translate(marginX, marginY);
    draw(canvas);
    final picture = recorder.endRecording();
    image = picture.toImageSync(pixelWidth, pixelHeight);
    picture.dispose();
    before?.dispose();
  }

  /// Paints the image where its map is in [view]'s view.
  void paintAt(Canvas canvas, MapCamera view) {
    final image = this.image;
    if (image == null || view.isEmpty || (camera.zoom - view.zoom).abs() > _farZoom) return;
    final at = view.screenOfWorld(camera.worldX(-marginX), camera.worldY(-marginY));
    final scale = view.scale / camera.scale / ratio;
    canvas
      ..save()
      ..clipRect(Offset.zero & Size(view.width, view.height))
      ..drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        Rect.fromLTWH(at.x, at.y, image.width * scale, image.height * scale),
        Paint()..filterQuality = FilterQuality.low,
      )
      ..restore();
  }

  void dispose() {
    image?.dispose();
    image = null;
  }
}

/// One picture as it is drawn.
final class _Run extends _Raster {
  _Run(MapCamera camera, this.content) : super(camera, content.ratio) {
    draw = MapDrawJob(camera, content.layers, marginX: marginX, marginY: marginY);
    labels = MapLabelJob(
      camera,
      content.layers,
      (text) => measureMapLabel(text, content.look),
      marginX: marginX,
      marginY: marginY,
    );
  }

  final _Content content;
  late final MapDrawJob draw;
  late final MapLabelJob labels;
  final MapCanvasSink sink = MapCanvasSink();

  bool step(int slice) {
    var isDone = false;
    compose((canvas) {
      sink.canvas = canvas;
      isDone = draw.step(slice, sink);
      sink.flush();
      if (isDone) {
        isDone = labels.step(slice);
        if (isDone) paintMapLabels(canvas, labels.placed, content.look);
      }
      sink.canvas = null;
    });
    return isDone;
  }
}

/// What a selection was drawn from. The layer's data is held weakly, so that
/// what was drawn keeps no layer alive that the map let go of.
final class _Selected {
  _Selected(MapSceneLayer layer, this.feature, this.look)
    : data = WeakReference(layer.prepared),
      color = layer.color,
      width = layer.width;

  final WeakReference<MapPreparedLayer> data;
  final int? color;
  final double? width;
  final int feature;
  final MapLook look;

  bool isOf(MapSceneLayer layer, int feature, MapLook look) =>
      identical(data.target, layer.prepared) &&
      layer.color == color &&
      layer.width == width &&
      feature == this.feature &&
      look == this.look;
}

/// A selection as it is drawn, or drawn.
final class _Selecting extends _Raster {
  _Selecting(MapCamera camera, this.of, MapSceneLayer layer, this.asked)
    : sink = MapCanvasSink(of.look),
      super(camera, asked) {
    job = _pass(layer);
  }

  final _Selected of;
  final double asked;
  final MapCanvasSink sink;

  /// Null when all is drawn: it holds the layer.
  MapDrawJob? job;

  MapDrawJob _pass(MapSceneLayer layer) =>
      MapDrawJob(camera, [layer], marginX: marginX, marginY: marginY, only: of.feature);

  /// The vertices of the last slice.
  int vertices = 0;

  bool step(int slice) {
    var isDone = false;
    vertices = 0;
    compose((canvas) {
      sink.canvas = canvas;
      while (!isDone && vertices < slice) {
        final job = this.job!, before = job.vertices;
        final isPassed = job.step(slice - vertices, sink);
        sink.flush();
        vertices += job.vertices - before;
        if (!isPassed) break;
        if (sink.isOver) {
          isDone = true;
        } else {
          // Again, for the strokes over all the halos.
          sink.isOver = true;
          this.job = _pass(job.layers.single);
        }
      }
      sink.canvas = null;
    });
    if (isDone) job = null;
    return isDone;
  }

  @override
  void dispose() {
    job = null;
    super.dispose();
  }
}

/// The selected feature, painted apart from the picture, so that selecting draws
/// no layer again. It is drawn in slices, one a frame, the first at once, and
/// moved until the view leaves it; while it is drawn anew, the one before is
/// painted, moved and scaled.
///
/// It tells its listeners when a drawing that took more than one frame is whole.
/// [MapPainter] listens.
final class MapSelectionPicture extends ChangeNotifier {
  MapSelectionPicture({this.slice = mapSlice});

  final int slice;

  _Selecting? _run;
  _Selecting? _shown;
  int? _callback;
  bool _isDisposed = false;

  /// How often the feature was drawn, and the vertices of the last slice, for
  /// the tests that count work.
  int drawn = 0;
  int lastSliceVertices = 0;

  bool get isDrawing => _run != null;

  /// Paints feature [feature] of [layer] as selected; without one, nothing, and
  /// what was drawn is dropped.
  void paint(
    Canvas canvas,
    MapCamera camera,
    MapSceneLayer? layer,
    int feature,
    MapLook look, {
    double pixelRatio = 1,
  }) {
    if (_isDisposed) return;
    if (layer == null || feature < 0 || camera.isEmpty) {
      clear();
      return;
    }
    // Another feature's drawing is never shown for this one.
    if (_shown case final shown? when !shown.of.isOf(layer, feature, look)) {
      shown.dispose();
      _shown = null;
    }
    if (_run case final run?
        when !run.of.isOf(layer, feature, look) ||
            run.camera.width != camera.width ||
            run.camera.height != camera.height ||
            _isFar(run.camera, camera)) {
      _cancel();
    }
    if (_run == null && !(_shown != null && _shown!.asked == pixelRatio && _covers(_shown!.camera, camera))) {
      _run = _Selecting(camera, _Selected(layer, feature, look), layer, pixelRatio);
      _step();
    }
    _shown?.paintAt(canvas, camera);
  }

  /// One slice; whether that finished the drawing.
  bool _step() {
    final run = _run!;
    final isDone = run.step(slice);
    lastSliceVertices = run.vertices;
    if (!isDone) {
      _callback ??= SchedulerBinding.instance.scheduleFrameCallback(_frame);
      return false;
    }
    _shown?.dispose();
    _shown = run;
    _run = null;
    drawn++;
    return true;
  }

  void _frame(Duration _) {
    _callback = null;
    if (_run != null && _step()) notifyListeners();
  }

  void _cancel() {
    if (_callback case final id?) SchedulerBinding.instance.cancelFrameCallbackWithId(id);
    _callback = null;
    _run?.dispose();
    _run = null;
  }

  /// Drops what was drawn and what is being drawn.
  void clear() {
    _cancel();
    _shown?.dispose();
    _shown = null;
  }

  @override
  void dispose() {
    _isDisposed = true;
    clear();
    super.dispose();
  }
}

/// Paints a map's [picture] and its selection for [camera].
final class MapPainter extends CustomPainter {
  MapPainter(this.picture, this.camera, {required this.look, this.selection, this.selected, this.feature = -1})
    : version = picture.version,
      super(repaint: Listenable.merge([picture, selection]));

  final MapPicture picture;
  final MapCamera camera;
  final MapLook look;

  /// Kept by whoever builds this; it outlives the painter.
  final MapSelectionPicture? selection;
  final MapSceneLayer? selected;
  final int feature;
  final int version;

  @override
  void paint(Canvas canvas, Size size) {
    picture.paint(canvas, camera);
    selection?.paint(canvas, camera, selected, feature, look, pixelRatio: picture._ratio);
  }

  @override
  bool shouldRepaint(MapPainter oldDelegate) =>
      !identical(oldDelegate.picture, picture) ||
      oldDelegate.version != version ||
      oldDelegate.camera != camera ||
      oldDelegate.look != look ||
      oldDelegate.selected != selected ||
      oldDelegate.feature != feature;
}
