// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../plan_model.dart';
import 'active_plan.dart';
import 'plan_keys.dart';
import 'plan_machine.dart';
import 'plan_module.dart';
import 'plan_summary.dart';

/// The ids of the module's commands.
abstract final class PlanCommandIds {
  static const String _prefix = 'noted.plan';

  /// Adds a Plan box.
  static const String insert = '$_prefix.insert';

  static String tool(PlanTool tool) => '$_prefix.${tool.name}';

  /// One of the Symbol tool's menu.
  static String symbolOf(SymbolKind kind) => '$_prefix.symbol.${kind.id}';

  static const String details = '$_prefix.details';
  static const String snapping = '$_prefix.snapping';
  static const String selectSeveral = '$_prefix.selectSeveral';
  static const String selectAll = '$_prefix.selectAll';
  static const String editText = '$_prefix.editText';
  static const String openLink = '$_prefix.openLink';
  static const String changePage = '$_prefix.changePage';
  static const String duplicate = '$_prefix.duplicate';
  static const String rotateLeft = '$_prefix.rotateLeft';
  static const String rotateRight = '$_prefix.rotateRight';
  static const String mirrorAcross = '$_prefix.mirrorAcross';
  static const String mirrorDown = '$_prefix.mirrorDown';
  static const String flipHinge = '$_prefix.flipHinge';
  static const String flipSwing = '$_prefix.flipSwing';
  static const String assignRoom = '$_prefix.assignRoom';
  static const String delete = '$_prefix.delete';
  static const String zoomOut = '$_prefix.zoomOut';
  static const String zoomIn = '$_prefix.zoomIn';
  static const String fit = '$_prefix.fit';

  /// The menu of the layers, and what is in it.
  static const String layers = '$_prefix.layers';
  static String showLayer(PlanLayer layer) => '$_prefix.layer.${layer.name}.show';
  static String lockLayer(PlanLayer layer) => '$_prefix.layer.${layer.name}.lock';

  /// The menu of the units and the scale, and what is in it.
  static const String units = '$_prefix.units';
  static String unitsOf(PlanUnits units) => '$_prefix.units.${units.name}';
  static const String feetInches = '$_prefix.units.feetInches';
  static String decimals(int count) => '$_prefix.units.decimals$count';
  static const String acceptScale = '$_prefix.acceptScale';
  static const String setScale = '$_prefix.setScale';

  /// The menu of the tracing image, and what is in it with [PlanTool.moveImage].
  static const String image = '$_prefix.image';
  static const String addImage = '$_prefix.addImage';
  static const String scaleImage = '$_prefix.scaleImage';
  static const String showImage = '$_prefix.showImage';
  static const String lockImage = '$_prefix.lockImage';
  static const String replaceImage = '$_prefix.replaceImage';
  static const String removeImage = '$_prefix.removeImage';
}

const Map<PlanTool, (String, IconData)> _tools = {
  PlanTool.select: ('Select items', Icons.highlight_alt_rounded),
  PlanTool.wall: ('Wall', Icons.polyline_outlined),
  PlanTool.door: ('Door', Icons.sensor_door_outlined),
  PlanTool.window: ('Window', Icons.window_outlined),
  PlanTool.room: ('Room name', Icons.label_outline_rounded),
  PlanTool.symbol: ('Symbol', Icons.category_outlined),
  PlanTool.measure: ('Measure', Icons.straighten_rounded),
  PlanTool.pin: ('Pin to a page', Icons.push_pin_outlined),
  PlanTool.pan: ('Pan the plan', Icons.back_hand_outlined),
  PlanTool.zoom: ('Zoom the plan', Icons.loupe_rounded),
  PlanTool.moveImage: ('Move image', Icons.open_with_rounded),
};

