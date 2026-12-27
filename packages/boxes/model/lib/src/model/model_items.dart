// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert' show base64Decode, base64Encode;
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:noted_core/noted_core.dart' show NotedLinkKind, isBoxPicture, parseNotedLink;

import 'json_value.dart';
import 'model_camera.dart';
import 'model_data_limits.dart';
import 'model_data_text.dart';
import 'model_geometry.dart';
import 'model_mesh.dart';

/// How far apart two points are, in their unit.
double modelDistance(ModelPoint a, ModelPoint b) {
  final x = (a.x - b.x).abs(), y = (a.y - b.y).abs(), z = (a.z - b.z).abs();
  // Divided by the longest first, so no square is too large or too small.
  final most = math.max(x, math.max(y, z));
  if (most == 0 || !most.isFinite) return most;
  return most * math.sqrt((x / most) * (x / most) + (y / most) * (y / most) + (z / most) * (z / most));
}

bool _isPoint(ModelPoint point) => point.x.isFinite && point.y.isFinite && point.z.isFinite;

/// Null for what isn't three finite numbers.
ModelPoint? readPoint(Object? json) => switch (json) {
  [final num x, final num y, final num z] => switch ((x: x.toDouble(), y: y.toDouble(), z: z.toDouble())) {
    final point when _isPoint(point) => point,
    _ => null,
  },
  _ => null,
};

/// Null for a point that isn't finite.
List<num>? pointJson(ModelPoint point) =>
    _isPoint(point) ? [jsonNumber(point.x), jsonNumber(point.y), jsonNumber(point.z)] : null;

/// The background of the drawing; the name is the value in the data. None is
/// the theme's.
enum ModelBackground {
  light,
  dark;

  static ModelBackground? tryParse(Object? json) => values.where((background) => background.name == json).firstOrNull;
}

/// A view of a model that was kept.
final class ModelView {
  const ModelView._(this.turn, this.center, this.span, this.aspect);

  /// Null for numbers that aren't a view: [turn] has the length 1, to a
  /// thousandth, and [span] is above 0. An [aspect] that is no number from
  /// 1:100 to 100:1 is left out.
  static ModelView? tryOf({
    required ModelTurn turn,
    required ModelPoint center,
    required double span,
    double? aspect,
  }) {
    final length = math.sqrt(turn.x * turn.x + turn.y * turn.y + turn.z * turn.z + turn.w * turn.w);
    // Neither holds for a NaN.
    final isTurn = (length - 1).abs() <= 1e-3, isSpan = span > 0 && span.isFinite;
    // Neither holds for a NaN.
    final shape = aspect != null && aspect >= 1 / _mostAspect && aspect <= _mostAspect ? aspect : null;
    return isTurn && isSpan && _isPoint(center) ? ModelView._(turn, center, span, shape) : null;
  }

  static ModelView? tryRead(Object? json) {
    if (json case {
      'turn': [final num x, final num y, final num z, final num w],
      'center': final Object? middle,
      'span': final num span,
    }) {
      final center = readPoint(middle);
      if (center == null) return null;
      return tryOf(
        turn: ModelTurn.stored(x.toDouble(), y.toDouble(), z.toDouble(), w.toDouble()),
        center: center,
        span: span.toDouble(),
        aspect: switch ((json as Map)['aspect']) {
          final num aspect => aspect.toDouble(),
          _ => null,
        },
      );
    }
    return null;
  }

  final ModelTurn turn;

  /// The point in the middle of the drawing.
  final ModelPoint center;

  /// The length across the shorter side of the drawing.
  final double span;

  /// The width of that drawing over its height; null where it isn't known.
  final double? aspect;

  static const double _mostAspect = 100;

  /// The [span] of a drawing of [width] by [height] that shows all of this
  /// view in its middle, as large as it fits: [span] itself in the shape it was
  /// kept from, and in any without an [aspect].
  double spanIn(double width, double height) {
    final shape = aspect;
    if (shape == null || !(width > 0 && height > 0)) return span;
    final across = span * math.max(shape, 1), high = span * math.max(1 / shape, 1);
    return math.min(width, height) * math.max(across / width, high / height);
  }

  Map<String, Object?> toJson() => {
    'turn': [jsonNumber(turn.x), jsonNumber(turn.y), jsonNumber(turn.z), jsonNumber(turn.w)],
    'center': pointJson(center),
    'span': jsonNumber(span),
    if (aspect case final aspect?) 'aspect': jsonNumber(aspect),
  };

  @override
  bool operator ==(Object other) =>
      other is ModelView &&
      other.turn == turn &&
      other.center == center &&
      other.span == span &&
      other.aspect == aspect;

