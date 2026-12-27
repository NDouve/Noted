// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../model/visual_codec.dart';
import 'box_place.dart';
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
      // It offers its sources on the page. A phone shows all of it, or its button
      // for the setup would be off the screen.
      invoke: () => insertInFreePlace(host, const VisualCodec(), newVisualBoxSize, leastWidth: 240),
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