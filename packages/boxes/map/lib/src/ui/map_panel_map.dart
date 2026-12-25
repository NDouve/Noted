// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../map_model.dart';
import 'imagery_text.dart';
import 'map_active.dart';
import 'map_controls.dart';
import 'map_name_field.dart';

/// The map's own settings: title, units, what the page shows, measuring and
/// imagery.
class MapSettingsTab extends StatelessWidget {
  const MapSettingsTab({super.key, required this.map});

  final ActiveMap map;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), text = NotedTypography.of(context), data = map.data;
    final gap = SizedBox(height: metrics.space3);
    final muted = text.small.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final settings = [
      MapNameField(map: map, label: 'Title'),
      gap,
      Text('Units', style: text.small),
      Wrap(
        spacing: metrics.space1,
        children: [
          for (final (units, label) in const [(MapUnits.metric, 'm and km'), (MapUnits.imperial, 'ft and mi')])
            MapTextButton(label: label, isSelected: data.units == units, onPressed: () => map.setUnits(units)),
        ],
      ),
      gap,
      Text('On the page', style: text.small),
      Wrap(
        children: [
          MapTextButton(label: 'Show this area on the page', onPressed: map.showOnPage),
          MapTextButton(label: 'Fit everything on the page', onPressed: data.view == null ? null : map.fitOnPage),
        ],
      ),
      gap,
    ];
    return ListView(
      padding: EdgeInsets.all(metrics.space2),
      children: [
        if (!map.isReadOnly) ...settings,
        Text('Measure', style: text.small),
        Wrap(
          spacing: metrics.space1,
          children: [
            MapTextButton(
              label: 'Distance',
              icon: Icons.straighten_rounded,
              isSelected: map.tool == MapTool.distance,
              onPressed: () => map.setTool(map.tool == MapTool.distance ? MapTool.select : MapTool.distance),
            ),
            MapTextButton(
              label: 'Area',
              icon: Icons.square_foot_rounded,
              isSelected: map.tool == MapTool.area,
              onPressed: () => map.setTool(map.tool == MapTool.area ? MapTool.select : MapTool.area),
            ),
          ],
        ),
        if (map.permission != null && !map.isReadOnly) ...[gap, ..._imagery(context, muted)],
      ],
    );
  }

  List<Widget> _imagery(BuildContext context, TextStyle muted) {
    final text = NotedTypography.of(context), data = map.data, why = map.unavailable;
    return [
      MergeSemantics(
        child: SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Imagery', style: text.body),
          value: data.isImageryOn,
          // Off is always possible: the map may have it on from another device.
          onChanged: why != null && !data.isImageryOn ? null : (_) => map.toggleImagery(),
        ),
      ),
      Text(why?.message ?? imageryConsentText, style: muted),
    ];
  }
}
