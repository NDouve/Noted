// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math';

import '../binder/binder.dart';
import 'bounds.dart';
import 'box_layout.dart';
import 'box_types.dart';
import 'ids.dart';
import 'page.dart';

/// Whether a layout box's file `x` or `width` differs from its columns by more
/// than 1 px: something that doesn't know the layout moved it (an older build
/// or another JSON Canvas app).
bool layoutMismatch(BoxRecord box, BoxLayout layout) =>
    (box.bounds.x - layout.x).abs() > 1 || (box.bounds.width - layout.width).abs() > 1;

double _ceilUnit(double v) => (v / layoutUnit).ceil() * layoutUnit;

// Whether a box at ([x], [y], [w], [h]) comes within the gap of [o].
bool _near(double x, double y, double w, double h, Bounds o) =>
    x < o.right + layoutGutter &&
    o.x < x + w + layoutGutter &&
    y < o.bottom + layoutRowGap &&
    o.y < y + h + layoutRowGap;

// The smallest y on the grid at or above [from] where a box at [x] of size
// [w] x [h] keeps its gap from every one of [obstacles].
double _firstFreeY(double x, double w, double h, double from, List<Bounds> obstacles) {
  var y = _ceilUnit(from);
  var moved = true;
  while (moved) {
    moved = false;
    for (final o in obstacles) {
      if (_near(x, y, w, h, o)) {
        y = _ceilUnit(o.bottom + layoutRowGap);
        moved = true;
      }
    }
  }
  return y;
}

int _byOrder((BoxRecord, BoxLayout) a, (BoxRecord, BoxLayout) b) {
  final c = compareOrderKeys(a.$2.order, b.$2.order);
  return c != 0 ? c : a.$1.id.compareTo(b.$1.id);
}

// The place of every flow box in [movable] (taken in the order given): its
// columns' `x` and `width`, and the smallest `y` on the grid that is at least
// 24 px below every box already placed in a column it shares and keeps its gap
// from every one of [obstacles]. A box in [heldInFlow] keeps its file bounds
// and so is not in the result. The one loop of [reflowManaged] and
// [adoptIntoManaged].
Map<String, Bounds> _flowPlace(
  List<(BoxRecord, BoxLayout)> movable,
  Set<String> heldInFlow,
  List<Bounds> obstacles,
) {
  final placed = <(BoxLayout, Bounds)>[];
  final out = <String, Bounds>{};
  for (final (box, layout) in movable) {
    final b = box.bounds;
    if (heldInFlow.contains(box.id)) {
      placed.add((layout, b));
      continue;
    }
    var from = 0.0;
    for (final (pl, pb) in placed) {
      if (pl.sharesColumn(layout)) from = max(from, pb.bottom + layoutRowGap);
    }
    final y = _firstFreeY(layout.x, layout.width, b.height, from, obstacles);
    final next = Bounds(layout.x, y, layout.width, b.height);
    placed.add((layout, next));
    out[box.id] = next;
  }
  return out;
}

/// The box types that grow with their content and so are measured by the app
/// (`BoxSizing.growsWithContent` in their codecs): a steward's note and AI
/// box. A writer that can't measure marks the height of one of these it
/// placed or made narrower as `estimated`, unless it has a `fixedHeight`.
const Set<String> layoutGrowingTypeIds = {'noted.note', 'noted.ai'};

/// The box types the saved files disallow for a page: every type whose choice
/// is `false` in the page's `boxTypes` ([chain]: the page's header, then its
/// parents'), in a parent page's, or in the saved [binder]'s, whether or not
/// this device has the module on or this build knows the type. Pure in the
/// bytes, so every device agrees. The note type is never in it (0111).
Set<String> fileDisallowedBoxTypes(Iterable<PageMeta> chain, {Binder? binder}) {
  final out = <String>{};
  for (final entry in [
    ...chain.map((m) => m.boxTypeChoices),
    if (binder != null) binder.boxTypeChoices,
  ]) {
    for (final e in entry.entries) {
      if (!e.value) out.add(e.key);
    }
  }
  out.remove('noted.note');
  return out;
}

