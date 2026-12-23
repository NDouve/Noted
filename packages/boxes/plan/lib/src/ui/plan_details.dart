// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../plan_model.dart';
import 'active_plan.dart';
import 'plan_detail_controls.dart';
import 'plan_image_details.dart';
import 'plan_details_state.dart';
import 'plan_item_list.dart';
import 'plan_numbers.dart';
import 'plan_overlay.dart' show typedLengthUnit;
import 'plan_pins.dart';
import 'plan_summary.dart';

/// The key of the details panel, beside the drawing or below it.
const Key planDetailsKey = ValueKey('plan-details');
const Key planDetailsCloseKey = ValueKey('plan-details-close');

/// The key of a tab of the panel.
Key planDetailsTabKey(PlanDetailsTab tab) => ValueKey('plan-details-${tab.name}');

/// The details panel: the fields of what is selected, the plan's units, scale
/// and layers, and the list of all items. What it does, [plan] does.
class PlanDetailsPanel extends StatelessWidget {
  const PlanDetailsPanel({
    super.key = planDetailsKey,
    required this.plan,
    required this.isBelow,
    required this.onLeave,
  });

  final ActivePlan plan;

  /// Below the drawing, not beside it.
  final bool isBelow;

  /// Gives the keyboard to the drawing.
  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final side = BorderSide(color: colors.outline);
    return Semantics(
      container: true,
      label: 'Details',
      explicitChildNodes: true,
      // Tab goes through all of it, as it is read, before what is beside it.
      child: FocusTraversalGroup(
        child: Material(
          color: colors.surface,
          shape: isBelow ? Border(top: side) : Border(left: side),
          child: ListenableBuilder(
            listenable: plan,
            builder: (context, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _tabs(context),
                Divider(height: 1, thickness: 1, color: colors.outline),
                // Its own group: what is scrolled away isn't above the tabs.
                Expanded(child: FocusTraversalGroup(child: _body(context))),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tabs(BuildContext context) {
    final metrics = NotedMetrics.of(context), type = NotedTypography.of(context);
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: metrics.space1),
      child: Row(
        children: [
          for (final tab in PlanDetailsTab.values)
            Expanded(
              child: Semantics(
                selected: tab == plan.detailsTab,
                child: TextButton(
                  key: planDetailsTabKey(tab),
                  onPressed: () => plan.showDetailsTab(tab),
                  style: TextButton.styleFrom(
                    minimumSize: Size(0, metrics.controlSize),
                    padding: EdgeInsets.symmetric(horizontal: metrics.space1),
                    foregroundColor: tab == plan.detailsTab ? colors.primary : colors.onSurface,
                    textStyle: tab == plan.detailsTab ? type.bodyStrong : type.body,
                    shape: RoundedRectangleBorder(borderRadius: metrics.borderMd),
                  ),
                  child: Text(tab.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ),
          IconButton(
            key: planDetailsCloseKey,
            tooltip: 'Close details',
            iconSize: metrics.icon,
            constraints: BoxConstraints.tightFor(width: metrics.controlSize, height: metrics.controlSize),
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.close_rounded),
            style: const ButtonStyle(backgroundBuilder: planFocusRing),
            onPressed: () => plan.showsDetails = false,
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context) {
    final tab = plan.detailsTab;
    if (tab == PlanDetailsTab.items) return PlanItemList(plan: plan);
    return SingleChildScrollView(
      key: ValueKey(tab),
      padding: EdgeInsets.symmetric(
        horizontal: NotedMetrics.of(context).space3,
        vertical: NotedMetrics.of(context).space1,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: tab == PlanDetailsTab.plan ? _plan() : _selection(),
      ),
    );
  }

  PlanDetailField _field(
    String name,
    String label,
    PlanTextTarget target, {
    String item = '',
    bool asksFocus = false,
    String Function(String typed)? unit,
  }) => PlanDetailField(
    unit: unit,
    plan: plan,
    name: name,
    label: label,
    target: target,
    item: item,
    asksFocus: asksFocus,
    onLeave: onLeave,
  );

  // The selection ---------------------------------------------------------------

  List<Widget> _selection() {
    final marks = plan.selection, data = plan.data, item = plan.selectedItem;
    if (marks.isEmpty) {
      return const [PlanDetailText('Nothing is selected. Select an item on the plan, or in Items.')];
    }
    if (item == null) return _several();
    return [
      PlanDetailHeading(itemTitle(item, data)),
      if (item is UsableItem)
        for (final kind in problemsWith(item.id, data)) PlanDetailText(problemText(kind), isProblem: true),
      ...switch (item) {
        PlanWall(:final id) => _wall(id),
        final PlanOpening opening => _opening(opening),
        final PlanRoom room => _room(room),
        final PlanSymbol symbol => _symbol(symbol),
        final PlanPin pin => [
          PlanPinDetails(key: ValueKey(('plan-pin', pin.id)), plan: plan, pin: pin),
          ..._place(pin.id, 'X', 'Y'),
        ],
        UnusableItem() => [
          PlanDetailText(problemText(PlanProblemKind.unusableItem), isProblem: true),
          PlanDetailButton(text: 'Delete', onPressed: plan.deleteSelection),
        ],
      },
      if (item is UsableItem && item is! PlanSymbol) PlanDetailValue('Layer', _title(item.layer.name)),
    ];
  }

  PlanDetailField _number(String id, PlanNumber number, String label) =>
      _field(number.name, label, ItemNumber(id, number), item: id);

  List<Widget> _place(String id, String x, String y) => [_number(id, PlanNumber.x, x), _number(id, PlanNumber.y, y)];

  List<Widget> _wall(String id) => [
    _field('length', 'Length', WallLength(id), item: id),
    _number(id, PlanNumber.angle, 'Angle'),
    ..._place(id, 'Start X', 'Start Y'),
  ];

  List<Widget> _opening(PlanOpening opening) => [
    PlanDetailChoice<OpeningKind>(
      label: 'Kind',
      value: opening.kind,
      choices: const {OpeningKind.door: 'Door', OpeningKind.window: 'Window'},
      onChosen: plan.setOpeningKind,
    ),
    _number(opening.id, PlanNumber.width, 'Width'),
    _number(opening.id, PlanNumber.offset, 'From wall start'),
    if (opening.hinge case final hinge?)
      PlanDetailChoice<WallEnd>(
        label: 'Hinge at',
        value: hinge,
        choices: const {WallEnd.a: 'Start', WallEnd.b: 'End'},
        onChosen: (_) => plan.flipHinge(),
      ),
    if (opening.swing case final swing?)
      PlanDetailChoice<WallSide>(
        label: 'Swings',
        value: swing,
        choices: const {WallSide.left: 'Left', WallSide.right: 'Right'},
        onChosen: (_) => plan.flipSwing(),
      ),
  ];

  List<Widget> _room(PlanRoom room) {
    final face = plan.data.analysis.faceOfRoom[room.id];
    return [
      _field('name', 'Name', RoomName(room.id), item: room.id),
      if (face != null)
        if (face.area case final area?) ...[
          PlanDetailValue('Centerline area', plan.data.labels.area(area)),
          PlanDetailValue('Perimeter', plan.data.labels.length(face.perimeter!)),
        ] else
          const PlanDetailText('It has no area, because a loop of walls is inside it.'),
      if (plan.lostRoom != null) ...[
        // With two names it is, and that is said above.
        if (problemsWith(room.id, plan.data).isEmpty) const PlanDetailText('This name isn\'t on a closed room.'),
        PlanDetailButton(text: 'Put it on a room', onPressed: () => plan.assignRoom(room.id)),
      ],
    ];
  }

  List<Widget> _symbol(PlanSymbol symbol) => [
    _field('label', 'Label', SymbolLabel(symbol.id), item: symbol.id),
    PlanDetailMenu<SymbolKind>(
      label: 'Kind',
      value: symbol.kind,
      choices: {for (final kind in SymbolKind.values) kind: symbolName(kind)},
      onChosen: (kind) => plan.changeSymbol(kind: kind),
    ),
    PlanDetailMenu<PlanLayer>(
      label: 'Layer',
      value: symbol.layer,
      choices: {for (final layer in PlanLayer.values.skip(1)) layer: _title(layer.name)},
      onChosen: (layer) => plan.changeSymbol(layer: layer),
    ),
    ..._place(symbol.id, 'X', 'Y'),
    _number(symbol.id, PlanNumber.width, 'Width'),
    _number(symbol.id, PlanNumber.height, 'Depth'),
    _number(symbol.id, PlanNumber.angle, 'Angle'),
    PlanDetailSwitch(
      label: 'Mirrored',
      value: symbol.mirrored,
      onChanged: (mirrored) => plan.changeSymbol(mirrored: mirrored),
    ),
  ];

  String _lengthUnit(String typed) => typedLengthUnit(typed, plan.data);

  // What the selected items have alike; a value that differs is said to.
  List<Widget> _several() {
    final data = plan.data, marks = plan.selection;
    final items = [for (final id in marks.selected) ?data[id]];
    final kinds = <String, int>{};
    Map<String, String>? shared;
    for (final item in items) {
      final (kind, values) = _values(item);
      kinds[kind] = (kinds[kind] ?? 0) + 1;
      shared = shared == null
          ? values
          : {
              for (final MapEntry(:key, :value) in shared.entries)
                if (values[key] case final other?) key: other == value ? value : 'Different',
            };
    }
    if (marks.places.isNotEmpty) {
      kinds['item that needs repair'] = marks.places.length;
      shared = null;
    }
    return [
      PlanDetailHeading('${countOf(marks.length, 'item')} selected'),
      PlanDetailText([for (final MapEntry(:key, :value) in kinds.entries) '$value × $key'].join(', ')),
      for (final MapEntry(:key, :value) in (shared ?? const {}).entries) PlanDetailValue(key, value),
      if (items.isNotEmpty && marks.places.isEmpty) ...[
        _field('right', 'Move right', const SelectionNumber(PlanChange.right), unit: _lengthUnit),
        _field('up', 'Move up', const SelectionNumber(PlanChange.up), unit: _lengthUnit),
        _field(
          'turn',
          'Turn left by',
          const SelectionNumber(PlanChange.turn),
          unit: (typed) => typed.contains('°') ? '' : '°',
        ),
      ],
    ];
  }

  (String, Map<String, String>) _values(UsableItem item) {
    final labels = plan.data.labels, layer = _title(item.layer.name);
    return switch (item) {
      PlanWall(:final length) => (
        'wall',
        {'Length': labels.length(length), 'Angle': plan.textOf(ItemNumber(item.id, PlanNumber.angle)), 'Layer': layer},
      ),
      PlanOpening(:final kind, :final width) => (kind.name, {'Width': labels.length(width), 'Layer': layer}),
      PlanRoom() => ('room name', {'Layer': layer}),
      PlanSymbol(:final kind, :final width, :final height) => (
        symbolName(kind).toLowerCase(),
        {
          'Width': labels.length(width),
          'Depth': labels.length(height),
          'Angle': plan.textOf(ItemNumber(item.id, PlanNumber.angle)),
          'Layer': layer,
        },
      ),
      PlanPin() => ('pin', {'Layer': layer}),
    };
  }

  // The plan --------------------------------------------------------------------

  List<Widget> _plan() {
    final data = plan.data, labels = data.labels;
    return [
      PlanDetailChoice<PlanUnits>(
        label: 'Units',
        value: data.units,
        choices: const {PlanUnits.metric: 'Metric', PlanUnits.imperial: 'Imperial'},
        onChosen: plan.setUnits,
      ),
      if (data.units == PlanUnits.imperial)
        PlanDetailSwitch(
          label: 'Feet and inches',
          value: labels.feetInches,
          onChanged: (value) => plan.setDisplay(feetInches: value),
        ),
      PlanDetailMenu<int>(
        label: 'Decimals',
        value: labels.decimals,
        choices: {for (var count = 0; count <= PlanLimits.decimals; count++) count: '$count'},
        onChosen: (count) => plan.setDisplay(decimals: count),
      ),
      const PlanDetailHeading('Scale'),
      if (!data.scaled) const PlanDetailText('Unscaled: the lengths have no unit yet.'),
      ListenableBuilder(
        listenable: plan.input,
        builder: (context, _) => plan.scaleLine != null
            ? const SizedBox.shrink()
            : PlanDetailButton(text: 'Set the scale from a known length', onPressed: () => _askScale(ofImage: false)),
      ),
      if (!data.scaled)
        PlanDetailButton(
          text: 'Use 1 unit = 1 ${data.units == PlanUnits.metric ? 'm' : 'ft'}',
          onPressed: plan.acceptScale,
        ),
      // A line that is measured is told by the pointer's side only.
      ListenableBuilder(listenable: plan.input, builder: (context, _) => _scale()),
      const PlanDetailHeading('Layers'),
      for (final layer in PlanLayer.values) _LayerRow(plan: plan, layer: layer),
      PlanImageDetails(plan: plan, onScale: () => _askScale(ofImage: true), onLeave: onLeave),
    ];
  }

  void _askScale({required bool ofImage}) {
    plan.askScale(ofImage: ofImage);
    // The arrows and Enter measure a line too.
    if (plan.input.awaitsScale) onLeave();
  }

  Widget _scale() {
    final line = plan.scaleLine, hasImage = plan.data.image != null, isOfImage = plan.scalesImage;
    if (line == null) return const PlanDetailText(ActivePlan.scaleHint);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PlanDetailValue(
          plan.input.measured != null ? 'Measured line' : 'Selected wall',
          plan.data.labels.length(line.$1.distanceTo(line.$2)),
        ),
        if (hasImage)
          PlanDetailChoice<bool>(
            label: 'Scale',
            value: isOfImage,
            choices: const {false: 'Whole plan', true: 'Image only'},
            onChosen: (value) => plan.scalesImage = value,
          ),
        _field(
          'scale',
          'Its real length',
          ScaleLength(ofImage: isOfImage),
          item: isOfImage ? 'image' : '',
          asksFocus: true,
        ),
        PlanDetailText(
          isOfImage
              ? 'This scales the image alone, and locks it.'
              : hasImage
              ? 'This scales the whole plan with its image, and locks the image.'
              : 'This scales the whole plan.',
        ),
      ],
    );
  }
}

String _title(String word) => '${word[0].toUpperCase()}${word.substring(1)}';

class _LayerRow extends StatelessWidget {
  const _LayerRow({required this.plan, required this.layer});

  final ActivePlan plan;
  final PlanLayer layer;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    final state = plan.data.layer(layer);
    Widget button(String part, String tooltip, IconData icon, {required bool isOn, required VoidCallback onPressed}) =>
        IconButton(
          key: ValueKey('plan-layer-${layer.name}-$part'),
          tooltip: tooltip,
          iconSize: metrics.icon,
          constraints: BoxConstraints.tightFor(width: metrics.controlSize, height: metrics.controlSize),
          padding: EdgeInsets.zero,
          color: isOn ? colors.onSurface : colors.onSurfaceVariant,
          icon: Icon(icon),
          style: const ButtonStyle(backgroundBuilder: planFocusRing),
          onPressed: onPressed,
        );
    return Row(
      children: [
        Expanded(
          child: Text(
            [_title(layer.name), if (!state.visible) 'hidden', if (state.locked) 'locked'].join(', '),
            style: NotedTypography.of(context).body
                .copyWith(color: state.visible ? colors.onSurface : colors.onSurfaceVariant),
          ),
        ),
        button(
          'show',
          '${state.visible ? 'Hide' : 'Show'} the ${layer.name} layer',
          state.visible ? Icons.visibility_outlined : Icons.visibility_off_outlined,
          isOn: state.visible,
          onPressed: () => plan.setLayer(layer, visible: !state.visible),
        ),
        button(
          'lock',
          '${state.locked ? 'Unlock' : 'Lock'} the ${layer.name} layer',
          state.locked ? Icons.lock_outline_rounded : Icons.lock_open_rounded,
          isOn: state.locked,
          onPressed: () => plan.setLayer(layer, locked: !state.locked),
        ),
      ],
    );
  }
}
