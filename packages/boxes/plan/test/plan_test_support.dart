// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_plan/plan_model.dart';

const PlanCodec codec = PlanCodec();

/// The box stored as [json], through the text it is saved as.
PlanData decoded(Object? json) => codec.decode(jsonDecode(jsonEncode(json)), 1);

/// The stored text of [data].
String encoded(PlanData data) => jsonEncode(codec.encode(data));

/// [data] saved and read again.
PlanData reread(PlanData data) => codec.decode(jsonDecode(encoded(data)), 1);

PlanData planOf({
  List<Object?> walls = const [],
  List<Object?> openings = const [],
  List<Object?> rooms = const [],
  List<Object?> symbols = const [],
  List<Object?> pins = const [],
  Map<String, Object?> more = const {},
}) => decoded({
  'v': 1,
  'units': 'metric',
  ...more,
  if (walls.isNotEmpty) 'walls': walls,
  if (openings.isNotEmpty) 'openings': openings,
  if (rooms.isNotEmpty) 'rooms': rooms,
  if (symbols.isNotEmpty) 'symbols': symbols,
  if (pins.isNotEmpty) 'pins': pins,
});

Map<String, Object?> wall(String id, num ax, num ay, num bx, num by) => {
  'id': id,
  'a': [ax, ay],
  'b': [bx, by],
};

Map<String, Object?> door(String id, String wall, num offset, num width, {String hinge = 'a', String swing = 'left'}) =>
    {'id': id, 'kind': 'door', 'wall': wall, 'offset': offset, 'width': width, 'hinge': hinge, 'swing': swing};

Map<String, Object?> window(String id, String wall, num offset, num width) => {
  'id': id,
  'kind': 'window',
  'wall': wall,
  'offset': offset,
  'width': width,
};

Map<String, Object?> room(String id, String name, List<String> face, [num x = 0, num y = 0]) => {
  'id': id,
  'name': name,
  'face': face,
  'at': [x, y],
};

Map<String, Object?> symbol(
  String id,
  String kind,
  String layer,
  num x,
  num y, {
  num angle = 0,
  bool mirrored = false,
}) => {
  'id': id,
  'kind': kind,
  'layer': layer,
  'at': [x, y],
  'size': [0.5, 0.5],
  'angle': angle,
  'mirrored': mirrored,
};

const String pageLink = 'noted:page/0123456789abcdef';

Map<String, Object?> pin(String id, num x, num y) => {
  'id': id,
  'at': [x, y],
  'href': pageLink,
};

/// The hash of no file there is.
final String noHash = 'ab' * 32;

/// A picture of 400 by 300 pixels, 4 by 3 meters, with its top left corner at
/// (0, 3): under [rectangle] of (0, 0, 4, 3).
Map<String, Object?> tracing({Map<String, Object?> file = const {}, Map<String, Object?> more = const {}}) => {
  'file': {'name': 'scan.png', 'size': 1234, 'hash': noHash, 'file': '$noHash.png', ...file},
  'width': 400,
  'height': 300,
  'at': [0, 3],
  'metersPerPixel': 0.01,
  ...more,
};

/// Four walls around a rectangle: `s`, `e`, `n`, `w`, each id after [prefix].
List<Map<String, Object?>> rectangle(num x, num y, num width, num height, {String prefix = ''}) => [
  wall('${prefix}s', x, y, x + width, y),
  wall('${prefix}e', x + width, y, x + width, y + height),
  wall('${prefix}n', x + width, y + height, x, y + height),
  wall('${prefix}w', x, y + height, x, y),
];

/// Ids in order, `new1` first.
String Function() counter() {
  var next = 0;
  return () => 'new${++next}';
}

PlanCommands edit(PlanData data) => PlanCommands(data, newId: counter());

/// The changed plan of [outcome], an edit of [before], after checking what
/// holds for every edit.
PlanChanged changed(PlanData before, PlanOutcome outcome) {
  final change = switch (outcome) {
    final PlanChanged changed => changed,
    PlanUnchanged() => throw StateError('Nothing changed.'),
    PlanRefused(:final reason) => throw StateError('Refused: $reason'),
  };
  checkChange(before, change);
  return change;
}

/// An accepted edit has no new problem, reads back as it is, and its undo and
/// redo give the exact bytes, whether or not the box was read again between.
void checkChange(PlanData before, PlanChanged change) {
  final after = change.data;
  final bytes = encoded(before), changedBytes = encoded(after);
  expect(changedBytes, isNot(bytes));
  expect(after.encodedBytes, utf8.encode(changedBytes).length);
  if (before.analysis.isChecked) {
    expect(after.analysis.isChecked, isTrue);
    final had = before.analysis.problems.where((problem) => problem.place == null).toSet();
    expect(after.analysis.problems.where((problem) => problem.place == null && !had.contains(problem)), isEmpty);
  }

  final again = reread(after);
  expect(encoded(again), changedBytes);
  expect(again.analysis.problems, after.analysis.problems, reason: 'the same after a save');
  expect(again.analysis.faceOfRoom.keys.toSet(), after.analysis.faceOfRoom.keys.toSet());
  for (final held in [after, again]) {
    final (undone, redo) = change.undo!.applyTo(held);
    expect(encoded(undone), bytes, reason: 'undo');
    for (final undoneAgain in [undone, reread(undone)]) {
      expect(encoded(redo.applyTo(undoneAgain).$1), changedBytes, reason: 'redo');
    }
  }
}

/// Why [outcome], an edit of [data], was refused, after checking that [data]
/// is as it was.
PlanRefusalReason refused(PlanData data, String bytes, PlanOutcome outcome) {
  expect(encoded(data), bytes, reason: 'a refused edit changes nothing');
  return switch (outcome) {
    final PlanRefused refused => refused.reason,
    PlanUnchanged() => throw StateError('Nothing changed.'),
    PlanChanged() => throw StateError('It was accepted.'),
  };
}

/// Expects [run] on [data] to be refused for [reason].
void expectRefused(PlanData data, PlanRefusalReason reason, PlanOutcome Function(PlanCommands commands) run) {
  final bytes = encoded(data);
  expect(refused(data, bytes, run(edit(data))), reason);
}

/// Each problem as its kind and ids.
List<String> problemsOf(PlanData data) => [for (final problem in data.analysis.problems) '$problem'];

Matcher near(num value, [double tolerance = 1e-5]) => closeTo(value, tolerance);

void expectPoint(PlanPoint actual, num x, num y, [double tolerance = 1.0000001e-6]) {
  expect(actual.x, closeTo(x, tolerance));
  expect(actual.y, closeTo(y, tolerance));
}
