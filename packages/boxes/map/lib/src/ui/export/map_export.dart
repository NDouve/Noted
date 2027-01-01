// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// A map's export: the picture the host makes of it, the KML of its layers, and
/// what is said with the file.
library;

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../../map_model.dart';
import '../map_module.dart';
import '../map_off_ui.dart';
import '../map_words.dart';
import 'map_export_hold.dart';

/// Writes a KML file away from the screen.
typedef MapKmlRunner = Future<KmlWritten> Function(KmlWritten Function() work);

Future<KmlWritten> writeKmlOffUi(KmlWritten Function() work) =>
    runOffUi(work);

/// The formats of [data]: KML only where there is something to write.
List<ExportFormat> mapExportFormats(MapData data) => [
  ExportFormat.png,
  if (data.shownPins.isNotEmpty ||
      data.shownLayers.any((layer) => layer.isVisible))
    ExportFormat.kml,
];

/// The file of [format] from the saved [data]; null when nothing can be made,
/// or the box went away meanwhile.
Future<ExportedFile?> exportMap(
  MapModule module,
  MapData data,
  ExportFormat format,
  ExportContext context,
) async {
  if (!mapExportFormats(data).contains(format)) return null;
  final hold = await module.exports.hold(module, data, context.attachments);
  if (hold == null) return null;
  try {
    if (format == ExportFormat.kml) return await _kml(module, hold);
    final Uint8List? png = await context.renderView();
    if (png == null) return null;
    return ExportedFile('', png, notice: mapPictureNotice(hold));
  } finally {
    module.exports.release(hold);
  }
}

Future<ExportedFile?> _kml(MapModule module, MapExportHold hold) async {
  final data = hold.data;
  if (hold.scene.isEmpty && data.shownPins.isEmpty) {
    throw const ExportRefused(
      'None of the map\'s layers could be read. Nothing was exported.',
    );
  }
  final most = module.budget.limits.kmlBytes;
  final written = await module.kmlRunner(
    _job(
      mapShown(data.title),
      [
        for (final drawn in hold.scene)
          if (data[drawn.id] case final MapLayer layer)
            (
              name: mapLayerName(layer),
              id: layer.id,
              format: layer.format,
              color: layer.color,
              width: layer.width,
              label: layer.label,
              features: drawn.prepared.features,
            ),
      ],
      [
        for (final pin in data.shownPins)
          (
            name: mapPinName(pin),
            longitude: pin.longitude,
            latitude: pin.latitude,
          ),
      ],
      most,
    ),
  );
  if (hold.isStopped) return null;
  switch (written) {
    case KmlTooLarge():
      throw ExportRefused(
        'This map is too large for a KML file: over ${most ~/ (1024 * 1024)} MB. '
        'Hide some layers and export again. Nothing was exported.',
      );
    case KmlDone(:final bytes, :final areasUnlikeMap):
      return ExportedFile(
        '',
        bytes,
        notice: mapNotice([
          if (data.shownPins.any((pin) => pin.href != null))
            'page links of pins left out',
          ...mapLeftOut(data, hold.unread),
          if (areasUnlikeMap > 0)
            '${mapCount(areasUnlikeMap, 'feature with a', 'features with')} crossing or very complex '
                '${areasUnlikeMap == 1 ? 'outline' : 'outlines'} may look different',
        ]),
      );
  }
}

// Made here, so that what goes to the other thread holds nothing but what it is
// given.
KmlWritten Function() _job(
  String title,
  List<KmlLayer> layers,
  List<KmlPin> pins,
  int maxBytes,
) =>
    () =>
        writeKml(title: title, layers: layers, pins: pins, maxBytes: maxBytes);

/// How many names a notice lists.
const int _mostNames = 3;

String _names(Iterable<MapLayer> layers) {
  final names = [for (final layer in layers) mapLayerName(layer)];
  return [
    names.take(_mostNames).join(', '),
    if (names.length > _mostNames) 'and ${names.length - _mostNames} more',
  ].join(' ');
}

/// What a file of [data] leaves out, for both formats.
List<String> mapLeftOut(MapData data, List<MapLayer> unread) {
  final hidden = [
    for (final layer in data.shownLayers)
      if (!layer.isVisible) layer,
  ];
  return [
    if (hidden.isNotEmpty)
      'hidden ${hidden.length == 1 ? 'layer' : 'layers'} left out: ${_names(hidden)}',
    if (unread.isNotEmpty)
      '${unread.length == 1 ? 'layer' : 'layers'} that couldn\'t be read left out: ${_names(unread)}',
    if (data.problems.isNotEmpty)
      '${mapCount(data.problems.length, 'entry that needs', 'entries that need')} repair left out',
  ];
}

/// [parts] as one sentence, or null for none.
String? mapNotice(List<String> parts) {
  if (parts.isEmpty) return null;
  final sentence = parts.join('; ');
  return '${sentence[0].toUpperCase()}${sentence.substring(1)}.';
}

/// What the picture leaves out, once it is painted.
String? mapPictureNotice(MapExportHold hold) => mapNotice([
  if (hold.data.isImageryOn) 'imagery left out',
  ...mapLeftOut(hold.data, hold.unread),
  if (hold.isLabelLeftOut) 'some labels left out: no room',
  if (hold.isLegendLeftOut) 'legend left out: the box is too small',
]);