/// Reflows the boxes the layout owns on a managed page and returns the result;
/// the same page when it isn't managed or nothing moves.
///
/// A box is movable when the saved files say so: it has a well-formed
/// `layout`, isn't pinned and its type isn't in [fileDisallowed] (see
/// [fileDisallowedBoxTypes]; 0166). Everything else with geometry is an
/// obstacle: held and pinned boxes and nodes Noted doesn't own. Nothing else is
/// read, so the same bytes reflow the same on every build and device, and a box
/// whose module is off is never decoded: only its core-owned geometry changes.
///
/// A disallowed box with a layout keeps its turn: it is taken in `(order, id)`
/// like a movable box but stays at its file `x`, `y` and height, so later boxes
/// in its columns flow below it. Its bytes never change, the mismatch rule
/// included.
///
/// Movable boxes are taken in `(order, id)`. Each gets `x` and `width` from its
/// columns and the smallest `y` on the 8 px grid that is at least 24 px below
/// every movable box already placed in a column it shares (0 if none) and keeps
/// its 24 px gap from every obstacle. It reads `order`, `col`, `span`, `height`
/// and the obstacles, never a movable box's current `y`, so reflowing twice
/// changes nothing. It mints no revision.
///
/// A layout box whose `x` or `width` no longer fits its columns (moved by an
/// older build or another app) loses its whole `layout`: the box becomes held
/// instead of being snapped back, under a new revision.
NotedPage reflowManaged(NotedPage page, {Set<String> fileDisallowed = const {}}) {
  if (!page.meta.isManaged) return page;
  final replace = <String, BoxRecord>{};
  final movable = <(BoxRecord, BoxLayout)>[];
  final heldInFlow = <String>{};
  final obstacles = <Bounds>[];
  for (final n in page.nodes) {
    if (n is! BoxRecord) {
      final b = n.bounds;
      if (b != null) obstacles.add(b);
      continue;
    }
    var box = n;
    var layout = box.layout;
    if (layout != null && fileDisallowed.contains(box.typeId)) {
      if (!layout.pinned) {
        movable.add((box, layout));
        heldInFlow.add(box.id);
      }
      obstacles.add(box.bounds);
      continue;
    }
    if (layout != null && layoutMismatch(box, layout)) {
      box = box.withLayoutChange(null, newRev: newId());
      replace[box.id] = box;
      layout = null;
    }
    if (layout == null || layout.pinned) {
      obstacles.add(box.bounds);
    } else {
      movable.add((box, layout));
    }
  }
  movable.sort(_byOrder);

  final placed = _flowPlace(movable, heldInFlow, obstacles);
  for (final (box, _) in movable) {
    final next = placed[box.id];
    if (next == null) continue;
    final moved = (replace[box.id] ?? box).withBounds(next);
    if (!identical(moved, box)) replace[box.id] = moved;
  }
  if (replace.isEmpty) return page;
  var out = page;
  for (final r in replace.values) {
    out = out.replaceNode(r);
  }
  return out;
}

/// The layout and bounds a new box of [area] and [height] gets on the managed
/// [page], for a writer that doesn't run the reflow (the steward through the
/// link when the page isn't open, the MCP server while Noted is closed).
///
/// `order` follows the last box of the flow, or goes by [hintY]: before the
/// first box that sits at or below it. `y` is the first on the grid below
/// every box in its columns, so nothing else moves; the reflow settles it when
/// the app opens the page. With [estimated] the layout carries the marker for
/// a height nobody measured (a note's estimate): the first measurement on open
/// may shrink it.
({BoxLayout layout, Bounds bounds}) placeManagedNew(
  NotedPage page, {
  required LayoutArea area,
  required double height,
  double? hintY,
  bool estimated = false,
  int Function(int max)? nextInt,
}) {
  final order = _orderFor(page, hintY, null, nextInt);
  final x = area.x, w = area.width;
  var from = 0.0;
  for (final n in page.nodes) {
    final b = n.bounds;
    if (b == null) continue;
    if (x < b.right + layoutGutter && b.x < x + w + layoutGutter) {
      from = max(from, b.bottom + layoutRowGap);
    }
  }
  return (
    layout: BoxLayout(area: area, order: order).withEstimated(estimated),
    bounds: Bounds(x, _ceilUnit(from), w, height),
  );
}

