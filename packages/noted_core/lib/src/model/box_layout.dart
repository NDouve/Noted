// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.


import '../json/raw_json.dart';
import 'ids.dart';

/// The page header value (`"layout": "managed"`) that turns the managed layout
/// on. Absent or any other value is freeform.
const String managedLayoutValue = 'managed';

/// The grid of a managed page: 12 columns of 74 px with 24 px gutters, origin
/// (0, 0), so column `c` starts at `x = 98c`.
const int layoutColumns = 12;
const double layoutColumnWidth = 74;
const double layoutGutter = 24;

/// The vertical gap between boxes and the unit `y` is rounded to.
const double layoutRowGap = 24;
const double layoutUnit = 8;

/// The `x` of column [col].
double layoutColumnX(int col) => col * (layoutColumnWidth + layoutGutter);

/// The width of [span] columns.
double layoutSpanWidth(int span) =>
    span * layoutColumnWidth + (span - 1) * layoutGutter;

/// Where on the grid the layout puts a box: full width, the main column or the
/// side column.
enum LayoutArea {
  full(0, layoutColumns),
  main(0, 8),
  side(8, 4);

  const LayoutArea(this.col, this.span);

  final int col;
  final int span;

  double get x => layoutColumnX(col);
  double get width => layoutSpanWidth(span);

  /// The area a box at [x] belongs to: main when `x < 784`, else side.
  static LayoutArea fromX(double x) => x < 784 ? main : side;

  /// The area named [name] (`full`, `main`, `side`), or null.
  static LayoutArea? parse(String? name) {
    for (final a in values) {
      if (a.name == name) return a;
    }
    return null;
  }

  /// The area whose columns are exactly [col] and [span], or null.
  static LayoutArea? of(int col, int span) {
    for (final a in values) {
      if (a.col == col && a.span == span) return a;
    }
    return null;
  }
}

/// A box's `noted.layout`: `{"col":0-11,"span":1-12,"order":"<key>","pinned":true?}`.
///
/// Present on a well-formed box means the layout placed the box and owns its
/// position; absent (or malformed) means the box is held and never moved.
/// Unknown keys are kept as written.
final class BoxLayout {
  const BoxLayout._(this.raw, this.col, this.span, this.order, this.pinned);

  /// A layout of [area] with the order key [order].
  factory BoxLayout({
    required LayoutArea area,
    required String order,
    bool pinned = false,
  }) => BoxLayout.columns(col: area.col, span: area.span, order: order, pinned: pinned);

  /// A layout of [span] columns from [col].
  factory BoxLayout.columns({
    required int col,
    required int span,
    required String order,
    bool pinned = false,
  }) {
    assert(isValidOrderKey(order));
    final o = RawObject([
      ('col', RawJson.encode(col)),
      ('span', RawJson.encode(span)),
      ('order', RawJson.encode(order)),
      if (pinned) ('pinned', const RawJson.trusted('true')),
    ]);
    return BoxLayout._(o, col, span, order, pinned);
  }

  /// Reads a `layout` value, or returns null if it is malformed: not an
  /// object, `col` or `span` out of range or `col + span > 12`, or `order` not
  /// a valid key.
  static BoxLayout? tryRead(RawJson? raw) {
    if (raw == null || !raw.isObject) return null;
    final RawObject o;
    try {
      o = RawObject.parse(raw.text);
    } on FormatException {
      return null;
    }
    final col = o.integer('col');
    final span = o.integer('span');
    final order = o.string('order');
    if (col == null || span == null || order == null) return null;
    if (col < 0 || col >= layoutColumns || span < 1 || span > layoutColumns || col + span > layoutColumns) return null;
    if (!isValidOrderKey(order)) return null;
    // `col` and `span` must be integers as written (not 1.5).
    if (o['col']!.text.contains('.') || o['span']!.text.contains('.')) return null;
    return BoxLayout._(o, col, span, order, o['pinned']?.text == 'true');
  }

  /// The object with every key as stored, unknown ones included.
  final RawObject raw;

  final int col;
  final int span;

  /// The box's place in the flow.
  final String order;

  /// Held by the layout: it keeps its column and order but is never moved.
  final bool pinned;

