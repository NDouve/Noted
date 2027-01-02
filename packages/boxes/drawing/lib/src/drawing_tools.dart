// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'drawing_codec.dart';
import 'drawing_module.dart';
import 'merge_notes.dart';
import 'stroke_render.dart';

/// A stroke that starts this close to a drawing box (page pixels) is added
/// to that box instead of starting a new one. To be tuned by hand.
const double joinDistance = 32;

/// Eraser radius in screen pixels, whatever the zoom.
const double eraserRadius = 10;

/// The pen's color and size, chosen in the toolbar.
class PenSettings extends ChangeNotifier {
  /// The pen swatches as stored: default ink and the four `ink-*` tokens.
  static final List<int> colors = [
    defaultInkValue,
    DesignColors.light.inkBlue.toARGB32(),
    DesignColors.light.inkOrange.toARGB32(),
    DesignColors.light.inkGreen.toARGB32(),
    DesignColors.light.inkPurple.toARGB32(),
  ];
  static const List<double> sizes = [2, 4, 8];

  int _color = colors.first;
  double _size = sizes[1];

  int get color => _color;
  double get size => _size;

  set color(int value) {
    _color = value;
    notifyListeners();
  }

  set size(double value) {
    _size = value;
    notifyListeners();
  }
}

/// A drawing box on the page with its decoded data and coordinate frame.
typedef _Drawing = (BoxRecord box, DrawingData data, DrawingFrame frame);

/// Drawing boxes this device can run, topmost first. While Focus view is on,
/// only the box it shows: the others are hidden, so no tool reaches them.
Iterable<_Drawing> _drawings(DrawingModule module, CanvasController c) sync* {
  final nodes = c.page.nodes;
  for (var i = nodes.length - 1; i >= 0; i--) {
    final n = nodes[i];
    if (n is! BoxRecord || n.typeId != DrawingCodec.id) continue;
    if (c.focusViewId != null && n.id != c.focusViewId) continue;
    if (c.disallowedTypes.contains(n.typeId)) continue; // never decoded (0111)
    // A sealed box takes no strokes and loses none (task 6): a stroke over
    // it makes a new box.
    if (n.isSealed) continue;
    final r = c.modules.codecs.resolve(n);
    if (r is! LiveBox) continue;
    final data = r.data! as DrawingData;
    final rect = n.bounds.rect;
    final (min, max) = scrollRange(data, rect.size);
    final s = module.scrollOf(n.id).value;
    final scroll = Offset(
      s.dx.clamp(min.dx, max.dx),
      s.dy.clamp(min.dy, max.dy),
    );
    yield (n, data, DrawingFrame(rect, data, scroll));
  }
}

/// The pen: ink anywhere (0016). A stroke goes into the drawing box it
/// starts in or near, which grows to fit it; otherwise it starts a new
/// drawing box, which may overlap other boxes (0024). In Focus view it always
/// goes into the drawing shown, and nowhere if that one is sealed.
class PenTool extends CanvasTool {
  PenTool(this.module);

  final DrawingModule module;

  @override
  String get id => 'noted.drawing.pen';
  @override
  String get label => 'Pen';
  @override
  StylusRole get stylusRole => StylusRole.pen;
  @override
  IconData get icon => Icons.edit_rounded;
  @override
  LogicalKeyboardKey? get shortcut => LogicalKeyboardKey.keyP;

  @override
  ToolSession? start(ToolContext context, ToolPointer pointer) {
    String? target;
    final focused = context.controller.focusViewId != null;
    if (focused && _drawings(module, context.controller).isEmpty) return null;
    for (final (box, _, _) in _drawings(module, context.controller)) {
      if (focused || box.bounds.rect.inflate(joinDistance).contains(pointer.position)) {
        target = box.id;
        break;
      }
    }
    return _PenSession(module, context, pointer, target);
  }
}

class _PenSession extends ToolSession {
  _PenSession(this.module, this.context, ToolPointer first, this.target)
    : color = module.settings.color,
      size = module.settings.size,
      hasPressure = first.pressure != null,
      startTime = first.time,
      startedAt = DateTime.now().millisecondsSinceEpoch {
    _add(first);
  }

  final DrawingModule module;
  final ToolContext context;
  final String? target;
  final int color;
  final double size;
  final bool hasPressure;
  final Duration startTime;
  final int startedAt;

  /// Page coordinates, four values per point as in [Stroke.points]. Every
  /// sample is kept: none are dropped or merged.
  final List<double> _points = [];

  void _add(ToolPointer p) {
    _points
      ..add(p.position.dx)
      ..add(p.position.dy)
      ..add(p.pressure ?? 0.5)
      ..add((p.time - startTime).inMicroseconds / 1000);
  }