/// Moves the layout box [box] of the managed [page] to [area] (null: keeps its
/// own) and to the place [hintY] gives in the flow, for a writer that doesn't
/// run the reflow (a closed `move_box`). Its `x` and `width` follow the area;
/// `y` is the first free one at or after the hint, moving no other box. The
/// layout is kept as it was but for `col`, `span` and `order` (`pinned` and
/// unknown keys stay), under a new revision. Null when [box] has no well-formed
/// layout.
BoxRecord? placeManagedMove(
  NotedPage page,
  BoxRecord box, {
  LayoutArea? area,
  double? hintY,
  int Function(int max)? nextInt,
}) {
  final layout = box.layout;
  if (layout == null) return null;
  final a = area ?? layout.area;
  var next = layout;
  if (area != null) next = next.withArea(area);
  if (hintY != null) next = next.withOrder(_orderFor(page, hintY, box.id, nextInt));
  final x = a?.x ?? next.x, w = a?.width ?? next.width;
  final others = [
    for (final n in page.nodes)
      if (n.id != box.id && n.bounds != null) n.bounds!,
  ];
  final y = _firstFreeY(x, w, box.bounds.height, hintY ?? box.bounds.y, others);
  return box
      .withLayoutChange(next.toRaw(), newRev: newId())
      .withBounds(Bounds(x, y, w, box.bounds.height));
}

// A new order key for a box in [page]'s flow, ignoring [exceptId]: after the
// last box, or before the first box at or below [hintY].
String _orderFor(NotedPage page, double? hintY, String? exceptId, int Function(int max)? nextInt) {
  final flow = <(BoxRecord, BoxLayout)>[];
  for (final n in page.nodes) {
    if (n is! BoxRecord || n.id == exceptId) continue;
    final l = n.layout;
    if (l != null && !l.pinned) flow.add((n, l));
  }
  flow.sort(_byOrder);
  var at = flow.length;
  if (hintY != null) {
    final i = flow.indexWhere((e) => e.$1.bounds.y >= hintY);
    if (i >= 0) at = i;
  }
  return orderKeyBetween(
    at == 0 ? null : flow[at - 1].$2.order,
    at == flow.length ? null : flow[at].$2.order,
    nextInt: nextInt,
  );
}

/// The order key for a box whose top is at [y] among the boxes of the flow of
/// [page], ignoring [exceptId]: before the first one at or below [y], else
/// after the last. For a click-created box and "Return to layout".
String orderKeyForY(NotedPage page, double y, {String? exceptId, int Function(int max)? nextInt}) =>
    _orderFor(page, y, exceptId, nextInt);

/// A guess at the height of a note whose text is [markdown] in a box [width]
/// wide, for a writer that can't measure (the server while Noted is closed,
/// or a link create before the page is shown): the wrapped line count times
/// the line height plus padding, rounded up to the 8 px unit. The app measures
/// the real height when it opens the page.
double estimateNoteHeight(String markdown, double width) {
  const lineHeight = 24.0, padding = 16.0, charWidth = 8.0;
  final perLine = max(1, ((width - 2 * padding) / charWidth).floor());
  var lines = 0;
  for (final line in markdown.split(RegExp(r'\r\n|\n|\r'))) {
    lines += max(1, (line.length / perLine).ceil());
  }
  return _ceilUnit(max(1, lines) * lineHeight + padding);
}

