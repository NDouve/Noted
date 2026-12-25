// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Writes layers and pins as KML 2.2, for Google Earth and whatever else reads
/// it. Elements are in the order the schema asks for. Nothing but what is given
/// is written: no ids, links or file names.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'map_features.dart';
import 'map_items.dart';
import 'map_limits.dart' show MapReadMeter;
import 'map_scene.dart';
import 'ring_groups.dart';

/// One layer as it is written: a folder. [color], [width] and [label] are the
/// layer's own settings, and [id] picks its color without one.
typedef KmlLayer = ({
  String name,
  String id,
  MapLayerFormat format,
  int? color,
  double? width,
  String? label,
  MapFeatures features,
});

typedef KmlPin = ({String name, double longitude, double latitude});

sealed class KmlWritten {
  const KmlWritten();
}

final class KmlDone extends KmlWritten {
  const KmlDone(this.bytes, {this.areasUnlikeMap = 0});
  final Uint8List bytes;

  /// Areas that may not look as on the map: a ring of theirs crosses itself, or
  /// they were too complex to work out. Of the latter with several rings, each
  /// ring is written as an area of its own.
  final int areasUnlikeMap;
}

/// The file would be over the cap. Nothing of it is kept.
final class KmlTooLarge extends KmlWritten {
  const KmlTooLarge();
}

/// Decimals of a degree. The ninth is a tenth of a millimeter on the ground, and
/// is what a pin is stored with, so no point moves.
const int _decimals = 9;

/// Writes the layers, the first first, and after them the [pins]. Stops as soon
/// as the file is over [maxBytes] in UTF-8. Past [ringSteps] the holes of areas
/// aren't worked out, and [KmlDone.areasUnlikeMap] counts them.
KmlWritten writeKml({
  required String title,
  required List<KmlLayer> layers,
  required List<KmlPin> pins,
  required int maxBytes,
  int ringSteps = ringSortSteps,
}) {
  try {
    return _Writer(maxBytes, ringSteps).write(title, layers, pins);
  } on _TooLarge {
    return const KmlTooLarge();
  }
}

final class _TooLarge implements Exception {
  const _TooLarge();
}

/// The text of a file, encoded and counted a piece at a time.
final class _Out {
  _Out(this.maxBytes);

  final int maxBytes;
  final StringBuffer _text = StringBuffer();
  final BytesBuilder _bytes = BytesBuilder(copy: false);

  void add(String text) {
    _text.write(text);
    if (_text.length >= 1 << 16) _flush();
  }

  void _flush() {
    final piece = utf8.encode(_text.toString());
    _text.clear();
    if (_bytes.length + piece.length > maxBytes) throw const _TooLarge();
    _bytes.add(piece);
  }

  Uint8List take() {
    _flush();
    return _bytes.takeBytes();
  }

  /// [value] as the text of an element or, with [isAttribute], of an attribute.
  /// What XML can't hold, half characters too, is left out.
  void escaped(String value, {bool isAttribute = false}) {
    var from = 0;
    for (var i = 0; i < value.length; i++) {
      final unit = value.codeUnitAt(i);
      if (unit >= 0xD800 &&
          unit < 0xDC00 &&
          i + 1 < value.length &&
          value.codeUnitAt(i + 1) & 0xFC00 == 0xDC00) {
        i++;
        continue;
      }
      final String? instead = switch (unit) {
        0x26 => '&amp;',
        0x3C => '&lt;',
        0x3E => '&gt;',
        0x22 => '&quot;',
        0x27 => '&apos;',
        // A reader turns a bare one into a line feed.
        0x0D => '&#13;',
        0x09 => isAttribute ? '&#9;' : null,
        0x0A => isAttribute ? '&#10;' : null,
        _
            when unit < 0x20 ||
                (unit >= 0xD800 && unit <= 0xDFFF) ||
                unit >= 0xFFFE =>
          '',
        _ => null,
      };
      if (instead == null) continue;
      if (i > from) add(value.substring(from, i));
      add(instead);
      from = i + 1;
    }
    if (from < value.length) add(from == 0 ? value : value.substring(from));
  }

  void element(String name, String value) {
    add('<$name>');
    escaped(value);
    add('</$name>');
  }
}

/// A style as KML says it: colors are 0xAARRGGBB.
typedef _Style = ({int line, double width, int fill});

/// KML's `aabbggrr`.
String _color(int argb) {
  final swapped =
      (argb & 0xFF00FF00) | ((argb & 0xFF) << 16) | ((argb >> 16) & 0xFF);
  return swapped.toRadixString(16).padLeft(8, '0');
}