  @override
  void update(ToolPointer pointer) {
    _add(pointer);
    context.repaintOverlay();
  }

  @override
  void paint(Canvas canvas, double scale) {
    final path = strokeOutline(
      _points,
      size: size,
      hasPressure: hasPressure,
      complete: false,
    );
    canvas.drawPath(path, Paint()..color = displayInkColor(color, context.brightness));
  }

  @override
  void cancel() {}

  @override
  void end() {
    final c = context.controller;
    // The type was disallowed during the stroke: it goes nowhere, neither into
    // its box nor into a new one (0111).
    if (c.disallowedTypes.contains(DrawingCodec.id)) return;
    var minX = double.infinity, minY = double.infinity;
    var maxX = -double.infinity, maxY = -double.infinity;
    for (var i = 0; i < _points.length; i += 4) {
      minX = math.min(minX, _points[i]);
      maxX = math.max(maxX, _points[i]);
      minY = math.min(minY, _points[i + 1]);
      maxY = math.max(maxY, _points[i + 1]);
    }
    // The ink's page extent, padded for the stroke's width, on whole pixels.
    final pad = size / 2 + strokePadding;
    final ink = Rect.fromLTRB(
      (minX - pad).floorToDouble(),
      (minY - pad).floorToDouble(),
      (maxX + pad).ceilToDouble(),
      (maxY + pad).ceilToDouble(),
    );

    _Drawing? into;
    if (target != null) {
      for (final d in _drawings(module, c)) {
        if (d.$1.id == target) into = d;
      }
    }

    Stroke strokeIn(Offset Function(Offset) toContent) {
      final pts = Float64List.fromList(_points);
      for (var i = 0; i < pts.length; i += 4) {
        final p = toContent(Offset(pts[i], pts[i + 1]));
        pts[i] = p.dx;
        pts[i + 1] = p.dy;
      }
      return Stroke(
        id: newId(),
        points: pts,
        color: color,
        size: size,
        hasPressure: hasPressure,
        t0: startedAt,
      );
    }

    const codec = DrawingCodec();
    if (into == null) {
      final stroke = strokeIn((p) => p - ink.topLeft);
      // Stamped with the device and time like any other content write.
      final at = c.deviceName == null ? null : DateTime.now().millisecondsSinceEpoch;
      final box = commitBox(
        createBox(codec, ink.bounds),
        codec,
        DrawingData(strokes: [stroke]),
        device: c.deviceName,
        at: at,
      );
      c.insertBox(box);
      return;
    }

    final (box, data, frame) = into;
    final stroke = strokeIn(frame.toContent);
    // Grow the box to fit the stroke. Growing left or up moves the box's
    // corner; shifting the origin by the same amount keeps every stroke
    // where it was on the page.
    final old = box.bounds.rect;
    final grown = old.expandToInclude(ink);
    final dx = old.left - grown.left;
    final dy = old.top - grown.top;
    final moved = dx != 0 || dy != 0;
    c.editBox(
      box.id,
      data.copyWith(
        originX: data.originX + dx,
        originY: data.originY + dy,
        strokes: [...data.strokes, stroke],
      ),
      bounds: grown == old ? null : grown.bounds,
      undo: StrokeEdit(
        remove: {stroke.id},
        origin: moved ? (data.originX, data.originY) : null,
      ),
    );
  }
}

/// The stroke eraser: removes whole strokes it touches. One drag is one
/// undo step, with the drawing boxes it left without strokes, which are deleted.
class EraserTool extends CanvasTool {
  EraserTool(this.module);

  final DrawingModule module;

  @override
  String get id => 'noted.drawing.eraser';
  @override
  String get label => 'Eraser';
  @override
  StylusRole get stylusRole => StylusRole.eraser;
  @override
  IconData get icon => Icons.layers_clear_rounded;
  @override
  LogicalKeyboardKey? get shortcut => LogicalKeyboardKey.keyE;

  @override
  ToolSession? start(ToolContext context, ToolPointer pointer) =>
      _EraserSession(module, context, pointer.position);
}

class _EraserSession extends ToolSession {
  _EraserSession(this.module, this.context, Offset start) : _at = start {
    _notes = MergeNotes(_noteMerge);
    _erase(start, start);
  }

  final DrawingModule module;
  final ToolContext context;
  Offset _at;

  /// Strokes erased in this drag, by box and id, for one undo step at the end.
  final Map<String, Map<String, Stroke>> _erased = {};

  /// Each touched box as it was before this drag, and as the drag last left it.
  final Map<String, BoxRecord> _before = {};
  final Map<String, CanvasNode?> _left = {};

