// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:typed_data';

import 'json_value.dart';
import 'model_data_limits.dart';
import 'model_file_unit.dart';
import 'model_items.dart';
import 'model_mesh.dart';
import 'model_units.dart';

/// What this version can't use of `measurements` or `hidden`, and why. [index]
/// is the measurement's place, or null when the whole isn't a list. It can only
/// be deleted: `ModelCommands.removeProblem`.
typedef ModelProblem = ({int? index, ModelUnusableReason reason});

/// A Model box's data. Immutable: `ModelCommands` makes the next one.
///
/// It is a view of its [json]. What no edit touched is the JSON it was read
/// from, unknown keys and values this version can't use included.
final class ModelData {
  ModelData._(this.json);

  /// A box without a file.
  factory ModelData.empty([ModelUnits units = ModelUnits.mm]) => ModelData.read({'units': units.code});

  /// Reads [source]. Throws a [FormatException] for data that isn't an object,
  /// or is nested too deep. Whatever else can't be read is read as absent, and
  /// stays until an edit sets it.
  factory ModelData.read(Object? source) {
    if (source is! Map) throw const FormatException('A Model box holds an object.');
    return ModelData._(freezeJson(source)! as Map<String, Object?>);
  }

  /// The encoded data. Unmodifiable.
  final Map<String, Object?> json;

  // The file

  /// The JSON of an attachment reference as stored, or null without one that
  /// finds a file: this library knows no attachments.
  late final Map<String, Object?>? file = isFileRef(json['file']) ? json['file']! as Map<String, Object?> : null;

  /// The content hash of [file].
  String? get fileHash => file?['hash'] as String?;

  /// The name the user sees, as stored. Empty for none.
  String get fileName => _textOf(file?['name']);

  /// Null for a format this version doesn't know.
  ModelFormat? get format => ModelFormat.tryParse(json['format']);

  /// The unit of every number in the data, or null when it can't be read: then
  /// no length is known.
  ModelFileUnit? get fileUnit => ModelFileUnit.tryParse(json['fileUnit']);

  late final ModelSummary summary = ModelSummary.read(json['summary']);

  // What shows

  String get title => _textOf(json['title']);

  /// Millimeters for units this version doesn't know.
  ModelUnits get units => ModelUnits.tryParse(json['units']) ?? ModelUnits.mm;

  /// Null for the theme's.
  ModelBackground? get background => ModelBackground.tryParse(json['background']);

  /// Null for everything, fitted.
  late final ModelView? view = ModelView.tryRead(json['view']);

  /// The keys of the hidden parts, also ones the file doesn't have.
  late final Set<String> hidden = Set.unmodifiable(_list('hidden').whereType<String>());

  /// Whether `hidden` is absent or a list.
  bool get hasHiddenList => !json.containsKey('hidden') || json['hidden'] is List;

  late final ModelPicture? picture = ModelPicture.tryRead(json['picture']);

  /// The PNG of the saved picture, within its caps, or null.
  Uint8List? get pictureBytes => picture?.bytes;

  /// What a picture of this model shows.
  late final ModelLook look = ModelLook(fileHash: fileHash, view: view, hidden: hidden);

  /// Whether a picture made for [look] shows this model as it is now.
  bool isPictureCurrentFor(ModelLook look) => look == this.look;

  /// As stored, for the field that edits it: it can hold a password, which
  /// [ModelLink.label] leaves out. Empty for none. Only [link] is opened.
  String get linkText => _textOf(json['link']);

  /// Null when there is none, or one that is never opened.
  late final ModelLink? link = ModelLink.tryParse(linkText);

  // The measurements

  /// Whether `measurements` is absent or a list.
  bool get hasMeasurementList => !json.containsKey('measurements') || json['measurements'] is List;

  /// Every entry in order, the ones this version can't use too.
  late final List<ModelEntry> entries = () {
    final taken = <String>{};
    return List<ModelEntry>.unmodifiable([for (final entry in _list('measurements')) readEntry(entry, taken)]);
  }();

  /// Every usable measurement.
  late final List<ModelMeasurement> measurements = List.unmodifiable(entries.whereType<ModelMeasurement>());

  /// The measurements a model shows: a stored one can hold more than the cap.
  late final List<ModelMeasurement> shownMeasurements = List.unmodifiable(
    measurements.take(ModelDataLimits.measurements),
  );

  late final List<ModelProblem> problems = List.unmodifiable([
    if (!hasHiddenList) (index: null, reason: ModelUnusableReason.hiddenNotAList),
    if (!hasMeasurementList) (index: null, reason: ModelUnusableReason.notAList),
    for (final (index, entry) in entries.indexed)
      if (entry is UnusableModelEntry) (index: index, reason: entry.reason),
  ]);

