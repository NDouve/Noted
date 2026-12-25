// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../map_model.dart';
import 'map_active.dart';
import 'map_keys.dart';
import 'map_module.dart';

/// The ids of the module's commands.
abstract final class MapCommandIds {
  static const String _prefix = 'noted.map';

  /// Adds a Map box.
  static const String insert = '$_prefix.insert';

  static String tool(MapTool tool) => '$_prefix.${tool.name}';

  static const String addLayer = '$_prefix.addLayer';
  static const String panel = '$_prefix.panel';
  static const String layers = '$_prefix.layers';
  static const String features = '$_prefix.features';
  static const String imagery = '$_prefix.imagery';
  static const String zoomOut = '$_prefix.zoomOut';
  static const String zoomIn = '$_prefix.zoomIn';
  static const String fit = '$_prefix.fit';
  static const String zoomToSelection = '$_prefix.zoomToSelection';
  static const String showOnPage = '$_prefix.showOnPage';
  static const String fitOnPage = '$_prefix.fitOnPage';

  /// The menu of the units, and what is in it.
  static const String units = '$_prefix.units';
  static String unitsOf(MapUnits units) => '$_prefix.units.${units.name}';

  /// Every command of the shared toolbar while a map is edited, in groups.
  static final List<List<String>> toolbar = [
    [tool(MapTool.select), tool(MapTool.pin), tool(MapTool.distance), tool(MapTool.area)],
    [addLayer, layers, features, imagery],
    [zoomOut, zoomIn, fit, zoomToSelection],
    [showOnPage, fitOnPage, units, panel],
  ];
}

const Map<MapTool, (String, IconData)> _tools = {
  MapTool.select: ('Select features', Icons.highlight_alt_rounded),
  MapTool.pin: ('Drop a pin', Icons.location_on_outlined),
  MapTool.distance: ('Measure distance', Icons.straighten_rounded),
  MapTool.area: ('Measure area', Icons.square_foot_rounded),
};

/// The module's commands (Box API 0.4). Each does what the map in Focus view
/// has a method for, as its keys and its panel do. Those keys are taken on the
/// drawing (`map_keys.dart`); a shortcut here is for the tooltip. One that
/// `edits` is off for a map that is read-only.
List<Command> mapCommands(MapModule module, CommandHost host) {
  final canvas = host.controller, active = module.active;
  ActiveMap? target() {
    final map = active.map;
    return identical(map?.canvas, canvas) ? map : null;
  }

  final listenable = Listenable.merge([canvas, active]);
  Command command(
    String id,
    String label,
    IconData icon,
    void Function(ActiveMap map) run, {
    bool Function(ActiveMap map)? when,
    bool Function(ActiveMap map)? checked,
    LogicalKeyboardKey? key,
    List<String> menu = const [],
    bool edits = false,
  }) => Command(
    id: id,
    label: label,
    icon: icon,
    shortcut: key == null ? null : SingleActivator(key),
    menu: menu,
    enabled: () => switch (target()) {
      null => false,
      final map => !(edits && map.isReadOnly) && (when?.call(map) ?? true),
    },
    checked: checked == null
        ? null
        : () => switch (target()) {
            null => false,
            final map => checked(map),
          },
    listenable: listenable,
    invoke: () {
      if (target() case final map?) run(map);
    },
  );

  final toolKeys = {for (final MapEntry(:key, :value) in mapToolKeys.entries) value: key};
  return [
    Command(
      id: MapCommandIds.insert,
      label: 'Map',
      icon: Icons.map_outlined,
      text: () => 'Map',
      enabled: () => !canvas.readOnly,
      listenable: canvas,
      invoke: () => insertMapBox(canvas, host.viewCentre),
    ),
    for (final MapEntry(key: tool, value: (label, icon)) in _tools.entries)
      command(
        MapCommandIds.tool(tool),
        label,
        icon,
        (map) => map.setTool(tool),
        checked: (map) => map.tool == tool,
        key: toolKeys[tool],
        edits: tool == MapTool.pin,
      ),
    if (module.pickFiles != null)
      command(
        MapCommandIds.addLayer,
        'Add layer',
        Icons.note_add_outlined,
        (map) => map.import(),
        edits: true,
      ),
    command(
      MapCommandIds.panel,
      'Panel',
      Icons.view_sidebar_outlined,
      (map) => map.togglePanel(),
      checked: (map) => map.panel.isOpen,
    ),
    command(MapCommandIds.layers, 'Layers', Icons.layers_rounded, (map) => map.showTab(MapPanelTab.layers)),
    command(MapCommandIds.features, 'Find a feature', Icons.manage_search_rounded, (map) {
      map.clearSelection();
      map.showTab(MapPanelTab.features);
    }),
    if (module.imagery != null)
      command(
        MapCommandIds.imagery,
        'Imagery',
        Icons.satellite_alt_rounded,
        (map) => map.toggleImagery(),
        when: (map) => map.unavailable == null || map.data.isImageryOn,
        checked: (map) => map.data.isImageryOn,
        edits: true,
      ),
    command(MapCommandIds.zoomOut, 'Zoom out the map', Icons.zoom_out_rounded, (map) => map.view.zoomStep(-1)),
    command(MapCommandIds.zoomIn, 'Zoom in the map', Icons.zoom_in_rounded, (map) => map.view.zoomStep(1)),
    command(MapCommandIds.fit, 'Fit all on the map', Icons.fit_screen_rounded, (map) => map.view.fitAll()),
    command(
      MapCommandIds.zoomToSelection,
      'Zoom to the selected feature',
      Icons.filter_center_focus_rounded,
      (map) => map.zoomToSelection(),
      when: (map) => map.selected != null || map.selectedPin != null,
    ),
    command(
      MapCommandIds.showOnPage,
      'Show this area on the page',
      Icons.crop_free_rounded,
      (map) => map.showOnPage(),
      edits: true,
    ),
    command(
      MapCommandIds.fitOnPage,
      'Fit everything on the page',
      Icons.settings_overscan_rounded,
      (map) => map.fitOnPage(),
      when: (map) => map.data.view != null,
      edits: true,
    ),
    command(
      MapCommandIds.units,
      'Units',
      Icons.numbers_rounded,
      (map) {},
      menu: [for (final units in MapUnits.values) MapCommandIds.unitsOf(units)],
      edits: true,
    ),
    for (final units in MapUnits.values)
      command(
        MapCommandIds.unitsOf(units),
        units == MapUnits.metric ? 'Meters and kilometers' : 'Feet and miles',
        Icons.numbers_rounded,
        (map) => map.setUnits(units),
        checked: (map) => map.data.units == units,
        edits: true,
      ),
  ];
}

/// Adds an empty Map box in the middle of the view, or else below the selected
/// box or the page's content, and selects it.
void insertMapBox(CanvasController canvas, Offset? center) {
  if (canvas.readOnly) return;
  const size = newMapBoxSize, gap = 16.0;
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
  final box = createBox(const MapCodec(), Bounds(x, y, size.width, size.height), device: canvas.deviceName);
  canvas.insertBox(box, autofocus: true);
}