/// Whether [a] and [b] are the same box but for the `y` of an unpinned layout
/// box, which the reflow recomputes. A reflow isn't an edit: it never brings
/// back a box the other side deleted and isn't a lost edit.
bool onlyReflowMoved(CanvasNode a, CanvasNode b) {
  if (a is! BoxRecord || b is! BoxRecord) return false;
  final l = a.layout;
  if (l == null || l.pinned || a.rawLayout != b.rawLayout) return false;
  return a.fields.remove('y').toRaw() == b.fields.remove('y').toRaw();
}

/// The merge of the layout of one box that both sides still have (a core-owned
/// choice, with its geometry; the content is chosen apart): [r] with the
/// bounds and `layout` the merge gives. [b] is the base, null when there is
/// none.
///
/// - No layout anywhere: the box is a freeform one and its bounds are last
///   write wins as a whole.
/// - `layout` equal on both sides: `x`/`width`, `y` and `height` merge apart,
///   each three-way, so an older build's horizontal drag against a reflow
///   reaches the mismatch rule.
/// - Only one side changed `layout`: that side brings `layout`, `x` and `width`
///   together, and `y` when the result is held or pinned.
/// - Both changed it differently: the side that removed it, else a side with
///   `pinned`, else mine, supplies the same.
///
/// An unpinned layout result takes `y` three-way: the reflow recomputes it.
BoxRecord mergeBoxGeometry(BoxRecord? b, BoxRecord m, BoxRecord t, BoxRecord r) {
  // The `estimated` marker is the measurement's, not a layout choice: a side
  // that only removed it has not changed the layout. Merge without it, then the
  // marker stays only if the base had it and neither side removed it.
  if (b != null && b.layout?.estimated == true) {
    BoxRecord bare(BoxRecord x) {
      final l = x.layout;
      return l == null ? x : x.withRawLayout(l.withEstimated(false).toRaw());
    }

    final merged = _mergeGeometry(bare(b), bare(m), bare(t), r);
    final l = merged.layout;
    final both = (m.layout?.estimated ?? false) && (t.layout?.estimated ?? false);
    return l == null || !both ? merged : merged.withRawLayout(l.withEstimated(true).toRaw());
  }
  return _mergeGeometry(b, m, t, r);
}

BoxRecord _mergeGeometry(BoxRecord? b, BoxRecord m, BoxRecord t, BoxRecord r) {
  final ml = m.rawLayout, tl = t.rawLayout, bl = b?.rawLayout;
  final bb = b?.bounds;
  if (ml == null && tl == null && bl == null) {
    return r.withBounds(bb != null && m.bounds == bb ? t.bounds : m.bounds);
  }
  final mb = m.bounds, tb = t.bounds;
  double pick(double Function(Bounds) f) => bb != null && f(mb) == f(bb) ? f(tb) : f(mb);
  final height = pick((x) => x.height);
  if (ml == tl) {
    final unchangedX = bb != null && mb.x == bb.x && mb.width == bb.width;
    final from = unchangedX ? tb : mb;
    return r
        .withRawLayout(ml)
        .withBounds(Bounds(from.x, pick((x) => x.y), from.width, height));
  }
  final mineChanged = b == null || ml != bl;
  final theirsChanged = b == null || tl != bl;
  bool pinned(BoxRecord x) => x.layout?.pinned ?? false;
  final BoxRecord winner;
  if (mineChanged && !theirsChanged) {
    winner = m;
  } else if (theirsChanged && !mineChanged) {
    winner = t;
  } else if (ml == null) {
    winner = m;
  } else if (tl == null) {
    winner = t;
  } else if (pinned(m)) {
    winner = m;
  } else if (pinned(t)) {
    winner = t;
  } else {
    winner = m;
  }
  final heldOrPinned = winner.layout == null || pinned(winner);
  final y = heldOrPinned ? winner.bounds.y : pick((x) => x.y);
  return r
      .withRawLayout(winner.rawLayout)
      .withBounds(Bounds(winner.bounds.x, y, winner.bounds.width, height));
}

/// What a host says of a box for [adoptIntoManaged], from what `move_box`
/// allows on it now: not conflicted, not encrypted, supported and decodable,
/// its type allowed, not sealed, the steward's right to move it given and its
/// level confirmed on this machine.
enum AdoptVerdict {
  /// `move_box` would move it.
  adoptable,

