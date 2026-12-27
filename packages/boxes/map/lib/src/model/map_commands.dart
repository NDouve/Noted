// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_core/noted_core.dart' as core show newId;
import 'package:noted_core/noted_core.dart' show NotedLinkKind, parseNotedLink;

import 'json_value.dart';
import 'map_data.dart';
import 'map_data_limits.dart';
import 'map_edit.dart';
import 'map_items.dart';
import 'map_text.dart';
import 'map_units.dart';

/// What an edit came to.
sealed class MapOutcome {
  const MapOutcome();
}

/// The changed map, which can always be saved, and the edit that takes the
/// change back: one undo step.
final class MapChanged extends MapOutcome {
  const MapChanged(this.data, this.undo, {this.note, this.created = const []});

  final MapData data;

  /// Null only after [MapCommands.removeUnwritable]: the map before it can't be
  /// saved again.
  final MapSwap? undo;

  /// What else the edit did, for the user, or null.
  final String? note;

  /// The ids of the new entries, in order.
  final List<String> created;
}

/// There was nothing to change.
final class MapUnchanged extends MapOutcome {
  const MapUnchanged();
}

/// Nothing was changed, because of a limit or a rule.
final class MapRefused extends MapOutcome {
  const MapRefused(this.reason, {this.isOverCap = false}) : _message = null;

  /// [data] holds a number that can't be saved.
  MapRefused._unwritable(MapData data)
    : reason = MapRefusalReason.unwritable,
      isOverCap = false,
      _message = data.hasUnwritableField
          ? 'This map holds a number outside its layers and pins that can\'t be saved, so it can\'t be changed.'
          : '${_unwritableText(data)} can\'t be saved. Remove ${data.unwritableCount == 1 ? 'it' : 'them'} first.';

  final String? _message;

  final MapRefusalReason reason;

  /// Whether the map was over the cap [reason] names before the edit, so it
  /// takes only edits that make it smaller.
  final bool isOverCap;

  /// The notice for the user, naming the limit.
  String get message =>
      _message ??
      (isOverCap
          ? 'This map is over a limit. ${refusalMessage(reason)} Delete something first.'
          : refusalMessage(reason));
}

String _unwritableText(MapData data) =>
    '${groupedCount(data.unwritableCount)} ${data.unwritableCount == 1 ? 'entry' : 'entries'} in this map';

/// A layer to add, from an import.
final class NewMapLayer {
  const NewMapLayer({
    required this.name,
    required this.format,
    required this.files,
    required this.system,
    required this.summary,
    this.member,
    this.color,
  });

  /// 0xRRGGBB; null for the file's own.
  final int? color;

  /// From the file, so any text: it is put on one line and cut.
  final String name;

  final MapLayerFormat format;

  /// By part, each an attachment reference as JSON: `kml`, `kmz` or `zip`
  /// alone, or `shp` with `shx`, `dbf`, `prj` and `cpg`.
  final Map<String, Map<String, Object?>> files;

  /// The shapefile inside a zip.
  final String? member;

  final MapLayerSystem system;
  final MapSummary summary;
}

/// Where a file is kept: under the name [file] in the page's folder, or as
/// [data], its bytes in base64.
typedef MapFilePlace = ({String? file, String? data});

/// Ends an edit from inside its helpers; never leaves [MapCommands].
final class _Refusal implements Exception {
  const _Refusal(this.reason);

  final MapRefusalReason reason;
}

/// The edits on one version of a map. Each gives a whole change or none;
/// [data] stays as it is.
///
/// An edit may not take the map over a cap. A stored map that is over one takes
/// only edits that make it smaller, and [storeFiles] to the folder. One that
/// can't be saved takes [removeUnwritable] only.
final class MapCommands {
  const MapCommands(this.data, {String Function()? newId}) : _newId = newId ?? core.newId;

  final MapData data;
  final String Function() _newId;

  // Layers

