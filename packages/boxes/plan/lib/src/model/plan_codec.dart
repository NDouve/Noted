// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show JsonUnsupportedObjectError, base64Decode, base64Encode;

import 'package:noted_core/noted_core.dart';

import 'json_value.dart';
import 'plan_data.dart';
import 'plan_snapshot.dart';
import 'plan_units.dart';

/// The data side of the Plan box (`noted.plan`).
final class PlanCodec extends BoxCodec<PlanData> {
  const PlanCodec({this.newUnits});

  /// The units a new, empty plan starts with, asked for each one. Null is
  /// metric. No other plan depends on it.
  final PlanUnits Function()? newUnits;

  static const String id = 'noted.plan';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  /// The box keeps the size the user gives it and fits the plan in it (0005).
  @override
  BoxSizing get sizing => BoxSizing.fixed;

  @override
  PlanData create() => PlanData.empty(newUnits?.call() ?? PlanUnits.metric);

  /// Throws a [FormatException] for data that isn't a version 1 plan, so the
  /// box shows its snapshot and its data isn't touched. An item of a plan that
  /// can't be used is kept instead: see [PlanData].
  @override
  PlanData decode(Object? json, int storedVersion) => PlanData.read(json);

  /// Throws a [JsonUnsupportedObjectError] for a plan that isn't
  /// [PlanData.isWritable], so nothing of it is written.
  @override
  Object? encode(PlanData data) =>
      data.isWritable ? data.json : throw JsonUnsupportedObjectError(data.json, cause: 'A number JSON can\'t write.');

  @override
  String snapshotText(PlanData data) => planSnapshot(data);

  /// The tracing image's folder file, also of an image this version can't use:
  /// what the page needs is copied and moved with it.
  @override
  List<String> folderFiles(PlanData data) => switch (data.json['image']) {
    {'file': {'file': final String file}} when file.isNotEmpty => [file],
    _ => const [],
  };

  /// The tracing image's file, also of an image this version can't use.
  @override
  List<BoxAttachment> attachments(PlanData data) {
    final image = _imageFile(data);
    final hash = image?['hash'], file = image?['file'], text = image?['data'];
    if (hash is! String) return const [];
    final name = file is String && isAttachmentFileName(file) ? file : null;
    if (text is String) {
      try {
        final bytes = base64Decode(text);
        if (contentHash(bytes) == hash) return [BoxAttachment(hash: hash, file: name, bytes: bytes)];
      } on FormatException {
        // Damaged: kept as it is, and it holds nothing.
      }
    }
    return [BoxAttachment(hash: hash, file: name)];
  }

  @override
  PlanData? embedAttachment(PlanData data, String hash, List<int> bytes) {
    final file = _imageFile(data);
    // Embedded data (damaged too) and a name of another type are never dropped.
    if (file == null || file['hash'] != hash || file['data'] != null || file['file'] is! String?) return null;
    if (!data.isWritable || contentHash(bytes) != hash) return null;
    final image = data.json['image']! as Map<String, Object?>;
    return data.change(
      keys: {
        'image': freezeJson(changedJson(image, {'file': changedJson(file, {'file': null, 'data': base64Encode(bytes)})})),
      },
    );
  }

  static Map<String, Object?>? _imageFile(PlanData data) => switch (data.json['image']) {
    {'file': final Map<String, Object?> file} => file,
    _ => null,
  };

  /// Reads and writes the page's assets folder.
  @override
  Set<BoxPermission> get permissions => {const BoxPermission('attachments')};

  @override
  AiExposure aiExposure(PlanData data) => AiText(planSnapshot(data));
}