  /// The touched boxes that something else changed since: another device moved
  /// one, drew in it, and so on. Such a box is never deleted, for Undo couldn't
  /// put it back as it was before the drag.
  final Set<String> _changed = {};

  /// The strokes of each box that were erased here and that another device erased
  /// too, or may have: Undo refuses them. What only this drag erased comes back.
  final Map<String, Set<String>> _inDoubt = {};

  /// Each touched box as [_look] last saw it or the drag last left it.
  final Map<String, BoxRecord> _seen = {};

  /// The merges made from a touched box during this drag, each with the revision
  /// the box had: the result has it as its base, which tells an applied one.
  final Map<String, List<(String, MergeNote)>> _merges = {};
  late final MergeNotes _notes;

  void _noteMerge(MergeNote note) {
    _look(); // what the page has now, before the result of this merge hides it
    for (final MapEntry(key: id, value: box) in _seen.entries) {
      final rev = box.rev;
      final data = _read(box);
      if (rev != null && data != null && sameStrokeIds(data, note.mine)) (_merges[id] ??= []).add((rev, note));
    }
  }

  DrawingData? _read(BoxRecord box) {
    final c = context.controller;
    if (c.disallowedTypes.contains(box.typeId)) return null;
    final r = c.modules.codecs.resolve(box);
    return r is LiveBox ? r.data! as DrawingData : null;
  }

  /// Looks at what came into the touched boxes since the last look: at every step
  /// of the drag and every merge, as a later one hides what an earlier one tells.
  /// (The session is no listener of the controller, which takes one for a canvas.)
  void _look() {
    for (final MapEntry(key: id, value: seen) in _seen.entries.toList()) {
      final box = context.controller.page.node(id);
      if (box is! BoxRecord || identical(box, seen)) continue;
      _seen[id] = box;
      // An edit of the content has its own revision, also when it erased the
      // same strokes; a move keeps it.
      if (seen.rev == box.rev && sameBoxContent(seen, box)) continue;
      final erased = _erased[id]!.keys;
      final inDoubt = _inDoubt[id] ??= {};
      final now = _read(box);
      if (now == null) {
        inDoubt.addAll(erased);
        continue;
      }
      if (box.baseRev == null || box.baseRev != seen.rev) {
        // Not made from what was here: what it lacks may have been erased there,
        // also when it has the same strokes.
        inDoubt.addAll(erased);
      } else {
        // Made from it, it lacks what this drag erased, and a merge tells more. Of
        // several with this result any may be the applied one.
        final notes = [
          for (final (rev, n) in _merges[id] ?? const <(String, MergeNote)>[])
            if (rev == box.baseRev && sameStrokeIds(n.merged, now)) n,
        ];
        for (final s in erased) {
          if (notes.any((n) => _erasedThere(n, s))) {
            inDoubt.add(s);
          } else if (notes.isNotEmpty && notes.every((n) => _holds(n.theirs, s))) {
            inDoubt.remove(s); // erased here only, or undone there
          }
        }
      }
      inDoubt.removeWhere((s) => _holds(now, s)); // it is there again
    }
  }

  // When the base lacked it already, this drag's erase was saved or an earlier
  // merge had theirs, and it can't be known.
  static bool _erasedThere(MergeNote n, String id) =>
      !_holds(n.theirs, id) && (_holds(n.base, id) || n.base.erased.contains(id) || n.theirs.erased.contains(id));

  static bool _holds(DrawingData d, String id) => !d.erased.contains(id) && d.strokes.any((s) => s.id == id);

  /// Notes whether something else changed [box] since the drag left it.
  void _noteChanged(BoxRecord box) {
    final left = _left[box.id];
    if (left != null && left.toRaw() != box.toRaw() && !onlyReflowMoved(left, box)) _changed.add(box.id);
  }

  /// Each touched box's [DrawingData.storedErased] before this drag.
  final Map<String, ({Object? json})?> _storedErased = {};

  @override
  void update(ToolPointer pointer) {
    final from = _at;
    _at = pointer.position;
    _erase(from, _at);
    context.repaintOverlay();
  }

