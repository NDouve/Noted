// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show base64Encode;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart' show AttachmentRef, convertAttachment;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../map_model.dart';
import 'export/map_export.dart';
import 'export/map_export_hold.dart';
import 'export/map_export_picture.dart';
import 'imagery_gate.dart';
import 'imagery_platform.dart';
import 'imagery_store.dart';
import 'imagery_text.dart';
import 'import/map_import_flow.dart';
import 'import/map_importer.dart';
import 'map_active.dart';
import 'map_box_view.dart';
import 'map_loader.dart';
import 'map_off_ui.dart';
import 'map_tools.dart';
import 'map_viewport.dart';
import 'map_words.dart';

/// The size of a new Map box, in page units.
const Size newMapBoxSize = Size(480, 360);

/// Asks the user for one of [host]'s pages; null when none is picked.
typedef PickMapPage = Future<LinkablePage?> Function(BuildContext context, NotedLinkHost host);

/// The Map box module (`noted.map`). The box on the page is the map in the view
/// the page keeps, read-only; it is worked in in Focus view.
final class MapModule extends BoxModule<MapData> {
  MapModule({
    this.imagery,
    this.pickFiles,
    this.pickPage,
    MapLimits? limits,
    @visibleForTesting this.codec = const MapCodec(),
    @visibleForTesting this.runner,
    @visibleForTesting this.importRunner = runOffUi,
    @visibleForTesting this.imageryStore,
    @visibleForTesting this.imageryProblem = imageryUnavailable,
    @visibleForTesting this.kmlRunner = writeKmlOffUi,
  }) : budget = MapBudget(limits ?? mapLimitsFor(defaultTargetPlatform));

  /// Which maps this device may fetch imagery for. Without it there is none.
  final ImageryPermission? imagery;

  /// Asks the user for files to import. Without it they are only dropped.
  final PickMapFiles? pickFiles;

  /// What asks for the page a pin links to. Without it a pin keeps its page.
  final PickMapPage? pickPage;

  /// One import at a time, into any map.
  late final MapImporter importer = MapImporter(
    palette: mapPalette,
    pickFiles: pickFiles,
    limits: budget.limits,
    run: importRunner,
  );

  /// The memory of all open maps.
  final MapBudget budget;

  final MapRunner? runner;
  final MapImportRunner importRunner;
  final ImageryStore? imageryStore;
  final ImageryUnavailable? imageryProblem;
  final MapKmlRunner kmlRunner;

  /// The map that is edited in Focus view.
  final MapInFocus active = MapInFocus();

  /// How the user left the panel.
  final MapPanelState panel = MapPanelState();

  @override
  final BoxCodec<MapData> codec;

  // Where the user left each map in Focus view, by box id. For this session
  // only.
  final Map<String, MapPlaceInView> _places = {};

  /// Null for a map that shows what the page shows.
  MapPlaceInView? placeOf(String boxId) => _places[boxId];

  void keepPlace(String boxId, MapPlaceInView? place) {
    if (place == null) {
      _places.remove(boxId);
    } else {
      _places[boxId] = place;
    }
  }

  /// The views of maps that are in the tree: an export takes what they hold.
  final Set<MapBoxViewState> live = {};

  /// The exports under way.
  final MapExports exports = MapExports();

  @override
  List<ExportFormat> exportFormats(MapData data) => mapExportFormats(data);

  @override
  Future<ExportedFile?> export(MapData data, ExportFormat format, ExportContext context) =>
      exportMap(this, data, format, context);

  @override
  List<Command> commands(CommandHost host) => mapCommands(this, host);

  @override
  FocusLayout get focusLayout => FocusLayout.fill;

  @override
  Widget buildEditor(BuildContext context, BoxContext<MapData> box) =>
      MapBoxView(key: _keyOf(context, box), module: this, box: box);

  @override
  Widget buildFocusEditor(BuildContext context, BoxContext<MapData> box) =>
      MapBoxView(key: _keyOf(context, box), module: this, box: box, editing: true);

  @override
  Widget buildView(BuildContext context, BoxContext<MapData> box) => box.offscreen
      ? MapExportPicture(data: box.data, size: box.bounds.size, hold: exports.of(box.data))
      : MapBoxView(key: _keyOf(context, box), module: this, box: box);

  // A canvas wraps a box it can edit differently from one it can't. With a key
  // the map's view, and the selection and measurement in it, come through a
  // page that turns read-only.
  final Expando<Map<String, GlobalKey>> _viewKeys = Expando();

  GlobalKey? _keyOf(BuildContext context, BoxContext<MapData> box) {
    final canvas = context.findAncestorStateOfType<PageCanvasState>();
    if (canvas == null || box.offscreen) return null;
    return (_viewKeys[canvas] ??= {})[box.boxId] ??= GlobalKey(debugLabel: 'Map box');
  }

  /// A file over the limit for a page stays in the folder.
  @override
  Future<MapData?> convertAttachments(
    MapData data,
    AttachmentStorage to,
    AttachmentStore store,
    List<String> overLimit,
  ) async {
    // What can't be saved can't be written another way.
    if (!data.isWritable) return null;
    final places = <String, MapFilePlace>{};
    for (final layer in data.layers) {
      for (final json in layer.files.values) {
        final ref = AttachmentRef.fromJson(json);
        // Layers can share a file.
        if (ref == null || places.containsKey(ref.hash)) continue;
        final other = await convertAttachment(ref, to, store, overLimit);
        if (other == null) continue;
        final bytes = other.bytes;
        places[ref.hash] = (file: other.file, data: bytes == null ? null : base64Encode(bytes));
      }
    }
    if (places.isEmpty) return null;
    return switch (MapCommands(data).storeFiles(places)) {
      MapChanged(data: final changed) => changed,
      _ => null,
    };
  }

  static const Size minTemplateSize = Size(320, 240);
  static const Size maxTemplateSize = Size(960, 640);

  /// The proportions of what the page shows; null for a map that shows nothing.
  @override
  Size? templateSize(MapData data, Size current) {
    final shown = data.view ?? mapContentBounds(data.shownLayers, (_) => const MapLayerWaiting(), pins: data.shownPins);
    if (shown == null || !shown.isArea) return null;
    final wide = mercatorX(shown.east) - mercatorX(shown.west);
    final high = mercatorY(shown.south) - mercatorY(shown.north);
    if (!(wide > 0 && high > 0)) return null;
    // As large as the current box's longer side, within the limits.
    final ratio = wide / high, side = math.max(current.width, current.height);
    var size = ratio >= 1 ? Size(side, side / ratio) : Size(side * ratio, side);
    final share = math.min(1.0, math.min(maxTemplateSize.width / size.width, maxTemplateSize.height / size.height));
    size = size * share;
    return Size(
      size.width.clamp(minTemplateSize.width, maxTemplateSize.width),
      size.height.clamp(minTemplateSize.height, maxTemplateSize.height),
    );
  }
}
