// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../map_model.dart';
import 'map_active.dart';
import 'map_controls.dart';
import 'map_search.dart';
import 'map_words.dart';

const Key mapFilterKey = ValueKey('map-filter');
const Key mapFeatureListKey = ValueKey('map-feature-list');
const Key mapFeatureDetailsKey = ValueKey('map-feature-details');

/// The selected feature, or else the list of features with its filter.
class MapFeaturesTab extends StatelessWidget {
  const MapFeaturesTab({super.key, required this.map});

  final ActiveMap map;

  @override
  Widget build(BuildContext context) {
    final selected = map.selected;
    return selected == null
        ? _FeatureList(map: map)
        : _FeatureDetails(key: ValueKey((selected.id, map.selectedFeature)), map: map, layer: selected);
  }
}

class _FeatureDetails extends StatefulWidget {
  const _FeatureDetails({super.key, required this.map, required this.layer});

  final ActiveMap map;
  final MapSceneLayer layer;

  @override
  State<_FeatureDetails> createState() => _FeatureDetailsState();
}

class _FeatureDetailsState extends State<_FeatureDetails> {
  // A big shape takes a while to measure, so it is done once for the layer as
  // it was read; a file or a system that changes reads it anew.
  (MapPreparedLayer, int, MapUnits)? _measured;

  /// Null while they are worked out.
  List<String>? _measures;

  // What a job answers for another feature, layer or unit is dropped.
  void _measure((MapPreparedLayer, int, MapUnits) of) {
    if (_measured == of) return;
    _measured = of;
    final (layer, feature, units) = of;
    if (mapVerticesOf(layer.features, feature) <= mapMeasuredHere) {
      _measures = mapMeasures(layer, feature, units);
      return;
    }
    _measures = null;
    widget.map.offUi(mapMeasureJob(layer.features, feature, units)).then(
      (lines) => _measuredAs(of, lines),
      onError: (Object e) {
        debugPrint('Noted: measuring a map feature failed: ${e.runtimeType}');
        _measuredAs(of, const ['The size isn\'t available.']);
      },
    );
  }

  void _measuredAs((MapPreparedLayer, int, MapUnits) of, List<String> lines) {
    if (mounted && _measured == of) setState(() => _measures = lines);
  }

  @override
  Widget build(BuildContext context) {
    final map = widget.map, prepared = widget.layer.prepared, feature = map.selectedFeature;
    final features = prepared.features, metrics = NotedMetrics.of(context), text = NotedTypography.of(context);
    final layer = map.data[widget.layer.id];
    _measure((prepared, feature, map.data.units));
    final (place, count) = map.atPlace;
    final description = features.descriptions?[feature];
    final muted = text.small.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    final head = <Widget>[
      Align(
        alignment: Alignment.centerLeft,
        child: MapTextButton(label: 'All features', icon: Icons.arrow_back_rounded, onPressed: map.clearSelection),
      ),
      SelectableText(mapFeatureName(widget.layer, feature), style: text.bodyStrong),
      Text('${mapKindName(features.kindOf(feature))} in ${layer is MapLayer ? mapLayerName(layer) : ''}', style: muted),
      if (_measures case final lines?)
        for (final line in lines) SelectableText(line, style: text.body)
      else
        Text('Working out…', style: muted),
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
      if (features.fields.isEmpty && description == null) Text('No fields.', style: muted),
    ];
    final fields = features.fields.length;
    return ListView.builder(
      key: mapFeatureDetailsKey,
      padding: EdgeInsets.all(metrics.space2),
      itemCount: head.length + fields + (description == null ? 0 : 1),
      itemBuilder: (context, i) {
        if (i < head.length) return head[i];
        final at = i - head.length;
        final (name, value) = at < fields
            ? (features.fields[at].name, features.values.valueOf(feature, at))
            : ('Description', description!);
        return Padding(
          padding: EdgeInsets.only(bottom: metrics.space2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(mapShown(name), style: muted),
              SelectableText(mapShown(value, mapValueLength), style: text.body),
            ],
          ),
        );
      },
    );
  }
}

class _FeatureList extends StatefulWidget {
  const _FeatureList({required this.map});

  final ActiveMap map;

  @override
  State<_FeatureList> createState() => _FeatureListState();
}

class _FeatureListState extends State<_FeatureList> {
  final MapFeatureSearch _search = MapFeatureSearch();
  late final TextEditingController _query = TextEditingController(text: widget.map.query);

  @override
  void dispose() {
    _search.dispose();
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final map = widget.map, metrics = NotedMetrics.of(context), text = NotedTypography.of(context);
    _search.show(map.loader.scene, map.query);
    final scaler = MediaQuery.textScalerOf(context);
    double line(TextStyle style) => scaler.scale(style.fontSize!) * (style.height ?? 1.4);
    // One height for every row, so a jump far down lays out nothing between.
    final extent = math
        .max(metrics.controlSize, line(text.body) + line(text.small) + 2 * metrics.space1)
        .ceilToDouble();
    return LayoutBuilder(
      builder: (context, constraints) {
        final field = Padding(
          padding: EdgeInsets.all(metrics.space2),
          child: TextField(
            key: mapFilterKey,
            controller: _query,
            style: text.body,
            decoration: InputDecoration(
              labelText: 'Filter features',
              isDense: true,
              border: OutlineInputBorder(borderRadius: metrics.borderMd),
            ),
            onChanged: (value) => map.query = value,
          ),
        );
        return ListenableBuilder(
          listenable: _search,
          builder: (context, _) => CustomScrollView(
            key: mapFeatureListKey,
            slivers: [
              SliverToBoxAdapter(child: field),
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: metrics.space3),
                  child: Text(_countWords(), style: text.small),
                ),
              ),
              SliverFixedExtentList.builder(
                itemExtent: extent,
                itemCount: _search.length,
                itemBuilder: (context, i) {
                  final (layer, feature) = _search.at(i);
                  final of = map.data[layer.id];
                  return InkWell(
                    onTap: () => map.selectFeature(layer.id, feature),
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: metrics.space3),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            mapFeatureName(layer, feature),
                            style: text.body,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            of is MapLayer ? mapLayerName(of) : '',
                            style: text.small.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        );
      },
    );
  }

  String _countWords() {
    if (_search.isSearching) return 'Filtering… ${mapCount(_search.length, 'match', 'matches')} so far';
    if (_search.query.isNotEmpty) return mapCount(_search.length, 'match', 'matches');
    return _search.length == 0 ? 'No features to show.' : mapCount(_search.length, 'feature', 'features');
  }
}