  /// The `x` the columns give.
  double get x => layoutColumnX(col);

  /// The width the columns give.
  double get width => layoutSpanWidth(span);

  /// Whether this layout covers a column that [other] covers.
  bool sharesColumn(BoxLayout other) => col < other.col + other.span && other.col < col + span;

  /// The area these columns are, or null for another column range.
  LayoutArea? get area => LayoutArea.of(col, span);

  RawJson toRaw() => raw.toRaw();

  /// This layout with [area]'s columns. Order and pin are kept.
  BoxLayout withArea(LayoutArea area) => _with(
    raw.set('col', RawJson.encode(area.col)).set('span', RawJson.encode(area.span)),
  );

  /// Whether the box's height is a writer's estimate, not a measurement
  /// (`"estimated": true`): the first measurement on open may shrink it and
  /// removes the marker.
  bool get estimated => raw['estimated']?.text == 'true';

  BoxLayout withEstimated(bool value) => _with(
    value ? raw.set('estimated', const RawJson.trusted('true')) : raw.remove('estimated'),
  );

  BoxLayout withOrder(String key) => _with(raw.set('order', RawJson.encode(key)));

  BoxLayout withPinned(bool value) => _with(
    value ? raw.set('pinned', const RawJson.trusted('true')) : raw.remove('pinned'),
  );

  BoxLayout _with(RawObject o) => tryRead(o.toRaw())!;

  @override
  bool operator ==(Object other) => other is BoxLayout && other.toRaw() == toRaw();

  @override
  int get hashCode => toRaw().hashCode;

  @override
  String toString() => 'BoxLayout(${toRaw().text})';
}

// ---------------------------------------------------------------------------
// Order keys.

const String _alphabet = '0123456789abcdefghijklmnopqrstuvwxyz';

int _digit(String s, int i) => _alphabet.indexOf(s[i]);

/// Whether [key] is a valid order key: one or more of `0-9a-z`.
bool isValidOrderKey(String key) {
  if (key.isEmpty) return false;
  for (var i = 0; i < key.length; i++) {
    if (_digit(key, i) < 0) return false;
  }
  return true;
}

/// Orders two keys: by UTF-16 code unit, a key that is a prefix of the other
/// first.
int compareOrderKeys(String a, String b) => a.compareTo(b);


/// A new order key strictly between [before] (null: the start) and [after]
/// (null: the end).
///
/// A fractional midpoint plus a random four-character suffix, so two devices
/// inserting in the same gap get distinct keys. When [before] does not sort
/// before [after] (equal keys from a tie) the key follows [before].
String orderKeyBetween(String? before, String? after, {int Function(int max)? nextInt}) {
  final a = before ?? '';
  final b = (after != null && compareOrderKeys(a, after) < 0) ? after : null;
  final next = nextInt ?? secureRandomInt;
  final core = _midpoint(a, b);
  final suffix = StringBuffer();
  for (var i = 0; i < 4; i++) {
    // The last character is never `0`, so no key ends in the lowest digit.
    suffix.write(_alphabet[1 + next(_alphabet.length - 1)]);
  }
  return '$core$suffix';
}

// A key core with a < core < b (b null: unbounded) that is not a prefix of b,
// so appending any suffix keeps it below b.
String _midpoint(String a, String? b) {
  final out = StringBuffer();
  var bounded = b != null;
  for (var i = 0;; i++) {
    final da = i < a.length ? _digit(a, i) : -1;
    final int db;
    if (!bounded) {
      db = _alphabet.length;
    } else if (i < b!.length) {
      db = _digit(b, i);
    } else {
      // b is a prefix of what we built: nothing lies between. Only reachable
      // for keys that end in `0`; step above a instead.
      bounded = false;
      continue;
    }
    if (da == db) {
      out.write(_alphabet[da]);
      continue;
    }
    if (db - da > 1) {
      out.write(_alphabet[(da + db) ~/ 2]);
      return out.toString();
    }
    if (da < 0) {
      out.write(_alphabet[db]); // db is 0: follow b's digit
    } else {
      out.write(_alphabet[da]);
      bounded = false;
    }
  }
}
