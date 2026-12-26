// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_model/model_model.dart';

const ModelCodec codec = ModelCodec();

const String pageId = '0123456789abcdef';
const String pageLink = 'noted:page/$pageId';

/// The box stored as [json], through the text it is saved as.
ModelData decoded(Object? json) => codec.decode(jsonDecode(jsonEncode(json)), 1);

/// The stored text of [data].
String encoded(ModelData data) => jsonEncode(codec.encode(data));

/// [data] saved and read again.
ModelData reread(ModelData data) => codec.decode(jsonDecode(encoded(data)), 1);

ModelPoint point(double x, double y, double z) => (x: x, y: y, z: z);

/// A PNG as far as a picture is checked: a header and one IDAT, [length] bytes
/// long. [mark] tells two apart.
Uint8List png({int width = 48, int height = 36, int length = 60, int mark = 0}) {
  final bytes = Uint8List(length)
    ..setAll(0, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]);
  ByteData.sublistView(bytes)
    ..setUint32(16, width)
    ..setUint32(20, height)
    ..setUint32(33, length - 45)
    ..setUint32(37, 0x49444154);
  bytes[length - 1] = mark;
  return bytes;
}

ModelPicture picture([int mark = 0]) => ModelPicture.tryOf(png(mark: mark))!;

/// A view with its middle at [x].
ModelView view([double x = 1]) =>
    ModelView.tryOf(turn: const ModelTurn.stored(0, 0, 0.6, 0.8), center: point(x, 2.5, -3), span: 712.5)!;

/// A stored file in the page's folder.
Map<String, Object?> fileRef([String hash = 'aa']) => {
  'name': 'Case.stl',
  'size': 100,
  'hash': hash,
  'file': '$hash.stl',
};

Map<String, Object?> embeddedRef(String data, [String hash = 'aa']) => {
  'name': 'Case.stl',
  'size': 100,
  'hash': hash,
  'data': data,
};

Map<String, Object?> measurement(String id, [Object? b = const [450, 0, 0.5]]) => {
  'id': id,
  'a': [0, 0, 0.5],
  'b': b,
};

/// A stored box of an STL with every key, and one unknown key at every level.
Map<String, Object?> full({Map<String, Object?> more = const {}}) => {
  'later': [
    1.5,
    null,
    {'k': 1},
  ],
  'title': 'Case',
  'units': 'mm',
  'file': {...fileRef(), 'later': 1},
  'format': 'stl',
  'fileUnit': 'mm',
  'hidden': ['0.2', 7, 'gone'],
  'view': {
    'tilt': 1,
    'turn': [0, 0, 0.6, 0.8],
    'center': [225.123456789012, 300, 90],
    'span': 712.5,
  },
  'background': 'light',
  'measurements': [
    {...measurement('m1'), 'later': true},
    5,
    measurement('m2'),
  ],
  'link': 'https://example.com/case',
  'summary': {
    'later': 1,
    'min': [0, 0, 0],
    'max': [450, 600, 180],
    'triangles': 81234,
    'skipped': 2,
    'partCount': 3,
    'parts': [
      {'key': '0.0', 'name': 'Lid', 'triangles': 1200, 'later': 1},
      {'key': '0.1', 'name': 'Body', 'triangles': 80000},
      {'key': '0.2', 'name': 'Clip', 'triangles': 34},
    ],
    'notes': ['support', 'later'],
  },
  'picture': {'later': 1, ...picture().toJson()},
  ...more,
};

/// The edits of [data], with new ids `new1`, `new2` and so on.
ModelCommands edit(ModelData data) {
  var ids = 0;
  return ModelCommands(data, newId: () => 'new${++ids}');
}

typedef Run = ModelOutcome Function(ModelCommands commands);

/// The change [outcome], an edit of [before], came to, after [checkChange].
ModelChanged changed(ModelData before, ModelOutcome outcome) {
  final change = switch (outcome) {
    final ModelChanged changed => changed,
    ModelUnchanged() => throw StateError('Nothing changed.'),
    ModelRefused(:final reason) => throw StateError('Refused: $reason'),
  };
  checkChange(before, change);
  return change;
}

/// The model [run] makes of [data].
ModelData after(ModelData data, Run run) => changed(data, run(edit(data))).data;

/// An accepted edit reads back as it is, makes nothing unusable, and its undo
/// and redo give the exact bytes, whether or not the box was read between.
void checkChange(ModelData before, ModelChanged change) {
  final after = change.data;
  final bytes = encoded(before), changedBytes = encoded(after);
  expect(changedBytes, isNot(bytes));
  final frame = switch (after.json['file']) {
    {'data': String()} && final Map<String, Object?> file => '"data":""'.length + (file.length > 1 ? 1 : 0),
    _ => 0,
  };
  expect(after.totalBytes, utf8.encode(changedBytes).length - frame);
  expect(after.problems.length, lessThanOrEqualTo(before.problems.length));

  final again = reread(after);
  expect(encoded(again), changedBytes);
  expect(again.problems, after.problems, reason: 'the same after a save');
  for (final held in [after, again]) {
    final (undone, redo) = change.undo!.applyTo(held);
    expect(encoded(undone), bytes, reason: 'undo');
    for (final undoneAgain in [undone, reread(undone)]) {
      expect(encoded(redo.applyTo(undoneAgain).$1), changedBytes, reason: 'redo');
    }
  }
}

/// Expects [run] on [data] to be refused for [reason] and to change nothing.
ModelRefused expectRefused(ModelData data, ModelRefusalReason reason, Run run) {
  final bytes = encoded(data);
  final outcome = run(edit(data));
  expect(outcome, isA<ModelRefused>().having((refused) => refused.reason, 'reason', reason));
  expect(encoded(data), bytes, reason: 'a refused edit changes nothing');
  expect((outcome as ModelRefused).message, isNotEmpty);
  return outcome;
}

void expectUnchanged(ModelData data, Run run) => expect(run(edit(data)), isA<ModelUnchanged>());