  /// Adds [layers] on top, in order: all of them or none.
  MapOutcome addLayers(List<NewMapLayer> layers) => _edit(() {
    if (!layers.every((layer) => layer.system.id == null || _epsg.hasMatch(layer.system.id!))) {
      throw const _Refusal(MapRefusalReason.invalidSystem);
    }
    if (!layers.every((layer) => layer.color == null || _isColor(layer.color!))) {
      throw const _Refusal(MapRefusalReason.invalidColor);
    }
    return _add(MapList.layers, [
      for (final layer in layers)
        {
          'name': switch (oneLine(layer.name)) {
            '' => 'Layer',
            final name => name,
          },
          'format': layer.format.name,
          'files': layer.files,
          'member': ?layer.member,
          if (layer.color case final color?) 'color': _colorJson(color),
          'crs': layer.system.named(oneLine(layer.system.name)).toJson(),
          'summary': layer.summary.toJson(),
        },
    ]);
  });

  /// Takes a layer out. Its files stay, as every attachment's do, so undo works.
  MapOutcome removeLayer(String id) => _edit(() => _delete(MapList.layers, _item<MapLayer>(id)));

  /// Draws a layer over the next one.
  MapOutcome moveLayerUp(String id) => _edit(() => _moveLayer(id, (index) => index + 1));

  /// Draws a layer under the one below it.
  MapOutcome moveLayerDown(String id) => _edit(() => _moveLayer(id, (index) => index - 1));

  /// Moves a layer to [index] of [MapData.layers], or the nearest there is.
  MapOutcome moveLayer(String id, int index) => _edit(() => _moveLayer(id, (_) => index));

  MapOutcome _moveLayer(String id, int Function(int index) target) {
    final layer = _item<MapLayer>(id), layers = data.layers;
    final from = layers.indexOf(layer), to = target(from).clamp(0, layers.length - 1);
    if (from == to) return const MapUnchanged();
    // Entries that can't be used keep their places between the others.
    final items = [...data.itemsOf(MapList.layers)]..remove(layer);
    items.insert(items.indexOf(layers[to]) + (to > from ? 1 : 0), layer);
    // The next read would give the id to whichever comes first.
    final repeat = items.indexWhere((item) => item is UnusableMapItem && item.repeats == id);
    if (repeat >= 0 && repeat < items.indexOf(layer)) throw const _Refusal(MapRefusalReason.repeatedId);
    return _finish(data.change(lists: {MapList.layers: items}));
  }

  MapOutcome renameLayer(String id, String name) => _edit(() {
    final typed = _nameJson(name);
    if (typed.isEmpty) throw const _Refusal(MapRefusalReason.invalidName);
    return _change(_item<MapLayer>(id), {'name': typed});
  });

  MapOutcome showLayer(String id, {required bool visible}) => _edit(() {
    final layer = _item<MapLayer>(id), isRead = _isRead(layer.json, 'visible', layer.json['visible'] is bool);
    if (isRead && layer.isVisible == visible) return const MapUnchanged();
    return _change(layer, {'visible': visible ? null : false});
  });

  /// Sets a layer's color, 0xRRGGBB; null for the file's own.
  MapOutcome setLayerColor(String id, int? color) => _edit(() {
    final layer = _item<MapLayer>(id);
    if (color != null && !_isColor(color)) throw const _Refusal(MapRefusalReason.invalidColor);
    // Null too is a choice, over a color that can't be read.
    if (_isRead(layer.json, 'color', layer.color != null) && color == layer.color) return const MapUnchanged();
    return _change(layer, {'color': color == null ? null : _colorJson(color)});
  });

  static bool _isColor(int color) => color >= 0 && color <= 0xffffff;

  static String _colorJson(int color) => '#${color.toRadixString(16).toUpperCase().padLeft(6, '0')}';

  /// Sets a layer's line width in logical pixels; null for the file's own.
  MapOutcome setLayerWidth(String id, double? width) => _edit(() {
    final layer = _item<MapLayer>(id);
    if (width != null && !(width >= MapDataLimits.minWidth && width <= MapDataLimits.maxWidth)) {
      throw const _Refusal(MapRefusalReason.invalidWidth);
    }
    return _change(layer, {'width': width == null ? null : jsonNumber(width)});
  });

