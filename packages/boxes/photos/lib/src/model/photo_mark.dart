// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'photo_measure.dart';
import 'photo_point.dart';
import 'photos_limits.dart';

/// What a mark is; the name is the kind in the data.
enum MarkKind {
  /// A numbered place.
  pin(1),

  /// Its head is at the second point.
  arrow(2),
  line(2),

  /// A path of 2 or more points, drawn by hand or corner by corner.
  outline(2),

  /// A place whose label is the text.
  text(1);

  const MarkKind(this.points);

  /// How many points it has; an outline has at least as many.
  final int points;

  /// Whether it has a length, and so can be followed.
  bool get isMeasured => this == line || this == outline;

  bool takes(int count) => this == outline ? count >= points : count == points;
}

/// The colors of a mark; the name is the one in the data.
enum MarkColor { red, orange, yellow, green, blue, white }

/// A mark on a photo. A view of its [json]: a change makes a new one.
final class PhotoMark {
  PhotoMark._(this.json, this.id, this.kind, this.points, this.color);

  /// Unmodifiable.
  final Map<String, Object?> json;

  final String id;
  final MarkKind kind;

  /// In the photo's pixels.
  final List<PhotoPoint> points;
  final MarkColor color;

  /// The number of a pin, 0 for any other mark.
  int get number => kind == MarkKind.pin ? json['number']! as int : 0;

  /// Whether an outline goes back to its first point.
  bool get isClosed => kind == MarkKind.outline && json['closed'] == true;

  /// Empty when it has none. Of a text mark, its text.
  String get label => json['label'] as String? ?? '';

  /// The id in the data of what it follows. It may name nothing:
  /// `PhotosData.trackOf` knows.
  String? get trackId => kind.isMeasured ? json['track'] as String? : null;

  /// The length in photo pixels; 0 for a mark without one.
  late final double pixels = kind.isMeasured ? pathLength(points, closed: isClosed) : 0;
}

/// What was made of each mark's JSON: an edit reads only what it changed.
final Expando<Object> _read = Expando();

/// The mark [json] is, or null when it can't be used.
PhotoMark? readMark(Map<String, Object?> json) {
  final known = _read[json];
  if (known != null) return known is PhotoMark ? known : null;
  final mark = _markOf(json);
  _read[json] = mark ?? false;
  return mark;
}

PhotoMark? _markOf(Map<String, Object?> json) {
  final id = json['id'], points = json['points'], number = json['number'], color = json['color'];
  final label = json['label'], closed = json['closed'], track = json['track'];
  final kind = MarkKind.values.asNameMap()[json['kind']];
  final shown = json.containsKey('color') ? MarkColor.values.asNameMap()[color] : MarkColor.red;
  if (id is! String || kind == null || shown == null || points is! List || !kind.takes(points.length)) return null;
  if (label is! String? || closed is! bool? || track is! String?) return null;
  if (kind == MarkKind.pin && (number is! int || number < 1 || number > PhotosLimits.pinNumber)) return null;
  if (kind == MarkKind.text && (label ?? '').trim().isEmpty) return null;
  final read = <PhotoPoint>[];
  for (final point in points) {
    final at = readPoint(point);
    if (at == null) return null;
    read.add(at);
  }
  return PhotoMark._(json, id, kind, List.unmodifiable(read), shown);
}
