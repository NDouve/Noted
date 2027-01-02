// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../box_api/box_codec.dart';
import '../box_api/codec_registry.dart';
import '../json/raw_json.dart';
import '../model/bounds.dart';
import '../model/box_layout.dart';
import '../model/ids.dart';
import '../model/page.dart';
import 'stacking.dart' show hasOwnId;

// The values a step can expect the page to hold (see PageChange.expects).
String _nodeKey(String id) => 'node:$id';
String _contentKey(String id) => 'content:$id';
String _boundsKey(String id) => 'bounds:$id';
String _landedKey(String id) => 'landed:$id';
String _labelKey(String id) => 'label:$id';
String _order(String id) => 'order:$id';
const _backgroundKey = 'background';
const _pageLayoutKey = 'pageLayout';
String _layoutKey(String id) => 'layout:$id';

/// One undoable page-level change: a box moved, resized, added or removed,
/// or a module's own edit to a box's content.
///
/// Text edits inside a note box are undone by its editor, not here. Each
/// change knows how to revert itself and returns its own inverse, so the
/// same objects serve undo and redo.
sealed class PageChange {
  const PageChange();

  /// Records that a node was added. Reverting removes it again.
  const factory PageChange.added(String id) = _Added;

  /// Records that [node] was removed from [index]. Reverting puts it back.
  const factory PageChange.removed(CanvasNode node, int index) = _Removed;

  /// Records that a box's bounds (and whether its height is fixed) changed
  /// from [before] and [fixedHeightBefore]. Reverting restores both; content
  /// edits made since are kept.
  const factory PageChange.bounds(
    String id,
    Bounds before, {
    bool fixedHeightBefore,
  }) = _BoundsChanged;

  /// Records a module's edit to a box's content as a diff. Reverting applies
  /// [undo] through the box's codec and, if given, restores [boundsBefore].
  const factory PageChange.content(
    String id,
    BoxEdit undo, {
    Bounds? boundsBefore,
  }) = _ContentChanged;

  /// Records that [before] was replaced, in place, by another version of the
  /// same node (for example when a conflict is resolved). Reverting puts
  /// [before] back. With [over], the version that replaced it, that is done only
  /// while the node is still that one as [same] tells; otherwise the step is
  /// refused as one over an outside change is. So is the step that takes it back.
  factory PageChange.replaced(
    CanvasNode before, {
    BoxRecord? over,
    bool Function(BoxRecord a, BoxRecord b)? same,
  }) = _Replaced;

  /// Records that a box's `landed` marker changed from [before] (null: it had
  /// none), for example when the box was placed. Reverting restores only the
  /// marker, so content typed since is kept.
  const factory PageChange.landed(String id, BoxLanded? before) = _LandedChanged;

  /// Records that a box's stored `label` changed from [before] (null: none).
  /// Reverting restores exactly that text; a box sealed since is left alone
  /// and the step is dropped.
  const factory PageChange.label(String id, RawJson? before) = _LabelChanged;

  /// Records that node [id] was moved in the z-order. [after] is the id of the
  /// node it sat directly above before (null: it was bottom-most, or that node has no id of its own, whose
  /// positional id follows its place) and [index] its place in the list.
  /// Reverting puts it back after [after] if that node is still there,
  /// otherwise at [index] (clamped).
  const factory PageChange.order(String id, {String? after, required int index}) =
      _Order;

  /// Several changes made together, undone together. [changes] are in the
  /// order they were made. A group is dependent by default: when an outside
  /// change makes any member stale, the whole group is refused and dropped. An
  /// [independent] group loses only its stale members and keeps the rest.
  const factory PageChange.group(
    List<PageChange> changes, {
    bool independent,
  }) = _Group;

  /// Records that the page background was changed from [before], the stored
  /// `background` value (null: none). Reverting restores exactly that text;
  /// the other header fields are kept as they are now.
  const factory PageChange.background(RawJson? before) = _BackgroundChanged;

  /// Records that a box's `layout` and revision changed from the stored
  /// [layoutBefore] (null: none), [revBefore] and [baseRevBefore]. Reverting
  /// puts exactly those back and nothing else: the reflow recomputes `y`, so
  /// the step doesn't fail on a `y` it changed.
  const factory PageChange.layout(
    String id, {
    RawJson? layoutBefore,
    String? revBefore,
    String? baseRevBefore,
    double? xBefore,
    double? widthBefore,
    double? yBefore,
  }) = _LayoutChanged;

  /// Records that the page's `layout` header (the managed setting) changed
  /// from the stored [before] (null: none).
  const factory PageChange.pageLayout(RawJson? before) = _PageLayoutChanged;