String _degrees(double value) {
  var text = value.toStringAsFixed(_decimals);
  var end = text.length;
  while (text.codeUnitAt(end - 1) == 0x30) {
    end--;
  }
  if (text.codeUnitAt(end - 1) == 0x2E) end--;
  text = text.substring(0, end);
  return text == '-0' ? '0' : text;
}

final class _Writer {
  _Writer(int maxBytes, this.ringSteps) : out = _Out(maxBytes);

  final _Out out;
  final int ringSteps;
  final Map<_Style, int> styles = {};
  final MapReadMeter meter = MapReadMeter();
  int areasUnlikeMap = 0;

  KmlWritten write(String title, List<KmlLayer> layers, List<KmlPin> pins) {
    // The shared styles come before the folders that use them.
    final styleOf = [
      for (final layer in layers)
        Int32List.fromList([
          for (var f = 0; f < layer.features.length; f++)
            styles.putIfAbsent(
              mapFeatureStyle(
                layer.features,
                f,
                id: layer.id,
                color: layer.color,
                width: layer.width,
              ),
              () => styles.length,
            ),
        ]),
    ];
    out.add(
      '<?xml version="1.0" encoding="UTF-8"?>\n<kml xmlns="http://www.opengis.net/kml/2.2">\n<Document>',
    );
    if (title.isNotEmpty) out.element('name', title);
    out.add('\n');
    styles.forEach(_style);
    for (final (i, layer) in layers.indexed) {
      _layer(layer, styleOf[i]);
    }
    if (pins.isNotEmpty) {
      out.add('<Folder><name>Pins</name>\n');
      for (final pin in pins) {
        out.add('<Placemark>');
        out.element('name', pin.name);
        out.add(
          '<Point><coordinates>${_degrees(pin.longitude)},${_degrees(pin.latitude)}</coordinates></Point>',
        );
        out.add('</Placemark>\n');
      }
      out.add('</Folder>\n');
    }
    out.add('</Document>\n</kml>\n');
    return KmlDone(out.take(), areasUnlikeMap: areasUnlikeMap);
  }

  void _style(_Style style, int id) {
    final dot = MapSceneLayer.dotColor(style, MapFeatureKind.point);
    final isFilled = style.fill >> 24 != 0, isOutlined = style.line >> 24 != 0;
    out.add(
      '<Style id="s$id"><IconStyle><color>${_color(dot)}</color></IconStyle>'
      '<LineStyle><color>${_color(style.line)}</color><width>${style.width}</width></LineStyle>'
      '<PolyStyle><color>${_color(style.fill)}</color><fill>${isFilled ? 1 : 0}</fill>'
      '<outline>${isOutlined ? 1 : 0}</outline></PolyStyle></Style>\n',
    );
  }

  void _layer(KmlLayer layer, Int32List styleOf) {
    final features = layer.features;
    out.add('<Folder>');
    out.element('name', layer.name);
    out.add('\n');
    // A KML layer's first field is the placemark's own name.
    final isNamed =
        layer.format != MapLayerFormat.shapefile && features.fields.isNotEmpty;
    final label = layer.label == null
        ? -1
        : features.fields.indexWhere((field) => field.name == layer.label);
    Int32List? groups;
    for (var f = 0; f < features.length; f++) {
      out.add('<Placemark>');
      final name = _nameOf(features, f, isNamed: isNamed, label: label);
      if (name.isNotEmpty) out.element('name', name);
      if (features.descriptions?[f] case final description?) {
        // A description is HTML to whoever shows it, and this one is text.
        out.element('description', _asHtml(description));
      }
      out.add('<styleUrl>#s${styleOf[f]}</styleUrl>');
      _fields(features, f, from: isNamed ? 1 : 0);
      if (features.kindOf(f) == MapFeatureKind.polygon) {
        groups ??= Int32List(features.partStarts.length - 1);
      }
      _geometry(features, f, groups);
      out.add('</Placemark>\n');
    }
    out.add('</Folder>\n');
  }

