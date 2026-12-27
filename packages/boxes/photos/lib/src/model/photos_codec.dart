// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show JsonUnsupportedObjectError;
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart';

import 'photos_data.dart';
import 'photos_snapshot.dart';
import 'photos_units.dart';

/// The data side of the Photo comparison box (`noted.photos`).
final class PhotosCodec extends BoxCodec<PhotosData> {
  const PhotosCodec({this.newUnit});

  /// The unit a new box starts with, asked for each one. Null is cm. No other
  /// box depends on it.
  final PhotosUnit Function()? newUnit;

  static const String id = 'noted.photos';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  /// The box keeps the size the user gives it (0005).
  @override
  BoxSizing get sizing => BoxSizing.fixed;

  @override
  PhotosData create() => PhotosData.empty(newUnit?.call() ?? PhotosUnit.cm);

  /// Throws a [FormatException] for data that isn't a version 1 photo
  /// comparison, so the box shows its snapshot and its data isn't touched. An
  /// item that can't be used is kept instead: see [PhotosData].
  @override
  PhotosData decode(Object? json, int storedVersion) => PhotosData.read(json);

  /// Throws a [JsonUnsupportedObjectError] for data that isn't
  /// [PhotosData.isWritable], so nothing of it is written.
  @override
  Object? encode(PhotosData data) =>
      data.isWritable ? data.json : throw JsonUnsupportedObjectError(data.json, cause: 'A number JSON can\'t write.');

  @override
  String snapshotText(PhotosData data) => photosSnapshot(data);

  /// Every photo's folder file, also of a photo this version can't use: what
  /// the page needs is copied and moved with it.
  @override
  List<String> folderFiles(PhotosData data) => data.folderFiles;

  /// The files as stored, also of what this version can't use.
  @override
  List<BoxAttachment> attachments(PhotosData data) => attachmentsInJson(data.json);

  @override
  PhotosData? embedAttachment(PhotosData data, String hash, Uint8List bytes) {
    final next = data.isWritable ? embedInJson(data.json, hash, bytes) : null;
    if (next == null) return null;
    try {
      return PhotosData.read(next);
    } on FormatException {
      return null;
    }
  }

  /// Reads and writes the page's assets folder.
  @override
  Set<BoxPermission> get permissions => {const BoxPermission('attachments')};

  @override
  AiExposure aiExposure(PhotosData data) => AiText(photosSnapshot(data));
}
