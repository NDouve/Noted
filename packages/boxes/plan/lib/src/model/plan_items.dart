// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'json_value.dart';
import 'plan_data.dart';
import 'plan_geometry.dart';
import 'plan_limits.dart';

enum PlanLayer {
  /// Walls, openings, rooms and pins.
  structure,
  electrical,
  plumbing,
  furniture;

  static PlanLayer? tryParse(Object? json) => values.where((layer) => layer.name == json).firstOrNull;
}

enum OpeningKind {
  door(0.9),
  window(1.2);

  const OpeningKind(this.width);

  /// The width of a new one, in meters.
  final double width;
}

/// The end of a wall.
enum WallEnd { a, b }

/// A side of a wall, looking from its `a` to its `b`.
enum WallSide {
  left,
  right;

  WallSide get other => this == left ? right : left;
}

/// The symbols, with the layer and the size in meters of a new one.
enum SymbolKind {
  outlet('outlet', PlanLayer.electrical, 0.3, 0.3),
  lightSwitch('switch', PlanLayer.electrical, 0.3, 0.3),
  light('light', PlanLayer.electrical, 0.4, 0.4),
  sink('sink', PlanLayer.plumbing, 0.6, 0.5),
  toilet('toilet', PlanLayer.plumbing, 0.4, 0.7),
  table('table', PlanLayer.furniture, 1.2, 0.8),
  chair('chair', PlanLayer.furniture, 0.5, 0.5),
  bed('bed', PlanLayer.furniture, 1.5, 2),
  rectangle('rectangle', PlanLayer.furniture, 1, 1);

  const SymbolKind(this.id, this.layer, this.width, this.height);

  /// The name in the data.
  final String id;

  final PlanLayer layer;
  final double width;
  final double height;
}

/// An entry of one of the plan's lists.
///
/// It is a view of its [json], which keeps the keys and the order it was read
/// with. A change makes a new entry from the changed JSON, so an entry is
/// always what a later read gives.
sealed class PlanItem {
  PlanItem(this.json);

  /// Unmodifiable.
  final Object? json;

  /// The UTF-8 bytes of [json]. Throws for a number JSON can't write.
  late final int bytes = jsonBytes(json);

  /// Whether JSON can write it: a file can hold `1e999`, which it can't.
  late final bool isWritable = isJsonWritable(json);

  @override
  bool operator ==(Object other) => identical(this, other) || (other is PlanItem && jsonEquals(json, other.json));

  @override
  int get hashCode => jsonHash(json);
}

/// Why this version can't use an entry.
enum UnusableReason { notAnObject, noId, repeatedId, badValue }

/// An entry this version can't use, kept as it was read. It has no address but
/// its place in the list.
final class UnusableItem extends PlanItem {
  UnusableItem(super.json, this.reason);

  final UnusableReason reason;

  Object? get _id => switch (json) {
    {'id': final Object? id} => id,
    _ => null,
  };

  /// The usable item's id it repeats, or null.
  String? get repeats => reason == UnusableReason.repeatedId ? _id as String? : null;

  /// The points that can be read, to draw it at.
  List<PlanPoint> get points => switch (json) {
    final Map<Object?, Object?> map => [
      for (final key in const ['a', 'b', 'at']) ?_point(map[key]),
    ],
    _ => const [],
  };

  /// The layer it says it is on, or null.
  PlanLayer? get layer => switch (json) {
    {'layer': final Object? layer} => PlanLayer.tryParse(layer),
    _ => null,
  };
}

/// An item with an id of its own and values this version knows.
sealed class UsableItem extends PlanItem {
  UsableItem(super.json, this.id);

  final String id;

  PlanLayer get layer => PlanLayer.structure;

  @override
  Map<String, Object?> get json => super.json! as Map<String, Object?>;
}

final class PlanWall extends UsableItem {
  PlanWall._(super.json, super.id, this.a, this.b);

  final PlanPoint a;
  final PlanPoint b;

  double get length => a.distanceTo(b);

  PlanPoint end(WallEnd end) => end == WallEnd.a ? a : b;