  /// Reverts this change on [page]. Returns null if the change no longer
  /// applies, for example because its box is gone.
  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs);

  /// The values this change expects the page to still hold, as keys:
  /// `node:<id>`, `content:<id>`, `bounds:<id>`, `landed:<id>`, `order:<id>`,
  /// `layout:<id>`, `label:<id>`, `pageLayout` and `background`. An outside change to one of them makes this change
  /// stale ([PageHistory.changedElsewhere]).
  Set<String> get expects;

  /// Whether reverting this change on [page] would go through the codec of a
  /// box whose type is in [off]. Steps that move a record as it is (add,
  /// remove, replace) and the core-owned ones never are.
  bool _blockedBy(NotedPage page, Set<String> off) => false;

  /// Whether [page] still holds what this change left, as far as the change
  /// asks for more than [expects] ([PageChange.replaced]).
  bool _holdsOn(NotedPage page) => true;

  /// Whether its box is gone, was sealed since or came in a version this device
  /// can't read, so its content can't change. A step of its own is dropped; a
  /// part of an independent group is refused, so the user hears that the rest
  /// came back without it.
  bool _cantApplyOn(NotedPage page, CodecRegistry codecs) => false;
}

final class _Order extends PageChange {
  const _Order(this.id, {this.after, required this.index});

  final String id;
  final String? after;
  final int index;

  @override
  Set<String> get expects => {_order(id)};

  @override
  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs) {
    final i = page.indexOf(id);
    if (i < 0) return null;
    final inverse = PageChange.order(
      id,
      after: i == 0 || !hasOwnId(page.nodes[i - 1]) ? null : page.nodes[i - 1].id,
      index: i,
    );
    final rest = [for (final n in page.nodes) if (n.id != id) n.id];
    final p = after == null ? -1 : rest.indexOf(after!);
    final to = p >= 0 ? p + 1 : index;
    return (page.moveNode(id, to), inverse);
  }
}

final class _LayoutChanged extends PageChange {
  const _LayoutChanged(
    this.id, {
    this.layoutBefore,
    this.revBefore,
    this.baseRevBefore,
    this.xBefore,
    this.widthBefore,
    this.yBefore,
  });

  final String id;
  final RawJson? layoutBefore;
  final String? revBefore;
  final String? baseRevBefore;

  // The `x` and `width` the command changed with the layout (an area change),
  // put back with it; the `y` is the reflow's.
  final double? xBefore;
  final double? widthBefore;

  // The `y` put back when the restored state is held or pinned, where the
  // reflow no longer recomputes it.
  final double? yBefore;

  @override
  Set<String> get expects => {_layoutKey(id)};

  // A layout step on a box whose type is now disallowed is blocked like a
  // content step (0166).
  @override
  bool _blockedBy(NotedPage page, Set<String> off) {
    final n = page.node(id);
    return n is BoxRecord && off.contains(n.typeId);
  }

  @override
  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs) {
    final n = page.node(id);
    if (n is! BoxRecord || n.isSealed) return null;
    // A fresh revision, never the recorded one (revision 4.2): content synced in
    // since may have moved on, and a delayed conflict copy based on the old
    // revision must not look newer than it.
    var next = n.withLayoutChange(layoutBefore, newRev: newId());
    if (xBefore != null && widthBefore != null) {
      final b = n.bounds;
      next = next.withBounds(Bounds(xBefore!, b.y, widthBefore!, b.height));
    }
    final restored = BoxLayout.tryRead(layoutBefore);
    if (yBefore != null && (restored == null || restored.pinned)) {
      final b = next.bounds;
      next = next.withBounds(Bounds(b.x, yBefore!, b.width, b.height));
    }
    return (
      page.replaceNode(next),
      PageChange.layout(
        id,
        layoutBefore: n.rawLayout,
        revBefore: n.rev,
        baseRevBefore: n.baseRev,
        xBefore: xBefore == null ? null : n.bounds.x,
        widthBefore: widthBefore == null ? null : n.bounds.width,
        yBefore: yBefore == null ? null : n.bounds.y,
      ),
    );
  }
}

final class _PageLayoutChanged extends PageChange {
  const _PageLayoutChanged(this.before);

  final RawJson? before;

  @override
  Set<String> get expects => const {_pageLayoutKey};

  @override
  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs) => (
    page.withMeta(page.meta.withRawLayoutMode(before)),
    PageChange.pageLayout(page.meta.rawLayoutMode),
  );
}

final class _BackgroundChanged extends PageChange {
  const _BackgroundChanged(this.before);

  final RawJson? before;

  @override
  Set<String> get expects => const {_backgroundKey};

  @override
  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs) => (
    page.withMeta(page.meta.withRawBackground(before)),
    PageChange.background(page.meta.rawBackground),
  );
}

final class _LandedChanged extends PageChange {
  const _LandedChanged(this.id, this.before);

  final String id;
  final BoxLanded? before;

  @override
  Set<String> get expects => {_landedKey(id)};

