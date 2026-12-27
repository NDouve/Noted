// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'json_value.dart';
import 'map_data.dart';
import 'map_items.dart';
import 'map_text.dart';

/// The most UTF-8 bytes of a snapshot.
const int snapshotBytes = 16 * 1024;

/// The most bytes of all layers' field names together.
const int _fieldShare = 7000;

/// The map as plain text, the same for the same map, from the data alone. It
/// has no ids, file names or pin addresses: a reader may not be allowed to know
/// what a pin points at (0253).
String mapSnapshot(MapData data) {
  final text = _Snapshot();
  final title = oneLine(data.title);
  text.line(title.isEmpty ? 'Map' : 'Map: $title');
  text.line('Units: ${data.units.name}. Imagery: ${data.isImageryOn ? 'on' : 'off'}.');
  if (_shownBounds(data) case final bounds?) text.line('Bounds of what is shown: ${_boundsText(bounds)}');
  // The names of a few layers can be long, those of many are short.
  final fields = data.layers.isEmpty ? 0 : _fieldShare ~/ data.layers.length;
  text.list('Layers', 10000, data.layers, (_, layer) => _layerText(layer, fields));
  text.list(
    'Pins',
    5000,
    data.pins,
    (_, pin) => '${_named(pin.name, 'Pin')}: longitude ${_degrees(pin.longitude)}, latitude ${_degrees(pin.latitude)}',
  );
  if (data.problems.isNotEmpty) text.line('Entries that need repair: ${groupedCount(data.problems.length)}');
  return text.toString();
}

MapBounds? _shownBounds(MapData data) {
  MapBounds? bounds;
  for (final area in [
    for (final layer in data.shownLayers)
      if (layer.isVisible) ?layer.summary.bounds,
    for (final pin in data.shownPins) ?MapBounds.tryOf(pin.longitude, pin.latitude, pin.longitude, pin.latitude),
  ]) {
    bounds = bounds?.around(area) ?? area;
  }
  return bounds;
}

String _layerText(MapLayer layer, int fieldBytes) {
  final summary = layer.summary, system = oneLine(layer.system.name);
  final kinds = [
    for (final (count, one, more) in [
      (summary.points, 'point', 'points'),
      (summary.lines, 'line', 'lines'),
      (summary.polygons, 'polygon', 'polygons'),
      (summary.empty, 'without a shape', 'without a shape'),
    ])
      if (count > 0) _counted(count, one, more),
  ];
  return [
    _named(layer.name, 'Layer'),
    switch (layer.format) {
      MapLayerFormat.shapefile => 'shapefile',
      MapLayerFormat.kml => 'KML',
      MapLayerFormat.kmz => 'KMZ',
    },
    layer.isVisible ? 'shown' : 'hidden',
    '${_counted(summary.features, 'feature', 'features')}${kinds.isEmpty ? '' : ' (${kinds.join(', ')})'}',
    if (system.isNotEmpty) 'system $system',
    if (summary.bounds case final bounds?) _boundsText(bounds),
    if (summary.fieldCount > 0) 'fields: ${_fieldNames(summary, fieldBytes)}',
  ].join('; ');
}

/// The names of the fields that fit in [bytes], and how many more there are.
String _fieldNames(MapSummary summary, int bytes) {
  final names = <String>[];
  var left = bytes;
  for (final field in summary.fields) {
    final name = _named(field.name, 'field');
    left -= utf8Bytes(name) + 2;
    if (left < 0) break;
    names.add(name);
  }
  final more = summary.fieldCount - names.length;
  return [...names, if (more > 0) '… and ${groupedCount(more)} more'].join(', ');
}

String _counted(int count, String one, String more) => '${groupedCount(count)} ${count == 1 ? one : more}';

/// [name] for a text: a file can hold any.
String _named(String name, String what) => switch (oneLine(name)) {
  '' => '$what without a name',
  final name => name,
};

String _boundsText(MapBounds bounds) =>
    'west ${_degrees(bounds.west)}, south ${_degrees(bounds.south)}, '
    'east ${_degrees(bounds.east)}, north ${_degrees(bounds.north)}';

String _degrees(double value) {
  final text = value.toStringAsFixed(6);
  return text == '-0.000000' ? '0.000000' : text;
}

final class _Snapshot {
  final StringBuffer _text = StringBuffer();
  int _bytes = 0;

  /// What the lists before this one left of their shares.
  int _spare = 0;

  void line(String line) {
    if (_text.isNotEmpty) _text.write('\n');
    _text.write(line);
    _bytes += utf8Bytes(line) + 1;
  }

  /// Writes [items] under [title], as many as fit in [share] bytes and what
  /// earlier lists left. The shares together with every other line stay under
  /// [snapshotBytes]. An item that isn't written has no text made.
  void list<T>(String title, int share, List<T> items, String Function(int index, T item) textOf) {
    final most = _bytes + share + _spare;
    if (items.isNotEmpty) line('$title:');
    // '… and 2,000 more' and its line end, with room for a longer count.
    const rest = 30;
    for (final (i, entry) in items.indexed) {
      final item = textOf(i, entry);
      final size = utf8Bytes(item) + 3;
      if (_bytes + size > most - (i == items.length - 1 ? 0 : rest)) {
        line('… and ${groupedCount(items.length - i)} more');
        break;
      }
      line('- $item');
    }
    _spare = most - _bytes;
  }

  @override
  String toString() => _text.toString();
}
