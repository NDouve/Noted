// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';

const MapCodec codec = MapCodec();

const String pageLink = 'noted:page/0123456789abcdef';

/// The box stored as [json], through the text it is saved as.
MapData decoded(Object? json) => codec.decode(jsonDecode(jsonEncode(json)), 1);

/// The stored text of [data].
String encoded(MapData data) => jsonEncode(codec.encode(data));

/// [data] saved and read again.
MapData reread(MapData data) => codec.decode(jsonDecode(encoded(data)), 1);

MapData mapOf({List<Object?> layers = const [], List<Object?> pins = const [], Map<String, Object?> more = const {}}) =>
    decoded({'units': 'metric', ...more, if (layers.isNotEmpty) 'layers': layers, if (pins.isNotEmpty) 'pins': pins});

/// A file in the page's folder, its hash and name made from [hash].
Map<String, Object?> fileRef(String hash, [String extension = 'shp']) => {
  'name': 'Source.$extension',
  'size': 100,
  'hash': hash,
  'file': '$hash.$extension',
};

Map<String, Object?> embeddedRef(String hash, String data) => {
  'name': 'Source.shp',
  'size': 100,
  'hash': hash,
  'data': data,
};

/// A stored shapefile layer.
Map<String, Object?> layer(String id, {String? name, Map<String, Object?> more = const {}}) => {
  'id': id,
  'name': name ?? 'Layer $id',
  'format': 'shapefile',
  'files': {'shp': fileRef('h$id'), 'prj': fileRef('p$id', 'prj')},
  'crs': {'from': 'prj', 'name': 'NAD83 / Test'},
  'summary': {
    'features': 3,
    'points': 0,
    'lines': 0,
    'polygons': 2,
    'empty': 1,
    'bounds': [-10, 20, -9.5, 20.25],
    'fields': [
      {'name': 'LABEL', 'type': 'text'},
    ],
    'notes': ['zValues'],
  },
  ...more,
};

/// A stored KML layer.
Map<String, Object?> kmlLayer(String id) => {
  'id': id,
  'name': 'KML $id',
  'format': 'kml',
  'files': {'kml': fileRef('k$id', 'kml')},
  'crs': {'from': 'file', 'name': 'WGS84'},
};

Map<String, Object?> userSystem(String id) => {'from': 'user', 'id': id, 'name': 'Picked'};

Map<String, Object?> pin(String id, [num lon = 1, num lat = 2, String name = 'Gate']) => {
  'id': id,
  'lon': lon,
  'lat': lat,
  'name': name,
};

NewMapLayer newLayer(String name, {String hash = 'new', MapSummary? summary}) => NewMapLayer(
  name: name,
  format: MapLayerFormat.shapefile,
  files: {'shp': fileRef(hash)},
  system: const MapLayerSystem.prj('NAD83 / Test'),
  summary: summary ?? MapSummary(features: 1, points: 1, bounds: MapBounds.tryOf(1, 2, 1, 2)),
);

/// The edits of [data], with new ids `new1`, `new2` and so on.
MapCommands edit(MapData data) {
  var ids = 0;
  return MapCommands(data, newId: () => 'new${++ids}');
}

/// The change [outcome], an edit of [before], came to, after [checkChange].
MapChanged changed(MapData before, MapOutcome outcome) {
  final change = switch (outcome) {
    final MapChanged changed => changed,
    MapUnchanged() => throw StateError('Nothing changed.'),
    MapRefused(:final reason) => throw StateError('Refused: $reason'),
  };
  checkChange(before, change);
  return change;
}

/// The map [run] makes of [data].
MapData after(MapData data, MapOutcome Function(MapCommands commands) run) => changed(data, run(edit(data))).data;

/// An accepted edit reads back as it is, makes nothing unusable, and its undo
/// and redo give the exact bytes, whether or not the box was read between.
void checkChange(MapData before, MapChanged change) {
  final after = change.data;
  final bytes = encoded(before), changedBytes = encoded(after);
  expect(changedBytes, isNot(bytes));
  expect(after.totalBytes, utf8.encode(changedBytes).length - _dataFrames(after.json));
  expect(after.problems.length, lessThanOrEqualTo(before.problems.length));

  final again = reread(after);
  expect(encoded(again), changedBytes);
  expect(again.problems, after.problems, reason: 'the same after a save');
  expect([for (final item in again.layers) item.id], [for (final item in after.layers) item.id]);
  expect([for (final item in again.pins) item.id], [for (final item in after.pins) item.id]);
  for (final held in [after, again]) {
    final (undone, redo) = change.undo!.applyTo(held);
    expect(encoded(undone), bytes, reason: 'undo');
    for (final undoneAgain in [undone, reread(undone)]) {
      expect(encoded(redo.applyTo(undoneAgain).$1), changedBytes, reason: 'redo');
    }
  }
}

/// The bytes of `,"data":""` for each embedded file, which count as neither.
int _dataFrames(Map<String, Object?> json) => [
  for (final list in [json['layers'], json['pins']])
    for (final item in list as List<Object?>? ?? const [])
      if (item case {'files': final Map<String, Object?> files})
        for (final ref in files.values)
          if (ref case {'data': String()}) ',"data":""'.length,
].fold(0, (sum, length) => sum + length);

/// Expects [run] on [data] to be refused for [reason] and to change nothing.
MapRefused expectRefused(MapData data, MapRefusalReason reason, MapOutcome Function(MapCommands commands) run) {
  final bytes = encoded(data);
  final outcome = run(edit(data));
  expect(outcome, isA<MapRefused>().having((refused) => refused.reason, 'reason', reason));
  expect(encoded(data), bytes, reason: 'a refused edit changes nothing');
  expect((outcome as MapRefused).message, isNotEmpty);
  return outcome;
}
