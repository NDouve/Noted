// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' as core show newId;

import 'json_value.dart';
import 'model_geometry.dart';
import 'model_data.dart';
import 'model_data_limits.dart';
import 'model_data_text.dart';
import 'model_edit.dart';
import 'model_file_unit.dart';
import 'model_items.dart';
import 'model_mesh.dart';
import 'model_units.dart';

/// What an edit came to.
sealed class ModelOutcome {
  const ModelOutcome();
}

/// The changed model, which can always be saved, and the edit that takes the
/// change back: one undo step.
final class ModelChanged extends ModelOutcome {
  const ModelChanged(this.data, this.undo, {this.note, this.created});

  final ModelData data;

  /// Null only after [ModelCommands.removeUnwritable]: the model before it
  /// can't be saved again.
  final ModelSwap? undo;

  /// What else the edit did, for the user, or null.
  final String? note;

  /// The id of the new measurement, or null.
  final String? created;
}

/// There was nothing to change.
final class ModelUnchanged extends ModelOutcome {
  const ModelUnchanged();
}

/// Nothing was changed, because of a limit or a rule.
final class ModelRefused extends ModelOutcome {
  const ModelRefused(this.reason, {this.isOverCap = false}) : _message = null;

  /// [data] holds a number that can't be saved.
  ModelRefused._unwritable(ModelData data)
    : reason = ModelRefusalReason.unwritable,
      isOverCap = false,
      _message = data.hasUnwritableField
          ? 'This model holds a number outside its measurements that can\'t be saved, so it can\'t be changed.'
          : '${_unwritableText(data)} can\'t be saved. Remove ${data.unwritableCount == 1 ? 'it' : 'them'} first.';

  final String? _message;

  final ModelRefusalReason reason;

  /// Whether the model was over the cap [reason] names before the edit, so it
  /// takes only edits that make it smaller.
  final bool isOverCap;

  /// The notice for the user, naming the limit.
  String get message =>
      _message ??
      (isOverCap
          ? 'This model is over a limit. ${refusalMessage(reason)} Delete something first.'
          : refusalMessage(reason));
}

String _unwritableText(ModelData data) =>
    '${groupedCount(data.unwritableCount)} ${data.unwritableCount == 1 ? 'measurement' : 'measurements'} '
    'in this model';

/// A file to put in a box, as it was read.
final class NewModelFile {
  const NewModelFile({required this.file, required this.format, required this.unit, required this.summary});

  /// An attachment reference as JSON.
  final Map<String, Object?> file;

  final ModelFormat format;

  /// The user's answer for an STL, the file's own for a 3MF.
  final ModelFileUnit unit;

  final ModelSummary summary;
}

/// Where a file is kept: under the name [file] in the page's folder, or as
/// [data], its bytes in base64.
typedef ModelFilePlace = ({String? file, String? data});

/// Ends an edit from inside its helpers; never leaves [ModelCommands].
final class _Refusal implements Exception {
  const _Refusal(this.reason);

  final ModelRefusalReason reason;
}

/// The edits on one version of a model. Each gives a whole change or none;
/// [data] stays as it is.
///
/// An edit may not take the model over a cap. A stored model that is over one
/// takes only edits that make it smaller, and [storeFiles] to the folder. One
/// that can't be saved takes [removeUnwritable] only.
///
/// An edit that changes what the picture shows takes the new picture. Without
/// one it removes the old, which would be out of date.
final class ModelCommands {
  const ModelCommands(this.data, {String Function()? newId}) : _newId = newId ?? core.newId;

  final ModelData data;
  final String Function() _newId;

  // The file

  /// The data of a new box with [file], as the change of an empty one.
  static ModelOutcome create(NewModelFile file, {required ModelUnits units, ModelPicture? picture}) =>
      ModelCommands(ModelData.empty(units)).addFile(file, picture: picture);

  /// Puts [file] in a box that has none.
  ModelOutcome addFile(NewModelFile file, {ModelPicture? picture}) => _edit(() {
    // One this version can't use too: it is kept.
    if (data.json['file'] != null) throw const _Refusal(ModelRefusalReason.hasFile);
    if (!isFileRef(file.file)) throw const _Refusal(ModelRefusalReason.invalidFile);
    return _finishLook({
      'file': file.file,
      'format': file.format.code,
      'fileUnit': file.unit.code,
      'summary': file.summary.toJson(),
    }, picture);
  });

  /// Says which unit an STL's numbers are in. Nothing else changes: every
  /// length in the data is in the file's unit.
  ModelOutcome setFileUnit(ModelFileUnit unit) => _edit(
    () => data.format == ModelFormat.stl
        ? _finish({'fileUnit': unit.code})
        : throw const _Refusal(ModelRefusalReason.unitFromFile),
  );

