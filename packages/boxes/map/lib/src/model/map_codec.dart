// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show JsonUnsupportedObjectError;
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart';

import 'map_data.dart';
import 'map_snapshot.dart';

/// The data side of the Map box (`noted.map`). Two edits of one map are a
/// conflict, the default (0020).
final class MapCodec extends BoxCodec<MapData> {
  const MapCodec();

  static const String id = 'noted.map';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  /// The box keeps the size the user gives it and fits the map in it (0005).
  @override
  BoxSizing get sizing => BoxSizing.fixed;

  @override
  MapData create() => MapData.empty();

  /// Throws a [FormatException] for data that isn't a map, so the box shows its
  /// snapshot and its data isn't touched. A layer or a pin that can't be used
  /// is kept instead: see [MapData].
  @override
  MapData decode(Object? json, int storedVersion) => MapData.read(json);

  /// Throws a [JsonUnsupportedObjectError] for a map that isn't
  /// [MapData.isWritable], so nothing of it is written.
  @override
  Object? encode(MapData data) =>
      data.isWritable ? data.json : throw JsonUnsupportedObjectError(data.json, cause: 'A number JSON can\'t write.');

  @override
  String snapshotText(MapData data) => mapSnapshot(data);

  @override
  List<String> folderFiles(MapData data) => data.folderFiles;

  /// The files as stored, also of what this version can't use.
  @override
  List<BoxAttachment> attachments(MapData data) => attachmentsInJson(data.json);

  @override
  MapData? embedAttachment(MapData data, String hash, Uint8List bytes) {
    final next = data.isWritable ? embedInJson(data.json, hash, bytes) : null;
    if (next == null) return null;
    try {
      return MapData.read(next);
    } on FormatException {
      return null;
    }
  }

  /// Reads and writes the page's assets folder; imagery comes from the network
  /// once the user turns it on.
  @override
  Set<BoxPermission> get permissions => {const BoxPermission('attachments'), const BoxPermission('network')};

  @override
  AiExposure aiExposure(MapData data) => AiText(mapSnapshot(data));
}
