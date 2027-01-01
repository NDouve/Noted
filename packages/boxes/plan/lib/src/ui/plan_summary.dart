// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../../plan_model.dart';
import '../model/plan_limits.dart' show groupedCount;
import '../model/plan_snapshot.dart' show oneLine, roomName;
import 'plan_machine.dart' show PlanTool;
import 'plan_scene.dart';

/// What a part of the status line is about.
enum PlanStatusKind {
  tool,

  /// What the plan needs next.
  step,
  fact,
  problem,

  /// How many items need repair.
  repair;

  bool get isProblem => this == problem || this == repair;
}

/// A part of the status line.
typedef PlanStatus = ({String text, PlanStatusKind kind});

/// What a narrow status line shows of [parts]: whole parts, the last ones
/// dropped first, and problems only after everything else. Only the count of
/// repairs outlasts the tool. A next step stays, with the tool, whether they fit
/// or not.
List<PlanStatus> partsThatFit(List<PlanStatus> parts, bool Function(List<PlanStatus> shown) fits) {
  final shown = parts.toList(), hasStep = parts.any((part) => part.kind == PlanStatusKind.step);
  int lastOf(PlanStatusKind kind) => shown.lastIndexWhere((part) => part.kind == kind);
  bool isKept(PlanStatus part) => hasStep && (part.kind == PlanStatusKind.step || part.kind == PlanStatusKind.tool);
  while (!shown.every(isKept) && !fits(shown)) {
    final tool = lastOf(PlanStatusKind.tool);
    final next = [
      lastOf(PlanStatusKind.fact),
      if (tool >= 0 || hasStep) lastOf(PlanStatusKind.problem),
      if (hasStep) lastOf(PlanStatusKind.repair) else tool,
    ].firstWhere((index) => index >= 0, orElse: () => shown.length - 1);
    shown.removeAt(next);
  }
  return shown;
}

/// What the status line says. It begins with [tool] unless that is Select: the
/// toolbar of a phone doesn't show every tool. While it [isEdited] it says what
/// a plan over a tracing image needs next.
List<PlanStatus> planStatus(
  PlanData data, {
  required bool showsAreas,
  required int hiddenLabels,
  String? tool,
  bool isEdited = false,
}) {
  final analysis = data.analysis;
  final needsScale = isEdited && !data.scaled && data.image != null;
  return [
    if (tool != null) (text: tool, kind: PlanStatusKind.tool),
    (
      text: needsScale
          ? 'Set the scale from a known length'
          : !data.scaled
          ? 'Unscaled'
          : data.units == PlanUnits.metric
          ? 'Metric'
          : 'Imperial',
      kind: needsScale ? PlanStatusKind.step : PlanStatusKind.fact,
    ),
    if (!analysis.isChecked) (text: 'Too large to check', kind: PlanStatusKind.problem),
    if (data.hasUnwritableField) (text: 'This plan can\'t be saved', kind: PlanStatusKind.problem),
    if (data.unwritableCount > 0 || !data.isImageWritable)
      (text: '${unwritableText(data).$1} can\'t be saved', kind: PlanStatusKind.problem),
    if (analysis.repairCount case final count when count > 0)
      (text: repairText(count), kind: PlanStatusKind.repair),
    if (hiddenLabels > 0) (text: '${_count(hiddenLabels, 'label')} hidden', kind: PlanStatusKind.fact),
    // A room is smaller inside its walls.
    if (showsAreas) (text: 'Centerline areas', kind: PlanStatusKind.fact),
  ];
}

/// The most rooms a summary names.
const int _mostNamed = 10;

/// What assistive technology says for the whole drawing: as the drawing, it
/// leaves out what is on a hidden layer.
String planSummary(PlanData data) {
  if (isPlanEmpty(data)) return 'Floor plan, empty';
  final analysis = data.analysis;
  List<T> shown<T extends UsableItem>(List<T> items) => [
    for (final item in items)
      if (data.layer(item.layer).visible) item,
  ];
  final openings = shown(data.openings), named = shown(data.rooms);
  final doors = openings.where((opening) => opening.kind == OpeningKind.door).length;
  final windows = openings.length - doors;
  final counts = [
    for (final (count, word) in [
      (shown(data.walls).length, 'wall'),
      (doors, 'door'),
      (windows, 'window'),
      (shown(data.symbols).length, 'symbol'),
      (shown(data.pins).length, 'pin'),
    ])
      if (count > 0) _count(count, word),
  ];
  final rooms = [
    for (final room in named.take(_mostNamed))
      '${roomName(room)}${switch (analysis.faceOfRoom[room.id]) {
        PlanFace(:final area?) => ', centerline area ${data.labels.area(area)}',
        PlanFace() => ', no area',
        null => analysis.isChecked ? ', not in a closed room' : '',
      }}',
    if (named.length > _mostNamed) '${groupedCount(named.length - _mostNamed)} more rooms',
  ];
  return [
    'Floor plan, ${data.scaled ? data.units.name : 'unscaled'}',
    if (counts.isNotEmpty) counts.join(', '),
    if (data.image case final image?) image.isVisible ? 'Tracing image' : 'Tracing image, hidden',
    ...rooms,
    for (final part in planStatus(data, showsAreas: false, hiddenLabels: 0).skip(1)) part.text,
  ].join('. ');
}

/// Whether nothing was drawn yet.
bool isPlanEmpty(PlanData data) => !data.hasImage && _hasNoItem(data);

bool _hasNoItem(PlanData data) => PlanList.values.every((list) => data.itemsOf(list).isEmpty);

