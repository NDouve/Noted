// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pure Dart: no Flutter imports, so the codec can later move into a package
// a non-UI process can load.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart';

import 'merge_notes.dart';

/// The space the pen leaves between a stroke's edge and its box's, in page
/// pixels.
const double strokePadding = 2;

/// One ink stroke. Immutable; edits add or remove whole strokes.
///
/// The stroke model is meant to be shared with reMarkable strokes (0030):
/// position, pressure and time for every point, plus tool, color and size.
final class Stroke {
  Stroke({
    required this.id,
    required this.points,
    this.tool = 'pen',
    this.color = 0xFF202124,
    this.size = 3,
    this.hasPressure = false,
    this.t0 = 0,
    this.kept = const {},
  }) : assert(points.length % 4 == 0 && points.isNotEmpty);

  final String id;
  final String tool;

  /// 0xAARRGGBB.
  final int color;

  /// Nominal width in page pixels.
  final double size;

  /// Whether pressure came from the device; if not, it is simulated when
  /// drawing and the stored pressure is 0.5.
  final bool hasPressure;

  /// When the stroke started, in milliseconds since the epoch.
  final int t0;

  /// Four values per point: x, y (content coordinates, see [DrawingData]),
  /// pressure (0 to 1) and time (ms since [t0]).
  final Float64List points;

  /// Stored values written back as they are: keys this version doesn't know,
  /// and known ones whose value has a type it doesn't expect.
  final Map<String, Object?> kept;

  int get length => points.length ~/ 4;
  double x(int i) => points[i * 4];
  double y(int i) => points[i * 4 + 1];
  double pressure(int i) => points[i * 4 + 2];
  double time(int i) => points[i * 4 + 3];

  /// The centre line's extent, (minX, minY, maxX, maxY).
  late final (double, double, double, double) extent = () {
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    for (var i = 0; i < length; i++) {
      minX = math.min(minX, x(i));
      maxX = math.max(maxX, x(i));
      minY = math.min(minY, y(i));
      maxY = math.max(maxY, y(i));
    }
    return (minX, minY, maxX, maxY);
  }();
}

/// A drawing box's content.
///
/// Strokes are stored in content coordinates. A point `c` is drawn at page
/// position `box.topLeft + origin + c - scroll`, where scroll is the view's
/// internal scroll offset (a resized box scrolls the part it crops). When a
/// stroke grows the box to the left or upwards, only [origin] changes: the
/// strokes are never rewritten.
///
/// [erased] holds the ids of deleted strokes, so a sync merge (0020: strokes
/// merge as a union) can't bring an erased stroke back.
final class DrawingData {
  DrawingData({
    this.originX = 0,
    this.originY = 0,
    Iterable<Stroke> strokes = const [],
    Set<String> erased = const {},
    Map<String, Object?> kept = const {},
  }) : strokes = List.unmodifiable(
         strokes.toList()..sort((a, b) {
           final c = a.t0.compareTo(b.t0);
           return c != 0 ? c : a.id.compareTo(b.id);
         }),
       ),
       erased = Set.unmodifiable(erased),
       kept = Map.unmodifiable({
         for (final e in kept.entries)
           if (e.key != 'erased' || erased.isEmpty) e.key: e.value,
       });

  final double originX;
  final double originY;

  /// In drawing order: by start time, then id. A fixed order keeps a merge or
  /// an undo from reshuffling overlapping strokes.
  final List<Stroke> strokes;
  final Set<String> erased;

  /// Stored values written back as they are, as in [Stroke.kept]. A stored
  /// `erased` that isn't a list is here until a stroke is erased.
  final Map<String, Object?> kept;

  /// The stored `erased` that isn't a list, or null.
  ({Object? json})? get storedErased => _valueAt(kept, 'erased');

  DrawingData copyWith({
    double? originX,
    double? originY,
    Iterable<Stroke>? strokes,
    Set<String>? erased,
    Map<String, Object?>? kept,
  }) => DrawingData(
    kept: kept ?? this.kept,
    originX: originX ?? this.originX,
    originY: originY ?? this.originY,
    strokes: strokes ?? this.strokes,
    erased: erased ?? this.erased,
  );

