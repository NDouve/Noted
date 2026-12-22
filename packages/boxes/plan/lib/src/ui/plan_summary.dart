// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../../plan_model.dart';
import '../model/plan_limits.dart' show groupedCount;
import '../model/plan_snapshot.dart' show roomName;
import 'plan_machine.dart' show PlanTool;
import 'plan_scene.dart';

/// A part of the status line.
typedef PlanStatus = ({String text, bool isProblem});

/// What a narrow status line shows of [parts]: whole parts, the last ones
/// dropped first, and problems only after everything else.
List<PlanStatus> partsThatFit(List<PlanStatus> parts, bool Function(List<PlanStatus> shown) fits) {
  final shown = parts.toList();
  while (shown.isNotEmpty && !fits(shown)) {
    final other = shown.lastIndexWhere((part) => !part.isProblem);
    shown.removeAt(other < 0 ? shown.length - 1 : other);
  }
  return shown;
}

/// What the status line says.
List<PlanStatus> planStatus(PlanData data, {required bool showsAreas, required int hiddenLabels}) {
  final analysis = data.analysis, unwritable = data.unwritableCount;
  return [
    (
      text: !data.scaled
          ? 'Unscaled'
          : data.units == PlanUnits.metric
          ? 'Metric'
          : 'Imperial',
      isProblem: false,
    ),
    if (!analysis.isChecked) (text: 'Too large to check', isProblem: true),
    if (data.hasUnwritableField) (text: 'This plan can\'t be saved', isProblem: true),
    if (unwritable > 0) (text: '${_items(unwritable)} can\'t be saved', isProblem: true),
    if (analysis.repairCount case final count when count > 0)
      (text: '${_items(count)} ${count == 1 ? 'needs' : 'need'} repair', isProblem: true),
    if (hiddenLabels > 0) (text: '${_count(hiddenLabels, 'label')} hidden', isProblem: false),
    // A room is smaller inside its walls.
    if (showsAreas) (text: 'Centerline areas', isProblem: false),
  ];
}

/// The most rooms a summary names.
const int _mostNamed = 10;

/// What assistive technology says for the whole drawing.
String planSummary(PlanData data) {
  if (isPlanEmpty(data)) return 'Floor plan, empty';
  final analysis = data.analysis;
  final doors = data.openings.where((opening) => opening.kind == OpeningKind.door).length;
  final windows = data.openings.length - doors;
  final counts = [
    for (final (count, word) in [
      (data.walls.length, 'wall'),
      (doors, 'door'),
      (windows, 'window'),
      (data.symbols.length, 'symbol'),
      (data.pins.length, 'pin'),
    ])
      if (count > 0) _count(count, word),
  ];
  final rooms = [
    for (final room in data.rooms.take(_mostNamed))
      '${roomName(room)}${switch (analysis.faceOfRoom[room.id]) {
        PlanFace(:final area?) => ', centerline area ${data.labels.area(area)}',
        PlanFace() => ', no area',
        null => analysis.isChecked ? ', not in a closed room' : '',
      }}',
    if (data.rooms.length > _mostNamed) '${groupedCount(data.rooms.length - _mostNamed)} more rooms',
  ];
  return [
    'Floor plan, ${data.scaled ? data.units.name : 'unscaled'}',
    if (counts.isNotEmpty) counts.join(', '),
    ...rooms,
    for (final part in planStatus(data, showsAreas: false, hiddenLabels: 0).skip(1)) part.text,
  ].join('. ');
}

/// Whether nothing was drawn yet.
bool isPlanEmpty(PlanData data) => PlanList.values.every((list) => data.itemsOf(list).isEmpty);

/// What assistive technology says for [shape].
String shapeLabel(PlanShape shape, PlanData data) {
  final labels = data.labels;
  return switch (shape) {
    WallShape(:final wall) => 'Wall, ${labels.length(wall.length)}',
    OpeningShape(:final opening) =>
      '${opening.kind == OpeningKind.door ? 'Door' : 'Window'}, ${labels.length(opening.width)}',
    RoomShape(:final name, :final face) => switch (face?.area) {
      final area? => 'Room $name, ${labels.area(area)}',
      null => 'Room $name',
    },
    SymbolShape(:final symbol, :final label) => [symbolName(symbol.kind), if (label.isNotEmpty) label].join(', '),
    PinShape() => 'Pin',
    UnusableShape() => 'Item that needs repair',
  };
}

/// What [shape] is, inside a sentence.
String shapeKind(PlanShape shape) => switch (shape) {
  WallShape() => 'wall',
  OpeningShape(:final opening) => opening.kind.name,
  RoomShape() => 'room name',
  SymbolShape(:final symbol) => symbolName(symbol.kind).toLowerCase(),
  PinShape() => 'pin',
  UnusableShape() => 'item',
};

String symbolName(SymbolKind kind) => '${kind.id[0].toUpperCase()}${kind.id.substring(1)}';

String toolName(PlanTool tool) => '${tool.name[0].toUpperCase()}${tool.name.substring(1)}';

String _items(int count) => _count(count, 'item');

/// `1 wall`, `1,000 walls`.
String countOf(int count, String word) => _count(count, word);

String _count(int count, String word) => '${groupedCount(count)} $word${count == 1 ? '' : 's'}';
