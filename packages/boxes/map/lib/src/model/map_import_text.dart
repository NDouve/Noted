// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Every text an import shows, in one place. A name from a file goes through
/// [shownFileName] before it is in one. What a reader refuses it words itself,
/// as a `MapFileException`.
library;

import 'map_features.dart';
import 'map_import_read.dart';
import 'map_items.dart';
import 'map_limits.dart';
import 'map_text.dart';

/// What the report says about one layer.
typedef MapLayerReport = ({String name, List<String> lines});

abstract final class MapImportText {
  // Titles and buttons.
  static const String readingTitle = 'Reading files';
  static const String addingTitle = 'Adding layers';
  static const String questionTitle = 'Choose the coordinate system';
  static const String reportTitle = 'Add to the map';
  static const String refusedTitle = 'Nothing was added';
  static const String add = 'Add';
  static const String cancel = 'Cancel';
  static const String close = 'Close';
  static const String next = 'Continue';
  static const String usePrj = 'Use a .prj file…';
  static const String search = 'Search by name or EPSG code';
  static const String noMatch = 'No system matches.';
  static const String checking = 'Checking the coordinates…';
  static const String progress = 'Import in progress';

  static String reading(String file) => 'Reading $file…';
  static String storing(String file) => 'Saving $file…';

  static String question(String file) => '$file has no .prj file. Pick the system its coordinates are in.';

  static String forAll(int files) => 'Use it for all $files layers without a .prj';

  // Why nothing was added. Each is a whole sentence.
  static const String gone = 'The map can’t be changed now.';
  static const String noStore = 'This page can’t keep files.';
  static const String commitRefused = 'The map couldn’t be changed.';
  static const String closed = 'The map was closed.';
  static const String unpicked = 'The files couldn’t be picked.';
  static const String busy = 'An import is already running.';
  static String unreadable(String file) => '$file couldn’t be read.';
  static String changed(String file) => '$file changed while it was being imported.';
  static String unsaved(String file) => '$file couldn’t be saved.';
  static String notPrj(String file) => '$file isn’t a .prj file.';

  /// For a notice, where no dialog says [refusedTitle] over it.
  static String notice(String reason) => 'Nothing was added to the map. $reason';

  static String added(int layers) => '${_count(layers, 'layer', 'layers')} added to the map.';

  /// The parts a zip has beside its shapefiles.
  static String leftOutOfZip(List<String> names) => 'Not imported, without a .shp: ${_list(names)}.';

  static String bounds(MapBounds? bounds) {
    if (bounds == null) return 'Nothing has a place.';
    String at(double degrees) => degrees.toStringAsFixed(5);
    return 'Longitude ${at(bounds.west)} to ${at(bounds.east)}, '
        'latitude ${at(bounds.south)} to ${at(bounds.north)}.';
  }

  static const String nad83Remark = 'Its datum is treated as WGS84: positions may be off by up to about 2 m.';

  static MapLayerReport report(MapReadLayer layer) {
    final summary = layer.summary, system = layer.system;
    final kinds = [
      if (summary.points > 0) _count(summary.points, 'point', 'points'),
      if (summary.lines > 0) _count(summary.lines, 'line', 'lines'),
      if (summary.polygons > 0) _count(summary.polygons, 'area', 'areas'),
      if (summary.empty > 0) '${groupedCount(summary.empty)} without a shape',
    ];
    return (
      name: layer.name,
      lines: [
        summary.features == 0
            ? 'No features.'
            : '${_count(summary.features, 'feature', 'features')}: ${kinds.join(', ')}.',
        summary.fields.isEmpty ? 'No fields.' : 'Fields: ${_list([for (final field in summary.fields) field.name])}.',
        if (system != null)
          switch (system.from) {
            MapSystemSource.file => 'Coordinates: WGS84, as in every KML file.',
            MapSystemSource.prj => 'Coordinates: ${shownFileName(system.name)}, from the .prj file.',
            MapSystemSource.user => 'Coordinates: ${shownFileName(system.name)}, as you picked.',
          },
        if (layer.treatedAsWgs84) nad83Remark,
        if (summary.bounds != null) bounds(summary.bounds),
        for (final note in layer.notes) leftOut(note),
      ],
    );
  }

  /// What a reader left out or read another way.
  static String leftOut(MapNoteCount note) => noteWords(note.note, count: note.count, names: note.names);

  /// The words for [kind]; without a [count], as a layer keeps only that it
  /// happened.
  static String noteWords(MapNote kind, {int? count, List<String> names = const []}) {
    String are(String one, String many) {
      if (count == null) return '${many[0].toUpperCase()}${many.substring(1)} are';
      return '${_count(count, one, many)} ${count == 1 ? 'is' : 'are'}';
    }

    final named = names.isEmpty ? '' : ': ${_list(names)}';
    return switch (kind) {
      MapNote.zValues => 'Heights (Z values) are left out.',
      MapNote.mValues => 'Measures (M values) are left out.',
      MapNote.noIndex => 'There is no .shx index, so the .shp was read in order.',
      MapNote.noFields => 'There is no .dbf table, so the features have no fields.',
      MapNote.deletedRows => '${are('feature', 'features')} marked as deleted and left out.',
      MapNote.groundOverlays => '${are('ground overlay', 'ground overlays')} not shown.',
      MapNote.otherOverlays => '${are('screen or photo overlay', 'screen or photo overlays')} not shown.',
      MapNote.networkLinks => '${are('network link', 'network links')} not fetched$named.',
      MapNote.icons => 'Icons aren’t loaded: points are drawn as dots.',
      MapNote.models => '${are('3D model', '3D models')} not shown.',
      MapNote.tracks => '${are('track', 'tracks')} not shown.',
      MapNote.tours => '${are('tour', 'tours')} not shown.',
      MapNote.regions => 'Regions are ignored: everything is shown at every zoom.',
      MapNote.binaryFields => '${are('field', 'fields')} left out, holding data that isn’t text$named.',
    };
  }

  /// The most names a line lists.
  static const int listed = 8;

  static String _list(List<String> names) => [
    for (final name in names.take(listed)) shownFileName(name),
    if (names.length > listed) 'and ${groupedCount(names.length - listed)} more',
  ].join(', ');

  static String _count(int count, String one, String many) => '${groupedCount(count)} ${count == 1 ? one : many}';
}
