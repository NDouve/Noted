// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'json_value.dart';
import 'plan_analysis.dart';
import 'plan_items.dart';
import 'plan_limits.dart';
import 'plan_units.dart';
import 'plan_walls.dart';

/// The plan's lists; the name is the key in the data.
enum PlanList { walls, openings, rooms, symbols, pins }

/// The place of an item in one of the plan's lists.
typedef PlanPlace = ({PlanList list, int index});

/// Whether a layer is shown and can change.
typedef LayerState = ({bool visible, bool locked});

/// A Plan box's data. Immutable: `PlanCommands` makes the next one.
///
/// It is a view of its [json]. What no edit touched is the JSON it was read
/// from, unknown keys and items this version can't use included.
final class PlanData {
  PlanData._(this.json, this._lists, this._walls);

  /// An empty plan. An imperial one starts in feet and inches.
  factory PlanData.empty([PlanUnits units = PlanUnits.metric]) => PlanData.read({
    'v': 1,
    'units': units.name,
    if (units == PlanUnits.imperial) 'display': const {'feetInches': true},
  });

  /// Reads [source]. Throws a [FormatException] for data this version can't
  /// read as a plan at all.
  factory PlanData.read(Object? source) {
    if (source is! Map) throw const FormatException('A Plan box holds an object.');
    if (source['v'] != 1) throw const FormatException('Not a version 1 plan.');
    final json = freezeJson(source)! as Map<String, Object?>;
    void check(String key, bool Function(Object? value) fits) {
      if (json.containsKey(key) && !fits(json[key])) throw FormatException('Not a plan\'s "$key".');
    }

    check('units', (value) => value is String);
    check('scaled', (value) => value is bool);
    for (final key in const ['display', 'layers', 'image']) {
      check(key, (value) => value is Map);
    }
    for (final list in PlanList.values) {
      check(list.name, (value) => value is List);
    }
    return PlanData._read(json);
  }

  factory PlanData._read(Map<String, Object?> json) {
    final taken = <String>{};
    final lists = {
      for (final list in PlanList.values)
        list: List<PlanItem>.unmodifiable([
          for (final item in json[list.name] as List<Object?>? ?? const []) readItem(list, item, taken),
        ]),
    };
    return PlanData._(json, lists, WallGraph(lists[PlanList.walls]!.whereType<PlanWall>()));
  }

  /// The encoded data. Unmodifiable.
  final Map<String, Object?> json;

  final Map<PlanList, List<PlanItem>> _lists;

  /// Shared by every version of the plan with the same walls.
  final WallGraph _walls;

  /// Every entry of [list], in order, the ones this version can't use too.
  List<PlanItem> itemsOf(PlanList list) => _lists[list]!;

  List<PlanWall> get walls => _walls.walls;
  late final List<PlanOpening> openings = _usable(PlanList.openings);
  late final List<PlanRoom> rooms = _usable(PlanList.rooms);
  late final List<PlanSymbol> symbols = _usable(PlanList.symbols);
  late final List<PlanPin> pins = _usable(PlanList.pins);

  List<T> _usable<T extends UsableItem>(PlanList list) => List.unmodifiable(_lists[list]!.whereType<T>());

  late final Map<String, UsableItem> _byId = {
    for (final items in _lists.values)
      for (final item in items.whereType<UsableItem>()) item.id: item,
  };

  /// The usable item with [id].
  UsableItem? operator [](String id) => _byId[id];

  late final Set<Object?> _ids = {
    for (final items in _lists.values)
      for (final item in items)
        if (item.json case {'id': final Object? id}) id,
  };

  /// Whether an item has [id], one this version can't use too.
  bool hasId(String id) => _ids.contains(id);

  /// Metric for units this version doesn't know: the coordinates are in meters
  /// whatever this says.
  late final PlanUnits units = PlanUnits.tryParse(json['units']) ?? PlanUnits.metric;

  /// Whether the plan has a real scale.
  bool get scaled => json['scaled'] as bool? ?? false;

  late final PlanLabels labels = () {
    final display = json['display'] as Map<String, Object?>? ?? const {};
    final decimals = display['decimals'];
    return PlanLabels(
      units: units,
      decimals: decimals is num && decimals >= 0 && decimals <= PlanLimits.decimals && decimals == decimals.truncate()
          ? decimals.toInt()
          : 2,
      feetInches: display['feetInches'] == true,
      scaled: scaled,
    );
  }();

  LayerState layer(PlanLayer layer) {
    final state = (json['layers'] as Map<String, Object?>?)?[layer.name];
    if (state is! Map) return (visible: true, locked: false);
    return (visible: state['visible'] != false, locked: state['locked'] == true);
  }

  /// The joints, rooms and problems, worked out once.
  late final PlanAnalysis analysis = PlanAnalysis(this, _walls);

  /// Whether there is a tracing image, one that can't be used too.
  bool get hasImage => json.containsKey('image');

  /// The tracing image; null when there is none, or none that can be used.
  late final PlanImage? image = readImage(json['image']);