  /// Its level isn't confirmed on this machine yet: skipped, and counted.
  unconfirmed,

  /// `move_box` would refuse it.
  refused,
}

/// The area a box of [b] is brought into: side when `x >= 784`, else full when
/// wider than 760, else main. It extends [LayoutArea.fromX], which never gives
/// full.
LayoutArea adoptionArea(Bounds b) => b.x >= 784
    ? LayoutArea.side
    : b.width > 760
    ? LayoutArea.full
    : LayoutArea.main;

/// What [adoptIntoManaged] decided.
final class ManagedAdoption {
  const ManagedAdoption({
    required this.changed,
    required this.adopted,
    required this.held,
    required this.unconfirmed,
    required this.heldBoxes,
  });

  /// The records that change (a new `layout` under a new revision, or only a
  /// new `y`), in the page's node order, to put in the page and in the file.
  final List<BoxRecord> changed;

  /// How many boxes got a `layout` now.
  final int adopted;

  /// How many Noted boxes have no well-formed `layout` after the call.
  final int held;

  /// How many boxes were skipped because their level isn't confirmed here.
  final int unconfirmed;

  /// The ids of the held boxes that `move_box` could bring in now.
  final List<String> heldBoxes;

  /// The answer of `set_page_layout` for [pageId].
  Map<String, Object?> answer(String pageId) => {
    'page': pageId,
    'adopted': adopted,
    'held': held,
    'unconfirmed': unconfirmed,
    'held_boxes': heldBoxes,
  };
}

