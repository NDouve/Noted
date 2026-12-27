// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What a map says about its layers and features.
library;

import 'dart:typed_data';

import '../../map_model.dart';
import '../model/map_text.dart';
import 'map_loader.dart';

/// The most characters of a field's value that are shown (design section 4).
const int mapValueLength = 10000;

/// A text from a file, safe to lay out: whole characters, and no characters
/// that turn the reading direction.
String mapShown(String text, [int length = 200]) => wellFormed(cutText(text, length)).replaceAll(_turns, '');

final RegExp _turns = RegExp('[\u202A-\u202E\u2066-\u2069]');

String mapLayerName(MapLayer layer) => switch (mapShown(oneLine(layer.name))) {
  '' => 'Layer without a name',
  final name => name,
};

String mapKindName(MapFeatureKind kind) => switch (kind) {
  MapFeatureKind.empty => 'No shape',
  MapFeatureKind.point => 'Point',
  MapFeatureKind.line => 'Line',
  MapFeatureKind.polygon => 'Area',
};

String mapCount(int count, String one, String many) => '${groupedCount(count)} ${count == 1 ? one : many}';

/// What a feature is called in the list: the value of the layer's label, else
/// of its first text field that has one, else its kind and number.
String mapFeatureName(MapSceneLayer layer, int feature) {
  final features = layer.prepared.features;
  String valueOf(int field) => mapShown(oneLine(features.values.valueOf(feature, field)));
  if (layer.labelField >= 0) {
    final value = valueOf(layer.labelField);
    if (value.isNotEmpty) return value;
  }
  // A few are enough to find a name.
  for (var field = 0; field < features.fields.length && field < 8; field++) {
    if (features.fields[field].type != MapFieldType.text || features.fields[field].name == 'Folder') continue;
    final value = valueOf(field);
    if (value.isNotEmpty) return value;
  }
  return '${mapKindName(features.kindOf(feature))} ${groupedCount(feature + 1)}';
}

/// The most vertices of a feature that is measured while the panel is built; a
/// larger one is measured off the UI thread.
const int mapMeasuredHere = 2000;

/// The vertices of feature [f].
int mapVerticesOf(MapFeatures features, int f) =>
    features.partStarts[features.featureParts[f + 1]] - features.partStarts[features.featureParts[f]];

/// The length or the area of a feature, in words; empty for a point.
List<String> mapMeasures(MapPreparedLayer layer, int feature, MapUnits units) {
  final features = layer.features;
  return _sizeWords(
    features.kindOf(feature),
    features.coordinates,
    features.partStarts,
    features.featureParts[feature],
    features.featureParts[feature + 1],
    units,
  );
}

/// [mapMeasures] as a job for another thread, which is sent only the feature's
/// own vertices.
List<String> Function() mapMeasureJob(MapFeatures features, int feature, MapUnits units) {
  final first = features.featureParts[feature], end = features.featureParts[feature + 1];
  final from = features.partStarts[first];
  return _sizeJob(
    features.kindOf(feature),
    features.coordinates.sublist(2 * from, 2 * features.partStarts[end]),
    Int32List.fromList([for (var part = first; part <= end; part++) features.partStarts[part] - from]),
    units,
  );
}

// Made here, so that the job holds nothing but what it is given.
List<String> Function() _sizeJob(MapFeatureKind kind, Float64List coordinates, Int32List partStarts, MapUnits units) =>
    () => _sizeWords(kind, coordinates, partStarts, 0, partStarts.length - 1, units);

List<String> _sizeWords(
  MapFeatureKind kind,
  Float64List coordinates,
  Int32List partStarts,
  int first,
  int end,
  MapUnits units,
) {
  switch (kind) {
    case MapFeatureKind.empty || MapFeatureKind.point:
      return const [];
    case MapFeatureKind.line:
      final length = measureLine(coordinates, partStarts, first, end);
      return [length == null ? 'Length isn\'t available for this line.' : 'Length: ${units.length(length)}'];
    case MapFeatureKind.polygon:
      final (:area, :perimeter, :gap) = measurePolygon(coordinates, partStarts, first, end);
      return [
        if (area != null)
          'Area: ${units.area(area)}'
        else
          switch (gap) {
            AreaGap.selfCrossing => 'Its outline crosses itself, so the area isn\'t given.',
            AreaGap.overlapping => 'Its areas overlap, so the area isn\'t given.',
            AreaGap.tooComplex => 'Its shape is too complex, so the area isn\'t given.',
            null => 'Area isn\'t available for this shape.',
          },
        perimeter == null ? 'Perimeter isn\'t available for this shape.' : 'Perimeter: ${units.length(perimeter)}',
      ];
  }
}

/// Why a layer isn't drawn, or null when it is.
String? mapStateWords(MapLayerState state) => switch (state) {
  MapLayerReady() => null,
  MapLayerWaiting() || MapLayerReading() => 'Reading…',
  MapLayerMissing() => 'Its file isn\'t here yet.',
  MapLayerDamaged(:final reason) => reason,
  MapLayerTooLarge(:final reason) => 'Too large for this device. $reason',
  MapLayerNoRoom() => 'Not enough memory to show it beside the others. Hide another layer.',
  MapLayerNeedsNewer() => 'Needs a newer version of Noted.',
};

/// What the import left out, from a code in the layer's summary.
String mapNoteWords(String code) => switch (MapNote.values.asNameMap()[code]) {
  final note? => MapImportText.noteWords(note),
  null => 'Something a newer version of Noted names was left out.',
};

/// The coordinate system of a layer, with what is said of its datum.
List<String> mapSystemWords(MapLayer layer) {
  final system = layer.system, name = mapShown(shownFileName(system.name));
  final isNearWgs84 = switch (system.from) {
    MapSystemSource.file => false,
    MapSystemSource.user => findMapCrs(system.id!)?.crs.treatedAsWgs84 ?? false,
    // The `.prj`'s datum is in its name.
    MapSystemSource.prj => _nearWgs84.hasMatch(system.name),
  };
  return [
    'Coordinates: $name',
    if (isNearWgs84) MapImportText.nad83Remark,
  ];
}

final RegExp _nearWgs84 = RegExp(r'NAD[ _]?(19)?83|North_American_(Datum_)?1983|ETRS', caseSensitive: false);

/// `40.000000, -77.000000`: latitude first, as it is read out.
String mapDegrees(double longitude, double latitude) =>
    '${latitude.toStringAsFixed(6)}, ${longitude.toStringAsFixed(6)}';

String mapPinName(MapPin pin) => switch (mapShown(oneLine(pin.name))) {
  '' => 'Pin without a name',
  final name => name,
};

/// The area around the [pins] and the visible layers: what was read of them,
/// else what their import saw.
MapBounds? mapContentBounds(
  Iterable<MapLayer> layers,
  MapLayerState Function(String id) stateOf, {
  Iterable<MapPin> pins = const [],
}) {
  MapBounds? around;
  void add(MapBounds? bounds) {
    if (bounds != null) around = around?.around(bounds) ?? bounds;
  }

  for (final layer in layers) {
    if (!layer.isVisible) continue;
    add(switch (stateOf(layer.id)) {
      MapLayerReady(layer: final prepared) => prepared.bounds,
      _ => layer.summary.bounds,
    });
  }
  for (final pin in pins) {
    add(MapBounds.tryOf(pin.longitude, pin.latitude, pin.longitude, pin.latitude));
  }
  return around;
}