  late final Set<Object?> _ids = {
    for (final entry in entries)
      if (entry.json case {'id': final Object? id}) id,
  };

  /// Whether an entry has [id], one this version can't use too.
  bool hasId(String id) => _ids.contains(id);

  // Files and sizes

  /// The files kept in the page's folder, as stored. A later version may nest
  /// them deeper: a copy of the page needs those too.
  late final List<String> folderFiles = () {
    final names = <String>{};
    void collect(Object? value) {
      switch (value) {
        case Map():
          if (value['file'] case final String name when name.isNotEmpty) names.add(name);
          value.values.forEach(collect);
        case List():
          value.forEach(collect);
      }
    }

    collect(json['file']);
    return List<String>.unmodifiable(names);
  }();

  /// The base64 of the embedded file, or null.
  String? get _embedded => switch (json['file']) {
    {'data': final String data} => data,
    _ => null,
  };

  /// The bytes of the encoded data, without those of an embedded file. Throws
  /// for a number JSON can't write.
  late final int encodedBytes = jsonBytes(
    _embedded == null
        ? json
        : changedJson(json, {
            'file': changedJson(json['file']! as Map<String, Object?>, const {'data': null}),
          }),
  );

  /// [encodedBytes] with the base64 of the embedded file.
  late final int totalBytes = encodedBytes + (_embedded?.length ?? 0);

  /// How much it holds of what [cap] limits. Throws for a number JSON can't
  /// write.
  int amountOf(ModelRefusalReason cap) => switch (cap) {
    ModelRefusalReason.titleTooLong => title.length,
    ModelRefusalReason.tooManyMeasurements => entries.length,
    ModelRefusalReason.tooManyHidden => _list('hidden').length,
    ModelRefusalReason.linkTooLong => linkText.length,
    ModelRefusalReason.pictureTooLarge => switch (json['picture']) {
      {'png': final String png} => ModelPicture.base64Size(png),
      _ => 0,
    },
    ModelRefusalReason.tooLarge => encodedBytes,
    _ => 0,
  };

  /// The reasons that are caps, with the most of each.
  static const Map<ModelRefusalReason, int> caps = {
    ModelRefusalReason.titleTooLong: ModelDataLimits.titleLength,
    ModelRefusalReason.tooManyMeasurements: ModelDataLimits.measurements,
    ModelRefusalReason.tooManyHidden: ModelDataLimits.hidden,
    ModelRefusalReason.linkTooLong: ModelDataLimits.linkLength,
    ModelRefusalReason.pictureTooLarge: ModelDataLimits.pictureBytes,
    ModelRefusalReason.tooLarge: ModelDataLimits.encodedBytes,
  };

  /// The cap a stored model is over, or null. Such a model takes only edits
  /// that make it smaller. Throws for a number JSON can't write.
  late final ModelRefusalReason? overCap = caps.entries
      .where((cap) => amountOf(cap.key) > cap.value)
      .map((cap) => cap.key)
      .firstOrNull;

  /// How many entries hold a number JSON can't write, usable ones too: it can
  /// be under a key this version doesn't know. `ModelCommands.removeUnwritable`
  /// takes them out.
  late final int unwritableCount = entries.where((entry) => !entry.isWritable).length;

  /// Whether the model itself, outside its entries, holds such a number.
  /// Nothing can take that out.
  late final bool hasUnwritableField = json.entries.any(
    (field) => !(field.key == 'measurements' && field.value is List) && !isJsonWritable(field.value),
  );

  /// Whether the model can be saved. One that can't takes no edit.
  bool get isWritable => unwritableCount == 0 && !hasUnwritableField;

  /// This model with other top-level [keys], a null taking a key away. Every
  /// other key stays as it is, in its place. Throws a [FormatException] for a
  /// value that is no JSON or nested too deep.
  ModelData change(Map<String, Object?> keys) => ModelData._(
    Map.unmodifiable(changedJson(json, {for (final MapEntry(:key, :value) in keys.entries) key: freezeJson(value, 1)})),
  );

  List<Object?> _list(String key) => switch (json[key]) {
    final List<Object?> list => list,
    _ => const [],
  };

  static String _textOf(Object? json) => json is String ? json : '';

  @override
  bool operator ==(Object other) => identical(this, other) || (other is ModelData && jsonEquals(json, other.json));

  @override
  int get hashCode => jsonHash(json);
}

/// Whether [json] is an attachment reference that finds a file. Its name and
/// size are only shown, and its bytes aren't decoded here.
bool isFileRef(Object? json) {
  if (json is! Map<String, Object?>) return false;
  final file = json['file'];
  return json['hash'] is String && ((file is String && file.isNotEmpty) || json['data'] is String);
}