  /// The extent of all strokes in content coordinates, including their
  /// width, or null if there are none.
  (double, double, double, double)? get inkExtent {
    if (strokes.isEmpty) return null;
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    for (final s in strokes) {
      final (l, t, r, b) = s.extent;
      final half = s.size / 2;
      minX = math.min(minX, l - half);
      minY = math.min(minY, t - half);
      maxX = math.max(maxX, r + half);
      maxY = math.max(maxY, b + half);
    }
    return (minX, minY, maxX, maxY);
  }
}

/// The value of [key] in [map], or null if the key is absent (a stored null is
/// a value).
({Object? json})? _valueAt(Map<String, Object?> map, String key) => map.containsKey(key) ? (json: map[key]) : null;

bool _sameValue(({Object? json})? a, ({Object? json})? b) =>
    a == null || b == null ? a == null && b == null : _jsonEquals(a.json, b.json);

/// Whether two JSON values are equal in depth. The order of keys doesn't
/// matter.
bool _jsonEquals(Object? a, Object? b) {
  if (a is Map && b is Map) {
    return a.length == b.length && a.keys.every((k) => b.containsKey(k) && _jsonEquals(a[k], b[k]));
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_jsonEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// Whether [v], a decoded JSON value, holds no number read as infinity
/// (`1e999`), at any depth.
bool _isFinite(Object? v) => switch (v) {
  double() => v.isFinite,
  List() => v.every(_isFinite),
  Map() => v.values.every(_isFinite),
  _ => true,
};

/// The entries of [json] that [known] doesn't name.
Map<String, Object?> _unknown(Map<Object?, Object?> json, Set<String> known) => {
  for (final MapEntry(:key, :value) in json.entries)
    if (key is String && !known.contains(key)) key: value,
};

/// The data side of the drawing box (0016).
final class DrawingCodec extends BoxCodec<DrawingData> {
  const DrawingCodec();

  static const String id = 'noted.drawing';

  @override
  String get typeId => id;

  @override
  int get dataVersion => 1;

  @override
  BoxApiVersion get apiVersion => boxApiVersion;

  /// The box doesn't size itself to its content the way a note does: the
  /// pen grows it to fit each stroke, and a resize crops it (0039).
  @override
  BoxSizing get sizing => BoxSizing.fixed;

  @override
  DrawingData create() => DrawingData();

  @override
  DrawingData decode(Object? json, int storedVersion) {
    if (json is! Map) throw const FormatException('not a drawing');
    // It couldn't be written again: the box is read-only and keeps its bytes.
    if (!_isFinite(json)) throw const FormatException('a number too large to write');
    final origin = json['origin'];
    final strokes = json['strokes'];
    final erased = json['erased'];
    if (origin is! List || origin.length != 2 || strokes is! List) {
      throw const FormatException('not a drawing');
    }
    return DrawingData(
      originX: (origin[0] as num).toDouble(),
      originY: (origin[1] as num).toDouble(),
      strokes: [for (final s in strokes) _decodeStroke(s)],
      erased: {if (erased is List) ...erased.cast<String>()},
      kept: {
        if (json.containsKey('erased') && erased is! List) 'erased': erased,
        ..._unknown(json, const {'origin', 'strokes', 'erased'}),
      },
    );
  }

  Stroke _decodeStroke(Object? s) {
    if (s is! Map) throw const FormatException('not a stroke');
    final pts = s['pts'];
    if (pts is! List || pts.isEmpty || pts.length % 4 != 0) {
      throw const FormatException('bad stroke points');
    }
    final t0 = s['t0'] as num?;
    return Stroke(
      id: s['id'] as String,
      tool: s['tool'] as String? ?? 'pen',
      color: int.parse((s['color'] as String).substring(1), radix: 16),
      size: (s['size'] as num).toDouble(),
      hasPressure: s['pressure'] == true,
      t0: t0?.toInt() ?? 0,
      points: Float64List.fromList([
        for (final v in pts) (v as num).toDouble(),
      ]),
      kept: {
        if (s.containsKey('tool') && s['tool'] == null) 'tool': null,
        if (s.containsKey('pressure') && s['pressure'] is! bool) 'pressure': s['pressure'],
        if (s.containsKey('t0') && t0 != t0?.toInt()) 't0': t0,
        if (s.containsKey('t0') && t0 == null) 't0': null,
        ..._unknown(s, const {'id', 'tool', 'color', 'size', 'pressure', 't0', 'pts'}),
      },
    );
  }

  static Map<String, Object?> _encodeStroke(Stroke s) => {
    'id': s.id,
    'tool': s.tool,
    'color': '#${s.color.toRadixString(16).padLeft(8, '0')}',
    'size': _num(s.size),
    'pressure': s.hasPressure,
    't0': s.t0,
    'pts': [
      for (var i = 0; i < s.length; i++) ...[
        _round(s.x(i), 10),
        _round(s.y(i), 10),
        _round(s.pressure(i), 100),
        s.time(i).round(),
      ],
    ],
    ...s.kept, // a known key keeps its place
  };

  @override
  Object? encode(DrawingData data) => {
    'origin': [_num(data.originX), _num(data.originY)],
    'strokes': [for (final s in data.strokes) _encodeStroke(s)],
    if (data.erased.isNotEmpty) 'erased': (data.erased.toList()..sort()),
    ...data.kept,
  };

  /// A drawing has no text.
  @override
  String snapshotText(DrawingData data) => '';

  /// Not while it holds something this version doesn't know: an empty box is
  /// removed without asking.
  @override
  bool isEmpty(DrawingData data) => data.strokes.isEmpty && data.kept.isEmpty;

  /// No handwriting recognition yet: the AI only learns there is a drawing.
  @override
  AiExposure aiExposure(DrawingData data) => const AiPlaceholder('Drawing');

  /// Strokes merge as a union (0020), minus every stroke either side erased.
  /// Content coordinates don't depend on [DrawingData.origin] (only the
  /// box's anchor does), so the strokes need no conversion; [mine]'s origin
  /// is kept, and [mergeFrame] fits it to the merged bounds.
  ///
  /// A stroke both sides have with other content, and every value written back
  /// as it is stored ([DrawingData.kept]), is the side's that changed it. Both
  /// changed it differently: a conflict.
  @override
  MergeResult<DrawingData> merge(
    DrawingData base,
    DrawingData mine,
    DrawingData theirs,
  ) {
    final erased = {...mine.erased, ...theirs.erased};
    final baseById = {for (final s in base.strokes) s.id: s};
    final byId = {for (final s in theirs.strokes) s.id: s};
    for (final s in mine.strokes) {
      final other = byId[s.id];
      if (other != null && !erased.contains(s.id) && !_sameStroke(s, other)) {
        final was = baseById[s.id];
        if (was == null) return const Conflicted();
        if (_sameStroke(s, was)) continue; // theirs changed it
        if (!_sameStroke(other, was)) return const Conflicted();
      }
      byId[s.id] = s;
    }
    byId.removeWhere((id, _) => erased.contains(id));

    final kept = <String, Object?>{};
    for (final key in {...mine.kept.keys, ...theirs.kept.keys}) {
      if (key == 'erased') continue;
      final m = _valueAt(mine.kept, key), t = _valueAt(theirs.kept, key), b = _valueAt(base.kept, key);
      final ({Object? json})? value;
      if (_sameValue(m, t) || _sameValue(t, b)) {
        value = m;
      } else if (_sameValue(m, b)) {
        value = t;
      } else {
        return const Conflicted();
      }
      if (value != null) kept[key] = value.json;
    }

    // Two lists of erased ids are a union. A stored `erased` that isn't a list
    // can't be joined with anything.
    if (mine.storedErased == null && theirs.storedErased == null) {
      return _noted(base, mine, theirs, mine.copyWith(strokes: byId.values, erased: erased, kept: kept));
    }
    final DrawingData from;
    if (_sameErased(mine, theirs) || _sameErased(theirs, base)) {
      from = mine;
    } else if (_sameErased(mine, base)) {
      from = theirs;
    } else {
      return const Conflicted();
    }
    if (from.storedErased case final stored?) kept['erased'] = stored.json;
    return _noted(base, mine, theirs, mine.copyWith(strokes: byId.values, erased: from.erased, kept: kept));
  }

  static Merged<DrawingData> _noted(DrawingData base, DrawingData mine, DrawingData theirs, DrawingData merged) {
    MergeNotes.add((base: base, mine: mine, theirs: theirs, merged: merged));
    return Merged(merged);
  }

  static bool _sameStroke(Stroke a, Stroke b) => identical(a, b) || _jsonEquals(_encodeStroke(a), _encodeStroke(b));

  static bool _sameErased(DrawingData a, DrawingData b) =>
      _sameValue(a.storedErased, b.storedErased) &&
      a.erased.length == b.erased.length &&
      a.erased.containsAll(b.erased);

  /// The origin and the frame belong together.
  @override
  bool get fitsFrame => true;

  /// Merges the anchor (where content zero is on the page: position plus
  /// origin), taken whole from one side, and per axis the frame (the box's edges
  /// in content coordinates). A move changes only the anchor; growing or
  /// cropping the box changes the frame. Position and origin taken from
  /// different sides would shift the ink.
  ///
  /// Null when no side changed the origin or the strokes: plain moves and
  /// resizes are last write wins (0051).
  @override
  ({DrawingData data, Bounds bounds})? mergeFrame({
    required DrawingData base,
    required Bounds baseBounds,
    required DrawingData mine,
    required Bounds mineBounds,
    required DrawingData theirs,
    required Bounds theirsBounds,
    required DrawingData merged,
    required Bounds mergedBounds,
    required bool positionFromLayout,
  }) {
    if (!_inkChanged(base, mine) && !_inkChanged(base, theirs)) return null;
    final old = {for (final s in base.strokes) s.id};
    final added = {
      for (final s in merged.strokes)
        if (!old.contains(s.id)) s.id,
    };
    final (mineX, mineY) = _shownInk(mine, mineBounds, added);
    final (theirsX, theirsY) = _shownInk(theirs, theirsBounds, added);
    final bx = _Axis(baseBounds.x, baseBounds.width, base.originX);
    final by = _Axis(baseBounds.y, baseBounds.height, base.originY);
    final mx = _Axis(mineBounds.x, mineBounds.width, mine.originX, mineX);
    final my = _Axis(mineBounds.y, mineBounds.height, mine.originY, mineY);
    final tx = _Axis(theirsBounds.x, theirsBounds.width, theirs.originX, theirsX);
    final ty = _Axis(theirsBounds.y, theirsBounds.height, theirs.originY, theirsY);

    // One side's place is taken whole: the side the layout's rules placed the
    // box by, else mine if it moved the ink on either axis, else theirs.
    final bool mineMoved;
    if (positionFromLayout && mx.position != tx.position) {
      mineMoved = mergedBounds.x == mx.position;
    } else if (positionFromLayout && my.position != ty.position) {
      mineMoved = mergedBounds.y == my.position;
    } else {
      mineMoved = !_equal(mx.anchor, bx.anchor) || !_equal(my.anchor, by.anchor);
    }
    final x = _mergeAxis(bx, mx, tx, (mineMoved ? mx : tx).anchor);
    final y = _mergeAxis(by, my, ty, (mineMoved ? my : ty).anchor);
    return (
      data: merged.copyWith(originX: x.origin, originY: y.origin),
      bounds: Bounds(x.position, y.position, x.size, y.size),
    );
  }

  static bool _inkChanged(DrawingData base, DrawingData side) {
    if (side.originX != base.originX || side.originY != base.originY) return true;
    final ids = {for (final s in base.strokes) s.id};
    return side.strokes.length != ids.length || side.strokes.any((s) => !ids.contains(s.id));
  }

  /// The extent on each axis, in content coordinates, of the strokes of [d]
  /// in [ids] with the pen's padding, as far as the box at [bounds] shows them:
  /// a stroke its own side cropped stays cropped.
  static ((double, double)?, (double, double)?) _shownInk(DrawingData d, Bounds bounds, Set<String> ids) {
    final left = -d.originX, top = -d.originY;
    final right = left + bounds.width, bottom = top + bounds.height;
    (double, double)? x, y;
    for (final s in d.strokes) {
      if (!ids.contains(s.id)) continue;
      final (l, t, r, b) = s.extent;
      final half = s.size / 2;
      if (l - half >= right || r + half <= left || t - half >= bottom || b + half <= top) continue;
      final pad = half + strokePadding;
      final x0 = math.max(l - pad, left), x1 = math.min(r + pad, right);
      final y0 = math.max(t - pad, top), y1 = math.min(b + pad, bottom);
      x = x == null ? (x0, x1) : (math.min(x.$1, x0), math.max(x.$2, x1));
      y = y == null ? (y0, y1) : (math.min(y.$1, y0), math.max(y.$2, y1));
    }
    return (x, y);
  }

  /// One axis of [mergeFrame]: the frame, placed at [anchor].
  static _Axis _mergeAxis(_Axis base, _Axis mine, _Axis theirs, double anchor) {
    // An edge is the side's that changed it; when both grew it, the outer one;
    // else mine.
    final double near;
    if (_equal(mine.near, base.near)) {
      near = theirs.near;
    } else if (theirs.near < base.near && mine.near < base.near) {
      near = math.min(mine.near, theirs.near);
    } else {
      near = mine.near;
    }
    final double far;
    if (_equal(mine.far, base.far)) {
      far = theirs.far;
    } else if (theirs.far > base.far && mine.far > base.far) {
      far = math.max(mine.far, theirs.far);
    } else {
      far = mine.far;
    }
    // Edges from two sides can cross: mine then.
    var (from, to) = far > near ? (near, far) : (mine.near, mine.far);
    for (final ink in [mine.added, theirs.added]) {
      if (ink == null) continue;
      from = math.min(from, ink.$1);
      to = math.max(to, ink.$2);
    }

    // Bounds are whole pixels: round outwards, and let the origin take up the
    // difference so the ink doesn't shift.
    final start = _snap(anchor + from).floorToDouble();
    final end = _snap(anchor + to).ceilToDouble();
    return _Axis(start, end - start, anchor - start);
  }

  static bool _equal(double a, double b) => (a - b).abs() < 1e-6;

  static double _snap(double v) => _equal(v, v.roundToDouble()) ? v.roundToDouble() : v;

  static num _num(double v) => v == v.roundToDouble() ? v.toInt() : v;

  static num _round(double v, int precision) =>
      _num((v * precision).roundToDouble() / precision);
}

/// One axis of a drawing box: its [position] on the page, its [size], its
/// [origin], and the extent of the ink [added] since the base.
final class _Axis {
  const _Axis(this.position, this.size, this.origin, [this.added]);

  final double position;
  final double size;
  final double origin;
  final (double, double)? added;

  /// Where content zero is on the page.
  double get anchor => position + origin;

  /// The box's edges in content coordinates.
  double get near => -origin;
  double get far => size - origin;
}

/// A diff to a drawing for page undo: strokes to add, stroke ids to remove,
/// and optionally a new origin. Removing records the ids as erased; adding
/// clears them.
final class StrokeEdit implements BoxEdit {
  const StrokeEdit({this.add = const [], this.remove = const {}, this.origin, this.storedErased});

  final List<Stroke> add;
  final Set<String> remove;
  final (double, double)? origin;

  /// The stored `erased` that recording erased ids replaced
  /// ([DrawingData.storedErased]), put back once no id is left.
  final ({Object? json})? storedErased;

  @override
  (Object?, BoxEdit) apply(Object? data) {
    final d = data! as DrawingData;
    final removed = [
      for (final s in d.strokes)
        if (remove.contains(s.id)) s,
    ];
    final addIds = {for (final s in add) s.id};
    final next = d.copyWith(
      originX: origin?.$1,
      originY: origin?.$2,
      strokes: [
        for (final s in d.strokes)
          if (!remove.contains(s.id) && !addIds.contains(s.id)) s,
        ...add,
      ],
      erased: {...d.erased.difference(addIds), ...remove},
      kept: {...d.kept, if (storedErased case final stored?) 'erased': stored.json},
    );
    final inverse = StrokeEdit(
      storedErased: d.storedErased,
      add: removed,
      remove: addIds,
      origin: origin == null ? null : (d.originX, d.originY),
    );
    return (next, inverse);
  }
}