  @override
  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs) {
    final n = page.node(id);
    if (n is! BoxRecord) return null;
    final next = before == null ? n.withoutLanded() : n.withLanded(before!);
    return (page.replaceNode(next), PageChange.landed(id, n.landed));
  }
}

final class _LabelChanged extends PageChange {
  const _LabelChanged(this.id, this.before);

  final String id;
  final RawJson? before;

  @override
  Set<String> get expects => {_labelKey(id)};

  @override
  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs) {
    final n = page.node(id);
    // A box sealed since: its label can't change; the step is dropped.
    if (n is! BoxRecord || n.isSealed) return null;
    return (page.replaceNode(n.withRawLabel(before)), PageChange.label(id, n.rawLabel));
  }
}

final class _Replaced extends PageChange {
  _Replaced(this.before, {this.over, this.same});

  // Follows how the box is shown ([PageHistory.reshown]).
  CanvasNode before;
  final bool Function(BoxRecord a, BoxRecord b)? same;

  // Follows what the box's module makes of it without an edit
  // ([PageHistory.reworked]).
  BoxRecord? over;

  bool _isOver(CanvasNode? now) =>
      over == null || (now is BoxRecord && (same?.call(now, over!) ?? now.data == over!.data));

  @override
  bool _holdsOn(NotedPage page) => page.node(before.id) == null || _isOver(page.node(before.id));

  @override
  Set<String> get expects => {_nodeKey(before.id)};

  @override
  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs) {
    final current = page.node(before.id);
    if (current == null) return null;
    final back = before;
    return (page.replaceNode(before), _Replaced(current, over: over != null && back is BoxRecord ? back : null, same: same));
  }
}

final class _Group extends PageChange {
  const _Group(this.changes, {this.independent = false});

  final List<PageChange> changes;
  final bool independent;

  @override
  Set<String> get expects => {for (final c in changes) ...c.expects};

  // A group is reverted whole or not at all.
  @override
  bool _blockedBy(NotedPage page, Set<String> off) =>
      changes.any((c) => c._blockedBy(page, off));

  @override
  bool _holdsOn(NotedPage page) => changes.every((c) => c._holdsOn(page));

  @override
  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs) {
    var p = page;
    final inverses = <PageChange>[];
    for (final c in changes.reversed) {
      final r = c.revert(p, codecs);
      if (r == null) continue;
      p = r.$1;
      inverses.add(r.$2);
    }
    if (inverses.isEmpty) return null;
    return (p, PageChange.group(inverses, independent: independent));
  }
}

final class _Added extends PageChange {
  const _Added(this.id);

  final String id;

  @override
  Set<String> get expects => {_nodeKey(id)};

  @override
  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs) {
    final i = page.indexOf(id);
    if (i < 0) return null;
    return (page.removeNode(id), PageChange.removed(page.nodes[i], i));
  }
}

final class _Removed extends PageChange {
  const _Removed(this.node, this.index);

  final CanvasNode node;
  final int index;

  @override
  Set<String> get expects => {_nodeKey(node.id)};

  @override
  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs) {
    if (page.indexOf(node.id) >= 0) return null;
    return (page.insertNode(node, index), PageChange.added(node.id));
  }
}

final class _BoundsChanged extends PageChange {
  const _BoundsChanged(this.id, this.before, {this.fixedHeightBefore = false});

  final String id;
  final Bounds before;
  final bool fixedHeightBefore;

  @override
  Set<String> get expects => {_boundsKey(id)};

  @override
  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs) {
    final n = page.node(id);
    if (n is! BoxRecord) return null;
    return (
      page.replaceNode(n.withBounds(before).withFixedHeight(fixedHeightBefore)),
      PageChange.bounds(id, n.bounds, fixedHeightBefore: n.fixedHeight),
    );
  }
}

final class _ContentChanged extends PageChange {
  const _ContentChanged(this.id, this.undo, {this.boundsBefore});

  final String id;
  final BoxEdit undo;
  final Bounds? boundsBefore;

  @override
  Set<String> get expects => {
    _contentKey(id),
    if (boundsBefore != null) _boundsKey(id),
  };

  @override
  bool _blockedBy(NotedPage page, Set<String> off) {
    final n = page.node(id);
    return n is BoxRecord && off.contains(n.typeId);
  }

  @override
  bool _cantApplyOn(NotedPage page, CodecRegistry codecs) {
    final n = page.node(id);
    if (n is! BoxRecord || n.isSealed) return true;
    // A module that is off is no change of the box.
    final codec = codecs.codecFor(n.typeId);
    return codec != null && n.dataVersion > codec.dataVersion;
  }

  @override
  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs) {
    final n = page.node(id);
    // A box sealed since: its content can't change; the step is dropped.
    if (n is! BoxRecord || n.isSealed) return null;
    final live = codecs.resolve(n);
    final codec = codecs.codecFor(n.typeId);
    if (live is! LiveBox || codec == null) return null;
    final (data, redo) = undo.apply(live.data);
    var next = commitBox(n, codec, data);
    if (boundsBefore != null) next = next.withBounds(boundsBefore!);
    return (
      page.replaceNode(next),
      PageChange.content(id, redo, boundsBefore: boundsBefore == null ? null : n.bounds),
    );
  }
}

