// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show JsonUnsupportedObjectError;
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart';

import 'model_data.dart';
import 'model_snapshot.dart';

/// The data side of the Model box (`noted.model`). Two edits of one model are a
/// conflict, the default (0020).
final class ModelCodec extends BoxCodec<ModelData> {
  const ModelCodec();

  static const String id = 'noted.model';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  /// The box keeps the size the user gives it and fits the model in it (0005).
  @override
  BoxSizing get sizing => BoxSizing.fixed;

  @override
  ModelData create() => ModelData.empty();

  /// Throws a [FormatException] for data that isn't an object, so the box shows
  /// its snapshot and its data isn't touched. What else can't be used is kept
  /// instead: see [ModelData].
  @override
  ModelData decode(Object? json, int storedVersion) => ModelData.read(json);

  /// Throws a [JsonUnsupportedObjectError] for a model that isn't
  /// [ModelData.isWritable], so nothing of it is written.
  @override
  Object? encode(ModelData data) =>
      data.isWritable ? data.json : throw JsonUnsupportedObjectError(data.json, cause: 'A number JSON can\'t write.');

  @override
  String snapshotText(ModelData data) => modelSnapshot(data);

  @override
  Uint8List? snapshotPicture(ModelData data) => data.pictureBytes;

  @override
  List<String> folderFiles(ModelData data) => data.folderFiles;

  /// The files as stored, also of what this version can't use.
  @override
  List<BoxAttachment> attachments(ModelData data) => attachmentsInJson(data.json);

  @override
  ModelData? embedAttachment(ModelData data, String hash, Uint8List bytes) {
    final next = data.isWritable ? embedInJson(data.json, hash, bytes) : null;
    if (next == null) return null;
    try {
      return ModelData.read(next);
    } on FormatException {
      return null;
    }
  }

  /// Reads and writes the page's assets folder.
  @override
  Set<BoxPermission> get permissions => {const BoxPermission('attachments')};

  @override
  AiExposure aiExposure(ModelData data) => AiText(modelSnapshot(data));
}
