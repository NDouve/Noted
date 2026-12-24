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
  void paint(Canvas canvas, MapCamera camera) {
    final shown = _shown;
    final image = shown?.image;
    if (shown == null || image == null || camera.isEmpty) return;
    final of = shown.camera;
    if ((of.zoom - camera.zoom).abs() > _farZoom) return;
    final at = camera.screenOfWorld(of.worldX(-shown.marginX), of.worldY(-shown.marginY));
    final scale = camera.scale / of.scale / shown.ratio;
    canvas
      ..save()
      ..clipRect(Offset.zero & Size(camera.width, camera.height))
      ..drawImageRect(
        image,
        Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
        Rect.fromLTWH(at.x, at.y, image.width * scale, image.height * scale),
        Paint()..filterQuality = FilterQuality.low,
      )
      ..restore();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _cancel();
    _shown?.dispose();
    _shown = null;
    super.dispose();
  }
}

/// One picture as it is drawn.
final class _Run {
  _Run(this.camera, this.content) : marginX = camera.width * _marginShare, marginY = camera.height * _marginShare {
    final width = camera.width + 2 * marginX, height = camera.height + 2 * marginY;
    ratio = math.min(content.ratio, _mostPixels / math.max(width, height));
    pixelWidth = math.max(1, (width * ratio).ceil());
    pixelHeight = math.max(1, (height * ratio).ceil());
    draw = MapDrawJob(camera, content.layers, marginX: marginX, marginY: marginY);
    labels = MapLabelJob(
      camera,
      content.layers,
      (text) => measureMapLabel(text, content.look),
      marginX: marginX,
      marginY: marginY,
    );
  }

  final MapCamera camera;
  final _Content content;
  final double marginX;
  final double marginY;
  late final double ratio;
  late final int pixelWidth;
  late final int pixelHeight;
  late final MapDrawJob draw;
  late final MapLabelJob labels;
  final MapCanvasSink sink = MapCanvasSink();

  /// What is drawn so far. Each slice is put on the one before, so no frame
  /// rasterizes more than one slice.
  ui.Image? image;

  bool step(int slice) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder, Rect.fromLTWH(0, 0, pixelWidth.toDouble(), pixelHeight.toDouble()));
    final before = image;
    if (before != null) canvas.drawImage(before, Offset.zero, Paint());
    canvas
      ..scale(ratio)
      ..translate(marginX, marginY);
    sink.canvas = canvas;
    var isDone = draw.step(slice, sink);
    sink.flush();
    if (isDone) {
      isDone = labels.step(slice);
      if (isDone) paintMapLabels(canvas, labels.placed, content.look);
    }
    sink.canvas = null;
    final picture = recorder.endRecording();
    image = picture.toImageSync(pixelWidth, pixelHeight);
    picture.dispose();
    before?.dispose();
    return isDone;
  }

  void dispose() {
    image?.dispose();
    image = null;
  }
}

/// The selected feature, painted apart from the picture, so that selecting draws
/// no layer again. It is drawn once and moved until the view leaves it.
final class MapSelectionPicture {
  ui.Picture? _picture;
  MapCamera? _camera;
  MapSceneLayer? _layer;
  int _feature = -1;
  MapLook? _look;

  /// How often the feature was drawn, for the tests that count work.
  int drawn = 0;

  /// Paints feature [feature] of [layer] as selected; nothing without one.
  void paint(Canvas canvas, MapCamera camera, MapSceneLayer? layer, int feature, MapLook look) {
    if (layer == null || camera.isEmpty) {
      dispose();
      return;
    }
    final of = _camera;
    final isKept =
        _picture != null &&
        of != null &&
        _layer == layer &&
        _feature == feature &&
        _look == look &&
        _covers(of, camera);
    final from = isKept ? of : camera;
    if (!isKept) {
      _picture?.dispose();
      final recorder = ui.PictureRecorder();
      final sink = MapCanvasSink(look)..canvas = Canvas(recorder);
      final job = MapDrawJob(
        camera,
        [layer],
        marginX: camera.width * _marginShare,
        marginY: camera.height * _marginShare,
        only: feature,
      );
      while (!job.step(1 << 30, sink)) {}
      _picture = recorder.endRecording();
      _camera = camera;
      _layer = layer;
      _feature = feature;
      _look = look;
      drawn++;
    }
    final at = camera.screenOfWorld(from.worldX(0), from.worldY(0));
    canvas
      ..save()
      ..clipRect(Offset.zero & Size(camera.width, camera.height))
      ..translate(at.x, at.y)
      ..drawPicture(_picture!)
      ..restore();
  }

  void dispose() {
    _picture?.dispose();
    _picture = null;
    _camera = null;
    _layer = null;
  }
}

/// Paints a map's [picture] and its selection for [camera].
final class MapPainter extends CustomPainter {
  MapPainter(this.picture, this.camera, {required this.look, this.selection, this.selected, this.feature = -1})
    : version = picture.version,
      super(repaint: picture);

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
    selection?.paint(canvas, camera, selected, feature, look);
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
