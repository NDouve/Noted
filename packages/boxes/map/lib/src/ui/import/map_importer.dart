// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../../map_model.dart';
import 'map_import_dialog.dart';
import 'map_import_flow.dart';
import 'map_import_target.dart';

/// Asks the user for files, without reading them; empty when canceled. The app
/// gives the module one.
typedef PickMapFiles = Future<List<OfferedFile>> Function();

/// The caps of the device this runs on.
MapLimits mapLimitsFor(TargetPlatform platform) => switch (platform) {
  TargetPlatform.android || TargetPlatform.iOS => MapLimits.phone,
  _ => MapLimits.desktop,
};

/// Imports files into maps, one import at a time. A module holds one.
final class MapImporter {
  MapImporter({required this.palette, this.pickFiles, this.limits, this.run = runOffUi});

  /// The colors the drawing gives layers, 0xAARRGGBB or 0xRRGGBB.
  final List<int> palette;

  /// Null where the app gives no picker: then files only come by dropping.
  final PickMapFiles? pickFiles;

  /// Null for the caps of this device.
  final MapLimits? limits;
  final MapImportRunner run;

  bool _isImporting = false;
  bool get isImporting => _isImporting;

  /// Asks for files and imports them. Null when another import runs.
  Future<MapImportEnd?> pick(BuildContext context, MapImportTarget target) => _only(target, () async {
    final List<OfferedFile> files;
    try {
      files = await pickFiles?.call() ?? const [];
    } on Object catch (e) {
      debugPrint('Noted: picking map files failed: ${e.runtimeType}');
      return _told(target, const MapImportRefused(MapImportText.unpicked));
    }
    if (files.isEmpty) return const MapImportCanceled();
    if (!context.mounted) return _told(target, const MapImportRefused(MapImportText.gone));
    return _show(context, target, files);
  });

  /// Imports [files], as dropped on the map. Null when another import runs.
  Future<MapImportEnd?> import(BuildContext context, MapImportTarget target, List<OfferedFile> files) => _only(
    target,
    () async => context.mounted && files.isNotEmpty ? _show(context, target, files) : const MapImportCanceled(),
  );

  Future<MapImportEnd?> _only(MapImportTarget target, Future<MapImportEnd> Function() import) async {
    if (_isImporting) {
      target.attachments?.notify(MapImportText.busy);
      return null;
    }
    _isImporting = true;
    try {
      return await import();
    } finally {
      _isImporting = false;
    }
  }

  /// For an end no dialog can show.
  MapImportEnd _told(MapImportTarget target, MapImportRefused end) {
    target.attachments?.notify(MapImportText.notice(end.reason));
    return end;
  }

  Future<MapImportEnd> _show(BuildContext context, MapImportTarget target, List<OfferedFile> files) async {
    // The page can close while files are picked.
    if (target.current() == null) return _told(target, const MapImportRefused(MapImportText.gone));
    final flow = MapImportFlow(
      target,
      limits: limits ?? mapLimitsFor(defaultTargetPlatform),
      palette: palette,
      run: run,
    );
    await showDialog<void>(
      context: context,
      useRootNavigator: true,
      barrierDismissible: false,
      builder: (context) => MapImportDialog(flow: flow, files: files, pickFiles: pickFiles),
    );
    // However the dialog was closed; an end it already has stays.
    flow.cancel();
    final end = flow.end!;
    if (end case MapImportAdded(:final ids)) target.attachments?.notify(MapImportText.added(ids.length));
    return end;
  }
}