  @override
  int get hashCode => Object.hash(turn, center, span, aspect);

  @override
  String toString() => 'ModelView($turn, $center, $span, $aspect)';
}

/// What a picture of a model shows. One made for another look is out of date.
final class ModelLook {
  ModelLook({required this.fileHash, required this.view, required Iterable<String> hidden})
    : hidden = Set.unmodifiable(hidden);

  /// The content hash of the file, or null without one.
  final String? fileHash;

  /// Null for everything, fitted.
  final ModelView? view;

  /// The keys of the hidden parts.
  final Set<String> hidden;

  @override
  bool operator ==(Object other) =>
      other is ModelLook &&
      other.fileHash == fileHash &&
      other.view == view &&
      other.hidden.length == hidden.length &&
      other.hidden.containsAll(hidden);

  @override
  int get hashCode => Object.hash(fileHash, view, Object.hashAllUnordered(hidden));
}

/// The saved picture of a model: a PNG.
final class ModelPicture {
  ModelPicture._(this.bytes, this.width, this.height);

  /// Null for what isn't a PNG within the caps. Its size is read from its
  /// header; the rest isn't checked.
  static ModelPicture? tryOf(Uint8List png) {
    // The core's own check, so what the box keeps is also shown without it.
    if (!isBoxPicture(png)) return null;
    final header = ByteData.sublistView(png, 16, 24);
    final width = header.getUint32(0), height = header.getUint32(4);
    return ModelPicture._(Uint8List.fromList(png).asUnmodifiableView(), width, height);
  }

