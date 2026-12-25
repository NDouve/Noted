// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../model/visual_codec.dart';
import 'visual_module.dart';

/// The ids of the module's commands.
abstract final class VisualCommandIds {
  /// Adds a Visual box.
  static const String insert = 'noted.visual.insert';

  /// Opens and closes the setup of the selected Visual box.
  static const String setup = 'noted.visual.setup';
}

List<Command> visualCommands(VisualModule module, CommandHost host) {
  final canvas = host.controller;
  // The box in Focus view is the selected one.
  String? target() => module.canSetUp(canvas, canvas.selectedId) ? canvas.selectedId : null;
  return [
    Command(
      id: VisualCommandIds.insert,
      label: 'Chart',
      icon: Icons.insert_chart_outlined_rounded,
      text: () => 'Chart',
      enabled: () => !canvas.readOnly,
      listenable: canvas,
      invoke: () => insertVisualBox(canvas, host.viewCentre),
    ),
    Command(
      id: VisualCommandIds.setup,
      label: 'Set up chart',
      icon: Icons.tune_rounded,
      whileEditing: true,
      enabled: () => target() != null,
      checked: () => module.setupIsOpen.value && target() != null && canvas.focusViewId == target(),
      listenable: Listenable.merge([canvas, module.setupIsOpen]),
      invoke: () {
        if (target() case final id?) module.showSetup(canvas, id);
      },
    ),
  ];
}

/// Adds an empty Visual box in the middle of the view, or else below the
/// selected box or the page's content, and selects it. It offers its sources on
/// the page.
void insertVisualBox(CanvasController canvas, Offset? centre) {
  if (canvas.readOnly) return;
  const size = newVisualBoxSize;
  var x = 40.0, y = 40.0;
  if (centre != null) {
    x = centre.dx - size.width / 2;
    y = centre.dy - size.height / 2;
  } else {
    final selected = canvas.selectedId == null ? null : canvas.page.node(canvas.selectedId!)?.bounds;
    final all = canvas.page.nodes.map((node) => node.bounds).nonNulls.toList();
    final beside = selected ?? (all.isEmpty ? null : all.reduce((a, b) => a.union(b)));
    if (beside != null) {
      x = beside.x;
      y = beside.bottom + 16;
    }
  }
  final box = createBox(const VisualCodec(), Bounds(x, y, size.width, size.height), device: canvas.deviceName);
  canvas.insertBox(box, autofocus: true);
}