  /// Erases every stroke within reach of the segment [a]–[b], so a fast
  /// drag doesn't skip strokes between two samples.
  void _erase(Offset a, Offset b) {
    final c = context.controller;
    _look();
    final r = eraserRadius / context.scale;
    final reach = Rect.fromPoints(a, b).inflate(r);
    for (final (box, data, frame) in _drawings(module, c).toList()) {
      if (!box.bounds.rect.inflate(r).overlaps(reach)) continue;
      final ca = frame.toContent(a);
      final cb = frame.toContent(b);
      final hits = [
        for (final s in data.strokes)
          if (_touches(s, ca, cb, r)) s,
      ];
      if (hits.isEmpty) continue;
      final ids = {for (final s in hits) s.id};
      _noteChanged(box);
      _before.putIfAbsent(box.id, () => box);
      _storedErased.putIfAbsent(box.id, () => data.storedErased);
      c.editBox(
        box.id,
        data.copyWith(
          strokes: [
            for (final s in data.strokes)
              if (!ids.contains(s.id)) s,
          ],
          erased: {...data.erased, ...ids},
        ),
      );
      final left = c.page.node(box.id);
      _left[box.id] = left;
      if (left is BoxRecord) _seen[box.id] = left;
      (_erased[box.id] ??= {}).addAll({for (final s in hits) s.id: s});
    }
  }

  @override
  void end() {
    _look();
    _notes.close();
    final c = context.controller;
    // One step together, each box's part on its own (0204).
    final kept = <PageChange>[];
    final emptied = <String, BoxRecord>{};
    for (final MapEntry(key: id, value: strokes) in _erased.entries) {
      final box = c.page.node(id);
      PageChange part(Iterable<Stroke> back, ({Object? json})? stored) =>
          PageChange.content(id, StrokeEdit(add: [...back], storedErased: stored));
      // Deleted elsewhere during the drag: Undo says so.
      if (box is! BoxRecord) {
        kept.add(part(strokes.values, _storedErased[id]));
        continue;
      }
      // Disallowed during the drag: the box is kept and not decoded; the step
      // for what was already erased is recorded, and blocked until the type
      // is allowed again.
      final off = c.disallowedTypes.contains(box.typeId);
      final r = off ? null : c.modules.codecs.resolve(box);
      _noteChanged(box);
      // A box with a recorded other version is never removed (0020, 0120), nor
      // is one sealed during the drag.
      if (r is LiveBox && !_changed.contains(id) && !box.isSealed && !box.hasRecordedConflicts && r.codec.isEmpty(r.data) && c.canDelete(id)) {
        emptied[id] = _before[id]!;
        continue;
      }
      // What another device put there since the erase stays as it has it.
      final now = r is LiveBox && _changed.contains(id) ? r.data! as DrawingData : null;
      final there = {...?now?.strokes.map((s) => s.id)};
      final inDoubt = _inDoubt[id] ?? const {};
      // A part that is never as it was left: Undo says so and drops it.
      if (inDoubt.isNotEmpty) kept.add(PageChange.replaced(box, over: box, same: (_, _) => false));
      final back = strokes.values.where((s) => !there.contains(s.id) && !inDoubt.contains(s.id));
      if (back.isNotEmpty) kept.add(part(back, now?.storedErased == null ? _storedErased[id] : null));
    }
    if (kept.isNotEmpty || emptied.isNotEmpty) c.deleteBoxes(emptied, also: kept);
  }

  @override
  void cancel() => end();

  @override
  void paint(Canvas canvas, double scale) {
    canvas.drawCircle(
      _at,
      eraserRadius / scale,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1 / scale
        ..color = context.colors.toolRing,
    );
  }
}

/// Whether [s] passes within [r] (plus half its width) of segment [a]–[b].
bool _touches(Stroke s, Offset a, Offset b, double r) {
  final reach = r + s.size / 2;
  final (l, t, rr, bb) = s.extent;
  final box = Rect.fromLTRB(l, t, rr, bb).inflate(reach);
  if (!box.overlaps(Rect.fromPoints(a, b).inflate(0.001))) return false;
  if (s.length == 1) {
    return _pointSegment(Offset(s.x(0), s.y(0)), a, b) <= reach;
  }
  for (var i = 1; i < s.length; i++) {
    final p = Offset(s.x(i - 1), s.y(i - 1));
    final q = Offset(s.x(i), s.y(i));
    if (_segmentSegment(p, q, a, b) <= reach) return true;
  }
  return false;
}

double _pointSegment(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.distanceSquared;
  if (len2 == 0) return (p - a).distance;
  final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
  return (p - (a + ab * t)).distance;
}

double _segmentSegment(Offset p, Offset q, Offset a, Offset b) {
  double cross(Offset o, Offset u, Offset v) =>
      (u.dx - o.dx) * (v.dy - o.dy) - (u.dy - o.dy) * (v.dx - o.dx);
  final d1 = cross(a, b, p), d2 = cross(a, b, q);
  final d3 = cross(p, q, a), d4 = cross(p, q, b);
  if (((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) &&
      ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))) {
    return 0;
  }
  return [
    _pointSegment(p, a, b),
    _pointSegment(q, a, b),
    _pointSegment(a, p, q),
    _pointSegment(b, p, q),
  ].reduce(math.min);
}
