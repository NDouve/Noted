// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What a map's export shows: the page's view with its pins, title and scale
/// bar, and under it a legend of the visible layers. It is painted at once from
/// what the export holds, and has no imagery.
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../../map_model.dart';
import '../../model/map_text.dart';
import '../map_loader.dart';
import '../map_overlay.dart';
import '../map_painting.dart';
import '../map_words.dart';
import 'map_export_hold.dart';

/// The keys of the two parts of the picture.
const Key mapExportMapKey = ValueKey('map-export-map');
const Key mapExportLegendKey = ValueKey('map-export-legend');

/// How much of the picture's height the legend may take.
const double _legendShare = 0.3;

/// The widest a name is in the legend.
const double _legendNameWidth = 180;

const double _swatch = 12, _gap = 4, _between = 16, _pad = 8;

/// One line of the legend: a layer's swatch and name, or the pins' or the
/// words for those left out.
typedef MapLegendItem = ({
  String name,
  int line,
  int fill,
  bool isPins,
  bool isMore,
});

/// The legend of [hold]'s picture, placed: each item with its top left.
typedef MapLegend = ({
  List<(MapLegendItem, Offset, TextPainter)> items,
  double height,
  int leftOut,
});

/// What the legend of a picture of [data] names: the layers that are drawn, the
/// top one first, and the pins.
List<MapLegendItem> mapLegendItems(MapData data, List<MapSceneLayer> scene) => [
  for (final drawn in scene.reversed)
    if (data[drawn.id] case final MapLayer layer) _layerItem(layer, drawn),
  if (data.shownPins.isNotEmpty)
    (name: 'Pins', line: 0, fill: 0, isPins: true, isMore: false),
];

MapLegendItem _layerItem(MapLayer layer, MapSceneLayer drawn) {
  final features = drawn.prepared.features;
  // The first shape says how the layer looks; a file can style each its own.
  var first = 0;
  while (first < features.length &&
      features.kindOf(first) == MapFeatureKind.empty) {
    first++;
  }
  final color = 0xFF000000 | (layer.color ?? mapDefaultColor(layer.id));
  final style = first < features.length
      ? drawn.styleOf(first)
      : (line: color, width: 2.0, fill: 0);
  return (
    name: mapLayerName(layer),
    line: style.line,
    fill: style.fill,
    isPins: false,
    isMore: false,
  );
}

TextPainter _words(String text, TextStyle style, double width) => TextPainter(
  text: TextSpan(text: text, style: style),
  textDirection: TextDirection.ltr,
  maxLines: 1,
  ellipsis: '…',
)..layout(maxWidth: math.max(0, width));

/// Places [items] in rows of [width] within [maxHeight]; what doesn't fit is
/// counted in a last "and N more". Without room for a row there is no legend.
MapLegend layMapLegend(
  List<MapLegendItem> items,
  TextStyle style,
  double width,
  double maxHeight,
) {
  final probe = _words('Ag', style, double.infinity);
  final row = math.max(_swatch, probe.height) + _gap;
  probe.dispose();
  final rows = ((maxHeight - _pad) / row).floor();
  final nameWidth = math.min(_legendNameWidth, width - _swatch - _gap);
  if (items.isEmpty || rows < 1 || nameWidth < 24) {
    return (items: const [], height: 0, leftOut: items.length);
  }

  final placed = <(MapLegendItem, Offset, TextPainter)>[];
  var x = 0.0, at = 0;
  double wide(MapLegendItem item, TextPainter words) =>
      (item.isMore ? 0 : _swatch + _gap) + words.width;
  var leftOut = 0;
  for (var i = 0; i < items.length; i++) {
    final words = _words(items[i].name, style, nameWidth);
    final w = wide(items[i], words);
    if (x > 0 && x + w > width) {
      x = 0;
      at++;
    }
    if (at >= rows) {
      words.dispose();
      leftOut = items.length - i;
      break;
    }
    placed.add((items[i], Offset(x, at * row), words));
    x += w + _between;
  }
  while (leftOut > 0) {
    final more = (
      name: 'and ${groupedCount(leftOut)} more',
      line: 0,
      fill: 0,
      isPins: false,
      isMore: true,
    );
    final words = _words(more.name, style, width);
    final last = placed.isEmpty ? null : placed.last;
    final next = last == null
        ? Offset.zero
        : last.$2 + Offset(wide(last.$1, last.$3) + _between, 0);
    final fits = next.dx + words.width <= width;
    if (fits) {
      placed.add((more, next, words));
      break;
    }
    if (next.dy / row + 1 < rows) {
      placed.add((more, Offset(0, next.dy + row), words));
      break;
    }
    words.dispose();
    if (placed.isEmpty) break;
    placed.removeLast().$3.dispose();
    leftOut++;
  }
  final used = placed.isEmpty ? 0.0 : placed.last.$2.dy + row;
  return (items: placed, height: used == 0 ? 0 : used + _pad, leftOut: leftOut);
}

class _LegendPainter extends CustomPainter {
  _LegendPainter(this.legend, this.look);