  /// Labels a layer's features by the field called [field], exactly as the file
  /// has it; null for no labels.
  MapOutcome setLayerLabel(String id, String? field) => _edit(() {
    final layer = _item<MapLayer>(id);
    if (field != null && (field.isEmpty || field.length > MapDataLimits.nameLength)) {
      throw const _Refusal(MapRefusalReason.invalidField);
    }
    final isRead = _isRead(layer.json, 'label', layer.json['label'] is String);
    return isRead && field == layer.label ? const MapUnchanged() : _change(layer, {'label': field});
  });

  /// Takes another of the listed systems for a layer whose system the user
  /// chose. [system] is its `EPSG:` id; [bounds] are the layer's, read again
  /// with it.
  MapOutcome changeLayerSystem(String id, String system, {required String name, required MapBounds? bounds}) =>
      _edit(() {
        final layer = _item<MapLayer>(id);
        if (layer.system.from != MapSystemSource.user) throw const _Refusal(MapRefusalReason.systemFromFile);
        if (!_epsg.hasMatch(system)) throw const _Refusal(MapRefusalReason.invalidSystem);
        final summary = _or(layer.json, 'summary', const <String, Object?>{});
        return _change(layer, {
          'crs': changedJson(layer.json['crs']! as Map<String, Object?>, {'id': system, 'name': oneLine(name)}),
          // One that can't be read has no bounds to correct, and stays.
          if (summary is Map<String, Object?>) 'summary': changedJson(summary, {'bounds': bounds?.toJson()}),
        });
      });

  static final RegExp _epsg = RegExp(r'^EPSG:[1-9][0-9]{0,8}$');

  /// Keeps files another way, for "Embed attachments" and "Move attachments to
  /// folder": [places] has them by content hash. Changes every reference with
  /// such a hash, of the layer with [id] or of all layers, and nothing else of
  /// it. A move to the folder is no subject of the caps: the added file names
  /// are nothing beside the bytes that leave the page.
  MapOutcome storeFiles(Map<String, MapFilePlace> places, {String? id}) => _edit(() {
    final only = id == null ? null : _item<MapLayer>(id);
    MapItem stored(MapItem item) {
      if (item is! MapLayer || (only != null && !identical(item, only))) return item;
      final files = {
        for (final MapEntry(key: part, value: ref) in item.files.entries)
          if (places[ref['hash']] case final place?) part: changedJson(ref, {'file': place.file, 'data': place.data}),
      };
      if (files.isEmpty) return item;
      return _changed(MapList.layers, item, {'files': changedJson(item.json['files']! as Map<String, Object?>, files)});
    }

    return _finish(
      data.change(
        lists: {
          if (data.layers.isNotEmpty) MapList.layers: [for (final item in data.itemsOf(MapList.layers)) stored(item)],
        },
      ),
      isCapped: places.values.any((place) => place.data != null),
    );
  });

  // Pins

  /// Adds a pin on top. [href] is a `noted:page/` link.
  MapOutcome addPin(double longitude, double latitude, {String name = '', String? href}) => _edit(
    () => _add(MapList.pins, [
      {
        ..._placeJson(longitude, latitude),
        if (_nameJson(name) case final name when name.isNotEmpty) 'name': name,
        if (href != null) 'href': _linkJson(href),
      },
    ]),
  );

  MapOutcome movePin(String id, double longitude, double latitude) =>
      _edit(() => _change(_item<MapPin>(id), _placeJson(longitude, latitude)));

  /// An empty [name] takes it away.
  MapOutcome renamePin(String id, String name) => _edit(() {
    final pin = _item<MapPin>(id), typed = _nameJson(name);
    if (_isRead(pin.json, 'name', pin.json['name'] is String) && typed == pin.name) return const MapUnchanged();
    return _change(pin, {'name': typed.isEmpty ? null : typed});
  });

  /// Links a pin to a page: [href] is a `noted:page/` link, or null for none.
  MapOutcome linkPin(String id, String? href) =>
      _edit(() => _change(_item<MapPin>(id), {'href': href == null ? null : _linkJson(href)}));