/// Brings the boxes of [page] that [check] calls adoptable into the managed
/// layout, for a page that is about to become managed (the steward's
/// `set_page_layout`), and returns what changes. Nothing is written and the
/// page's header is not read for anything but whether it is managed already:
/// then nothing changes and the answer only counts.
///
/// - An adoptable box with no `layout`, or an unpinned one that no longer
///   matches its `x` and `width`, gets a new one: the area from where it is
///   ([adoptionArea]), its `width` following the area, `estimated` when its
///   width changed, its type grows with its content ([layoutGrowingTypeIds])
///   and it has no `fixedHeight`.
/// - An adoptable, well-formed, matching, unpinned one keeps `col`, `span` and
///   `order` and takes its turn.
/// - Everything else is an obstacle at its file bounds: pinned boxes, boxes
///   with a malformed `layout` (held, perhaps a newer build's), boxes [check]
///   doesn't allow and nodes the core doesn't own. Their bytes never change.
///
/// The flow is the existing boxes in `(order, id)`. New boxes are taken in
/// `(y, x, id)` order and each goes before the first existing box whose `y` is
/// at or below its own, else at the end; keys in one gap are minted one after
/// another, each between the last one minted and the existing box after the
/// gap, so the reading order holds. Then the flow is placed by the reflow's
/// own loop, so a writer that never reflows leaves no two boxes intersecting.
ManagedAdoption adoptIntoManaged(
  NotedPage page,
  AdoptVerdict Function(BoxRecord box) check, {
  int Function(int max)? nextInt,
}) {
  final obstacles = <Bounds>[];
  final existing = <(BoxRecord, BoxLayout)>[];
  final fresh = <BoxRecord>[];
  final verdicts = <String, AdoptVerdict>{};
  final managed = page.meta.isManaged;
  var unconfirmed = 0;
  for (final n in page.nodes) {
    if (n is! BoxRecord) {
      final b = n.bounds;
      if (b != null) obstacles.add(b);
      continue;
    }
    final v = check(n);
    verdicts[n.id] = v;
    if (v == AdoptVerdict.unconfirmed) unconfirmed++;
    if (managed) continue;
    final l = n.layout;
    if (v != AdoptVerdict.adoptable || (l == null && n.rawLayout != null) || (l != null && l.pinned)) {
      obstacles.add(n.bounds);
    } else if (l == null || layoutMismatch(n, l)) {
      fresh.add(n);
    } else {
      existing.add((n, l));
    }
  }
  final changed = <BoxRecord>[];
  var adopted = 0;
  final newLayouts = <String, BoxLayout>{};
  if (!managed && (fresh.isNotEmpty || existing.isNotEmpty)) {
    existing.sort(_byOrder);
    fresh.sort((a, b) {
      var c = a.bounds.y.compareTo(b.bounds.y);
      if (c == 0) c = a.bounds.x.compareTo(b.bounds.x);
      return c != 0 ? c : a.id.compareTo(b.id);
    });
    // The last key minted in each gap, by the index of the existing box after it.
    final last = <int, String>{};
    for (final n in fresh) {
      var at = existing.indexWhere((e) => e.$1.bounds.y >= n.bounds.y);
      if (at < 0) at = existing.length;
      final key = orderKeyBetween(
        last[at] ?? (at == 0 ? null : existing[at - 1].$2.order),
        at == existing.length ? null : existing[at].$2.order,
        nextInt: nextInt,
      );
      last[at] = key;
      final area = adoptionArea(n.bounds);
      final estimated = adoptionEstimated(n, area);
      newLayouts[n.id] = BoxLayout(area: area, order: key).withEstimated(estimated);
    }
    final movable = [
      ...existing,
      for (final n in fresh) (n, newLayouts[n.id]!),
    ]..sort(_byOrder);
    final placed = _flowPlace(movable, const {}, obstacles);
    for (final n in page.nodes) {
      if (n is! BoxRecord) continue;
      final next = placed[n.id];
      if (next == null) continue;
      final layout = newLayouts[n.id];
      var rec = n;
      if (layout != null) {
        rec = rec.withLayoutChange(layout.toRaw(), newRev: newId());
        adopted++;
      }
      rec = rec.withBounds(next);
      if (!identical(rec, n)) changed.add(rec);
    }
  }
  var held = 0;
  final heldBoxes = <String>[];
  for (final n in page.nodes) {
    if (n is! BoxRecord) continue;
    final layoutNow = (newLayouts[n.id] ?? n.layout);
    if (layoutNow != null) continue;
    held++;
    if (verdicts[n.id] == AdoptVerdict.adoptable) heldBoxes.add(n.id);
  }
  return ManagedAdoption(
    changed: changed,
    adopted: adopted,
    held: held,
    unconfirmed: unconfirmed,
    heldBoxes: heldBoxes,
  );
}

/// Whether [box] moved to [area] needs its height marked as an estimate: its
/// width changes, its type grows with its content and it has no `fixedHeight`,
/// so nobody has measured it at that width.
bool adoptionEstimated(BoxRecord box, LayoutArea area) =>
    (box.bounds.width - area.width).abs() > 0 && layoutGrowingTypeIds.contains(box.typeId) && !box.fixedHeight;

/// Brings the held [box] of the managed [page] into the layout, for a writer
/// that doesn't run the reflow (a closed `move_box` with `area`): [area] as
/// asked, the `order` from [hintY] or the box's own `y`, `estimated` by
/// [adoptionEstimated], under a new revision. Its `x` and `width` follow the
/// area; `y` is the first free one at or after [hintY] (else its own), and no
/// other box moves. A malformed `layout` is replaced.
BoxRecord placeManagedHeld(
  NotedPage page,
  BoxRecord box, {
  required LayoutArea area,
  double? hintY,
  int Function(int max)? nextInt,
}) {
  final from = hintY ?? box.bounds.y;
  final layout = BoxLayout(
    area: area,
    order: _orderFor(page, from, box.id, nextInt),
  ).withEstimated(adoptionEstimated(box, area));
  final others = [
    for (final n in page.nodes)
      if (n.id != box.id && n.bounds != null) n.bounds!,
  ];
  final y = _firstFreeY(area.x, area.width, box.bounds.height, from, others);
  return box
      .withLayoutChange(layout.toRaw(), newRev: newId())
      .withBounds(Bounds(area.x, y, area.width, box.bounds.height));
}
