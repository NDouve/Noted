// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_codec.dart';
import 'flow_module.dart';

/// The flow module's command ids.
abstract final class FlowCommands {
  /// Adds a flow box.
  static const String insert = 'noted.flow.insert';

  /// Opens the status menu for the selected items of the focused flow box.
  static const String setStatus = 'noted.flow.setStatus';

  /// Places the items of the focused Manual Flowchart by the layered layout,
  /// leaving pinned items where they are (one undo step).
  static const String autoArrange = 'noted.flow.autoArrange';

  /// Makes the focused flow box a development tracker (one undo step). Only a
  /// box without the tracker mark offers it.
  static const String makeTracker = 'noted.flow.makeTracker';
}

/// The size of a new flow box.
const Size newFlowBoxSize = Size(760, 320);

/// The flow module's commands (Box API 0.4).
List<Command> flowCommands(FlowModule module, CommandHost host) => [
  Command(
    id: FlowCommands.insert,
    label: 'Flow box',
    icon: Icons.timeline_rounded,
    text: () => 'Flow box',
    enabled: () => !host.controller.readOnly,
    listenable: host.controller,
    invoke: () => insertFlowBox(host.controller, host.viewCentre),
  ),
  Command(
    id: FlowCommands.setStatus,
    label: 'Set status',
    icon: Icons.flag_rounded,
    whileEditing: true,
    enabled: () => !host.controller.readOnly && (module.focused.value?.hasSelection ?? false),
    listenable: Listenable.merge([host.controller, module.focused]),
    invoke: () => module.focused.value?.showStatusMenu(),
  ),
  Command(
    id: FlowCommands.autoArrange,
    label: 'Auto-arrange',
    icon: Icons.auto_fix_high_outlined,
    enabled: () => !host.controller.readOnly && module.focused.value != null && module.focused.value!.autoArrangeBlocked == null,
    listenable: Listenable.merge([host.controller, module.focused]),
    invoke: () => module.focused.value?.autoArrange(),
  ),
  Command(
    id: FlowCommands.makeTracker,
    label: 'Make tracker',
    icon: Icons.checklist_rounded,
    enabled: () => !host.controller.readOnly && module.focused.value != null && module.focused.value!.makeTrackerBlocked == null,
    listenable: Listenable.merge([host.controller, module.focused]),
    invoke: () => module.focused.value?.makeTracker(),
  ),
];

/// Adds an empty flow box in the middle of the view, or else below the
/// selected box or the page's content, and selects it.
void insertFlowBox(CanvasController c, Offset? centre) {
  if (c.readOnly) return;
  const codec = FlowCodec();
  const size = newFlowBoxSize;
  Bounds at;
  if (centre != null) {
    at = Bounds(centre.dx - size.width / 2, centre.dy - size.height / 2, size.width, size.height);
  } else {
    const gap = 16.0;
    const margin = 40.0;
    Bounds? sel;
    for (final n in c.page.nodes) {
      if (n.id == c.selectedId) sel = n.bounds;
    }
    var x = margin, y = margin;
    if (sel != null) {
      x = sel.x;
      y = sel.bottom + gap;
    } else {
      final all = c.page.nodes.map((n) => n.bounds).nonNulls.toList();
      if (all.isNotEmpty) {
        final u = all.reduce((a, b) => a.union(b));
        x = u.x;
        y = u.bottom + gap;
      }
    }
    at = Bounds(x, y, size.width, size.height);
  }
  final box = createBox(codec, at, device: c.deviceName);
  c.insertBox(box, autofocus: true);
}