  MapOutcome deletePin(String id) => _edit(() => _delete(MapList.pins, _item<MapPin>(id)));

  // Entries that need repair

  /// Deletes the entry at [place], one this version can't use.
  MapOutcome deleteEntry(MapPlace place) => _edit(() {
    final items = data.itemsOf(place.list);
    final item = place.index >= 0 && place.index < items.length ? items[place.index] : null;
    return item is UnusableMapItem ? _delete(place.list, item) : throw const _Refusal(MapRefusalReason.notFound);
  });

  /// Removes every entry that can't be saved, and nothing else. It can't be
  /// undone. Caps don't matter, since nothing else can change such a map.
  MapOutcome removeUnwritable() {
    if (data.hasUnwritableField) return MapRefused._unwritable(data);
    if (data.isWritable) return const MapUnchanged();
    return MapChanged(
      data.withoutUnwritable(),
      null,
      note:
          '${_unwritableText(data)} that couldn\'t be saved ${data.unwritableCount == 1 ? 'was' : 'were'} removed. '
          'This can\'t be undone.',
    );
  }

  // The map

  /// An empty [title] takes it away.
  MapOutcome setTitle(String title) => _edit(() {
    final typed = _nameJson(title);
    if (_isRead(data.json, 'title', data.json['title'] is String) && typed == data.title) return const MapUnchanged();
    return _setKey('title', typed.isEmpty ? null : typed);
  });

  MapOutcome setUnits(MapUnits units) => _edit(
    // Units this version doesn't know show as metric, and can be made it.
    () => units == data.units && !data.json.containsKey('units') ? const MapUnchanged() : _setKey('units', units.name),
  );

  /// Makes [bounds] what the page shows.
  MapOutcome setView(MapBounds bounds) => _edit(() {
    final view = MapBounds.tryOf(
      _rounded(bounds.west),
      _rounded(bounds.south),
      _rounded(bounds.east),
      _rounded(bounds.north),
    );
    if (view == null || !view.isArea) throw const _Refusal(MapRefusalReason.emptyView);
    final stored = data.json['view'], old = stored is Map<String, Object?> ? stored : const <String, Object?>{};
    return _setKey('view', changedJson(old, {'bounds': view.toJson()}));
  });

  /// Fits everything on the page.
  MapOutcome clearView() => _edit(() => _setKey('view', null));

  /// Switches imagery on or off. Whether this device fetches any is not in the
  /// data.
  MapOutcome setImagery({required bool on}) => _edit(() {
    final stored = _or(data.json, 'imagery', const <String, Object?>{});
    final old = stored is Map<String, Object?> ? stored : const <String, Object?>{};
    final isRead = identical(old, stored) && _isRead(old, 'on', old['on'] is bool);
    if (isRead && on == data.isImageryOn) return const MapUnchanged();
    if (on && !data.isImageryKnown) throw const _Refusal(MapRefusalReason.unknownImagery);
    return _setKey('imagery', changedJson(old, {'on': on, if (on) 'source': usgsImagery}));
  });

  // The parts of an edit

  /// Runs [edit], on a map that can be saved.
  MapOutcome _edit(MapOutcome Function() edit) {
    if (!data.isWritable) return MapRefused._unwritable(data);
    try {
      return edit();
    } on _Refusal catch (refusal) {
      return MapRefused(refusal.reason);
    }
  }

  /// The usable layer or pin with [id].
  T _item<T extends UsableMapItem>(String id) {
    final item = data[id];
    if (item is T) return item;
    throw _Refusal(item == null && data.hasId(id) ? MapRefusalReason.unusableEntry : MapRefusalReason.notFound);
  }

  MapOutcome _add(MapList list, List<Map<String, Object?>> entries) {
    if (entries.isEmpty) return const MapUnchanged();
    final created = <String>{};
    for (var i = 0; i < entries.length; i++) {
      var id = _newId();
      while (data.hasId(id) || !created.add(id)) {
        id = _newId();
      }
    }
    return _finish(
      data.change(
        lists: {
          list: [
            ...data.itemsOf(list),
            for (final (i, id) in created.indexed) _read(list, {'id': id, ...entries[i]}),
          ],
        },
      ),
      created: created.toList(),
    );
  }

