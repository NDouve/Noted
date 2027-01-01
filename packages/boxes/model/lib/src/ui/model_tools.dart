// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../model_model.dart';
import 'model_control.dart';
import 'model_module.dart';
import 'model_navigation.dart';
import 'model_words_ui.dart';

/// The ids of the module's commands.
abstract final class ModelCommandIds {
  static const String _prefix = 'noted.model';

  /// Adds a Model box.
  static const String insert = '$_prefix.insert';

  static const String addFile = '$_prefix.addFile';
  static const String keepView = '$_prefix.keepView';
  static const String fitOnPage = '$_prefix.fitOnPage';
  static const String fit = '$_prefix.fit';
  static const String zoomOut = '$_prefix.zoomOut';
  static const String zoomIn = '$_prefix.zoomIn';
  static const String showAll = '$_prefix.showAll';
  static const String measure = '$_prefix.measure';
  static const String panel = '$_prefix.panel';

  /// The menu of the sides, and what is in it.
  static const String views = '$_prefix.views';
  static String side(String name) => '$_prefix.view.$name';

  /// The menu of the units, and what is in it.
  static const String units = '$_prefix.units';
  static String unitsOf(ModelUnits units) => '$_prefix.units.${units.code}';

  /// Every command of the shared toolbar while a model is in Focus view, in
  /// groups.
  static final List<List<String>> toolbar = [
    [zoomOut, zoomIn, fit, views],
    [keepView, fitOnPage, showAll, measure],
    [addFile, units, panel],
  ];
}

/// The module's commands (Box API 0.4). Each does what the box in Focus view
/// has a method for, as its keys and its panel do.
List<Command> modelCommands(ModelModule module, CommandHost host) {
  final canvas = host.controller, active = module.active;
  ModelControl? target() {
    final control = active.value;
    return identical(control?.canvas, canvas) ? control : null;
  }

  final listenable = Listenable.merge([canvas, active, module.panel]);
  Command command(
    String id,
    String label,
    IconData icon,
    void Function(ModelControl control) run, {
    bool Function(ModelControl control)? when,
    bool Function(ModelControl control)? checked,
    List<String> menu = const [],
  }) => Command(
    id: id,
    label: label,
    icon: icon,
    menu: menu,
    enabled: () => switch (target()) {
      null => false,
      final control => when?.call(control) ?? true,
    },
    checked: checked == null
        ? null
        : () => switch (target()) {
            null => false,
            final control => checked(control),
          },
    listenable: listenable,
    invoke: () {
      if (target() case final control?) run(control);
    },
  );

  return [
    Command(
      id: ModelCommandIds.insert,
      label: ModelText.name,
      icon: Icons.view_in_ar_outlined,
      text: () => ModelText.name,
      enabled: () => !canvas.readOnly,
      listenable: canvas,
      invoke: () => insertModelBox(module, canvas, host.viewCentre),
    ),
    command(
      ModelCommandIds.zoomOut,
      'Zoom out the model',
      Icons.zoom_out_rounded,
      (control) => control.viewport.zoomBy(0.8),
      when: (control) => control.hasModel,
    ),
    command(
      ModelCommandIds.zoomIn,
      'Zoom in the model',
      Icons.zoom_in_rounded,
      (control) => control.viewport.zoomBy(1.25),
      when: (control) => control.hasModel,
    ),
    command(
      ModelCommandIds.fit,
      'Fit the model',
      Icons.fit_screen_rounded,
      (control) => control.viewport.fit(),
      when: (control) => control.hasModel,
    ),
    command(
      ModelCommandIds.views,
      'View from',
      Icons.view_in_ar_outlined,
      (control) {},
      when: (control) => control.hasModel,
      menu: [for (final (name, _, _) in modelSides) ModelCommandIds.side(name)],
    ),
    for (final (name, label, turn) in modelSides)
      command(
        ModelCommandIds.side(name),
        label,
        Icons.view_in_ar_outlined,
        (control) => control.viewport.fit(turn),
        when: (control) => control.hasModel,
      ),
    command(
      ModelCommandIds.keepView,
      'Keep this view',
      Icons.crop_free_rounded,
      (control) => control.keepView(),
      when: (control) => control.canEdit && control.hasModel,
    ),
    command(
      ModelCommandIds.fitOnPage,
      'Fit on the page',
      Icons.settings_overscan_rounded,
      (control) => control.fitOnPage(),
      when: (control) => control.canEdit && control.hasModel && control.data.view != null,
    ),
    command(
      ModelCommandIds.measure,
      'Measure',
      Icons.straighten_rounded,
      (control) => control.measure.toggle(),
      when: (control) => control.canEdit && control.hasModel,
      checked: (control) => control.measure.isOn,
    ),
    command(
      ModelCommandIds.showAll,
      'Show all parts',
      Icons.visibility_outlined,
      (control) => control.showAll(),
      when: (control) => control.canEdit && control.hasModel && control.data.hidden.isNotEmpty,
    ),
    if (module.pickFile != null)
      command(
        ModelCommandIds.addFile,
        'Add file',
        Icons.note_add_outlined,
        (control) => control.addFile(),
        when: (control) => control.canEdit && control.data.file == null && !control.isAdding,
      ),
    command(
      ModelCommandIds.units,
      'Units',
      Icons.numbers_rounded,
      (control) {},
      when: (control) => control.canEdit,
      menu: [for (final units in ModelUnits.values) ModelCommandIds.unitsOf(units)],
    ),
    for (final units in ModelUnits.values)
      command(
        ModelCommandIds.unitsOf(units),
        units == ModelUnits.mm ? 'Millimeters' : 'Inches',
        Icons.numbers_rounded,
        (control) => control.setUnits(units),
        when: (control) => control.canEdit,
        checked: (control) => control.data.units == units,
      ),
    command(
      ModelCommandIds.panel,
      'Panel',
      Icons.view_sidebar_outlined,
      (control) => module.panel.toggle(),
      checked: (control) => module.panel.isOpen,
    ),
  ];
}

/// Adds a Model box in the middle of the view, or else below the selected box or
/// the page's content, selects it and asks for its file.
void insertModelBox(ModelModule module, CanvasController canvas, Offset? center) {
  if (canvas.readOnly || canvas.disallowedTypes.contains(ModelCodec.id)) return;
  const size = newModelBoxSize, gap = 16.0;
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
  // One time for the box and its content, and none without a device (0052).
  final device = canvas.deviceName, at = device == null ? null : DateTime.now().millisecondsSinceEpoch;
  final blank = createBox(module.codec, Bounds(x, y, size.width, size.height), device: device, at: at);
  final units = module.newUnits?.call() ?? ModelUnits.mm;
  final box = commitBox(blank, module.codec, ModelData.empty(units), device: device, at: at);
  if (module.pickFile != null) module.wantsFile.add(box.id);
  canvas.insertBox(box, autofocus: true);
}
