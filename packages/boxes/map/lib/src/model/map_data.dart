// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'json_value.dart';
import 'map_data_limits.dart';
import 'map_items.dart';

/// The units lengths and areas show in; the name is the value in the data.
enum MapUnits { metric, imperial }

/// The imagery this version can show, as `imagery.source` in the data.
const String usgsImagery = 'usgs-imagery';

/// An entry this version can't use, and why. It can only be deleted.
typedef MapProblem = ({MapPlace place, MapUnusableReason reason});

/// A Map box's data. Immutable: `MapCommands` makes the next one.
///
/// It is a view of its [json]. What no edit touched is the JSON it was read
/// from, unknown keys and entries this version can't use included.
final class MapData {
  MapData._(this.json, this._lists);

  factory MapData.empty() => MapData.read(const {'units': 'metric'});

  /// Reads [source]. Throws a [FormatException] for data this version can't
  /// read as a map at all.
  factory MapData.read(Object? source) {
    if (source is! Map) throw const FormatException('A Map box holds an object.');
    final json = freezeJson(source)! as Map<String, Object?>;
    void check(String key, bool Function(Object? value) fits) {
      if (json.containsKey(key) && !fits(json[key])) throw FormatException('Not a map\'s "$key".');
    }

    check('title', (value) => value is String);
    check('imagery', (value) => value is Map);
    check('view', (value) => value is Map);
    for (final list in MapList.values) {
      check(list.name, (value) => value is List);
    }
    return MapData._read(json);
  }

  factory MapData._read(Map<String, Object?> json) {
    final taken = <String>{};
    return MapData._(json, {
      for (final list in MapList.values)
        list: List<MapItem>.unmodifiable([
          for (final item in json[list.name] as List<Object?>? ?? const []) readItem(list, item, taken),
        ]),
    });
  }

  /// The encoded data. Unmodifiable.
  final Map<String, Object?> json;

  final Map<MapList, List<MapItem>> _lists;

  /// Every entry of [list], in order, the ones this version can't use too.
  List<MapItem> itemsOf(MapList list) => _lists[list]!;

  /// Every usable layer, the first at the bottom.
  late final List<MapLayer> layers = List.unmodifiable(_lists[MapList.layers]!.whereType<MapLayer>());

  /// Every usable pin, the first at the bottom.
  late final List<MapPin> pins = List.unmodifiable(_lists[MapList.pins]!.whereType<MapPin>());

  /// The layers and pins a map shows: a stored one can hold more than the caps.
  late final List<MapLayer> shownLayers = List.unmodifiable(layers.take(MapDataLimits.layers));
  late final List<MapPin> shownPins = List.unmodifiable(pins.take(MapDataLimits.pins));

  late final List<MapProblem> problems = List.unmodifiable([
    for (final MapEntry(key: list, value: items) in _lists.entries)
      for (final (index, item) in items.indexed)
        if (item is UnusableMapItem) (place: (list: list, index: index), reason: item.reason),
  ]);

  late final Map<String, UsableMapItem> _byId = {
    for (final items in _lists.values)
      for (final item in items.whereType<UsableMapItem>()) item.id: item,
  };

  /// The usable layer or pin with [id].
  UsableMapItem? operator [](String id) => _byId[id];

  late final Set<Object?> _ids = {
    for (final items in _lists.values)
      for (final item in items)
        if (item.json case {'id': final Object? id}) id,
  };

  /// Whether an entry has [id], one this version can't use too.
  bool hasId(String id) => _ids.contains(id);

  String get title => json['title'] as String? ?? '';

  /// Metric for units this version doesn't know.
  late final MapUnits units = MapUnits.values.asNameMap()[json['units']] ?? MapUnits.metric;

  /// The area the page shows, or null for everything.
  late final MapBounds? view = switch (json['view']) {
    {'bounds': final Object? bounds} => switch (MapBounds.tryRead(bounds)) {
      final view? when view.isArea => view,
      _ => null,
    },
    _ => null,
  };

  Map<String, Object?> get _imagery => json['imagery'] as Map<String, Object?>? ?? const {};