  /// The point [distance] along the wall from its `a`.
  PlanPoint pointAt(double distance) => length == 0 ? a : a + (b - a) * (distance / length);
}

final class PlanOpening extends UsableItem {
  PlanOpening._(super.json, super.id, this.kind, this.wall, this.offset, this.width, this.hinge, this.swing);

  final OpeningKind kind;

  /// The id of its wall.
  final String wall;

  /// From the wall's `a` to the opening's near end.
  final double offset;

  final double width;

  /// The wall end a door's hinge is nearest to; null for a window.
  final WallEnd? hinge;

  /// The side a door opens to; null for a window.
  final WallSide? swing;

  double get far => offset + width;
}

/// A name for a closed face of the walls.
final class PlanRoom extends UsableItem {
  PlanRoom._(super.json, super.id, this.name, this.face, this.at);

  final String name;

  /// The key of its face: see `PlanFace.key`.
  final List<String> face;

  /// Where the name is drawn while it is on no face.
  final PlanPoint at;
}

final class PlanSymbol extends UsableItem {
  PlanSymbol._(
    super.json,
    super.id,
    this.kind,
    this.layer,
    this.at,
    this.width,
    this.height,
    this.angle,
    this.mirrored,
    this.label,
  );

  final SymbolKind kind;

  @override
  final PlanLayer layer;

  /// Its center.
  final PlanPoint at;
  final double width;
  final double height;

  /// Counter-clockwise, in degrees.
  final double angle;

  /// Flipped left to right, before it is turned.
  final bool mirrored;

  final String label;

  List<PlanPoint> get corners {
    final across = directionOf(angle) * (width / 2), up = directionOf(angle + 90) * (height / 2);
    return [at - across - up, at + across - up, at + across + up, at - across + up];
  }

  /// What the bounds of a plan are for: the corners can reach past them. The
  /// size is bounded like a coordinate.
  List<PlanPoint> get bounded => [at, PlanPoint(width, height)];
}

final class PlanPin extends UsableItem {
  PlanPin._(super.json, super.id, this.at, this.href);

  final PlanPoint at;

  /// As stored: only a strict page link opens anything.
  final String href;
}

/// Reads an entry of [list]. [taken] holds the ids read before it, and gets
/// this one's when the item is usable.
PlanItem readItem(PlanList list, Object? json, Set<String> taken) {
  if (json is! Map<String, Object?>) return UnusableItem(json, UnusableReason.notAnObject);
  final id = json['id'];
  if (id is! String || id.isEmpty) return UnusableItem(json, UnusableReason.noId);
  final item = switch (list) {
    PlanList.walls => _wall(json, id),
    PlanList.openings => _opening(json, id),
    PlanList.rooms => _room(json, id),
    PlanList.symbols => _symbol(json, id),
    PlanList.pins => _pin(json, id),
  };
  if (item == null) return UnusableItem(json, UnusableReason.badValue);
  return taken.add(id) ? item : UnusableItem(json, UnusableReason.repeatedId);
}

PlanWall? _wall(Map<String, Object?> json, String id) {
  final a = _point(json['a']), b = _point(json['b']);
  return a == null || b == null ? null : PlanWall._(json, id, a, b);
}

PlanOpening? _opening(Map<String, Object?> json, String id) {
  final kind = OpeningKind.values.asNameMap()[json['kind']];
  final wall = json['wall'], offset = _number(json['offset']), width = _number(json['width']);
  if (kind == null || wall is! String || offset == null || width == null || width <= 0) return null;
  if (kind == OpeningKind.window) return PlanOpening._(json, id, kind, wall, offset, width, null, null);
  final hinge = WallEnd.values.asNameMap()[json['hinge']], swing = WallSide.values.asNameMap()[json['swing']];
  return hinge == null || swing == null ? null : PlanOpening._(json, id, kind, wall, offset, width, hinge, swing);
}

PlanRoom? _room(Map<String, Object?> json, String id) {
  final name = json['name'], face = json['face'], at = _point(json['at']);
  if (name is! String || face is! List || !face.every((wall) => wall is String) || at == null) return null;
  return PlanRoom._(json, id, name, leastRotation(face.cast<String>()), at);
}

