// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../model/slicer_codec.dart';
import 'slicer_module.dart';

/// The ids of the module's commands.
abstract final class SlicerCommandIds {
  /// Adds a Slicer box.
  static const String insert = 'noted.slicer.insert';

  /// Unpicks everything in the Slicer that is worked in.
  static const String clear = 'noted.slicer.clear';
}

/// The Slicer box the commands act on: the one that is worked in.
abstract interface class SlicerTarget {
  /// The page it is on.
  CanvasController? get canvas;

  bool get canClear;

  void clear();
}

/// Which Slicer box is active, if any. It notifies when that, or what it can
/// do, may have changed.
final class ActiveSlicer extends ChangeNotifier {
  SlicerTarget? _target;

  SlicerTarget? get target => _target;

  void enter(SlicerTarget target) {
    _target = target;
    notifyListeners();
  }

  /// [target] is no longer active; nothing if another box is.
  void leave(SlicerTarget target) {
    if (!identical(_target, target)) return;
    _target = null;
    notifyListeners();
  }

  void changed(SlicerTarget target) {
    if (identical(_target, target)) notifyListeners();
  }
}

List<Command> slicerCommands(SlicerModule module, CommandHost host) {
  final canvas = host.controller;
  final active = module.active;
  SlicerTarget? target() {
    final target = active.target;
    return !canvas.readOnly && identical(target?.canvas, canvas)
        ? target
        : null;
  }

  return [
    Command(
      id: SlicerCommandIds.insert,
      label: 'Slicer',
      icon: Icons.filter_alt_outlined,
      text: () => 'Slicer',
      enabled: () => !canvas.readOnly,
      listenable: canvas,
      invoke: () => insertSlicerBox(canvas, host.viewCentre),
    ),
    Command(
      id: SlicerCommandIds.clear,
      label: 'Clear slicer',
      icon: Icons.filter_alt_off_rounded,
      whileEditing: true,
      enabled: () => target()?.canClear ?? false,
      listenable: Listenable.merge([canvas, active]),
      invoke: () => target()?.clear(),
    ),
  ];
}

/// Adds an empty Slicer box in the middle of the view, or else below the
/// selected box or the page's content, and selects it.
void insertSlicerBox(CanvasController c, Offset? centre) {
  if (c.readOnly) return;
  const size = newSlicerBoxSize;
  var x = 40.0, y = 40.0;
  if (centre != null) {
    x = centre.dx - size.width / 2;
    y = centre.dy - size.height / 2;
  } else {
    final selected = c.selectedId == null
        ? null
        : c.page.node(c.selectedId!)?.bounds;
    final all = c.page.nodes.map((node) => node.bounds).nonNulls.toList();
    final beside =
        selected ?? (all.isEmpty ? null : all.reduce((a, b) => a.union(b)));
    if (beside != null) {
      x = beside.x;
      y = beside.bottom + 16;
    }
  }
  final box = createBox(
    const SlicerCodec(),
    Bounds(x, y, size.width, size.height),
    device: c.deviceName,
  );
  c.insertBox(box, autofocus: true);
}
