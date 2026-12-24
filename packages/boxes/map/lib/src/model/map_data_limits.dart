// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'map_text.dart';

/// The caps of a Map box's saved data.
abstract final class MapDataLimits {
  static const int layers = 20;
  static const int pins = 500;

  /// The most UTF-8 bytes of the box's encoded data, without the bytes of
  /// embedded files.
  static const int encodedBytes = 1024 * 1024;

  /// The most characters (UTF-16 code units) in the title, a name or a label's
  /// field.
  static const int nameLength = 200;

  /// The most fields a layer's summary lists, and the most characters of each.
  static const int summaryFields = 64;
  static const int summaryFieldLength = 60;

  /// A layer's line width, in logical pixels.
  static const double minWidth = 0.5;
  static const double maxWidth = 12;
}

/// Why an edit changed nothing.
enum MapRefusalReason {
  tooManyLayers,
  tooManyPins,
  tooLarge,

  /// The data holds a number JSON can't write, or would.
  unwritable,

  invalidName,
  invalidField,
  invalidColor,
  invalidWidth,
  invalidLink,

  /// Not a longitude and latitude in degrees.
  outOfBounds,

  /// The area to show has no width or no height.
  emptyView,

  /// The files, with their member and system, aren't those of one layer.
  invalidFiles,

  /// Not an `EPSG:` code.
  invalidSystem,

  /// The layer's coordinate system comes from its file.
  systemFromFile,

  /// The map names imagery this version doesn't know.
  unknownImagery,

  /// The layer or pin isn't in the map.
  notFound,

  /// This version can't use the entry.
  unusableEntry,

  /// An entry with the same id would take this one's place.
  repeatedId,
}

/// The notice for [reason], naming the limit.
String refusalMessage(MapRefusalReason reason) => switch (reason) {
  MapRefusalReason.tooManyLayers => 'A map holds ${groupedCount(MapDataLimits.layers)} layers.',
  MapRefusalReason.tooManyPins => 'A map holds ${groupedCount(MapDataLimits.pins)} pins.',
  MapRefusalReason.tooLarge =>
    'A map holds ${MapDataLimits.encodedBytes ~/ (1024 * 1024)} MB of data besides its files.',
  MapRefusalReason.unwritable => 'That would make a number that can\'t be saved.',
  MapRefusalReason.invalidName => 'Type up to ${MapDataLimits.nameLength} characters on one line.',
  MapRefusalReason.invalidField => 'A label is a field with a name of 1 to ${MapDataLimits.nameLength} characters.',
  MapRefusalReason.invalidColor => 'That isn\'t a color.',
  MapRefusalReason.invalidWidth => 'Type a width from ${MapDataLimits.minWidth} to ${MapDataLimits.maxWidth.toInt()}.',
  MapRefusalReason.invalidLink => 'A pin links to a page.',
  MapRefusalReason.outOfBounds => 'A longitude is within 180 degrees, a latitude within 90.',
  MapRefusalReason.emptyView => 'That area is too small to show.',
  MapRefusalReason.invalidFiles => 'Those files don\'t make a layer.',
  MapRefusalReason.invalidSystem => 'Pick a coordinate system from the list.',
  MapRefusalReason.systemFromFile => 'The layer\'s coordinate system comes from its file.',
  MapRefusalReason.unknownImagery => 'This map uses imagery this version of Noted doesn\'t know.',
  MapRefusalReason.notFound => 'That isn\'t in the map any more.',
  MapRefusalReason.unusableEntry => 'This needs repair. It can only be deleted.',
  MapRefusalReason.repeatedId => 'Another entry has the same id. Delete that one, which needs repair, first.',
};