  /// Keeps the file another way, for "Embed attachments" and "Move attachments
  /// to folder": [places] has it by content hash. A move to the folder is no
  /// subject of the caps: the added file name is nothing beside the bytes that
  /// leave the page.
  ModelOutcome storeFiles(Map<String, ModelFilePlace> places) => _edit(() {
    final file = data.file, place = places[data.fileHash];
    if (file == null || place == null) return const ModelUnchanged();
    final stored = changedJson(file, {'file': place.file, 'data': place.data});
    if (!isFileRef(stored)) throw const _Refusal(ModelRefusalReason.invalidFile);
    return _finish({'file': stored}, isCapped: place.data != null);
  });

  // What shows

  /// An empty [title] takes it away.
  ModelOutcome setTitle(String title) => _edit(() {
    final typed = title.trim();
    if (typed.length > ModelDataLimits.titleLength || typed.contains(controlCharacters)) {
      throw const _Refusal(ModelRefusalReason.invalidTitle);
    }
    if (_isRead('title', data.json['title'] is String) && typed == data.title) return const ModelUnchanged();
    return _finish({'title': typed.isEmpty ? null : typed});
  });

  ModelOutcome setUnits(ModelUnits units) => _edit(
    // Units this version doesn't know show as millimeters, and can be made it.
    () => units == data.units && !data.json.containsKey('units')
        ? const ModelUnchanged()
        : _finish({'units': units.code}),
  );

  /// Null for the theme's.
  ModelOutcome setBackground(ModelBackground? background) => _edit(() => _finish({'background': background?.name}));

  /// Makes [view] what the page shows. [picture] is of it.
  ModelOutcome keepView(ModelView view, {ModelPicture? picture}) =>
      // A shape that was kept before doesn't stay with a view without one.
      _edit(() => _finishLook({'view': changedJson(_objectOf('view'), {'aspect': null, ...view.toJson()})}, picture));

  /// Fits everything on the page. [picture] is of that.
  ModelOutcome forgetView({ModelPicture? picture}) => _edit(() => _finishLook({'view': null}, picture));

  /// Hides or shows the parts with [keys] and leaves the others as they are.
  /// [picture] is of the model after that.
  ModelOutcome setHidden(Iterable<String> keys, {required bool hidden, ModelPicture? picture}) => _edit(() {
    if (!data.hasHiddenList) throw const _Refusal(ModelRefusalReason.unusableHidden);
    final parts = keys.toSet();
    final isChanged = hidden ? !data.hidden.containsAll(parts) : parts.any(data.hidden.contains);
    if (!isChanged) return _finishLook(const {}, picture);
    final after = [
      ...(data.json['hidden'] as List<Object?>? ?? const []).where((key) => hidden || !parts.contains(key)),
      if (hidden) ...parts.difference(data.hidden),
    ];
    return _finishLook({'hidden': after.isEmpty ? null : after}, picture);
  });

  /// Links the box to a web address or a page; empty for none.
  ModelOutcome setLink(String text) => _edit(() {
    if (text.trim().isEmpty) {
      return data.json['link'] == '' ? const ModelUnchanged() : _finish({'link': null});
    }
    final link = ModelLink.tryParse(text);
    if (link == null) {
      throw _Refusal(
        text.trim().length > ModelDataLimits.linkLength
            ? ModelRefusalReason.linkTooLong
            : ModelRefusalReason.invalidLink,
      );
    }
    return _finish({'link': link.href});
  });

  // Measurements

  /// Adds a measurement between two points in the file's unit.
  ModelOutcome addMeasurement(ModelPoint a, ModelPoint b) => _edit(() {
    if (!data.hasMeasurementList) throw const _Refusal(ModelRefusalReason.unusableList);
    final from = pointJson(a), to = pointJson(b);
    if (from == null || to == null) throw const _Refusal(ModelRefusalReason.invalidPoint);
    var id = _newId();
    while (data.hasId(id)) {
      id = _newId();
    }
    return _finish({
      'measurements': [
        for (final entry in data.entries) entry.json,
        {'id': id, 'a': from, 'b': to},
      ],
    }, created: id);
  });

  ModelOutcome removeMeasurement(String id) => _edit(() {
    final gone = data.measurements.where((measurement) => measurement.id == id).firstOrNull;
    if (gone == null) {
      throw _Refusal(data.hasId(id) ? ModelRefusalReason.unusableEntry : ModelRefusalReason.notFound);
    }
    // The next read would give the deleted id to the entry that repeats it.
    if (data.entries.any((entry) => entry is UnusableModelEntry && entry.repeats == id)) {
      throw const _Refusal(ModelRefusalReason.repeatedId);
    }
    return _delete(gone);
  });