/// The module's commands (Box API 0.4). Each does what the plan that is edited
/// has a method for, as the keys of the drawing and the details panel do. Those
/// keys are taken there (`plan_keys.dart`): the canvas runs no command by its
/// shortcut while a box is edited, so a key does nothing twice, and nothing in a
/// text field. A shortcut here is for the tooltip and the list of shortcuts.
List<Command> planCommands(PlanModule module, CommandHost host) {
  final canvas = host.controller, active = module.active;
  ActivePlan? target() {
    final plan = active.plan;
    return !canvas.readOnly && identical(plan?.canvas, canvas) ? plan : null;
  }

  final listenable = Listenable.merge([canvas, active]);
  final isMac = defaultTargetPlatform == TargetPlatform.macOS;
  Command command(
    String id,
    String label,
    IconData icon,
    void Function(ActivePlan plan) run, {
    bool Function(ActivePlan plan)? when,
    bool Function(ActivePlan plan)? checked,
    LogicalKeyboardKey? key,
    bool hasControl = false,
    bool repeats = true,
    List<SingleActivator> more = const [],
    List<String> menu = const [],
    Widget Function(BuildContext context, bool checked)? iconBuilder,
  }) => Command(
    iconBuilder: iconBuilder,
    id: id,
    label: label,
    icon: icon,
    shortcut: key == null ? null : SingleActivator(key, control: hasControl, includeRepeats: repeats),
    alternateShortcuts: [
      if (key != null && hasControl && isMac) SingleActivator(key, meta: true, includeRepeats: repeats),
      ...more,
    ],
    menu: menu,
    enabled: () => switch (target()) {
      null => false,
      final plan => when?.call(plan) ?? true,
    },
    checked: checked == null
        ? null
        : () => switch (target()) {
            null => false,
            final plan => checked(plan),
          },
    listenable: listenable,
    invoke: () {
      if (target() case final plan?) run(plan);
    },
  );

  final toolKeys = {for (final MapEntry(:key, :value) in planToolKeys.entries) value: key};
  bool hasItems(ActivePlan plan) => plan.selection.selected.isNotEmpty;
  // A command has no words for why it can't be used, so without an image, or
  // with a locked one, these say it when they are chosen.
  bool takesImage(ActivePlan plan) => plan.data.hasImage || plan.canAddImage;
  // The symbol that is about to be placed turns too.
  bool turns(ActivePlan plan) => hasItems(plan) || plan.tool == PlanTool.symbol;
  return [
    Command(
      id: PlanCommandIds.insert,
      label: 'Floor plan',
      icon: Icons.architecture_rounded,
      text: () => 'Floor plan',
      enabled: () => !canvas.readOnly,
      listenable: canvas,
      invoke: () => insertPlanBox(canvas, host.viewCentre, module.codec),
    ),
    for (final MapEntry(key: tool, value: (label, icon)) in _tools.entries.where(
      // A pin needs a page.
      (entry) => entry.key != PlanTool.pin || module.pickPage != null,
    ))
      command(
        PlanCommandIds.tool(tool),
        label,
        icon,
        (plan) => tool == PlanTool.moveImage ? plan.pickMoveImage() : plan.setTool(tool),
        when: tool == PlanTool.moveImage ? takesImage : (plan) => plan.offers(tool),
        checked: (plan) => plan.tool == tool,
        key: toolKeys[tool],
        menu: [
          if (tool == PlanTool.symbol)
            for (final kind in SymbolKind.values) PlanCommandIds.symbolOf(kind),
        ],
        // The button of a menu isn't marked as in use by the toolbar.
        iconBuilder: tool == PlanTool.symbol
            ? (context, _) => Icon(
                icon,
                color: target()?.tool == tool ? Theme.of(context).colorScheme.primary : null,
              )
            : null,
      ),
    for (final kind in SymbolKind.values)
      command(
        PlanCommandIds.symbolOf(kind),
        // In the More menu of a phone they are among other commands.
        symbolToPlace(kind),
        Icons.category_outlined,
        (plan) => plan.setSymbol(kind),
        checked: (plan) => plan.tool == PlanTool.symbol && plan.symbolKind == kind,
      ),
    command(
      PlanCommandIds.details,
      'Details',
      Icons.tune_rounded,
      (plan) => plan.showsDetails = !plan.showsDetails,
      checked: (plan) => plan.showsDetails,
    ),
    command(
      PlanCommandIds.snapping,
      'Snap to walls and grid',
      Icons.grid_4x4_rounded,
      (plan) => plan.snapping = !plan.snapping,
      checked: (plan) => plan.snapping,
    ),
    command(
      PlanCommandIds.selectSeveral,
      'Select several',
      Icons.library_add_check_outlined,
      (plan) => plan.adds = !plan.adds,
      checked: (plan) => plan.adds,
    ),
    command(
      PlanCommandIds.selectAll,
      'Select all items',
      Icons.select_all_rounded,
      (plan) => plan.selectAll(),
      key: LogicalKeyboardKey.keyA,
      hasControl: true,
    ),
    // Enter on the drawing. It is no shortcut here: it belongs to the button
    // that has the focus.
    command(
      PlanCommandIds.editText,
      'Edit name, label or length',
      Icons.edit_outlined,
      (plan) => plan.editSelection(),
      when: (plan) => plan.selectedItem is PlanRoom || plan.selectedItem is PlanSymbol || plan.selectedItem is PlanWall,
    ),
    command(
      PlanCommandIds.openLink,
      'Open link',
      Icons.open_in_new_rounded,
      (plan) => plan.openLink(),
      when: (plan) => plan.selectedPin != null,
    ),
    if (module.pickPage != null)
      command(
        PlanCommandIds.changePage,
        'Change page',
        Icons.find_in_page_outlined,
        (plan) => plan.changePage(),
        when: (plan) => plan.selectedPin != null && plan.canChoosePage,
      ),
    command(
      PlanCommandIds.duplicate,
      'Duplicate items',
      Icons.copy_all_rounded,
      (plan) => plan.duplicate(),
      when: hasItems,
      key: LogicalKeyboardKey.keyD,
      hasControl: true,
      repeats: false,
    ),
    command(
      PlanCommandIds.rotateLeft,
      'Turn left 90°',
      Icons.rotate_90_degrees_ccw_rounded,
      (plan) => plan.rotate(90),
      when: turns,
    ),
    command(
      PlanCommandIds.rotateRight,
      'Turn right 90°',
      Icons.rotate_90_degrees_cw_rounded,
      (plan) => plan.rotate(-90),
      when: turns,
    ),
    command(
      PlanCommandIds.mirrorAcross,
      'Mirror left to right',
      Icons.swap_horiz_rounded,
      (plan) => plan.mirror(PlanFlip.leftToRight),
      when: turns,
    ),
    command(
      PlanCommandIds.mirrorDown,
      'Mirror top to bottom',
      Icons.swap_vert_rounded,
      (plan) => plan.mirror(PlanFlip.topToBottom),
      when: turns,
    ),
    command(
      PlanCommandIds.flipHinge,
      'Hinge on the other side',
      Icons.compare_arrows_rounded,
      (plan) => plan.flipHinge(),
      when: (plan) => plan.selectedDoor != null,
    ),
    command(
      PlanCommandIds.flipSwing,
      'Open to the other side',
      Icons.flip_rounded,
      (plan) => plan.flipSwing(),
      when: (plan) => plan.selectedDoor != null,
    ),
    command(
      PlanCommandIds.assignRoom,
      'Put name on a room',
      Icons.new_label_outlined,
      (plan) => plan.assignRoom(plan.lostRoom!.id),
      when: (plan) => plan.lostRoom != null,
    ),
    command(
      PlanCommandIds.delete,
      'Delete items',
      Icons.delete_outline_rounded,
      (plan) => plan.deleteSelection(),
      when: (plan) => !plan.selection.isEmpty,
      key: LogicalKeyboardKey.delete,
      repeats: false,
      more: const [SingleActivator(LogicalKeyboardKey.backspace, includeRepeats: false)],
    ),
    command(PlanCommandIds.zoomOut, 'Zoom out on the plan', Icons.remove_rounded, (plan) => plan.zoomOut()),
    command(PlanCommandIds.zoomIn, 'Zoom in on the plan', Icons.add_rounded, (plan) => plan.zoomIn()),
    command(PlanCommandIds.fit, 'Show the whole plan', Icons.fit_screen_rounded, (plan) => plan.fit()),
    command(
      PlanCommandIds.layers,
      'Layers',
      Icons.layers_outlined,
      (_) {},
      menu: [
        for (final layer in PlanLayer.values) ...[PlanCommandIds.showLayer(layer), PlanCommandIds.lockLayer(layer)],
      ],
    ),
    for (final layer in PlanLayer.values) ...[
      command(
        PlanCommandIds.showLayer(layer),
        'Show ${layer.name}',
        Icons.visibility_outlined,
        (plan) => plan.setLayer(layer, visible: !plan.data.layer(layer).visible),
        checked: (plan) => plan.data.layer(layer).visible,
      ),
      command(
        PlanCommandIds.lockLayer(layer),
        'Lock ${layer.name}',
        Icons.lock_outline_rounded,
        (plan) => plan.setLayer(layer, locked: !plan.data.layer(layer).locked),
        checked: (plan) => plan.data.layer(layer).locked,
      ),
    ],
    command(
      PlanCommandIds.units,
      'Units and scale',
      Icons.square_foot_rounded,
      (_) {},
      menu: [
        for (final units in PlanUnits.values) PlanCommandIds.unitsOf(units),
        PlanCommandIds.feetInches,
        for (var count = 0; count <= PlanLimits.decimals; count++) PlanCommandIds.decimals(count),
        PlanCommandIds.acceptScale,
        PlanCommandIds.setScale,
      ],
    ),
    for (final units in PlanUnits.values)
      command(
        PlanCommandIds.unitsOf(units),
        units == PlanUnits.metric ? 'Metric' : 'Imperial',
        Icons.square_foot_rounded,
        (plan) => plan.setUnits(units),
        checked: (plan) => plan.data.units == units,
      ),
    command(
      PlanCommandIds.feetInches,
      'Feet and inches',
      Icons.square_foot_rounded,
      (plan) => plan.setDisplay(feetInches: !plan.data.labels.feetInches),
      when: (plan) => plan.data.units == PlanUnits.imperial,
      checked: (plan) => plan.data.labels.feetInches,
    ),
    for (var count = 0; count <= PlanLimits.decimals; count++)
      command(
        PlanCommandIds.decimals(count),
        '$count ${count == 1 ? 'decimal' : 'decimals'}',
        Icons.square_foot_rounded,
        (plan) => plan.setDisplay(decimals: count),
        checked: (plan) => plan.data.labels.decimals == count,
      ),
    command(
      PlanCommandIds.acceptScale,
      'Use 1 unit = 1 m or ft',
      Icons.square_foot_rounded,
      (plan) => plan.acceptScale(),
      when: (plan) => !plan.data.scaled,
    ),
    command(
      PlanCommandIds.setScale,
      'Set scale from a known length',
      Icons.square_foot_rounded,
      (plan) => plan.askScale(),
    ),
    command(
      PlanCommandIds.image,
      'Tracing image',
      Icons.image_outlined,
      (_) {},
      menu: [
        PlanCommandIds.addImage,
        PlanCommandIds.tool(PlanTool.moveImage),
        PlanCommandIds.scaleImage,
        PlanCommandIds.showImage,
        PlanCommandIds.lockImage,
        PlanCommandIds.replaceImage,
        PlanCommandIds.removeImage,
      ],
    ),
    command(
      PlanCommandIds.addImage,
      'Add image',
      Icons.add_photo_alternate_outlined,
      (plan) => plan.addImage(),
      when: (plan) => plan.canAddImage && !plan.data.hasImage,
    ),
    command(
      PlanCommandIds.scaleImage,
      'Scale image',
      Icons.straighten_rounded,
      (plan) => plan.askScale(ofImage: true),
      when: takesImage,
    ),
    command(
      PlanCommandIds.showImage,
      'Show image',
      Icons.visibility_outlined,
      (plan) => plan.toggleImageShown(),
      when: takesImage,
      checked: (plan) => plan.data.image?.isVisible ?? false,
    ),
    command(
      PlanCommandIds.lockImage,
      'Lock image',
      Icons.lock_outline_rounded,
      (plan) => plan.toggleImageLocked(),
      when: takesImage,
      checked: (plan) => plan.data.image?.isLocked ?? false,
    ),
    command(
      PlanCommandIds.replaceImage,
      'Replace image',
      Icons.image_search_rounded,
      (plan) => plan.replaceImage(),
      when: (plan) => plan.canAddImage,
    ),
    command(
      PlanCommandIds.removeImage,
      'Remove image',
      Icons.hide_image_outlined,
      (plan) => plan.data.hasImage ? plan.removeImage() : plan.sayNoImage(),
      when: takesImage,
    ),
  ];
}

/// Adds an empty Plan box in the middle of the view, or else below the
/// selected box or the page's content, and selects it.
void insertPlanBox(CanvasController canvas, Offset? center, BoxCodec<PlanData> codec) {
  if (canvas.readOnly) return;
  const size = newPlanBoxSize, gap = 16.0;
  var x = 40.0, y = 40.0;
  if (center != null) {
    x = center.dx - size.width / 2;
    y = center.dy - size.height / 2;
  } else {
    final selected = canvas.selectedId == null ? null : canvas.page.node(canvas.selectedId!)?.bounds;
    final all = canvas.page.nodes.map((node) => node.bounds).nonNulls.toList();
    final beside = selected ?? (all.isEmpty ? null : all.reduce((a, b) => a.union(b)));
    if (beside != null) {
      x = beside.x;
      y = beside.bottom + gap;
    }
  }
  final box = createBox(codec, Bounds(x, y, size.width, size.height), device: canvas.deviceName);
  canvas.insertBox(box, autofocus: true);
}
