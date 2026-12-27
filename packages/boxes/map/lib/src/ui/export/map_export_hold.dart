// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The layers an export reads and holds: a picture is painted at once, and a
/// file is written from what is in memory.
library;

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../../map_model.dart';
import '../map_box_view.dart';
import '../map_files_store.dart';
import '../map_loader.dart';
import '../map_module.dart';

/// What one export holds until [MapExports.release].
final class MapExportHold {
  MapExportHold._(this.data, this._loader, this._isStopped, this.scene, this.unread);

  final MapData data;
  final MapLayerLoader _loader;
  final bool Function() _isStopped;

  /// Whether the box went from the screen: nobody waits for the file.
  bool get isStopped => _isStopped();

  /// The visible layers that were read, in the order they are drawn.
  final List<MapSceneLayer> scene;

  /// The visible layers that weren't: missing, damaged or too large.
  final List<MapLayer> unread;

  /// What the picture left out, told by whoever paints it.
  bool isLabelLeftOut = false;
  bool isLegendLeftOut = false;
}

/// The exports of maps that are under way.
final class MapExports {
  final List<MapExportHold> _holds = [];

  /// How many there are.
  @visibleForTesting
  int get length => _holds.length;

  /// The hold of the export of [data], which the host draws from the same
  /// object it gave the export.
  MapExportHold? of(MapData data) {
    for (final hold in _holds.reversed) {
      if (identical(hold.data, data)) return hold;
    }
    return null;
  }

  /// Reads the visible layers of [data], through the loader and the budget the
  /// view uses; what a view of the box already holds is taken from it. Null when
  /// the box went from the screen meanwhile: the export stops.
  Future<MapExportHold?> hold(
    MapModule module,
    MapData data,
    AttachmentStore? store,
  ) async {
    // The views that show this map now. When the last of them goes, so does
    // what asked for the export: a page was left, or the box deleted.
    final views = [
      for (final view in module.live)
        if (identical(view.boxData, data)) view,
    ];
    bool isStopped() => views.isNotEmpty && !views.any((view) => view.mounted);

    final visible = [
      for (final layer in data.shownLayers)
        if (layer.isVisible) layer,
    ];
    final ready = <String, MapPreparedLayer>{};
    for (final layer in visible) {
      for (final MapBoxViewState view in module.live) {
        if (view.readyLayer(layer) case final prepared?) {
          ready[layer.id] = prepared;
          break;
        }
      }
    }
    final rest = [
      for (final layer in visible)
        if (!ready.containsKey(layer.id)) layer,
    ];

    final loader = MapLayerLoader(budget: module.budget, runner: module.runner);
    final done = Completer<void>();
    bool isPending() => rest.any(
      (layer) => switch (loader.stateOf(layer.id)) {
        MapLayerWaiting() || MapLayerReading() => true,
        _ => false,
      },
    );
    void check() {
      if (!done.isCompleted && (isStopped() || !isPending())) done.complete();
    }

    loader
      ..addListener(check)
      ..show(rest, PageMapFiles.of(store));
    check();
    await done.future;
    if (isStopped()) {
      loader.dispose();
      return null;
    }
    for (final layer in rest) {
      if (loader.stateOf(layer.id) case MapLayerReady(layer: final prepared)) {
        ready[layer.id] = prepared;
      }
    }
    final hold = MapExportHold._(
      data,
      loader,
      isStopped,
      [
        for (final (place, layer) in data.shownLayers.indexed)
          if (layer.isVisible && ready[layer.id] != null)
            MapSceneLayer.of(layer, place, ready[layer.id]!),
      ],
      [
        for (final layer in visible)
          if (ready[layer.id] == null) layer,
      ],
    );
    _holds.add(hold);
    return hold;
  }

  void release(MapExportHold hold) {
    _holds.remove(hold);
    hold._loader.dispose();
  }
}