  /// Deletes what [problem], one of [ModelData.problems], is about. [picture]
  /// is of the model after that, and only taken for `hidden`.
  ModelOutcome removeProblem(ModelProblem problem, {ModelPicture? picture}) =>
      problem.reason == ModelUnusableReason.hiddenNotAList
      ? removeHidden(picture: picture)
      : removeEntry(problem.index);

  /// Deletes `hidden` when it isn't a list.
  ModelOutcome removeHidden({ModelPicture? picture}) => _edit(
    () =>
        data.hasHiddenList ? throw const _Refusal(ModelRefusalReason.notFound) : _finishLook({'hidden': null}, picture),
  );

  /// Deletes the entry at [index], one this version can't use, or with null
  /// the whole of `measurements` when it isn't a list: see [ModelProblem].
  ModelOutcome removeEntry(int? index) => _edit(() {
    if (index == null) {
      return data.hasMeasurementList
          ? throw const _Refusal(ModelRefusalReason.notFound)
          : _finish({'measurements': null});
    }
    final entry = index >= 0 && index < data.entries.length ? data.entries[index] : null;
    return entry is UnusableModelEntry ? _delete(entry) : throw const _Refusal(ModelRefusalReason.notFound);
  });

  /// Removes every measurement that can't be saved, and nothing else. It can't
  /// be undone. Caps don't matter, since nothing else can change such a model.
  ModelOutcome removeUnwritable() {
    if (data.hasUnwritableField) return ModelRefused._unwritable(data);
    if (data.isWritable) return const ModelUnchanged();
    return ModelChanged(
      data.change({'measurements': _listJson(data.entries.where((entry) => entry.isWritable))}),
      null,
      note:
          '${_unwritableText(data)} that couldn\'t be saved ${data.unwritableCount == 1 ? 'was' : 'were'} removed. '
          'This can\'t be undone.',
    );
  }

  // The parts of an edit

  /// Runs [edit], on a model that can be saved.
  ModelOutcome _edit(ModelOutcome Function() edit) {
    if (!data.isWritable) return ModelRefused._unwritable(data);
    try {
      return edit();
    } on _Refusal catch (refusal) {
      return ModelRefused(refusal.reason);
    } on FormatException {
      // Only a file's reference comes from outside unchecked.
      return const ModelRefused(ModelRefusalReason.invalidFile);
    }
  }

  ModelOutcome _delete(ModelEntry gone) =>
      _finish({'measurements': _listJson(data.entries.where((entry) => !identical(entry, gone)))});

  /// Null for no entries: an empty list isn't written.
  static List<Object?>? _listJson(Iterable<ModelEntry> entries) =>
      entries.isEmpty ? null : [for (final entry in entries) entry.json];

  /// [_finish] for [keys] the picture shows. An edit that changes none of them
  /// leaves the picture unless it brings another.
  ModelOutcome _finishLook(Map<String, Object?> keys, ModelPicture? picture) {
    if (picture == null && data.change(keys) == data) return const ModelUnchanged();
    return _finish({...keys, 'picture': picture == null ? null : changedJson(_objectOf('picture'), picture.toJson())});
  }

  /// The model with other [keys], after the checks every edit ends with.
  ModelOutcome _finish(Map<String, Object?> keys, {String? created, bool isCapped = true}) {
    final after = data.change(keys);
    if (after == data) return const ModelUnchanged();
    if (!after.isWritable) return const ModelRefused(ModelRefusalReason.unwritable);
    if (isCapped) {
      for (final MapEntry(key: cap, value: most) in ModelData.caps.entries) {
        final amount = after.amountOf(cap), before = data.amountOf(cap);
        if (amount > most && amount > before) return ModelRefused(cap, isOverCap: before > most);
      }
      // With the embedded file: embedding makes the page bigger.
      if (data.overCap case final cap? when after.totalBytes >= data.totalBytes) {
        return ModelRefused(cap, isOverCap: true);
      }
    }
    return ModelChanged(
      after,
      ModelSwap(before: data, after: after),
      created: created,
    );
  }

  // Values as the data holds them

  /// The object under [key], whose keys an edit of it keeps, or an empty one.
  Map<String, Object?> _objectOf(String key) => switch (data.json[key]) {
    final Map<String, Object?> object => object,
    _ => const {},
  };

  /// Whether what [key] shows as is what the data says: it is absent or
  /// [readable]. Else setting it to what it shows as still writes it.
  bool _isRead(String key, bool readable) => readable || !data.json.containsKey(key);
}
