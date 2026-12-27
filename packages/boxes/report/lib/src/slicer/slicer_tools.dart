// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../model/slicer_codec.dart';
import '../visual/box_place.dart';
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
    return !canvas.readOnly && identical(target?.canvas, canvas) ? target : null;
  }

  return [
    Command(
      id: SlicerCommandIds.insert,
      label: 'Chart filter',
      icon: Icons.filter_alt_outlined,
      text: () => 'Chart filter',
      enabled: () => !canvas.readOnly,
      listenable: canvas,
      invoke: () => insertInFreePlace(host, const SlicerCodec(), newSlicerBoxSize),
    ),
    Command(
      id: SlicerCommandIds.clear,
      label: 'Clear chart filter',
      icon: Icons.filter_alt_off_rounded,
      whileEditing: true,
      enabled: () => target()?.canClear ?? false,
      listenable: Listenable.merge([canvas, active]),
      invoke: () => target()?.clear(),
    ),
  ];
}