  MapOutcome _change(UsableMapItem old, Map<String, Object?> changes) {
    final list = old is MapLayer ? MapList.layers : MapList.pins;
    return _finish(
      data.change(
        lists: {
          list: [for (final item in data.itemsOf(list)) identical(item, old) ? _changed(list, old, changes) : item],
        },
      ),
    );
  }

  MapItem _changed(MapList list, UsableMapItem item, Map<String, Object?> changes) =>
      _read(list, changedJson(item.json, changes));

  /// The entry the next read makes of [json]. Only a layer's files, member and
  /// system come from outside unchecked, so only they can make it unusable.
  MapItem _read(MapList list, Map<String, Object?> json) {
    final Object? kept;
    try {
      kept = freezeJson(json);
    } on FormatException {
      throw const _Refusal(MapRefusalReason.invalidFiles);
    }
    final item = readItem(list, kept, {});
    return item is UnusableMapItem ? throw const _Refusal(MapRefusalReason.invalidFiles) : item;
  }

  MapOutcome _delete(MapList list, MapItem gone) {
    // The next read would give the deleted id to the entry that repeats it.
    if (gone is UsableMapItem) {
      for (final other in MapList.values) {
        if (data.itemsOf(other).any((item) => item is UnusableMapItem && item.repeats == gone.id)) {
          throw const _Refusal(MapRefusalReason.repeatedId);
        }
      }
    }
    return _finish(
      data.change(
        lists: {
          list: [
            for (final item in data.itemsOf(list))
              if (!identical(item, gone)) item,
          ],
        },
      ),
    );
  }

  MapOutcome _setKey(String key, Object? value) => _finish(data.change(keys: {key: freezeJson(value)}));

  /// The checks every edit ends with.
  MapOutcome _finish(MapData after, {List<String> created = const [], bool isCapped = true}) {
    if (after == data) return const MapUnchanged();
    if (!after.isWritable) return const MapRefused(MapRefusalReason.unwritable);
    if (!isCapped) {
      // Nothing to check.
    } else if (data.overCap case final cap?) {
      // With the embedded files: embedding makes the page bigger.
      if (after.totalBytes >= data.totalBytes) return MapRefused(cap, isOverCap: true);
    } else if (after.overCap case final cap?) {
      return MapRefused(cap);
    }
    return MapChanged(
      after,
      MapSwap(before: data, after: after),
      created: List.unmodifiable(created),
    );
  }

  // Values as the data holds them

  static Object? _or(Map<String, Object?> json, String key, Object absent) =>
      json.containsKey(key) ? json[key] : absent;

  /// Whether what [key] shows as is what [json] says: it is absent or
  /// [readable]. Else setting it to what it shows as still writes it.
  static bool _isRead(Map<String, Object?> json, String key, bool readable) => readable || !json.containsKey(key);

  static Map<String, Object?> _placeJson(double longitude, double latitude) {
    if (!isLongitude(longitude) || !isLatitude(latitude)) throw const _Refusal(MapRefusalReason.outOfBounds);
    return {'lon': jsonNumber(_rounded(longitude)), 'lat': jsonNumber(_rounded(latitude))};
  }

  /// To 1e-9 degrees, a tenth of a millimeter.
  static double _rounded(double degrees) => (degrees * 1e9).roundToDouble() / 1e9;

  static String _nameJson(String name) {
    final typed = name.trim();
    return typed.length > MapDataLimits.nameLength || typed.contains(controlCharacters)
        ? throw const _Refusal(MapRefusalReason.invalidName)
        : typed;
  }

  static String _linkJson(String href) => switch (parseNotedLink(href)) {
    final link? when link.kind == NotedLinkKind.page => link.href,
    _ => throw const _Refusal(MapRefusalReason.invalidLink),
  };
}