  String _nameOf(
    MapFeatures features,
    int f, {
    required bool isNamed,
    required int label,
  }) {
    if (isNamed) return features.values.valueOf(f, 0);
    if (label >= 0) {
      final value = features.values.valueOf(f, label);
      if (value.isNotEmpty) return value;
    }
    // A few are enough to find a name.
    for (var field = 0; field < features.fields.length && field < 8; field++) {
      if (features.fields[field].type != MapFieldType.text) continue;
      final value = features.values.valueOf(f, field);
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  void _fields(MapFeatures features, int f, {required int from}) {
    var isOpen = false;
    for (var field = from; field < features.fields.length; field++) {
      final value = features.values.valueOf(f, field);
      if (value.isEmpty) continue;
      if (!isOpen) out.add('<ExtendedData>');
      isOpen = true;
      out.add('<Data name="');
      out.escaped(features.fields[field].name, isAttribute: true);
      out.add('">');
      out.element('value', value);
      out.add('</Data>');
    }
    if (isOpen) out.add('</ExtendedData>');
  }

  /// The parts of [f] with a vertex.
  List<int> _partsOf(MapFeatures features, int f) => [
    for (
      var p = features.featureParts[f];
      p < features.featureParts[f + 1];
      p++
    )
      if (features.partStarts[p + 1] > features.partStarts[p]) p,
  ];

  void _geometry(MapFeatures features, int f, Int32List? groups) {
    final parts = _partsOf(features, f);
    if (parts.isEmpty) return;
    switch (features.kindOf(f)) {
      case MapFeatureKind.empty:
        return;
      case MapFeatureKind.point:
        _many(parts, (p) {
          out.add('<Point>');
          _coordinates(features, p);
          out.add('</Point>');
        });
      case MapFeatureKind.line:
        _many(parts, (p) {
          out.add('<LineString><tessellate>1</tessellate>');
          _coordinates(features, p);
          out.add('</LineString>');
        });
      case MapFeatureKind.polygon:
        final holes = _rings(features, f, parts, groups!);
        _many([for (final MapEntry(:key) in holes.entries) key], (outer) {
          out.add('<Polygon><tessellate>1</tessellate><outerBoundaryIs>');
          _ring(features, outer);
          out.add('</outerBoundaryIs>');
          for (final hole in holes[outer]!) {
            out.add('<innerBoundaryIs>');
            _ring(features, hole);
            out.add('</innerBoundaryIs>');
          }
          out.add('</Polygon>');
        });
    }
  }

  void _many(List<int> parts, void Function(int part) one) {
    if (parts.length > 1) out.add('<MultiGeometry>');
    parts.forEach(one);
    if (parts.length > 1) out.add('</MultiGeometry>');
  }

  /// Each outline of an area with the holes in it: see [ringGroups]. [groups]
  /// has a place for every part of the layer.
  ///
  /// Counts in [areasUnlikeMap] an area the file may not show as the map does:
  /// one with a ring that crosses itself, which the map fills by even and odd and
  /// KML can't say so, or one too complex to tell.
  Map<int, List<int>> _rings(MapFeatures features, int f, List<int> parts, Int32List groups) {
    final first = features.featureParts[f], end = features.featureParts[f + 1];
    if (parts.length == 1) {
      // There is nothing to sort it with. Its own limit: a layer of many such
      // areas costs what its vertices do.
      final crosses = ringCrossesItself(
        features.coordinates,
        features.partStarts,
        parts.single,
        MapReadMeter(),
        most: ringSteps,
      );
      if (crosses != false) areasUnlikeMap++;
      return {parts.single: const []};
    }
    final sorting = ringGroups(
      features.coordinates,
      features.partStarts,
      first,
      end,
      groups,
      meter,
      most: ringSteps,
    );
    if (sorting == null || sorting.isCrossing) areasUnlikeMap++;
    // Each ring is written as an area of its own.
    if (sorting == null) return {for (final p in parts) p: const []};
    final outlines = <int, List<int>>{
      for (final p in parts)
        if (groups[p] == p) p: [],
    };
    for (final p in parts) {
      if (groups[p] != p) outlines[groups[p]]!.add(p);
    }
    return outlines;
  }

  void _ring(MapFeatures features, int part) {
    out.add('<LinearRing>');
    _coordinates(features, part, isRing: true);
    out.add('</LinearRing>');
  }

  void _coordinates(MapFeatures features, int part, {bool isRing = false}) {
    final xy = features.coordinates;
    final start = features.partStarts[part],
        end = features.partStarts[part + 1];
    String at(int v) => '${_degrees(xy[2 * v])},${_degrees(xy[2 * v + 1])}';
    out.add('<coordinates>');
    for (var v = start; v < end; v++) {
      if (v > start) out.add(' ');
      out.add(at(v));
    }
    // A ring ends where it starts.
    if (isRing &&
        (xy[2 * start] != xy[2 * end - 2] ||
            xy[2 * start + 1] != xy[2 * end - 1])) {
      out.add(' ${at(start)}');
    }
    out.add('</coordinates>');
  }
}

/// Plain text as HTML that shows it.
String _asHtml(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll(RegExp('\r\n?|\n'), '<br>');
