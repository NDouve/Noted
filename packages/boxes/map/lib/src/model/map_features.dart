// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

/// What a feature is. Its index is what [MapFeatures.kinds] holds.
enum MapFeatureKind {
  /// A record without a shape.
  empty,
  point,
  line,
  polygon,
}

/// What a reader left out or read another way: a code for the import report and
/// the layer's details, saved as its [name].
enum MapNote {
  zValues,
  mValues,
  noIndex,
  noFields,
  deletedRows,
  groundOverlays,
  otherOverlays,
  networkLinks,
  icons,
  models,
  tracks,
  tours,
  regions,

  /// Fields that hold bytes and not text.
  binaryFields,
}

/// One note, with how often, and what it is about where that has a name: the
/// hosts of links (never fetched), or fields.
typedef MapNoteCount = ({MapNote note, int count, List<String> names});

enum MapFieldType { text, number, date, yesNo }

typedef MapField = ({String name, MapFieldType type});

/// The values of a layer's fields, read when they are shown.
abstract interface class MapFieldValues {
  /// The value as text, empty for none.
  String valueOf(int feature, int field);

  /// The bytes this holds in memory.
  int get heldBytes;
}

/// The features of one layer, in WGS84 longitude and latitude (degrees). It is
/// sent between isolates, so it holds typed lists and plain values.
///
/// Feature `f` has the parts `featureParts[f]` to `featureParts[f + 1]`; part
/// `p` has the vertices `partStarts[p]` to `partStarts[p + 1]`; vertex `v` is
/// `coordinates[2 * v]`, `coordinates[2 * v + 1]`. A point's part has one
/// vertex. A polygon's part is a ring that ends where it starts. A file can give
/// a line of one vertex and a ring of fewer than four: they have no length and
/// no area.
final class MapFeatures {
  const MapFeatures({
    required this.kinds,
    required this.featureParts,
    required this.partStarts,
    required this.coordinates,
    required this.fields,
    required this.values,
    this.styleOf,
    this.styles = const [],
    this.descriptions,
    this.notes = const [],
  });

  final Uint8List kinds;
  final Int32List featureParts;
  final Int32List partStarts;
  final Float64List coordinates;

  final List<MapField> fields;
  final MapFieldValues values;

  /// The index in [styles] of each feature's own style, or -1; null when none
  /// has one.
  final Int32List? styleOf;
  final List<MapFeatureStyle> styles;

  /// Each feature's description as plain text; null when none has one.
  final List<String?>? descriptions;

  final List<MapNoteCount> notes;

  int get length => kinds.length;
  int get vertexCount => coordinates.length ~/ 2;

  /// About the bytes this holds in memory.
  int get heldBytes =>
      kinds.lengthInBytes +
      featureParts.lengthInBytes +
      partStarts.lengthInBytes +
      coordinates.lengthInBytes +
      (styleOf?.lengthInBytes ?? 0) +
      values.heldBytes +
      (descriptions ?? const []).fold(0, (sum, text) => sum + 8 + (text == null ? 0 : 24 + 2 * text.length));

  MapFeatureKind kindOf(int feature) => MapFeatureKind.values[kinds[feature]];
}

/// A style a file gives a feature. Colors are 0xAARRGGBB.
typedef MapFeatureStyle = ({int? line, double? width, int? fill});

/// What turns a file's coordinates into WGS84 longitude and latitude.
abstract interface class MapProjector {
  /// Converts x, y pairs in place. Throws a [MapCoordinateException] for one
  /// that has no place on the earth, and then [xy] is of no use.
  void toWgs84(Float64List xy);
}

/// A coordinate its system can't have.
final class MapCoordinateException implements Exception {
  const MapCoordinateException();
}