  final MapLegend legend;
  final MapLook look;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (item, at, words) in legend.items) {
      final top = at + const Offset(_pad, _pad / 2);
      final box = Rect.fromLTWH(
        top.dx,
        top.dy + (words.height - _swatch) / 2,
        _swatch,
        _swatch,
      );
      var x = top.dx;
      if (item.isPins) {
        canvas.drawCircle(
          box.center,
          _swatch / 2 - 1,
          Paint()..color = look.text,
        );
        x += _swatch + _gap;
      } else if (!item.isMore) {
        if (item.fill >> 24 != 0) {
          canvas.drawRect(box, Paint()..color = Color(item.fill));
        }
        canvas.drawRect(
          box.deflate(1),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2
            ..color = Color(
              item.line >> 24 != 0 ? item.line : 0xFF000000 | item.fill,
            ),
        );
        x += _swatch + _gap;
      }
      words.paint(canvas, Offset(x, top.dy));
    }
  }

  @override
  bool shouldRepaint(_LegendPainter oldDelegate) =>
      !identical(oldDelegate.legend, legend);
}

class _MapExportPainter extends CustomPainter {
  _MapExportPainter(this.camera, this.scene, this.pins, this.look, this.hold);

  final MapCamera camera;
  final List<MapSceneLayer> scene;
  final List<MapPin> pins;
  final MapLook look;
  final MapExportHold? hold;

  @override
  void paint(Canvas canvas, Size size) {
    final isLeftOut = paintMapNow(canvas, camera, scene, look, pins: pins);
    hold?.isLabelLeftOut = isLeftOut;
  }

  @override
  bool shouldRepaint(_MapExportPainter oldDelegate) => true;
}

/// The picture of [data] in a box of [size], from what [hold] has; without a
/// hold there are no layers.
class MapExportPicture extends StatefulWidget {
  const MapExportPicture({
    super.key,
    required this.data,
    required this.size,
    required this.hold,
  });

  final MapData data;
  final Size size;
  final MapExportHold? hold;

  @override
  State<MapExportPicture> createState() => _MapExportPictureState();
}

class _MapExportPictureState extends State<MapExportPicture> {
  // Taken at once: the export may be over before this is gone.
  late final MapExportHold? _hold = widget.hold;
  MapLegend? _legend;

  void _disposeLegend() {
    for (final (_, _, words)
        in _legend?.items ?? const <(MapLegendItem, Offset, TextPainter)>[]) {
      words.dispose();
    }
  }

  @override
  void dispose() {
    _disposeLegend();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data, scene = _hold?.scene ?? const <MapSceneLayer>[];
    final colors = Theme.of(context).colorScheme,
        metrics = NotedMetrics.of(context);
    final type = NotedTypography.of(context);
    // As large as the pixels the host makes of the box, so that a text has the
    // size it has on the screen. This device's text size is for its screen.
    final size = widget.size * exportRasterSize(widget.size, 1).scale;
    final look = MapLook(
      text: colors.onSurface,
      halo: colors.surface,
      selection: colors.primary,
      fontFamily: type.small.fontFamily,
      fontFamilyFallback: type.small.fontFamilyFallback,
    );
    _disposeLegend();
    final items = mapLegendItems(data, scene);
    final legend = _legend = layMapLegend(
      items,
      type.small.copyWith(color: colors.onSurface),
      size.width - 2 * _pad,
      size.height * _legendShare,
    );
    _hold?.isLegendLeftOut = items.isNotEmpty && legend.items.isEmpty;

    final map = Size(size.width, size.height - legend.height);
    final drawn = {for (final layer in scene) layer.id: layer};
    final all = mapContentBounds(
      data.shownLayers,
      (id) => drawn[id] == null
          ? const MapLayerWaiting()
          : MapLayerReady(drawn[id]!.prepared),
      pins: data.shownPins,
    );
    final camera = MapCamera.fit(
      data.view ?? all,
      width: map.width,
      height: map.height,
    );
    final bar = all == null ? null : camera.scaleBar(data.units, 100);
    final title = mapShown(data.title);
    final isEmpty =
        data.layers.isEmpty && data.shownPins.isEmpty && data.problems.isEmpty;
    return FittedBox(
      fit: BoxFit.fill,
      child: SizedBox.fromSize(
        size: size,
        child: ColoredBox(
          color: colors.surface,
          child: MediaQuery.withNoTextScaling(
            child: Column(
              children: [
                SizedBox.fromSize(
                  key: mapExportMapKey,
                  size: map,
                  child: ClipRect(
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        CustomPaint(
                          painter: _MapExportPainter(
                            camera,
                            scene,
                            data.shownPins,
                            look,
                            _hold,
                          ),
                        ),
                        if (isEmpty)
                          Center(
                            child: Text(
                              'Nothing on this map yet',
                              textAlign: TextAlign.center,
                              style: type.small.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        if (title.isNotEmpty)
                          Positioned(
                            left: metrics.space2,
                            right: metrics.space2,
                            top: metrics.space1,
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: type.bodyStrong.copyWith(
                                color: look.text,
                                shadows: mapHalo(look),
                              ),
                            ),
                          ),
                        if (bar != null && bar.pixels < map.width)
                          Positioned(
                            left: metrics.space2,
                            bottom: metrics.space2,
                            child: MapScaleBarView(
                              bar: bar,
                              look: look,
                              style: type.small,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (legend.height > 0)
                  CustomPaint(
                    key: mapExportLegendKey,
                    size: Size(size.width, legend.height),
                    painter: _LegendPainter(legend, look),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