/// The result of [PageHistory.undo] and [PageHistory.redo]. Host only.
final class HistoryStep {
  const HistoryStep._(this.page, this.isChangedElsewhere);

  /// A step was reverted; [page] is the result.
  const HistoryStep.done(NotedPage this.page) : isChangedElsewhere = false;

  /// Nothing to revert, or the top step is blocked and stays.
  static const none = HistoryStep._(null, false);

  /// The top step expects what an outside change replaced: nothing was
  /// reverted and the stale part was dropped.
  static const changedElsewhere = HistoryStep._(null, true);

  /// The reverted page, or null when nothing was reverted.
  final NotedPage? page;

  /// Whether the press was refused because of an outside change.
  final bool isChangedElsewhere;
}

class _Member {
  _Member(this.change);
  PageChange change;
  bool stale = false;
}

// One press of undo or redo: a single step, or the members of a group.
class _Entry {
  _Entry(this.members, {this.independent = false});

  factory _Entry.of(PageChange change) => change is _Group
      ? _Entry([for (final c in change.changes) _Member(c)], independent: change.independent)
      : _Entry([_Member(change)]);

  final List<_Member> members;
  final bool independent;

  bool get anyStale => members.any((m) => m.stale);

  PageChange? get single => members.length == 1 ? members.single.change : null;

  bool blockedBy(NotedPage page, Set<String> off) =>
      members.any((m) => m.change._blockedBy(page, off));

  (NotedPage, PageChange)? revert(NotedPage page, CodecRegistry codecs) {
    var p = page;
    final inverses = <PageChange>[];
    for (final m in members.reversed) {
      final r = m.change.revert(p, codecs);
      if (r == null) continue;
      p = r.$1;
      inverses.add(r.$2);
    }
    if (inverses.isEmpty) return null;
    if (members.length == 1) return (p, inverses.single);
    return (p, PageChange.group(inverses, independent: independent));
  }

  bool expectsAny(Set<String> keys) =>
      members.any((m) => m.change.expects.any(keys.contains));
}

/// How page undo keeps boxes' settings (0239; host only, not the Box API).
///
/// A box's settings (its codes, tombstones, owner and the like) are never an
/// undo step: they are committed outside the history, as an outside change is.
/// So a change that touched only a box's settings doesn't make the steps on
/// that box stale ([onlySettingsDiffer]), and undo or redo of any other step on
/// the box puts the record back with the box's current settings grafted in
/// ([graft]), so an undo can never bring back a revoked code.
abstract interface class BoxSettingsGraft {
  /// Whether [before] and [after], two versions of one box, differ in their
  /// settings and nothing else (revision and stamps aside). False whenever it
  /// can't be told without decoding a box this device doesn't decode.
  bool onlySettingsDiffer(BoxRecord before, BoxRecord after);

  /// [restored] with the settings of [current] (the same box as the page holds
  /// it now), or null to leave [restored] as it is (same settings, or a box
  /// that isn't decoded here).
  BoxRecord? graft(BoxRecord restored, BoxRecord current);
}

/// [BoxSettingsGraft] through the box codecs: only boxes whose module is on,
/// whose type isn't in [disallowed] and whose data the codec reads are decoded
/// (0166).
final class CodecBoxSettingsGraft implements BoxSettingsGraft {
  CodecBoxSettingsGraft(this.codecs, {Set<String> Function()? disallowed})
    : _disallowed = disallowed ?? (() => const {});

  final CodecRegistry codecs;
  final Set<String> Function() _disallowed;

  LiveBox? _live(BoxRecord box) {
    if (_disallowed().contains(box.typeId)) return null;
    final r = codecs.resolve(box);
    return r is LiveBox ? r : null;
  }

  // The record without what an edit restamps (revision, stamps), without its
  // data, which is compared apart, and without its snapshot text, which the
  // codec derives from the data and may show settings in (the steward box
  // lists its unrevoked codes).
  static String _rest(BoxRecord x) =>
      '${x.fields.remove('noted').remove('text').toRaw().text}\u0000'
      '${x.noted.remove('rev').remove('baseRev').remove('device').remove('at').remove('data').toRaw().text}';

  @override
  bool onlySettingsDiffer(BoxRecord before, BoxRecord after) {
    if (before.typeId != after.typeId || _rest(before) != _rest(after)) return false;
    if (codecs.codecFor(before.typeId)?.hasBoxSettings != true) return false;
    final a = _live(before), b = _live(after);
    if (a == null || b == null) return false;
    final c = a.codec;
    final wa = c.withBoxSettings(a.data, null), wb = c.withBoxSettings(b.data, null);
    if (wa == null || wb == null) return false;
    return RawJson.encode(c.encode(wa)).text == RawJson.encode(c.encode(wb)).text;
  }

