// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'map_data_limits.dart';
import 'map_features.dart';
import 'map_items.dart';
import 'map_prepared.dart';

/// The colors of layers without one of their own, one by each layer's id.
/// Middle tones: they show on a light page, a dark one and imagery.
const List<int> mapPalette = [
  0xFFE8590C,
  0xFF1C7ED6,
  0xFF2F9E44,
  0xFFAE3EC9,
  0xFFE03131,
  0xFF0C8599,
  0xFFF08C00,
  0xFF7048E8,
];

/// The color of the layer [id] when neither it nor its file gives one. It is the
/// same on every device and for good, wherever the layer stands in the list:
/// FNV-1a of the id, multiplied in two parts so that it is the same in a
/// browser.
int mapDefaultColor(String id) {
  var hash = 0x811C9DC5;
  for (final unit in id.codeUnits) {
    hash = (hash ^ unit) & 0xFFFFFFFF;
    hash = (hash * 0x193 + ((hash << 24) & 0xFFFFFFFF)) & 0xFFFFFFFF;
  }
  return mapPalette[hash % mapPalette.length];
}

const double mapDefaultWidth = 2;

/// How much of its color an area is filled with when nothing else is said.
const int _fillAlpha = 0x40000000;

/// How a feature is painted. Colors are 0xAARRGGBB; one without alpha isn't
/// painted.
typedef MapStyle = ({int line, double width, int fill});

/// The style of feature [f] of the layer [id]: the layer's [color] and [width]
/// where it has them, else the file's, else [mapDefaultColor] and the default
/// width. A color of the layer's leaves off what the file's style turns off,
/// unless that is all of it.
MapStyle mapFeatureStyle(MapFeatures features, int f, {required String id, int? color, double? width}) {
  final index = features.styleOf?[f] ?? -1;
  final own = index < 0 || index >= features.styles.length ? null : features.styles[index];
  final chosen = color;
  int line, fill;
  if (chosen != null) {
    final rgb = chosen & 0xFFFFFF;
    line = own?.line != null && own!.line! >> 24 == 0 ? 0 : 0xFF000000 | rgb;
    fill = own?.fill != null && own!.fill! >> 24 == 0 ? 0 : _fillAlpha | rgb;
    if (line == 0 && fill == 0) {
      line = 0xFF000000 | rgb;
      fill = _fillAlpha | rgb;
    }
  } else {
    final base = mapDefaultColor(id);
    line = own?.line ?? base;
    fill = own?.fill ?? (_fillAlpha | ((line >> 24 == 0 ? base : line) & 0xFFFFFF));
  }
  var wide = width ?? own?.width ?? mapDefaultWidth;
  if (!wide.isFinite) wide = mapDefaultWidth;
  return (line: line, width: wide.clamp(MapDataLimits.minWidth, MapDataLimits.maxWidth).toDouble(), fill: fill);
}

/// The colors of the little square that stands for a layer, in the panel and in
/// a picture's legend: its edge and its inside, which may be clear.
///
/// The first shape says how the layer looks; a file can style each its own.
/// Until the [features] are read it is solid in the layer's color.
({int line, int fill}) mapLayerSwatch(String id, {int? color, MapFeatures? features}) {
  final own = 0xFF000000 | (color ?? mapDefaultColor(id));
  if (features == null) return (line: own, fill: own);
  var first = 0;
  while (first < features.length && features.kindOf(first) == MapFeatureKind.empty) {
    first++;
  }
  if (first == features.length) return (line: own, fill: 0);
  final style = mapFeatureStyle(features, first, id: id, color: color);
  return (line: style.line >> 24 != 0 ? style.line : 0xFF000000 | style.fill, fill: style.fill);
}

/// One visible layer as it is drawn. The list of them is in the data's order,
/// the first at the bottom.
final class MapSceneLayer {
  const MapSceneLayer(this.id, this.prepared, {this.color, this.width, this.place = 0, this.labelField = -1});

  /// [layer] at [place] in the map's layers, drawn from [prepared].
  factory MapSceneLayer.of(MapLayer layer, int place, MapPreparedLayer prepared) => MapSceneLayer(
    layer.id,
    prepared,
    color: layer.color,
    width: layer.width,
    place: place,
    labelField: layer.label == null ? -1 : prepared.features.fields.indexWhere((field) => field.name == layer.label),
  );

  final String id;
  final MapPreparedLayer prepared;

  /// 0xRRGGBB, or null for the file's own.
  final int? color;
  final double? width;
  final int place;

  /// The field its labels show, or -1.
  final int labelField;

  /// [mapFeatureStyle] of feature [f].
  MapStyle styleOf(int f) => mapFeatureStyle(prepared.features, f, id: id, color: color, width: width);

  /// The color of a feature drawn as a dot.
  static int dotColor(MapStyle style, MapFeatureKind kind) {
    if (style.line >> 24 != 0) return style.line;
    if (style.fill >> 24 != 0) return 0xFF000000 | style.fill;
    return 0;
  }

  @override
  bool operator ==(Object other) =>
      other is MapSceneLayer &&
      other.id == id &&
      identical(other.prepared, prepared) &&
      other.color == color &&
      other.width == width &&
      other.place == place &&
      other.labelField == labelField;

  @override
  int get hashCode => Object.hash(id, prepared, color, width, place, labelField);
}
