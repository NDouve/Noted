// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';

const PhotosCodec codec = PhotosCodec();

/// The box stored as [json], through the text it is saved as.
PhotosData decoded(Object? json) => codec.decode(jsonDecode(jsonEncode(json)), 1);

/// The stored text of [data].
String encoded(PhotosData data) => jsonEncode(codec.encode(data));

/// [data] saved and read again.
PhotosData reread(PhotosData data) => codec.decode(jsonDecode(encoded(data)), 1);

PhotosData boxOf({
  List<Object?> photos = const [],
  List<Object?> tracks = const [],
  String unit = 'cm',
  Map<String, Object?> more = const {},
}) => decoded({
  'v': 1,
  'unit': unit,
  ...more,
  if (photos.isNotEmpty) 'photos': photos,
  if (tracks.isNotEmpty) 'tracks': tracks,
});

/// A photo of 400 by 300 pixels.
Map<String, Object?> photo(
  String id, {
  String? date,
  List<Object?> marks = const [],
  Map<String, Object?> file = const {},
  Map<String, Object?> more = const {},
}) => {
  'id': id,
  'file': {'name': '$id.jpg', 'size': 10, 'hash': 'hash-$id', 'file': 'hash-$id.jpg', ...file},
  'width': 400,
  'height': 300,
  'date': ?date,
  ...more,
  if (marks.isNotEmpty) 'marks': marks,
};

Map<String, Object?> mark(String id, String kind, List<List<num>> points, [Map<String, Object?> more = const {}]) => {
  'id': id,
  'kind': kind,
  'points': points,
  if (kind == 'pin') 'number': 1,
  if (kind == 'text') 'label': 'Text',
  ...more,
};

Map<String, Object?> line(String id, num length, {String? track}) => mark(
  id,
  'line',
  [
    [10, 10],
    [10 + length, 10],
  ],
  {'track': ?track},
);

Map<String, Object?> track(String id, [String name = 'Crack']) => {'id': id, 'name': name};

/// 100 pixels are [meters].
Map<String, Object?> scaleOf(num meters) => {
  'scale': {
    'a': [0, 0],
    'b': [100, 0],
    'meters': meters,
  },
};

const Map<String, Object?> frame = {
  'align': {'frame': true},
};

Map<String, Object?> alignOf(List<(List<num>, List<num>)> pairs) => {
  'align': {
    'points': [
      for (final (at, to) in pairs) {'at': at, 'to': to},
    ],
  },
};

/// Moved by ([x], [y]).
Map<String, Object?> moved(num x, num y) => alignOf([
  ([0, 0], [x, y]),
  ([100, 0], [100 + x, y]),
]);

NewPhoto newPhoto(
  String name, {
  int width = 400,
  int height = 300,
  PhotoDate? date,
  Map<String, Object?> file = const {},
}) => NewPhoto(
  file: {'name': '$name.jpg', 'size': 10, 'hash': 'hash-$name', 'file': 'hash-$name.jpg', ...file},
  width: width,
  height: height,
  date: date,
);

PhotoPoint at(num x, num y) => PhotoPoint(x.toDouble(), y.toDouble());

/// Ids in order, `new1` first.
String Function() counter() {
  var next = 0;
  return () => 'new${++next}';
}

PhotosCommands edit(PhotosData data) => PhotosCommands(data, newId: counter());

/// The change of [run] on [before], after checking what holds for every edit.
PhotosChanged changed(PhotosData before, PhotosOutcome Function(PhotosCommands commands) run) {
  final bytes = encoded(before);
  final change = switch (run(edit(before))) {
    final PhotosChanged changed => changed,
    PhotosUnchanged() => throw StateError('Nothing changed.'),
    PhotosRefused(:final reason) => throw StateError('Refused: $reason'),
  };
  expect(encoded(before), bytes, reason: 'the old data stays as it is');
  checkChange(before, change);
  return change;
}

/// An accepted edit reads back as it is, and its undo and redo give the exact
/// bytes, whether or not the box was read again between.
void checkChange(PhotosData before, PhotosChanged change) {
  final after = change.data, bytes = encoded(before), changedBytes = encoded(after);
  expect(changedBytes, isNot(bytes));
  expect(after.encodedBytes, bytesWithoutPhotos(after));
  final again = reread(after);
  expect(encoded(again), changedBytes);
  for (final (one, other) in [(after, again)]) {
    expect(one.unusable.map((item) => item.place), other.unusable.map((item) => item.place));
    expect(one.photos.map((photo) => photo.id), other.photos.map((photo) => photo.id));
    expect(one.inFrame.map((photo) => photo.id), other.inFrame.map((photo) => photo.id));
  }
  for (final held in [after, again]) {
    final (undone, redo) = change.undo!.applyTo(held);
    expect(encoded(undone), bytes, reason: 'undo');
    for (final undoneAgain in [undone, reread(undone)]) {
      expect(encoded(redo.applyTo(undoneAgain).$1), changedBytes, reason: 'redo');
    }
  }
}

/// The encoded bytes of [data] with each embedded file taken out.
int bytesWithoutPhotos(PhotosData data) {
  final json = jsonDecode(encoded(data)) as Map<String, Object?>;
  for (final photo in json['photos'] as List<Object?>? ?? const []) {
    if (photo case {'file': final Map<String, Object?> file} when file['data'] is String) file.remove('data');
  }
  return utf8.encode(jsonEncode(json)).length;
}

/// Expects [run] on [data] to be refused for [reason]; gives the message.
String refused(PhotosData data, PhotosRefusalReason reason, PhotosOutcome Function(PhotosCommands commands) run) {
  final bytes = encoded(data), outcome = run(edit(data));
  expect(encoded(data), bytes, reason: 'a refused edit changes nothing');
  expect(outcome, isA<PhotosRefused>());
  expect((outcome as PhotosRefused).reason, reason);
  expect(outcome.message, isNotEmpty);
  return outcome.message;
}

void unchanged(PhotosData data, PhotosOutcome Function(PhotosCommands commands) run) =>
    expect(run(edit(data)), isA<PhotosUnchanged>());

void expectPoint(PhotoPoint actual, num x, num y, [double tolerance = 1e-6]) {
  expect(actual.x, closeTo(x, tolerance));
  expect(actual.y, closeTo(y, tolerance));
}