  @override
  BoxRecord? graft(BoxRecord restored, BoxRecord current) {
    // A sealed record is restored as recorded: no settings write reaches it.
    if (restored.isSealed || restored.typeId != current.typeId) return null;
    // A type without settings: nothing to graft, nothing decoded.
    if (codecs.codecFor(restored.typeId)?.hasBoxSettings != true) return null;
    final r = _live(restored), c = _live(current);
    if (r == null || c == null) return null;
    final now = c.codec.boxSettings(c.data);
    final had = r.codec.boxSettings(r.data);
    if (RawJson.encode(now).text == RawJson.encode(had).text) return null;
    final next = r.codec.withBoxSettings(r.data, now);
    if (next == null) return null;
    return commitBox(restored, r.codec, next);
  }
}

/// Page-level undo and redo stacks.
///
/// Held in memory only and dropped with the page. Undo history never
/// persists (invariant 3 forbids persisted undo for encrypted content, and
/// Prototype 1 doesn't persist any).
///
/// A revert is only applied if the page still holds what the step left. An
/// outside change ([changedElsewhere]) marks the steps that expect the values
/// it changed as stale; a stale step is refused and dropped, never applied.
final class PageHistory {
  PageHistory({this.limit = 200, this.settings});

  final int limit;

  /// Keeps boxes' settings out of undo (see [BoxSettingsGraft]); null: no box
  /// has settings this history knows of.
  final BoxSettingsGraft? settings;
  final List<_Entry> _undo = [];
  final List<_Entry> _redo = [];

  // The redo steps the last [endRedo] ended.
  List<_Entry>? _ended;

  // Outside changes seen so far, and, while a mark is open, the keys each
  // changed (by change number), for steps recorded late.
  int _changes = 0;
  final List<int> _openMarks = [];
  final Map<int, Set<String>> _log = {};

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  /// The number of outside changes seen so far.
  int get mark => _changes;

  /// Opens a mark at the current [mark] and returns it. A step whose "before"
  /// was captured at that point passes it to [record] as `since`. Every mark
  /// opened must be closed with [closeMark].
  int openMark() {
    _openMarks.add(_changes);
    return _changes;
  }

  /// Closes one mark opened by [openMark]. The key log is cleared when none
  /// is left open.
  void closeMark(int mark) {
    _openMarks.remove(mark);
    if (_openMarks.isEmpty) _log.clear();
  }

  /// Closes every open mark.
  void dropMarks() {
    _openMarks.clear();
    _log.clear();
  }

  /// Records [change]. [since] is given when the change's "before" was
  /// captured earlier than now (a mark from [openMark]): members that expect
  /// a value an outside change altered after [since] are recorded stale.
  void record(PageChange change, {int? since}) {
    final entry = _Entry.of(change);
    if (since != null && since < _changes) {
      final keys = _keysSince(since);
      for (final m in entry.members) {
        if (keys == null || m.change.expects.any(keys.contains)) m.stale = true;
      }
    }
    _undo.add(entry);
    if (_undo.length > limit) _undo.removeAt(0);
    _redo.clear();
    _ended = null;
  }

  /// Records [change] as a step that is undone already: redo applies it. What
  /// could be redone before it is dropped, as by any new change.
  void recordUndone(PageChange change) {
    _redo
      ..clear()
      ..add(_Entry.of(change));
    _ended = null;
  }

  // The keys changed after [since], or null if they weren't kept (no mark was
  // open): then everything counts as changed.
  Set<String>? _keysSince(int since) {
    final keys = <String>{};
    for (var n = since + 1; n <= _changes; n++) {
      final k = _log[n];
      if (k == null) return null;
      keys.addAll(k);
    }
    return keys;
  }

  /// Tells the history that the open page was replaced from outside, from
  /// [before] to [after]: another device's merge, another editor, a header
  /// read back from disk. Every step on both stacks that expects a value that
  /// differs between the two pages (compared by stored bytes) becomes stale.
  /// Own changes never call this. [own]: a box whose passphrase this device changed
  /// in the same merge: its adding stays ([endContentHistory]).
  void changedElsewhere(NotedPage before, NotedPage after, {String? own}) {
    if (_undo.isEmpty && _redo.isEmpty && _openMarks.isEmpty) return;
    final keys = _changedKeys(before, after, settings);
    if (keys.isEmpty) return;
    _ended = null;
    _changes++;
    if (_openMarks.isNotEmpty) _log[_changes] = keys;
    for (final e in [..._undo, ..._redo]) {
      if (!e.expectsAny(keys)) continue;
      for (final m in e.members) {
        if (m.change case _Added(:final id) when id == own) continue;
        if (m.change.expects.any(keys.contains)) m.stale = true;
      }
    }
  }