PlanSymbol? _symbol(Map<String, Object?> json, String id) {
  final kind = SymbolKind.values.where((kind) => kind.id == json['kind']).firstOrNull;
  final layer = PlanLayer.tryParse(json['layer']);
  final at = _point(json['at']), size = _point(json['size']);
  final angle = _number(_or(json, 'angle', 0)), mirrored = _or(json, 'mirrored', false), label = _or(json, 'label', '');
  if (kind == null || layer == null || layer == PlanLayer.structure || at == null || angle == null) return null;
  if (size == null || size.x <= 0 || size.y <= 0 || mirrored is! bool || label is! String) return null;
  return PlanSymbol._(json, id, kind, layer, at, size.x, size.y, angle, mirrored, label);
}

PlanPin? _pin(Map<String, Object?> json, String id) {
  final at = _point(json['at']), href = json['href'];
  return at == null || href is! String ? null : PlanPin._(json, id, at, href);
}

/// The tracing image: a picture under the drawing. It is no item and on no
/// layer. Its [file] stays the JSON it is: this library knows no attachments.
final class PlanImage {
  PlanImage._(
    this.json,
    this.width,
    this.height,
    this.at,
    this.metersPerPixel,
    this.angle,
    this.opacity, {
    required this.isLocked,
    required this.isVisible,
  });

  /// The opacity of a new one.
  static const double newOpacity = 0.35;

  /// Unmodifiable.
  final Map<String, Object?> json;

  /// The image file, as an image box writes it.
  Map<String, Object?> get file => json['file']! as Map<String, Object?>;

  /// The size of the picture in pixels.
  final int width;
  final int height;

  /// Its top left corner.
  final PlanPoint at;

  final double metersPerPixel;

  /// Counter-clockwise about [at], in degrees.
  final double angle;

  final double opacity;
  final bool isLocked;
  final bool isVisible;

  /// The longer side, in meters.
  double get longerSide => (width > height ? width : height) * metersPerPixel;

  /// From the top left one clockwise, as the picture is seen.
  late final List<PlanPoint> corners = () {
    final across = directionOf(angle) * (width * metersPerPixel);
    final down = directionOf(angle - 90) * (height * metersPerPixel);
    return [at, at + across, at + across + down, at + down];
  }();
}

/// Reads the tracing image; null when it can't be used.
PlanImage? readImage(Object? json) {
  if (json is! Map<String, Object?>) return null;
  final file = json['file'];
  if (file is! Map || file['name'] is! String || file['hash'] is! String || file['size'] is! int) return null;
  final width = json['width'], height = json['height'];
  const most = PlanLimits.imagePixels;
  // Each side first: the product of two huge ones is any number.
  if (width is! int || height is! int || width < 1 || height < 1 || width > most || height > most) return null;
  if (width * height > most) return null;
  final at = _point(json['at']), pixel = _number(json['metersPerPixel']);
  final angle = _number(_or(json, 'angle', 0)), opacity = _number(_or(json, 'opacity', PlanImage.newOpacity));
  final isLocked = _or(json, 'locked', false), isVisible = _or(json, 'visible', true);
  if (at == null || pixel == null || pixel <= 0 || angle == null || opacity == null) return null;
  if (opacity < 0 || opacity > 1 || isLocked is! bool || isVisible is! bool) return null;
  return PlanImage._(
    json,
    width,
    height,
    at,
    pixel,
    angle % 360,
    opacity,
    isLocked: isLocked,
    isVisible: isVisible,
  );
}

Object? _or(Map<String, Object?> json, String key, Object absent) => json.containsKey(key) ? json[key] : absent;

double? _number(Object? json) => json is num && json.isFinite ? json.toDouble() : null;

PlanPoint? _point(Object? json) {
  if (json is! List || json.length != 2) return null;
  final x = _number(json[0]), y = _number(json[1]);
  return x == null || y == null ? null : PlanPoint(x, y);
}
