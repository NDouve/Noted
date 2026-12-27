// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'json_value.dart';
import 'plan_data.dart';
import 'plan_items.dart';
import 'plan_limits.dart';

/// The most UTF-8 bytes of a snapshot.
const int snapshotBytes = 16 * 1024;

/// The plan as plain text, the same for the same plan. It has no ids,
/// coordinates, image name or pin addresses: a reader may not be allowed to know what a
/// pin points at (0253).
String planSnapshot(PlanData data) {
  final text = _Snapshot();
  final labels = data.labels, analysis = data.analysis;

  text.line('Floor plan');
  text.line('Units: ${data.units.name}. ${data.scaled ? 'Scaled' : 'Unscaled'}.');
  if (!analysis.isChecked) text.line('The plan is too large to check: its rooms and problems aren\'t known.');

  final named = [
    for (final room in data.rooms)
      if (analysis.faceOfRoom[room.id] case final face?) (room, face),
  ];
  text.list('Rooms (centerline area, perimeter)', 5000, named, (_, entry) {
    final (room, face) = entry;
    return switch (face.area) {
      final area? => '${roomName(room)}: ${labels.area(area)}, ${labels.length(face.perimeter!)}',
      null => '${roomName(room)}: no area, another loop of walls is inside it',
    };
  });
  if (analysis.isChecked) {
    text.list('Names without a room', 1500, [
      for (final room in data.rooms)
        if (!analysis.faceOfRoom.containsKey(room.id)) room,
    ], (_, room) => '${roomName(room)} (not in a closed room)');
  } else {
    text.list('Room names', 1500, data.rooms, (_, room) => roomName(room));
  }
  text.list('Walls', 3000, data.walls, (i, wall) => '${i + 1}: ${labels.length(wall.length)}');
  text.list(
    'Doors and windows',
    3000,
    data.openings,
    (_, opening) =>
        '${opening.kind == OpeningKind.door ? 'Door' : 'Window'}, ${labels.length(opening.width)}, '
        '${switch (analysis.walls.indexOf(opening.wall)) {
          null => 'without a wall',
          final wall => 'wall ${wall + 1}',
        }}',
  );

  final byKind = <(PlanLayer, SymbolKind), List<PlanSymbol>>{};
  for (final symbol in data.symbols) {
    (byKind[(symbol.layer, symbol.kind)] ??= []).add(symbol);
  }
  final kinds = byKind.keys.toList()..sort((a, b) => a.$1 != b.$1 ? a.$1.index - b.$1.index : a.$2.index - b.$2.index);
  text.list('Symbols', 1500, kinds, (_, kind) => '${_title(kind.$1.name)}, ${kind.$2.id}: ${byKind[kind]!.length}');
  text.list('Symbol labels', 1500, [
    for (final kind in kinds)
      for (final symbol in byKind[kind]!)
        if (symbol.label.isNotEmpty) symbol,
  ], (_, symbol) => '${_title(symbol.kind.id)}: ${oneLine(symbol.label)}');

  for (final layer in PlanLayer.values) {
    final state = data.layer(layer);
    if (state.visible && !state.locked) continue;
    text.line('Layer ${layer.name}: ${[if (!state.visible) 'hidden', if (state.locked) 'locked'].join(', ')}');
  }
  if (data.hasImage) {
    final states = [if (data.image?.isVisible == false) 'hidden', if (data.image?.isLocked ?? false) 'locked'];
    text.line(['Tracing image', if (states.isNotEmpty) states.join(', ')].join(': '));
  }
  if (data.pins.isNotEmpty) text.line('Pins: ${data.pins.length}');
  if (analysis.repairCount > 0) text.line('Items that need repair: ${analysis.repairCount}');
  return text.toString();
}

/// The name of [room] for a text: a file can hold any.
String roomName(PlanRoom room) {
  final name = oneLine(room.name);
  return name.isEmpty ? 'Room without a name' : name;
}

String _title(String word) => word[0].toUpperCase() + word.substring(1);

/// Characters that end a line or don't print.
final RegExp controlCharacters = RegExp('[\u0000-\u001f\u007f-\u009f\u2028\u2029]');

/// Halves of a UTF-16 pair without the other half: text layout throws on one.
final RegExp _halfCharacters = RegExp(r'[\ud800-\udbff](?![\udc00-\udfff])|(?<![\ud800-\udbff])[\udc00-\udfff]');

/// A stored text on one line, cut to the longest an edit allows. Another
/// program may have written it.
String oneLine(String text) => cutText(
  text,
  PlanLimits.textLength,
).replaceAll(_halfCharacters, '\ufffd').replaceAll(controlCharacters, ' ').trim();

final class _Snapshot {
  final StringBuffer _text = StringBuffer();
  int _bytes = 0;

  /// What the lists before this one left of their shares.
  int _spare = 0;

  void line(String line) {
    if (_text.isNotEmpty) _text.write('\n');
    _text.write(line);
    _bytes += utf8Bytes(line) + 1;
  }

  /// Writes [items] under [title], as many as fit in [share] bytes and what
  /// earlier lists left. The shares together with every other line stay under
  /// [snapshotBytes]. An item that isn't written has no text made.
  void list<T>(String title, int share, List<T> items, String Function(int index, T item) textOf) {
    final most = _bytes + share + _spare;
    if (items.isNotEmpty) line('$title:');
    // '… and 2,000 more' and its line end.
    const rest = 20;
    for (final (i, entry) in items.indexed) {
      final item = textOf(i, entry);
      final size = utf8Bytes(item) + 3;
      if (_bytes + size > most - (i == items.length - 1 ? 0 : rest)) {
        line('… and ${groupedCount(items.length - i)} more');
        break;
      }
      line('- $item');
    }
    _spare = most - _bytes;
  }

  @override
  String toString() => _text.toString();
}