  /// Forgets [change], recorded with [record] and not undone since.
  void forget(PageChange change) => _undo.removeWhere((e) => identical(e.single, change));

  /// Box [id] was edited with no step of this history (typing, which its editor
  /// undoes): the undone steps on its content can't be redone over that.
  void endRedo(String id) {
    final keys = {_nodeKey(id), _contentKey(id)};
    _ended = [..._redo];
    _redo.removeWhere((e) => e.expectsAny(keys));
  }

  /// Box [id]'s content got a boundary that no step crosses (its passphrase
  /// changed): on both stacks, and in what [resumeRedo] would bring back, every
  /// step that holds an earlier version of it goes. An independent group loses
  /// only that part; a dependent one goes whole, so a copy it placed stays with no
  /// step. The box's own adding, and steps on its place, size, order, marker or
  /// label, stay: undoing the adding takes the version of that moment. Returns
  /// whether Undo or Redo lost anything.
  bool endContentHistory(String id) {
    var lost = false;
    // An undone step can be in [_ended] too: each is looked at once.
    for (final e in {..._undo, ..._redo, ...?_ended}) {
      final left = _withoutContent([for (final m in e.members) m.change], id, independent: e.independent);
      final kept = <_Member>[];
      for (final (i, m) in e.members.indexed) {
        final change = left[i];
        if (!identical(change, m.change)) lost = lost || _undo.contains(e) || _redo.contains(e);
        if (change != null) kept.add(m..change = change);
      }
      if (kept.length == e.members.length) continue;
      e.members
        ..clear()
        ..addAll(kept);
    }
    for (final steps in [_undo, _redo, ?_ended]) {
      steps.removeWhere((e) => e.members.isEmpty);
    }
    return lost;
  }

  // What [endContentHistory] leaves of each of [changes], made together: null for
  // one that goes. Beside a replacement, the adding of [id] is the copy that took
  // that box's other version ("Place both"), so it goes with it.
  static List<PageChange?> _withoutContent(List<PageChange> changes, String id, {required bool independent}) {
    final placed = !independent && changes.any((c) => c is _Replaced);
    PageChange? of(PageChange c) {
      switch (c) {
        case _ContentChanged(id: final x) when x == id:
        case _Replaced(before: CanvasNode(id: final x)) when x == id:
        case _Removed(node: CanvasNode(id: final x)) when x == id:
          return null;
        case _Added(id: final x) when x == id && placed:
          return null;
        case _Group():
          final left = _withoutContent(c.changes, id, independent: c.independent);
          if (c.changes.every(left.contains)) return c;
          final rest = [...left.nonNulls];
          return rest.isEmpty ? null : PageChange.group(rest, independent: c.independent);
        default:
          return c;
      }
    }

    final left = [for (final c in changes) of(c)];
    return independent || !left.contains(null) ? left : List.filled(left.length, null);
  }

  /// An edit that ended no Redo: there is no [endRedo] to take back.
  void keptRedo() => _ended = null;

  /// Takes the last [endRedo] back: that was no edit. Nothing after a step,
  /// [keptRedo] or [changedElsewhere].
  void resumeRedo() {
    final ended = _ended;
    if (ended == null) return;
    _ended = null;
    _redo
      ..clear()
      ..addAll(ended);
  }

  /// Adds [change] to what can be redone, before the step that is redone first is
  /// undone. [dropRedo] takes it out again.
  void keepRedo(PageChange change) => _redo.add(_Entry.of(change));

  void dropRedo(PageChange change) => _redo.removeWhere((e) => identical(e.single, change));

  /// Its module wrote box [was] as [now] without an edit (a measurement, a save):
  /// what was left as [was] is left as [now].
  void reworked(BoxRecord was, BoxRecord now) {
    for (final e in [..._undo, ..._redo, ...?_ended]) {
      for (final m in e.members) {
        final change = m.change;
        if (change is _Replaced && change.over != null && change.before.id == was.id && change._isOver(was)) change.over = now;
      }
    }
  }

  /// Box [id] is shown another way now (a view, a zoom), which is no step: [show]
  /// makes the same change in the versions of it that a redo would put back whole.
  void reshown(String id, BoxRecord Function(BoxRecord box) show) {
    for (final e in _redo) {
      for (final m in e.members) {
        final change = m.change;
        if (change is! _Replaced || change.before.id != id) continue;
        if (change.before case final BoxRecord box) change.before = show(box);
        if (change.over case final BoxRecord box) change.over = show(box);
      }
    }
  }

