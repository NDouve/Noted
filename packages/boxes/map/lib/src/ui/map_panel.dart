// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'map_active.dart';
import 'map_controls.dart';
import 'map_panel_features.dart';
import 'map_panel_layers.dart';
import 'map_panel_map.dart';

const Key mapPanelKey = ValueKey('map-panel');

/// The panel beside or under the map: its layers, its features and its own
/// settings. It follows the map and the reading of its layers, not the view.
class MapPanel extends StatefulWidget {
  const MapPanel({super.key, required this.map, required this.isBelow, required this.onLeave});

  final ActiveMap map;
  final bool isBelow;

  /// Gives the keyboard back to the drawing.
  final VoidCallback onLeave;

  /// How often a panel was built, for the tests that count work.
  @visibleForTesting
  static int builds = 0;

  @override
  State<MapPanel> createState() => _MapPanelState();
}

class _MapPanelState extends State<MapPanel> {
  late Listenable _changes = Listenable.merge([widget.map, widget.map.loader]);

  @override
  void didUpdateWidget(MapPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.map, widget.map)) _changes = Listenable.merge([widget.map, widget.map.loader]);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.delete || key == LogicalKeyboardKey.backspace) {
      final at = FocusManager.instance.primaryFocus?.context;
      if (at?.widget is EditableText || at?.findAncestorWidgetOfExactType<EditableText>() != null) {
        return KeyEventResult.ignored;
      }
      if (event is KeyDownEvent) widget.map.deleteSelectedPin();
      // Without a pin too: the canvas would delete the box.
      return KeyEventResult.handled;
    }
    if (key != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
    if (event is KeyDownEvent) widget.onLeave();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.surface,
          border: widget.isBelow
              ? Border(top: BorderSide(color: colors.outlineVariant))
              : Border(left: BorderSide(color: colors.outlineVariant)),
        ),
        child: Material(
          key: mapPanelKey,
          type: MaterialType.transparency,
          child: ListenableBuilder(listenable: _changes, builder: (context, _) => _content(context)),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    MapPanel.builds++;
    final map = widget.map, metrics = NotedMetrics.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.all(metrics.space1),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Wrap(
                  spacing: metrics.space1,
                  children: [
                    for (final (tab, label) in const [
                      (MapPanelTab.layers, 'Layers'),
                      (MapPanelTab.features, 'Features'),
                      (MapPanelTab.map, 'Map'),
                    ])
                      MapTextButton(label: label, isSelected: map.tab == tab, onPressed: () => map.showTab(tab)),
                  ],
                ),
              ),
              MapIconButton(label: 'Close the panel', icon: Icons.close_rounded, onPressed: map.togglePanel),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: switch (map.tab) {
            MapPanelTab.layers => MapLayersTab(map: map),
            MapPanelTab.features => MapFeaturesTab(map: map),
            MapPanelTab.map => MapSettingsTab(map: map),
          },
        ),
      ],
    );
  }
}