  /// The bytes of the encoded data, without those of an embedded image file:
  /// the host limits these. Throws for a number JSON can't write.
  late final int encodedBytes = () {
    var bytes = 1 + json.length;
    json.forEach((key, value) {
      bytes += jsonBytes(key) + 1;
      final items = PlanList.values.asNameMap()[key];
      if (items == null) {
        bytes += jsonBytes(key == 'image' ? _withoutFileData(value) : value);
        return;
      }
      final list = _lists[items]!;
      // The brackets and the commas between.
      bytes += list.isEmpty ? 2 : 1 + list.length;
      for (final item in list) {
        bytes += item.bytes;
      }
    });
    return bytes;
  }();

  static Object? _withoutFileData(Object? image) => switch (image) {
    final Map<String, Object?> map when map['file'] is Map<String, Object?> => switch (map['file']) {
      final Map<String, Object?> file when file['data'] is String => changedJson(map, {
        'file': changedJson(file, const {'data': null}),
      }),
      _ => image,
    },
    _ => image,
  };

  /// How many items hold a number JSON can't write, usable ones too: it can be
  /// under a key this version doesn't know. `PlanCommands.removeUnwritable`
  /// takes them out.
  late final int unwritableCount = [for (final items in _lists.values) ...items.where((item) => !item.isWritable)]
      .length;

  /// Whether the tracing image holds none, one that can't be used too.
  /// `PlanCommands.removeUnwritable` takes it out else.
  late final bool isImageWritable = isJsonWritable(json['image']);

  /// Whether the plan itself, outside its items and its image, holds such a
  /// number. Nothing can take that out.
  late final bool hasUnwritableField = json.entries.any(
    (field) =>
        field.key != 'image' && !PlanList.values.asNameMap().containsKey(field.key) && !isJsonWritable(field.value),
  );

  /// Whether the plan can be saved. One that can't takes no edit.
  bool get isWritable => unwritableCount == 0 && isImageWritable && !hasUnwritableField;

  /// This plan without the items, and the image, JSON can't write. It is read again: an item
  /// that repeated the id of one that is gone is usable now.
  PlanData withoutUnwritable() => PlanData._read(
    Map.unmodifiable(
      changedJson(json, {
        for (final MapEntry(key: list, value: items) in _lists.entries)
          if (items.any((item) => !item.isWritable))
            list.name: switch ([
              for (final item in items)
                if (item.isWritable) item.json,
            ]) {
              [] => null,
              final kept => List<Object?>.unmodifiable(kept),
            },
        if (!isImageWritable) 'image': null,
      }),
    ),
  );

  /// This plan with the file of its tracing [image] kept another way: under the
  /// name [file] in the page's folder, or as [data], its bytes in base64.
  /// Nothing else changes, whatever is locked.
  PlanData withImageFile({String? file, String? data}) => change(
    keys: {
      'image': freezeJson(changedJson(image!.json, {'file': changedJson(image!.file, {'file': file, 'data': data})})),
    },
  );

  /// This plan with other [lists] and other top-level [keys], a null taking a
  /// key away. Every other key stays as it is, in its place. The caller keeps
  /// ids unique.
  PlanData change({Map<PlanList, List<PlanItem>> lists = const {}, Map<String, Object?> keys = const {}}) {
    // A list with the same items isn't changed, so it keeps its key even when
    // it is empty.
    final replaced = {
      for (final MapEntry(key: list, value: items) in lists.entries)
        if (!_isSame(items, _lists[list]!)) list: items,
    };
    final changed = {
      ...keys,
      for (final MapEntry(key: list, value: items) in replaced.entries)
        list.name: items.isEmpty ? null : List<Object?>.unmodifiable([for (final item in items) item.json]),
    };
    return PlanData._(Map.unmodifiable(changedJson(json, changed)), {
      ..._lists,
      for (final MapEntry(:key, :value) in replaced.entries) key: List.unmodifiable(value),
    }, replaced.containsKey(PlanList.walls) ? WallGraph(replaced[PlanList.walls]!.whereType<PlanWall>()) : _walls);
  }

  static bool _isSame(List<PlanItem> items, List<PlanItem> old) {
    if (items.length != old.length) return false;
    for (var i = 0; i < items.length; i++) {
      if (!identical(items[i], old[i])) return false;
    }
    return true;
  }

  @override
  bool operator ==(Object other) => identical(this, other) || (other is PlanData && jsonEquals(json, other.json));

  @override
  int get hashCode => jsonHash(json);
}

/// [json] with [changes], a null taking a key away: known keys keep their
/// place, new ones come last.
Map<String, Object?> changedJson(Map<String, Object?> json, Map<String, Object?> changes) => {
  for (final MapEntry(:key, :value) in json.entries)
    if (!changes.containsKey(key)) key: value else if (changes[key] != null) key: changes[key],
  for (final MapEntry(:key, :value) in changes.entries)
    if (value != null && !json.containsKey(key)) key: value,
};