  /// Box [id], which the page doesn't hold now, comes back as [change] makes it
  /// from the version a step would put back (null: as it was). For settings that
  /// are taken back after the box was deleted (0239): no step is added or ends.
  void changeRemoved(String id, BoxRecord? Function(BoxRecord box) change) {
    PageChange of(PageChange c) => switch (c) {
      _Removed(node: final BoxRecord box, :final index) when box.id == id => PageChange.removed(change(box) ?? box, index),
      _Group(:final changes, :final independent) => PageChange.group([for (final x in changes) of(x)], independent: independent),
      _ => c,
    };
    for (final e in [..._undo, ..._redo]) {
      if (!e.expectsAny({_nodeKey(id)})) continue;
      for (final m in e.members) {
        m.change = of(m.change);
      }
    }
  }

  /// Forgets the record of adding [id], and any later changes to it. Used
  /// when an empty box is discarded, so undo doesn't stop on a no-op. Safe
  /// because no other change can depend on a box that was never filled.
  void forgetAdded(String id) {
    final i = _undo.lastIndexWhere(
      (e) => switch (e.single) {
        _Added(id: final x) => x == id,
        _ => false,
      },
    );
    if (i < 0) return;
    _undo.removeAt(i);
    _undo.removeWhere(
      (e) => switch (e.single) {
        _BoundsChanged(id: final x) => x == id,
        _ContentChanged(id: final x) => x == id,
        _LabelChanged(id: final x) => x == id,
        _Order(id: final x) => x == id,
        _LayoutChanged(id: final x) => x == id,
        _ => false,
      },
    );
  }

  /// Whether the step undo takes next is the addition of node [id] alone. Host
  /// only.
  bool lastAdded(String id) => switch (_undo.lastOrNull?.single) {
    _Added(id: final x) => x == id,
    _ => false,
  };

  /// Takes box [id], which its editor left empty, off [page] and returns the
  /// result. A box a step emptied is recorded as removed with the latest
  /// content it held, also when other steps came after, so one undo brings it
  /// back whole. Any other is forgotten ([forgetAdded]), unless redo would fill
  /// it: then redo brings the box back first. [isEmpty] tells whether a version
  /// of the box is empty.
  NotedPage discardEmpty(
    String id,
    NotedPage page,
    CodecRegistry codecs, {
    required bool Function(BoxRecord box) isEmpty,
  }) {
    final index = page.indexOf(id);
    final filled = _takeFilled(id, page, codecs, isEmpty);
    if (filled != null) {
      record(PageChange.removed(filled, index));
      return page.removeNode(id);
    }
    forgetAdded(id);
    final next = _redo.lastOrNull;
    if (next != null && !next.anyStale && _isContentOf(next, id)) {
      _redo.add(_Entry.of(PageChange.removed(page.nodes[index], index)));
    }
    return page.removeNode(id);
  }

  // The type of the encrypted box: what one held is never put in a new step.
  static const _encryptedType = 'noted.encrypted';

  // The empty box [id] of [page] with the latest content the undo steps give
  // back, or null: it held none since it was added, or an outside change came
  // in between (0204). The content steps gone back over leave the stack: the
  // caller's removal takes their place. The steps between them stay.
  BoxRecord? _takeFilled(String id, NotedPage page, CodecRegistry codecs, bool Function(BoxRecord box) isEmpty) {
    final box = page.node(id);
    if (box is! BoxRecord || box.typeId == _encryptedType) return null;
    var was = page;
    final taken = <(_Entry, _Member)>[];
    for (final e in _undo.reversed) {
      for (final m in e.members.reversed) {
        switch (m.change) {
          case _Added(id: final x) when x == id:
            return null;
          case _ContentChanged(id: final x) when x == id:
          case _Replaced(before: CanvasNode(id: final x)) when x == id:
            if (m.stale || (e.anyStale && !e.independent)) return null;
            final r = m.change.revert(was, codecs);
            if (r == null) return null;
            was = r.$1;
            taken.add((e, m));
          default:
            continue;
        }
        final before = _graft(page, was).node(id);
        if (before is! BoxRecord || before.typeId == _encryptedType) return null;
        if (isEmpty(before)) continue;
        for (final (e, m) in taken) {
          e.members.remove(m);
        }
        _undo.removeWhere((e) => e.members.isEmpty);
        return before;
      }
    }
    return null;
  }

  static bool _isContentOf(_Entry e, String id) => switch (e.single) {
    _ContentChanged(id: final x) => x == id,
    _ => false,
  };

  /// Whether undo (redo) has a step that isn't blocked: the stack is
  /// non-empty and its top doesn't revert through a codec of a type in
  /// [blockedTypes] (a type the page disallows).
  bool canUndoOn(NotedPage page, {Set<String> blockedTypes = const {}}) =>
      _undo.isNotEmpty && !_undo.last.blockedBy(page, blockedTypes);

  bool canRedoOn(NotedPage page, {Set<String> blockedTypes = const {}}) =>
      _redo.isNotEmpty && !_redo.last.blockedBy(page, blockedTypes);