  static ModelPicture? tryRead(Object? json) {
    if (json case {'png': final String png} when base64Size(png) <= ModelDataLimits.pictureBytes) {
      try {
        return tryOf(base64Decode(png));
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  /// The bytes [text] holds, without decoding it.
  static int base64Size(String text) =>
      (text.length + 3) ~/ 4 * 3 -
      (text.endsWith('==')
          ? 2
          : text.endsWith('=')
          ? 1
          : 0);

  /// Unmodifiable.
  final Uint8List bytes;

  /// In pixels.
  final int width;
  final int height;

  Map<String, Object?> toJson() => {'png': base64Encode(bytes), 'width': width, 'height': height};
}

/// The box's link: a web address or a page.
final class ModelLink {
  const ModelLink._(this.href, this.pageId);

  /// Null for anything but one `http` or `https` address or a
  /// `noted:page/<16 hex>` link: that is never opened.
  static ModelLink? tryParse(String text) {
    final typed = text.trim();
    if (typed.length > ModelDataLimits.linkLength) return null;
    if (parseNotedLink(typed) case final link? when link.kind == NotedLinkKind.page) {
      return ModelLink._(link.href, link.id);
    }
    // Programs disagree about where the host ends at a backslash.
    if (typed.contains(RegExp(r'[\s\\]')) || typed.contains(controlCharacters) || typed.contains(directionCharacters)) {
      return null;
    }
    final uri = Uri.tryParse(typed);
    if (uri == null || !(uri.isScheme('http') || uri.isScheme('https')) || uri.host.isEmpty) return null;
    return ModelLink._(typed, null);
  }

  final String href;

  /// [href] for a text or a label: a web address without its user and
  /// password.
  String get label => href.replaceFirst(RegExp('//[^/?#]*@'), '//');

  /// The page it opens, or null for a web address.
  final String? pageId;
}

/// A part as the summary lists it.
typedef ModelSummaryPart = ({String key, String name, int triangles});

/// What was read from the file when it was added. The file is the truth; this
/// is what shows before it is read, so what can't be used of a stored one is
/// left out.
final class ModelSummary {
  /// [parts] can be every part: [toJson] keeps the first
  /// [ModelDataLimits.summaryParts] and the count.
  ModelSummary({
    this.bounds,
    this.triangles = 0,
    this.skipped = 0,
    this.parts = const [],
    int? partCount,
    this.notes = const [],
  }) : partCount = partCount ?? parts.length;

  /// Of a file as read. The bounds are over the corners a triangle uses.
  factory ModelSummary.of(ModelMesh mesh) {
    final positions = mesh.positions;
    final min = [double.infinity, double.infinity, double.infinity];
    final max = [double.negativeInfinity, double.negativeInfinity, double.negativeInfinity];
    for (final corner in mesh.corners) {
      for (var axis = 0; axis < 3; axis++) {
        final value = positions[3 * corner + axis];
        if (value < min[axis]) min[axis] = value;
        if (value > max[axis]) max[axis] = value;
      }
    }
    return ModelSummary(
      bounds: mesh.corners.isEmpty
          ? null
          : (min: (x: min[0], y: min[1], z: min[2]), max: (x: max[0], y: max[1], z: max[2])),
      triangles: mesh.triangleCount,
      skipped: mesh.skipped,
      parts: List.unmodifiable([
        for (final part in mesh.parts) (key: part.key, name: part.name, triangles: part.triangles),
      ]),
      notes: mesh.notes,
    );
  }

  factory ModelSummary.read(Object? json) {
    if (json is! Map) return ModelSummary();
    int count(Object? value) => value is int && value >= 0 ? value : 0;
    List<Object?> list(String key) => switch (json[key]) {
      final List<Object?> list => list,
      _ => const [],
    };
    final parts = [
      for (final part in list('parts').take(ModelDataLimits.summaryParts))
        if (part case {'key': final String key})
          (
            key: key,
            name: switch (part['name']) {
              final String name => name,
              _ => '',
            },
            triangles: count(part['triangles']),
          ),
    ];
    final min = readPoint(json['min']), max = readPoint(json['max']), total = count(json['partCount']);
    return ModelSummary(
      bounds: min != null && max != null && min.x <= max.x && min.y <= max.y && min.z <= max.z
          ? (min: min, max: max)
          : null,
      triangles: count(json['triangles']),
      skipped: count(json['skipped']),
      parts: List.unmodifiable(parts),
      partCount: math.max(total, parts.length),
      notes: List.unmodifiable(list('notes').whereType<String>()),
    );
  }

  /// Null when it isn't known.
  final ({ModelPoint min, ModelPoint max})? bounds;

  final int triangles;

  /// Triangles without an area, which were left out.
  final int skipped;

  /// The first parts.
  final List<ModelSummaryPart> parts;

  /// How many parts the file has.
  final int partCount;

  /// `ModelNote` codes, also ones this version doesn't know.
  final List<String> notes;

  /// The width along X, the depth along Y and the height along Z.
  ModelPoint? get size => switch (bounds) {
    (:final min, :final max) => (x: max.x - min.x, y: max.y - min.y, z: max.z - min.z),
    null => null,
  };

  Map<String, Object?> toJson() => {
    if (bounds case (:final min, :final max)) ...{'min': pointJson(min), 'max': pointJson(max)},
    'triangles': triangles,
    'skipped': skipped,
    'partCount': partCount,
    'parts': [
      for (final part in parts.take(ModelDataLimits.summaryParts))
        {'key': part.key, 'name': oneLine(part.name, ModelDataLimits.partNameLength), 'triangles': part.triangles},
    ],
    'notes': notes,
  };
}

/// An entry of `measurements`.
///
/// It is a view of its [json], which keeps the keys and the order it was read
/// with.
sealed class ModelEntry {
  ModelEntry(this.json);

  /// Unmodifiable.
  final Object? json;

  /// Whether JSON can write it: a file can hold `1e999`, which it can't.
  late final bool isWritable = isJsonWritable(json);
}

/// Why this version can't use an entry; [notAList] is about the whole of
/// `measurements`, and [hiddenNotAList] about `hidden`.
enum ModelUnusableReason { notAList, hiddenNotAList, notAnObject, noId, repeatedId, badValue }

/// An entry this version can't use, kept as it was read. It has no address but
/// its place in the list, and can only be deleted.
final class UnusableModelEntry extends ModelEntry {
  UnusableModelEntry(super.json, this.reason);

  final ModelUnusableReason reason;

  /// The usable entry's id it repeats, or null.
  String? get repeats => switch (json) {
    {'id': final String id} when reason == ModelUnusableReason.repeatedId => id,
    _ => null,
  };
}

/// Two points of the model and the straight line between them.
final class ModelMeasurement extends ModelEntry {
  ModelMeasurement._(super.json, this.id, this.a, this.b);

  final String id;
  final ModelPoint a;
  final ModelPoint b;

  /// In the file's unit.
  double get distance => modelDistance(a, b);
}

/// Reads an entry of `measurements`. [taken] holds the ids read before it, and
/// gets this one's when the entry is usable.
ModelEntry readEntry(Object? json, Set<String> taken) {
  if (json is! Map<String, Object?>) return UnusableModelEntry(json, ModelUnusableReason.notAnObject);
  final id = json['id'];
  if (id is! String || id.isEmpty) return UnusableModelEntry(json, ModelUnusableReason.noId);
  final a = readPoint(json['a']), b = readPoint(json['b']);
  if (a == null || b == null) return UnusableModelEntry(json, ModelUnusableReason.badValue);
  return taken.add(id) ? ModelMeasurement._(json, id, a, b) : UnusableModelEntry(json, ModelUnusableReason.repeatedId);
}