/// Why nothing shows of a plan that isn't empty.
String whyNothingShows(PlanData data) {
  if (_hasNoItem(data)) {
    return data.image == null ? 'The tracing image can\'t be read.' : 'The tracing image doesn\'t show.';
  }
  var hidden = 0, count = 0;
  for (final list in PlanList.values) {
    for (final item in data.itemsOf(list)) {
      count++;
      if (layerOf(item, list) case final layer? when !data.layer(layer).visible) hidden++;
    }
  }
  if (hidden == count) return 'All layers with items are hidden.';
  // A door without its wall, or an entry without a point.
  return hidden == 0
      ? 'The items of this plan have no place on the drawing. Details lists them.'
      : 'Some items are on hidden layers, and the others have no place on the drawing. Details lists them.';
}

/// The layer [item] of [list] is shown and locked with; null when it names
/// none.
PlanLayer? layerOf(PlanItem item, PlanList list) => switch (item) {
  UsableItem(:final layer) => layer,
  UnusableItem(:final layer) => layer ?? (list == PlanList.symbols ? null : PlanLayer.structure),
};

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
    PinShape(:final pin) => itemTitle(pin, data),
    UnusableShape() => 'Item that needs repair',
  };
}

/// What the list calls [item], an entry of the plan.
String itemTitle(PlanItem item, PlanData data) => switch (item) {
  PlanWall(:final id) => 'Wall ${_wallNumber(id, data)}',
  PlanOpening(:final kind, :final wall) =>
    '${kind == OpeningKind.door ? 'Door' : 'Window'} ${switch (_wallNumber(wall, data)) {
      null => 'without a wall',
      final number => 'on wall $number',
    }}',
  final PlanRoom room => roomName(room),
  PlanSymbol(:final kind, :final label) => [symbolName(kind), if (label.isNotEmpty) oneLine(label)].join(', '),
  // As the walls are, in the order they are kept in.
  PlanPin(:final id) => 'Pin ${data.pins.indexWhere((pin) => pin.id == id) + 1}',
  UnusableItem() => 'Item that needs repair',
};

/// The number of a wall, as in the plan's text (`planSnapshot`).
int? _wallNumber(String id, PlanData data) => switch (data.analysis.walls.indexOf(id)) {
  null => null,
  final index => index + 1,
};

/// The size the list gives for [item], or null.
String? itemMeasure(PlanItem item, PlanData data) => switch (item) {
  PlanWall(:final length) => data.labels.length(length),
  PlanOpening(:final width) => data.labels.length(width),
  PlanRoom(:final id) => switch (data.analysis.faceOfRoom[id]) {
    PlanFace(:final area?) => data.labels.area(area),
    PlanFace() => 'no area',
    // With two names the room is there, and it is said to need repair.
    null when problemsWith(id, data).isNotEmpty => null,
    null => data.analysis.isChecked ? 'no room' : null,
  },
  PlanSymbol() || PlanPin() || UnusableItem() => null,
};

/// What is wrong, for the item that needs repair.
String problemText(PlanProblemKind kind) => switch (kind) {
  PlanProblemKind.unusableItem => 'This version of Noted can\'t use this item. It is kept as it is until you delete it.',
  PlanProblemKind.wallTooShort => 'This wall is too short. Make it longer, or delete it.',
  PlanProblemKind.outOfBounds => 'This is too far from the middle of the plan. Move it, or delete it.',
  PlanProblemKind.wallsOverlap => 'This wall lies on another one. Move it, or delete one of them.',
  PlanProblemKind.openingWithoutWall => 'This isn\'t on a wall any more. Delete it, and place a new one.',
  PlanProblemKind.openingOutsideWall => 'This doesn\'t fit on its wall. Change its width or its position.',
  PlanProblemKind.openingsOverlap => 'This overlaps another door or window. Move it, or make it narrower.',
  PlanProblemKind.jointInOpening => 'Another wall meets this door or window. Move it along its wall.',
  PlanProblemKind.roomsShareFace => 'This room has two names. Delete one of them.',
  PlanProblemKind.unreadableImage => 'The tracing image can\'t be read. It is kept as it is until you remove it.',
  PlanProblemKind.imageOutOfBounds =>
    'The tracing image is too far from the middle of the plan. Move it, or remove it.',
  PlanProblemKind.imageTooSmall => 'The tracing image is too small. Scale it, or remove it.',
};

/// What is wrong with the item with [id].
Set<PlanProblemKind> problemsWith(String id, PlanData data) => {
  for (final problem in data.analysis.problems)
    if (problem.ids.contains(id) && (problem.kind != PlanProblemKind.jointInOpening || problem.ids.first == id))
      problem.kind,
};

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

/// What [tool] is called; [symbol] is what the Symbol tool places.
String toolName(PlanTool tool, SymbolKind symbol) => switch (tool) {
  PlanTool.room => 'Room name',
  PlanTool.moveImage => 'Move image',
  PlanTool.symbol => symbolToPlace(symbol),
  _ => '${tool.name[0].toUpperCase()}${tool.name.substring(1)}',
};

String symbolToPlace(SymbolKind kind) => 'Symbol: ${symbolName(kind)}';

String repairText(int count) => '${_items(count)} ${count == 1 ? 'needs' : 'need'} repair';

String _items(int count) => _count(count, 'item');

/// `1 wall`, `1,000 walls`.
String countOf(int count, String word) => _count(count, word);

String _count(int count, String word) => '${groupedCount(count)} $word${count == 1 ? '' : 's'}';