  /// Whether imagery is switched on in the data. That alone fetches nothing:
  /// see [isImageryKnown], and the device has its own say.
  bool get isImageryOn => _imagery['on'] == true;

  /// Whether the imagery it names is the one this version can show. Another one
  /// is kept and never fetched.
  bool get isImageryKnown => !_imagery.containsKey('source') || _imagery['source'] == usgsImagery;

  /// The files kept in the page's folder, each once, also of entries this
  /// version can't use: what the page needs is copied and moved with it.
  late final List<String> folderFiles = List.unmodifiable({
    for (final items in _lists.values)
      for (final item in items) ...item.folderFiles,
  });

  /// The bytes of the encoded data, without those of embedded files. Throws for
  /// a number JSON can't write.
  late final int encodedBytes = () {
    var bytes = json.isEmpty ? 2 : 1 + json.length;
    json.forEach((key, value) {
      bytes += jsonBytes(key) + 1;
      final list = _lists[MapList.values.asNameMap()[key]];
      if (list == null) {
        bytes += jsonBytes(value);
        return;
      }
      // The brackets and the commas between.
      bytes += list.isEmpty ? 2 : 1 + list.length;
      for (final item in list) {
        bytes += item.bytes;
      }
    });
    return bytes;
  }();

  /// [encodedBytes] with the base64 of embedded files.
  late final int totalBytes = [
    for (final items in _lists.values)
      for (final item in items) item.embeddedLength,
  ].fold(encodedBytes, (sum, length) => sum + length);

  /// The cap a stored map is over, or null. Such a map takes only edits that
  /// make it smaller. Throws for a number JSON can't write.
  late final MapRefusalReason? overCap = () {
    if (_lists[MapList.layers]!.length > MapDataLimits.layers) return MapRefusalReason.tooManyLayers;
    if (_lists[MapList.pins]!.length > MapDataLimits.pins) return MapRefusalReason.tooManyPins;
    return encodedBytes > MapDataLimits.encodedBytes ? MapRefusalReason.tooLarge : null;
  }();

  /// How many entries hold a number JSON can't write, usable ones too: it can
  /// be under a key this version doesn't know. `MapCommands.removeUnwritable`
  /// takes them out.
  late final int unwritableCount = [for (final items in _lists.values) ...items.where((item) => !item.isWritable)]
      .length;

  /// Whether the map itself, outside its entries, holds such a number. Nothing
  /// can take that out.
  late final bool hasUnwritableField = json.entries.any(
    (field) => !MapList.values.asNameMap().containsKey(field.key) && !isJsonWritable(field.value),
  );

  /// Whether the map can be saved. One that can't takes no edit.
  bool get isWritable => unwritableCount == 0 && !hasUnwritableField;

  /// This map without the entries JSON can't write. It is read again: an entry
  /// that repeated the id of one that is gone is usable now.
  MapData withoutUnwritable() => MapData._read(
    Map.unmodifiable(
      changedJson(json, {
        for (final MapEntry(key: list, value: items) in _lists.entries)
          if (items.any((item) => !item.isWritable))
            list.name: _listJson([
              for (final item in items)
                if (item.isWritable) item,
            ]),
      }),
    ),
  );

  /// This map with other [lists] and other top-level [keys], a null taking a
  /// key away. Every other key stays as it is, in its place. The caller keeps
  /// ids unique.
  MapData change({Map<MapList, List<MapItem>> lists = const {}, Map<String, Object?> keys = const {}}) => MapData._(
    Map.unmodifiable(
      changedJson(json, {
        ...keys,
        for (final MapEntry(key: list, value: items) in lists.entries) list.name: _listJson(items),
      }),
    ),
    {..._lists, for (final MapEntry(:key, :value) in lists.entries) key: List.unmodifiable(value)},
  );

  /// Null for no items: an empty list isn't written.
  static List<Object?>? _listJson(List<MapItem> items) =>
      items.isEmpty ? null : List.unmodifiable([for (final item in items) item.json]);

  @override
  bool operator ==(Object other) => identical(this, other) || (other is MapData && jsonEquals(json, other.json));

  @override
  int get hashCode => jsonHash(json);
}
