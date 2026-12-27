// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../map_model.dart';
import 'map_active.dart';
import 'map_controls.dart';
import 'map_loader.dart';
import 'map_name_field.dart';
import 'map_words.dart';

/// The names of [mapPalette]'s colors, in its order.
const List<String> mapColorNames = ['Orange', 'Blue', 'Green', 'Purple', 'Red', 'Teal', 'Amber', 'Violet'];

const List<double> _widths = [1, 2, 3, 4, 6, 8, 12];

/// The layers, the one drawn on top first, and the entries that need repair.
class MapLayersTab extends StatelessWidget {
  const MapLayersTab({super.key, required this.map});

  final ActiveMap map;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), data = map.data, small = NotedTypography.of(context).small;
    final layers = data.layers.reversed.toList();
    final problems = data.problems;
    return ListView(
      padding: EdgeInsets.all(metrics.space2),
      children: [
        if (map.canPick && !map.isReadOnly)
          Align(
            alignment: Alignment.centerLeft,
            child: MapTextButton(label: 'Add layer', icon: Icons.add_rounded, onPressed: map.import),
          ),
        if (layers.isEmpty && problems.isEmpty)
          Padding(
            padding: EdgeInsets.all(metrics.space2),
            child: Text(
              map.isReadOnly
                  ? 'No layers.'
                  : map.canPick
                  ?'No layers yet. Add a KML, KMZ or shapefile, or drop one on the map.'
                  : 'No layers yet. Drop a KML, KMZ or shapefile on the map.',
              style: small,
            ),
          ),
        for (final layer in layers) _LayerTile(key: ValueKey('map-layer-${layer.id}'), map: map, layer: layer),
        for (final problem in problems)
          Padding(
            padding: EdgeInsets.symmetric(vertical: metrics.space1),
            child: Row(
              children: [
                Icon(Icons.warning_rounded, size: metrics.icon, color: Theme.of(context).colorScheme.error),
                SizedBox(width: metrics.space2),
                Expanded(child: Text(_problemWords(data, problem), style: small)),
                if (!map.isReadOnly)
                  MapIconButton(
                    label: 'Delete the entry that needs repair',
                    icon: Icons.delete_outline_rounded,
                    onPressed: () => map.deleteEntry(problem.place),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  static String _problemWords(MapData data, MapProblem problem) {
    final item = data.itemsOf(problem.place.list)[problem.place.index];
    final name = item is UnusableMapItem ? mapShown(item.name ?? '') : '';
    final what = problem.place.list == MapList.layers ? 'A layer' : 'A pin';
    return '${name.isEmpty ? what : name} needs repair: this version of Noted can\'t use it.';
  }
}

class _LayerTile extends StatelessWidget {
  const _LayerTile({super.key, required this.map, required this.layer});

  final ActiveMap map;
  final MapLayer layer;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), text = NotedTypography.of(context);
    final colors = Theme.of(context).colorScheme;
    final name = mapLayerName(layer), isOpen = map.openLayer == layer.id;
    final state = layer.isVisible ? map.loader.stateOf(layer.id) : null;
    final words = state == null ? 'Hidden' : mapStateWords(state);
    final isProblem = state != null && state is! MapLayerWaiting && state is! MapLayerReading && words != null;
    final color = Color(layer.color == null ? mapDefaultColor(layer.id) : 0xFF000000 | layer.color!);
    final swatch = mapLayerSwatch(
      layer.id,
      color: layer.color,
      features: state is MapLayerReady ? state.layer.features : null,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            if (map.isReadOnly)
              SizedBox(width: metrics.space2)
            else
              MapIconButton(
                label: layer.isVisible ? 'Hide $name' : 'Show $name',
                icon: layer.isVisible ? Icons.visibility_rounded : Icons.visibility_off_outlined,
                isOn: layer.isVisible,
                onPressed: () => map.setVisible(layer.id, visible: !layer.isVisible),
              ),
            // As in the legend of the map's picture.
            Container(
              key: ValueKey('map-swatch-${layer.id}'),
              width: 12,
              height: 12,
              margin: EdgeInsets.only(right: metrics.space2),
              decoration: BoxDecoration(
                color: Color(swatch.fill),
                border: Border.all(color: Color(swatch.line), width: 2),
                borderRadius: metrics.borderSm,
              ),
            ),
            Expanded(
              child: Semantics(
                button: true,
                expanded: isOpen,
                child: InkWell(
                  borderRadius: metrics.borderMd,
                  onTap: () => map.openSettings(isOpen ? null : layer.id),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: metrics.controlSize),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(name, style: text.body, maxLines: 2, overflow: TextOverflow.ellipsis),
                        Text(
                          words ?? mapCount(layer.summary.features, 'feature', 'features'),
                          style: text.small.copyWith(color: isProblem ? colors.error : colors.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            MapIconButton(
              label: 'Zoom to $name',
              icon: Icons.filter_center_focus_rounded,
              onPressed: () => map.zoomToLayer(layer),
            ),
          ],
        ),
        if (isOpen) _settings(context, color),
      ],
    );
  }

  Widget _settings(BuildContext context, Color color) {
    final metrics = NotedMetrics.of(context), text = NotedTypography.of(context);
    final size = metrics.controlSize, gap = SizedBox(height: metrics.space2);
    final fields = _fieldNames(), label = layer.label;
    final layers = map.data.layers, at = layers.indexWhere((other) => other.id == layer.id);
    final note = text.small.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final files = {for (final ref in layer.files.values) mapShown(shownFileName('${ref['name'] ?? ''}'))};
    final about = [
      for (final line in mapSystemWords(layer)) Text(line, style: note),
      if (layer.system.from == MapSystemSource.user && !map.isReadOnly)
        Align(
          alignment: Alignment.centerLeft,
          child: MapTextButton(label: 'Change coordinate system', onPressed: () => map.changeSystem(layer.id)),
        ),
      Text('From ${files.join(', ')}', style: note),
      for (final code in layer.summary.notes) Text(mapNoteWords(code), style: note),
    ];
    // A shapefile has no style of its own to go back to.
    final own = layer.format == MapLayerFormat.shapefile ? 'Default' : 'File\'s own';
    final padding = EdgeInsets.fromLTRB(metrics.space4, metrics.space1, 0, metrics.space3);
    if (map.isReadOnly) {
      return Padding(
        padding: padding,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: about),
      );
    }
    return Padding(
      padding: padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          MapNameField(map: map, item: layer.id, label: 'Name'),
          gap,
          Text('Color', style: text.small),
          Wrap(
            children: [
              MapTextButton(
                label: own,
                isSelected: layer.color == null,
                onPressed: () => map.setColor(layer.id, null),
              ),
              for (final (i, value) in mapPalette.indexed)
                Semantics(
                  selected: layer.color == (value & 0xFFFFFF) ? true : null,
                  child: IconButton(
                    tooltip: mapColorNames[i],
                    constraints: BoxConstraints.tightFor(width: size, height: size),
                    padding: EdgeInsets.zero,
                    onPressed: () => map.setColor(layer.id, value & 0xFFFFFF),
                    icon: Icon(
                      layer.color == (value & 0xFFFFFF) ? Icons.check_circle_rounded : Icons.circle,
                      color: Color(value),
                    ),
                  ),
                ),
            ],
          ),
          gap,
          _choice<double>(
            context,
            label: 'Line width',
            value: layer.width ?? 0,
            choices: {
              0: own,
              for (final width in {..._widths, ?layer.width}.toList()..sort()) width: _number(width),
            },
            onChanged: (width) => map.setWidth(layer.id, width == 0 ? null : width),
          ),
          gap,
          _choice<String>(
            context,
            label: 'Label by',
            value: label ?? '',
            choices: {
              '': 'No labels',
              for (final field in {...fields, ?label})
                if (field.isNotEmpty && field.length <= MapDataLimits.nameLength) field: mapShown(field),
            },
            onChanged: (field) => map.setLabel(layer.id, field.isEmpty ? null : field),
          ),
          gap,
          ...about,
          gap,
          Wrap(
            spacing: metrics.space1,
            children: [
              MapTextButton(
                label: 'Move up',
                icon: Icons.arrow_upward_rounded,
                onPressed: at >= layers.length - 1 ? null : () => map.moveLayer(layer.id, up: true),
              ),
              MapTextButton(
                label: 'Move down',
                icon: Icons.arrow_downward_rounded,
                onPressed: at <= 0 ? null : () => map.moveLayer(layer.id, up: false),
              ),
              MapTextButton(
                label: 'Remove layer',
                icon: Icons.delete_outline_rounded,
                onPressed: () => map.removeLayer(layer.id),
              ),
            ],
          ),
        ],
      ),
    );
  }

  static String _number(double width) => width == width.roundToDouble() ? '${width.round()}' : '$width';

  // Every field of the file once it is read, else what the import kept.
  List<String> _fieldNames() => [
    for (final field in switch (map.loader.stateOf(layer.id)) {
      MapLayerReady(layer: final prepared) => prepared.features.fields,
      _ => layer.summary.fields,
    })
      field.name,
  ];

  Widget _choice<T>(
    BuildContext context, {
    required String label,
    required T value,
    required Map<T, String> choices,
    required ValueChanged<T> onChanged,
  }) {
    final metrics = NotedMetrics.of(context), text = NotedTypography.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: text.small),
        Semantics(
          label: label,
          child: DropdownButton<T>(
            isExpanded: true,
            itemHeight: null,
            value: choices.containsKey(value) ? value : null,
            style: text.body.copyWith(color: Theme.of(context).colorScheme.onSurface),
            borderRadius: metrics.borderMd,
            items: [
              for (final MapEntry(:key, value: name) in choices.entries)
                DropdownMenuItem(
                  value: key,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(minHeight: metrics.controlSize),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      widthFactor: 1,
                      child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ),
            ],
            onChanged: (chosen) {
              if (chosen != null) onChanged(chosen);
            },
          ),
        ),
      ],
    );
  }
}