  /// Undoes the latest change that still applies. Content changes are
  /// replayed through [codecs]. A top step blocked by [blockedTypes] stays
  /// where it is and nothing is undone ([HistoryStep.none]). A stale step is
  /// refused ([HistoryStep.changedElsewhere]).
  HistoryStep undo(
    NotedPage page,
    CodecRegistry codecs, {
    Set<String> blockedTypes = const {},
  }) => _step(page, codecs, _undo, _redo, blockedTypes);

  HistoryStep redo(
    NotedPage page,
    CodecRegistry codecs, {
    Set<String> blockedTypes = const {},
  }) => _step(page, codecs, _redo, _undo, blockedTypes);

  HistoryStep _step(
    NotedPage page,
    CodecRegistry codecs,
    List<_Entry> from,
    List<_Entry> to,
    Set<String> blockedTypes,
  ) {
    while (from.isNotEmpty) {
      final top = from.last;
      if (top.blockedBy(page, blockedTypes)) return HistoryStep.none;
      for (final m in top.members) {
        if (!m.change._holdsOn(page) || top.independent && m.change._cantApplyOn(page, codecs)) m.stale = true;
      }
      if (top.anyStale) {
        // A dependent entry goes whole; an independent group keeps the rest.
        if (top.independent) {
          top.members.removeWhere((m) => m.stale);
          if (top.members.isEmpty) from.removeLast();
        } else {
          from.removeLast();
        }
        return HistoryStep.changedElsewhere;
      }
      from.removeLast();
      _ended = null;
      final result = top.revert(page, codecs);
      if (result == null) continue;
      to.add(_Entry.of(result.$2));
      return HistoryStep.done(_graft(page, result.$1));
    }
    return HistoryStep.none;
  }

  // [next], the page a step put back, with every box that the step changed
  // carrying the settings it has on [page] now: settings are never undone.
  NotedPage _graft(NotedPage page, NotedPage next) {
    final g = settings;
    if (g == null) return next;
    var out = next;
    for (final n in next.nodes) {
      // A sealed record is put back as recorded, never grafted.
      if (n is! BoxRecord || n.isSealed) continue;
      final now = page.node(n.id);
      if (now is! BoxRecord || identical(now, n)) continue;
      final grafted = g.graft(n, now);
      if (grafted != null) out = out.replaceNode(grafted);
    }
    return out;
  }
}

// The keys whose stored bytes differ between [a] and [b]. A box whose two
// versions differ only in their settings ([BoxSettingsGraft]) changes no key:
// settings are never an undo step, and a revert grafts the current ones in.
Set<String> _changedKeys(NotedPage a, NotedPage b, BoxSettingsGraft? settings) {
  final sa = _signatures(a);
  final sb = _signatures(b);
  final keys = <String>{};
  for (final id in {...sa.keys, ...sb.keys}) {
    final x = sa[id];
    final y = sb[id];
    if (x == null || y == null) {
      keys.addAll(_allKeys(id));
      continue;
    }
    final names = _keyNames;
    final differ = [for (var i = 0; i < names.length; i++) if (x[i] != y[i]) i];
    if (differ.isEmpty) continue;
    if (settings != null && differ.every((i) => i <= 1)) {
      final na = a.node(id), nb = b.node(id);
      if (na is BoxRecord && nb is BoxRecord && settings.onlySettingsDiffer(na, nb)) continue;
    }
    for (final i in differ) {
      keys.add('${names[i]}:$id');
    }
  }
  if (a.meta.rawBackground?.text != b.meta.rawBackground?.text) {
    keys.add(_backgroundKey);
  }
  if (a.meta.rawLayoutMode?.text != b.meta.rawLayoutMode?.text) {
    keys.add(_pageLayoutKey);
  }
  return keys;
}

const _keyNames = ['node', 'content', 'bounds', 'landed', 'order', 'layout', 'label'];

Iterable<String> _allKeys(String id) => [for (final n in _keyNames) '$n:$id'];

// Per node id: the stored text of each key, in _keyNames order.
Map<String, List<String?>> _signatures(NotedPage page) {
  final out = <String, List<String?>>{};
  final nodes = page.nodes;
  for (var i = 0; i < nodes.length; i++) {
    final n = nodes[i];
    final after = i == 0 || !hasOwnId(nodes[i - 1]) ? null : nodes[i - 1].id;
    out[n.id] = [
      n.toRaw().text,
      if (n is BoxRecord)
        '${n.rev}\u0000${n.typeId}\u0000${n.dataVersion}\u0000${n.data?.text}\u0000${n.snapshotText}'
      else
        null,
      if (n is BoxRecord) '${n.bounds.x},${n.bounds.y},${n.bounds.width},${n.bounds.height},${n.fixedHeight}' else null,
      if (n is BoxRecord) n.noted['landed']?.text else null,
      after,
      if (n is BoxRecord) n.rawLayout?.text else null,
      if (n is BoxRecord) n.rawLabel?.text else null,
    ];
  }
  return out;
}
