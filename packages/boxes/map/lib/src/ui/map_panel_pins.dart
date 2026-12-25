// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../map_model.dart';
import 'map_active.dart';
import 'map_controls.dart';
import 'map_name_field.dart';
import 'map_words.dart';

const Key mapPinDetailsKey = ValueKey('map-pin-details');
const Key mapPinNameKey = ValueKey('map-pin-name');
const Key mapLinkPinKey = ValueKey('map-pin-link');
const Key mapOpenPinKey = ValueKey('map-pin-open');
const Key mapUnlinkPinKey = ValueKey('map-pin-unlink');
const Key mapDeletePinKey = ValueKey('map-pin-delete');

/// The selected pin: its name, where it is and what can be done with it. Of its
/// link only whether it has one shows, never the page it names (0253).
class MapPinDetails extends StatefulWidget {
  const MapPinDetails({super.key, required this.map, required this.pin});

  final ActiveMap map;
  final MapPin pin;

  @override
  State<MapPinDetails> createState() => _MapPinDetailsState();
}

class _MapPinDetailsState extends State<MapPinDetails> {
  // Asked once, so a field made again doesn't take the keyboard.
  late final bool _takesFocus = widget.map.takeNameRequest();

  @override
  Widget build(BuildContext context) {
    final map = widget.map, pin = widget.pin;
    final metrics = NotedMetrics.of(context), text = NotedTypography.of(context);
    final muted = text.small.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final (place, count) = map.atPlace;
    final gap = SizedBox(height: metrics.space2);
    return ListView(
      key: mapPinDetailsKey,
      padding: EdgeInsets.all(metrics.space2),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: MapTextButton(label: 'All features', icon: Icons.arrow_back_rounded, onPressed: map.clearSelection),
        ),
        gap,
        if (map.isReadOnly)
          SelectableText(mapPinName(pin), style: text.bodyStrong)
        else
          MapNameField(key: mapPinNameKey, map: map, item: pin.id, label: 'Name', takesFocus: _takesFocus),
        gap,
        Text('Latitude, longitude', style: muted),
        SelectableText(mapDegrees(pin.longitude, pin.latitude), style: text.body),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (count > 1) ...[
              MapIconButton(
                label: 'Previous feature here',
                icon: Icons.chevron_left_rounded,
                onPressed: () => map.cycle(back: true),
              ),
              Text('$place of $count here', style: text.small),
              MapIconButton(label: 'Next feature here', icon: Icons.chevron_right_rounded, onPressed: map.cycle),
            ],
            MapTextButton(label: 'Zoom to it', icon: Icons.filter_center_focus_rounded, onPressed: map.zoomToSelection),
          ],
        ),
        const Divider(),
        Wrap(
          children: [
            if (map.canLink)
              MapTextButton(
                key: mapLinkPinKey,
                label: 'Link to a page',
                icon: Icons.add_link_rounded,
                onPressed: map.linkPin,
              ),
            if (pin.href != null)
              MapTextButton(
                key: mapOpenPinKey,
                label: 'Open page',
                icon: Icons.open_in_new_rounded,
                onPressed: map.openPinLink,
              ),
            if (pin.href != null && !map.isReadOnly)
              MapTextButton(
                key: mapUnlinkPinKey,
                label: 'Remove link',
                icon: Icons.link_off_rounded,
                onPressed: map.unlinkPin,
              ),
            if (!map.isReadOnly)
              MapTextButton(
                key: mapDeletePinKey,
                label: 'Delete pin',
                icon: Icons.delete_outline_rounded,
                onPressed: map.deleteSelectedPin,
              ),
          ],
        ),
      ],
    );
  }
}
