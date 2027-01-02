// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'draft_hook.dart';
import 'flow_export.dart';
import 'flow_header.dart';
import 'flow_module.dart';
import 'flow_view.dart' show FlowBoxTarget, commitFlowOps, flowArrangeFlowchartOnly, flowClearToMoveText, flowMakeTrackerBlocked, releaseFlowFocus;
import 'roadmap_layout.dart';
import 'roadmap_painter.dart';
import 'timeline_painter.dart';
import 'tracker_support.dart';

/// The views a Roadmap column drills down into.
const List<FlowView> roadmapDrillViews = [FlowView.timeline, FlowView.flowchart, FlowView.orgChart];

/// A flow box shown as a Roadmap: one column per top-level item (a phase),
/// its subtree as rows, a roll-up header per column. With [editable] false
/// (the read view) it takes no input. The header is drawn by the caller.
class RoadmapView extends StatefulWidget {
  const RoadmapView({
    super.key,
    required this.module,
    required this.box,
    required this.editable,
    this.onDrill,
    this.only,
    this.sort = FlowTrackerSort.stored,
    this.trackerView = FlowTrackerView.none,
    this.onEdit,
  });

  final FlowModule module;
  final BoxContext<FlowData> box;
  final bool editable;

  /// Called with a phase id and the view chosen from its title's menu
  /// ("Show in Timeline", ...). No menu when null.
  final void Function(String phase, FlowView view)? onDrill;

  /// The ids shown (a tracker's Type and Priority filter), or null for all.
  final Set<String>? only;

  /// How the work items under each parent are sorted (display only).
  final FlowTrackerSort sort;

  /// The tracker's filter: a new item gets its Type and Priority, so it shows.
  final FlowTrackerView trackerView;

  /// Opens the item editor for a phase ("Edit phase..." in its title menu);
  /// no entry when null.
  final Future<void> Function(String id)? onEdit;

  @override
  State<RoadmapView> createState() => RoadmapViewState();
}

// What the open text field edits: a title, a new step in a phase, or a new
// phase.
sealed class _Edit {
  const _Edit();
}

final class _EditTitle extends _Edit {
  const _EditTitle(this.id);
  final String id;
}

final class _AddStep extends _Edit {
  const _AddStep(this.phase);
  final String phase;
}

final class _AddPhase extends _Edit {
  const _AddPhase();
}

enum _Drag { scroll, step, column }

/// The state of a [RoadmapView]: scroll, selection, collapsed rows, the open
/// editor and the layout cache, all dropped with the view and never stored.
class RoadmapViewState extends State<RoadmapView> with DraftCommitHook<RoadmapView> implements FlowBoxTarget {
  late FlowData _data;
  final Set<String> _selected = {};
  final Set<String> _collapsed = {};
  Offset _scroll = Offset.zero;
  Size _view = Size.zero;
  final FocusNode _focus = FocusNode(debugLabel: 'flow roadmap');
  final FocusNode _editorFocus = FocusNode(debugLabel: 'flow roadmap editor');
  _Edit? _edit;
  final TextEditingController _editor = TextEditingController();
  Offset? _doubleTapAt;

  _Drag? _drag;
  String? _dragId;
  Offset? _dragAt;
  RoadmapDrop? _drop;
  int? _slot;

  RoadmapLayout? _layout;
  FlowData? _layoutData;
  int _collapseVersion = 0;
  int? _layoutCollapseVersion;

  /// The data shown (for tests).
  FlowData get data => _data;

  /// The selected item ids that are shown (for tests).
  Set<String> get selected => Set.unmodifiable(_selected.where(_isShown));
  // The filter's ids: an item it hides is never acted on, though it may still
  // be selected from before.
  bool _isShown(String id) => widget.only?.contains(id) ?? true;

  void _dropHidden() => _selected.removeWhere((id) => !_isShown(id));


  /// The collapsed rows (for tests).
  Set<String> get collapsed => Set.unmodifiable(_collapsed);

  /// The view's scroll offset into the content.
  Offset get scroll => _scroll;

  /// The current layout (for tests and export).
  RoadmapLayout get layout {
    final l = _layout;
    if (l != null &&
        identical(_layoutData, _data) &&
        _layoutCollapseVersion == _collapseVersion &&
        identical(_layoutOnly, widget.only) &&
        _layoutSort == widget.sort) {
      return l;
    }
    _layoutData = _data;
    _layoutCollapseVersion = _collapseVersion;
    _layoutOnly = widget.only;
    _layoutSort = widget.sort;
    return _layout = layoutRoadmap(_data, collapsed: _collapsed, only: widget.only, sort: widget.sort, expandedDone: _expandedDone, foldDone: widget.editable);
  }

  Set<String>? _layoutOnly;
  FlowTrackerSort? _layoutSort;

  // The Done phases of a tracker the user opened (view state only).
  final Set<String> _expandedDone = {};

  /// The Done phases shown open (for tests).
  Set<String> get expandedDone => Set.unmodifiable(_expandedDone);

  /// Opens or folds a tracker's Done phase. View state: not saved, no undo
  /// step.
  void toggleDone(String phase) => setState(() {
    if (!_expandedDone.remove(phase)) _expandedDone.add(phase);
    _collapseVersion++;
  });

  /// The chart-local position of content point [c].
  Offset contentToLocal(Offset c) => c - _scroll;

  @override
  void initState() {
    super.initState();
    _data = widget.box.data;
    _focus.addListener(_focusChanged);
  }

  @override
  void didUpdateWidget(RoadmapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.box.data, oldWidget.box.data) && !identical(widget.box.data, _data)) {
      final was = _data;
      _data = widget.box.data;
      _selected.removeWhere((id) => !_data.itemsById.containsKey(id));
      _dropGoneEdit(was, _data);
    }
    if (!identical(widget.only, oldWidget.only)) _dropHidden();
  }

  // The item being edited, or the phase a step is typed in, was deleted
  // elsewhere: what was typed brings it back.
  void _dropGoneEdit(FlowData was, FlowData now) {
    final text = _editor.text;
    switch (_edit) {
      case _EditTitle(:final id) when !now.itemsById.containsKey(id):
        _edit = null;
        loseDraft(
          was.itemsById[id]?.title == text ? null : FlowPutBack.item(was, now, id, FlowWireOp.updateItem(id, {'title': text}), text),
        );
      case _AddStep(:final phase) when !now.itemsById.containsKey(phase):
        _edit = null;
        loseDraft(text.trim().isEmpty ? null : FlowPutBack.step(was, now, phase, text));
      case _:
    }
  }

  /// The page has [now], which this view doesn't show yet: what was typed in an
  /// item it deletes is put back in it.
  void meetPage(FlowData now) {
    setState(() => _dropGoneEdit(_data, now));
    commitLost(now: now);
  }

  @override
  void dispose() {
    unhookDraft();
    _focus.removeListener(_focusChanged);
    releaseFlowFocus(widget.module, this);
    _focus.dispose();
    _editorFocus.dispose();
    _editor.dispose();
    super.dispose();
  }

  void _focusChanged() {
    final f = widget.module.focused;
    if (_focus.hasFocus) {
      f.value = this;
    } else if (identical(f.value, this)) {
      f.value = null;
    }
  }

  // Committing -----------------------------------------------------------

  /// Applies [ops] as one undo step. False (with a notice) when refused; [typed] is
  /// the text of the editor they are from, which the notice then keeps.
  bool apply(List<FlowOp> ops, {String typed = ''}) {
    if (ops.isEmpty || !widget.editable && typed.isEmpty) return false;
    final why = commitDraftOps(ops);
    if (why == null) return true;
    showFlowRefusal(ScaffoldMessenger.maybeOf(context), why, typed: typed);
    return false;
  }

  @override
  String? commitDraftOps(List<FlowOp> ops, {FlowData? now}) {
    if (!widget.editable) return 'This box can\'t be changed.';
    final r = commitFlowOps(context, widget.box, _data, ops, now: now);
    if (r is FlowOpError) return r.message;
    setState(() {
      _data = (r as FlowOpsApplied).data;
      _selected.removeWhere((id) => !_data.itemsById.containsKey(id));
    });
    return null;
  }

  @override
  bool get draftOpen => _edit != null;

  /// Hides or shows [id]'s children. View state: not saved, no undo step.
  void toggleCollapsed(String id) {
    if (layout.byRow[id]?.$2.hasChildren != true) return;
    setState(() {
      if (!_collapsed.remove(id)) _collapsed.add(id);
      _collapseVersion++;
      _selected.removeWhere((s) => !layout.byRow.containsKey(s) && !layout.byPhase.containsKey(s));
    });
  }

  /// The `move` for step [id] dropped at [drop], or null when it lands where
  /// it already is.
  FlowWireOp? dropOp(String id, RoadmapDrop drop) {
    final item = _data.itemsById[id];
    if (item == null) return null;
    final op = FlowWireOp.move(id, {'parent': drop.parent, 'after': drop.after});
    final r = applyFlowOps(_data, [op]);
    if (r is! FlowOpsApplied) return op; // refused on apply, with its message
    final before = [for (final row in flowTreeRows(_data)) row.item.id];
    final after = [for (final row in flowTreeRows(r.data)) row.item.id];
    if (r.data.itemsById[id]!.parent == item.parent && listEquals(before, after)) return null;
    return op;
  }

  /// The `move` that puts phase [id] at column slot [slot] (0 is first).
  FlowWireOp? columnOp(String id, int slot) {
    final others = [
      for (final c in layout.columns)
        if (c.id != id) c.id,
    ];
    final at = layout.byPhase[id]?.index;
    final s = slot.clamp(0, others.length);
    if (at == null || s == at) return null;
    return FlowWireOp.move(id, {'parent': null, 'after': s == 0 ? null : others[s - 1]});
  }

  /// Moves the selected step to the end of the previous ([forward] false) or
  /// next column, or the selected phase one column over.
  void shiftColumn(bool forward) {
    final id = _selected.length == 1 ? _selected.first : null;
    if (id == null) return;
    final l = layout;
    final phase = l.byPhase[id];
    if (phase != null) {
      final slot = phase.index + (forward ? 1 : -1);
      if (slot < 0 || slot >= l.columns.length) return;
      final op = columnOp(id, slot);
      if (op != null) apply([op]);
      return;
    }
    final at = l.byRow[id];
    if (at == null) return;
    final to = at.$1.index + (forward ? 1 : -1);
    if (to < 0 || to >= l.columns.length) return;
    final target = l.columns[to];
    apply([
      FlowWireOp.move(id, {'parent': target.id, 'after': flowLastChildId(_data, target.id)}),
    ]);
  }

  // FlowBoxTarget -----------------------------------------------------------

  List<String> get _targets => [
    for (final i in _data.items)
      if (_selected.contains(i.id) && _isShown(i.id)) i.id,
  ];

  @override
  bool get hasSelection => _targets.isNotEmpty;

  @override
  String? get autoArrangeBlocked => flowArrangeFlowchartOnly;

  @override
  String? get makeTrackerBlocked => flowMakeTrackerBlocked(_data, editable: widget.editable);

  @override
  void makeTracker() {
    if (makeTrackerBlocked == null) apply([FlowWireOp.setTracker()]);
  }

  @override
  void autoArrange() {}

  @override
  void setStatusAt(int index) {
    if (index < 0 || index >= _data.statuses.length || _targets.isEmpty) return;
    apply([FlowWireOp.setStatus(_targets, _data.statuses[index].id)]);
  }

  @override
  void showStatusMenu() {
    final ids = _targets;
    if (ids.isEmpty || !mounted) return;
    final l = layout;
    final id = ids.first;
    final badge = l.byPhase[id]?.badge ?? l.byRow[id]?.$2.badge;
    final box = context.findRenderObject() as RenderBox?;
    final local = badge == null ? Offset.zero : contentToLocal(badge.bottomLeft);
    _statusMenu(ids, box == null ? local : box.localToGlobal(local));
  }

  Future<void> _statusMenu(List<String> ids, Offset global) async {
    final palette = FlowPalette.of(context);
    final picked = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(global.dx, global.dy, global.dx, global.dy),
      items: [
        for (final (i, s) in _data.statuses.indexed)
          NotedMenuItem<String>(
            key: ValueKey('flow-status-item-${s.id}'),
            value: s.id,
            label: s.label,
            leading: FlowStatusDot(palette.statusColor(_data, s)),
            shortcut: i < 9 ? '${_modifierLabel()}+${i + 1}' : null,
          ),
      ],
    );
    if (picked == null || !mounted) return;
    apply([FlowWireOp.setStatus(ids, picked)]);
  }

  Future<void> _drillMenu(String phase, Offset global) async {
    final drill = widget.onDrill;
    if (drill == null) return;
    final item = _data.itemsById[phase];
    final tracked = _data.isTracker && item != null && item.trackerKind != null;
    final picked = await showMenu<Object>(
      context: context,
      position: RelativeRect.fromLTRB(global.dx, global.dy, global.dx, global.dy),
      items: [
        for (final v in roadmapDrillViews)
          NotedMenuItem<Object>(
            key: ValueKey('flow-drill-${v.value}'),
            value: v,
            label: 'Show in ${FlowHeader.viewLabel(v)}',
          ),
        if (tracked && widget.onEdit != null && item.trackerKind == FlowItemKind.phase)
          const NotedMenuItem<Object>(key: ValueKey('flow-phase-edit'), value: 'edit', label: 'Edit phase…'),
        if (item != null && flowCanMakePhase(_data, item))
          const NotedMenuItem<Object>(key: ValueKey('flow-make-phase'), value: 'makePhase', label: 'Make this a phase'),
        if (tracked && flowIsDonePhase(item))
          NotedMenuItem<Object>(
            key: const ValueKey('flow-phase-fold'),
            value: 'fold',
            label: _expandedDone.contains(phase) ? 'Fold this Done phase' : 'Open this Done phase',
          ),
      ],
    );
    if (picked == null || !mounted) return;
    if (picked is FlowView) {
      drill(phase, picked);
    } else if (picked == 'edit') {
      await widget.onEdit!(phase);
    } else if (picked == 'fold') {
      toggleDone(phase);
    } else if (picked == 'makePhase') {
      final r = trackerMakePhaseOps(_data, phase);
      if (r.ops == null) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(r.refusal!)));
      } else {
        apply(r.ops!);
      }
    }
  }

  static String _modifierLabel() =>
      defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS ? 'Cmd' : 'Ctrl';

  // Scroll -------------------------------------------------------------------

  Offset _clamp(Offset s) {
    final l = layout;
    final maxX = math.max(0.0, l.contentWidth - _view.width);
    final maxY = math.max(0.0, l.contentHeight - _view.height);
    return Offset(s.dx.clamp(0.0, maxX), s.dy.clamp(0.0, maxY));
  }

  bool _canScroll(Offset delta) => _clamp(_scroll + delta) != _scroll;

  void _scrollBy(Offset delta) {
    final next = _clamp(_scroll + delta);
    if (next != _scroll) setState(() => _scroll = next);
  }

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || HardwareKeyboard.instance.isControlPressed) return;
    var delta = event.scrollDelta;
    if (HardwareKeyboard.instance.isShiftPressed && delta.dx == 0) delta = Offset(delta.dy, 0);
    // Only claim the wheel when the view actually scrolls; otherwise the
    // canvas pans.
    if (!_canScroll(delta)) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) => _scrollBy(delta));
  }

  void _onPanZoomStart(PointerPanZoomStartEvent e) {
    if (_canScroll(const Offset(1, 1)) || _canScroll(const Offset(-1, -1))) TrackpadClaims.claim(e.pointer);
  }

  void _onPanZoomUpdate(PointerPanZoomUpdateEvent e) {
    if (TrackpadClaims.isClaimed(e.pointer)) _scrollBy(-e.localPanDelta);
  }

  // Gestures -----------------------------------------------------------------

  Offset _content(Offset local) => local + _scroll;

  void _select(String id, {required bool toggle}) {
    setState(() {
      if (toggle) {
        if (!_selected.remove(id)) _selected.add(id);
      } else {
        _selected
          ..clear()
          ..add(id);
      }
    });
  }

  void _onTapUp(TapUpDetails d) {
    _focus.requestFocus();
    final p = _content(d.localPosition);
    final l = layout;
    final chevron = l.chevronAt(p);
    if (chevron != null) {
      toggleCollapsed(chevron);
      return;
    }
    final badge = l.badgeAt(p);
    if (badge != null) {
      _statusMenu(_selected.contains(badge) ? _targets : [badge], d.globalPosition);
      return;
    }
    final title = l.titleAt(p);
    if (title != null) {
      _select(title, toggle: false);
      _drillMenu(title, d.globalPosition);
      return;
    }
    final add = l.addRowAt(p);
    if (add != null) {
      _startEdit(_AddStep(add));
      return;
    }
    if (l.addPhaseAt(p)) {
      _startEdit(const _AddPhase());
      return;
    }
    final id = l.itemAt(p);
    if (id == null) {
      setState(_selected.clear);
      return;
    }
    final k = HardwareKeyboard.instance;
    _select(id, toggle: k.isControlPressed || k.isMetaPressed);
  }

  void _onDoubleTap() {
    final at = _doubleTapAt;
    if (at == null) return;
    final id = layout.itemAt(_content(at));
    if (id != null) _startEdit(_EditTitle(id));
  }

  void _onPanStart(DragStartDetails d) {
    final p = _content(d.localPosition);
    final l = layout;
    _drag = _Drag.scroll;
    _dragId = null;
    if (l.chevronAt(p) != null || l.badgeAt(p) != null) return;
    final row = l.rowAt(p);
    if (row != null) {
      _drag = _Drag.step;
      _dragId = row.item.id;
      return;
    }
    final header = l.headerAt(p);
    if (header != null) {
      _drag = _Drag.column;
      _dragId = header.id;
    }
  }

  int _slotAt(double x) {
    final id = _dragId;
    var slot = 0;
    for (final c in layout.columns) {
      if (c.id == id) continue;
      if (x > c.rect.center.dx) slot++;
    }
    return slot;
  }

  void _onPanUpdate(DragUpdateDetails d) {
    final id = _dragId;
    switch (_drag) {
      case _Drag.scroll:
        _scrollBy(-d.delta);
      case _Drag.step when id != null:
        final p = _content(d.localPosition);
        setState(() {
          _dragAt = p;
          _drop = layout.dropAt(_data, id, p);
        });
      case _Drag.column when id != null:
        final p = _content(d.localPosition);
        setState(() {
          _dragAt = p;
          _slot = _slotAt(p.dx);
        });
      default:
        break;
    }
  }

  void _onPanEnd(DragEndDetails _) {
    final kind = _drag, id = _dragId, drop = _drop, slot = _slot;
    _onPanCancel();
    if (id == null) return;
    if (kind == _Drag.step && drop != null) {
      // Under a sort the place in a phase isn't the stored one: the drop would
      // change an order that can't be seen. Into another phase it may go.
      if (widget.sort != FlowTrackerSort.stored && _data.itemsById[id]?.parent == drop.parent) {
        ScaffoldMessenger.maybeOf(context)
          ?..clearSnackBars()
          ..showSnackBar(const SnackBar(content: Text(flowClearToMoveText)));
        return;
      }
      final op = dropOp(id, drop);
      if (op != null) apply([op]);
    } else if (kind == _Drag.column && slot != null) {
      final op = columnOp(id, slot);
      if (op != null) apply([op]);
    }
  }

  void _onPanCancel() {
    setState(() {
      _drag = null;
      _dragId = null;
      _dragAt = null;
      _drop = null;
      _slot = null;
    });
  }

  // The column-drag marker: a vertical line at the slot.
  Rect? get _slotMarker {
    final slot = _slot;
    if (slot == null) return null;
    final others = [
      for (final c in layout.columns)
        if (c.id != _dragId) c,
    ];
    final x = slot < others.length ? others[slot].rect.left - roadmapGap / 2 : layout.addPhase.left - roadmapGap / 2;
    return Rect.fromLTWH(x - 1, roadmapGap, 2, roadmapHeaderHeight);
  }

  // Editing ------------------------------------------------------------------

  void _startEdit(_Edit e) {
    if (!widget.editable) return;
    String text = '';
    if (e is _EditTitle) {
      final item = _data.itemsById[e.id];
      if (item == null) return;
      text = item.title;
    }
    setState(() {
      _edit = e;
      _editor.text = text;
      _editor.selection = TextSelection(baseOffset: 0, extentOffset: text.length);
    });
    hookDraft();
    // `autofocus` doesn't take focus from the view's own node, which a tap
    // has just claimed: the field asks for it once it is built.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _edit == e) _editorFocus.requestFocus();
    });
  }

  /// Ends the open editor: [commit] saves it. A new step that was saved
  /// opens the next empty one in the same column.
  void _editDone({required bool commit}) {
    final e = _edit;
    if (e == null) return;
    final text = _editor.text;
    setState(() => _edit = null);
    unhookDraft();
    if (commit) _commitEdit(e, text);
    // A saved step opens the next one, which keeps the text field's focus.
    if (_edit == null) _focus.requestFocus();
  }

  @override
  String get draftBoxId => widget.box.boxId;

  /// The notebook is about to save and close the page: an open draft is
  /// committed now. A saved step doesn't open the next one.
  @override
  void commitDraft() {
    commitLost();
    final e = _edit;
    if (e == null) return;
    final text = _editor.text;
    setState(() => _edit = null);
    unhookDraft();
    _commitEdit(e, text, next: false);
  }

  void _commitEdit(_Edit e, String text, {bool next = true}) {
    switch (e) {
      case _EditTitle(:final id):
        final item = _data.itemsById[id];
        if (item != null && item.title != text) {
          apply([FlowWireOp.updateItem(id, {'title': text})], typed: text);
        }
      case _AddStep(:final phase):
        if (text.trim().isEmpty) return;
        if (addStep(phase, text) && next) _startEdit(_AddStep(phase));
      case _AddPhase():
        if (text.trim().isEmpty) return;
        addPhase(text);
    }
  }

  /// Adds a step titled [title] at the end of [phase]: one undo step.
  ///
  /// The end is the stored one, whatever a filter or a sort shows; the new step
  /// gets the filter's Type and Priority, so it is shown.
  bool addStep(String phase, String title) {
    final id = newId();
    return apply([
      FlowWireOp.addItem({
        'id': id,
        'title': title,
        'parent': phase,
        'after': flowLastChildId(_data, phase),
        ...flowTrackerNewItemFields(_data, widget.trackerView),
      }),
    ], typed: title);
  }

  /// Adds a phase titled [title] after the last one: one undo step. In a
  /// tracker it is a Later phase.
  bool addPhase(String title) {
    return apply([
      FlowWireOp.addItem({
        'id': newId(),
        'title': title,
        'after': flowLastChildId(_data, null),
        if (_data.isTracker) ...{'kind': FlowItemKind.phase, 'state': FlowPhaseStateValue.later},
      }),
    ], typed: title);
  }

  /// Adds an empty row below the selected one, with the same parent, and
  /// edits its title; on a selected phase, a step at its end.
  void addBelow() {
    final id = _selected.length == 1 ? _selected.first : null;
    if (id == null) return;
    final l = layout;
    if (l.byPhase.containsKey(id)) {
      _startEdit(_AddStep(id));
      return;
    }
    final item = _data.itemsById[id];
    if (item == null) return;
    final parent = item.parent ?? l.byRow[id]?.$1.id;
    final n = newId();
    if (!apply([
      FlowWireOp.addItem({'id': n, 'title': '', 'parent': ?parent, 'after': id, ...flowTrackerNewItemFields(_data, widget.trackerView)}),
    ])) {
      return;
    }
    // An editor is never opened without a row: under a filter the row is there
    // once the box has been built again.
    if (layout.byRow.containsKey(n)) return _editNew(n);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && layout.byRow.containsKey(n)) _editNew(n);
    });
  }

  void _editNew(String n) {
    setState(() {
      _selected
        ..clear()
        ..add(n);
    });
    _startEdit(_EditTitle(n));
  }

  // Keyboard -----------------------------------------------------------------

  static final Map<LogicalKeyboardKey, int> _digits = {
    LogicalKeyboardKey.digit1: 0,
    LogicalKeyboardKey.digit2: 1,
    LogicalKeyboardKey.digit3: 2,
    LogicalKeyboardKey.digit4: 3,
    LogicalKeyboardKey.digit5: 4,
    LogicalKeyboardKey.digit6: 5,
    LogicalKeyboardKey.digit7: 6,
    LogicalKeyboardKey.digit8: 7,
    LogicalKeyboardKey.digit9: 8,
  };

  // The ids of column [c] in keyboard order: the phase, then its shown rows.
  List<String> _slots(RoadmapColumn c) => [c.id, for (final r in c.rows) r.item.id];

  void _moveSelection(int dRow, int dCol) {
    final l = layout;
    if (l.columns.isEmpty) return;
    final cur = _selected.length == 1 ? _selected.first : null;
    var col = 0, row = 0;
    if (cur != null) {
      final ph = l.byPhase[cur];
      final r = l.byRow[cur];
      final c = ph ?? r?.$1;
      if (c != null) {
        col = c.index;
        row = _slots(c).indexOf(cur);
      }
    }
    col = (col + dCol).clamp(0, l.columns.length - 1);
    final slots = _slots(l.columns[col]);
    row = (row + dRow).clamp(0, slots.length - 1);
    final next = slots[row];
    setState(() {
      _selected
        ..clear()
        ..add(next);
    });
    _reveal(next);
  }

  void _reveal(String id) {
    final l = layout;
    final r = l.byPhase[id]?.header ?? l.byRow[id]?.$2.rect;
    if (r == null) return;
    var s = _scroll;
    if (r.left < s.dx) s = Offset(r.left - roadmapGap, s.dy);
    if (r.right > s.dx + _view.width) s = Offset(r.right + roadmapGap - _view.width, s.dy);
    if (r.top < s.dy) s = Offset(s.dx, r.top - roadmapGap);
    if (r.bottom > s.dy + _view.height) s = Offset(s.dx, r.bottom + roadmapGap - _view.height);
    _scrollBy(s - _scroll);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (_edit != null || !widget.editable) return KeyEventResult.ignored;
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = HardwareKeyboard.instance;
    final mod = k.isControlPressed || k.isMetaPressed;
    final key = e.logicalKey;
    final digit = _digits[key];
    if (mod && digit != null) {
      setStatusAt(digit);
      return KeyEventResult.handled;
    }
    if (k.isAltPressed && (key == LogicalKeyboardKey.arrowLeft || key == LogicalKeyboardKey.arrowRight)) {
      shiftColumn(key == LogicalKeyboardKey.arrowRight);
      return KeyEventResult.handled;
    }
    if (mod && (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter)) {
      addBelow();
      return KeyEventResult.handled;
    }
    switch (key) {
      case LogicalKeyboardKey.arrowUp:
        _moveSelection(-1, 0);
      case LogicalKeyboardKey.arrowDown:
        _moveSelection(1, 0);
      case LogicalKeyboardKey.arrowLeft:
        _moveSelection(0, -1);
      case LogicalKeyboardKey.arrowRight:
        _moveSelection(0, 1);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        if (_selected.length != 1) return KeyEventResult.ignored;
        _startEdit(_EditTitle(_selected.first));
      case LogicalKeyboardKey.delete || LogicalKeyboardKey.backspace:
        final ids = _targets;
        if (ids.isEmpty) return KeyEventResult.ignored;
        apply([for (final id in ids) FlowWireOp.removeItem(id)]);
      case LogicalKeyboardKey.escape:
        if (_selected.isEmpty) return KeyEventResult.ignored;
        setState(_selected.clear);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // Building -----------------------------------------------------------------

  Set<String> _matches(BoxFind? find) {
    if (find == null) return const {};
    return {
      for (final i in _data.items)
        if (find.query.rangesIn('${flowItemLine(_data, i)} ${i.notes ?? ''}') != null) i.id,
    };
  }

  // Where the open editor sits, in view coordinates, and the key of what it
  // hides in the painter.
  (Rect, String)? _editorPlace() {
    final e = _edit;
    final l = layout;
    switch (e) {
      case _EditTitle(:final id):
        final c = l.byPhase[id];
        if (c != null) return (c.title.shift(-_scroll), id);
        final r = l.byRow[id]?.$2;
        if (r == null) return null;
        return (Rect.fromLTRB(r.textLeft, r.rect.top + 2, r.rect.right - 4, r.rect.bottom - 2).shift(-_scroll), id);
      case _AddStep(:final phase):
        final c = l.byPhase[phase];
        if (c == null) return null;
        return (c.addRow.deflate(2).shift(-_scroll), '+$phase');
      case _AddPhase():
        return (Rect.fromLTWH(l.addPhase.left + 6, l.addPhase.top + 6, l.addPhase.width - 12, 28).shift(-_scroll), '+');
      case null:
        return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = FlowPalette.of(context);
    final editable = widget.editable;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth.isFinite ? constraints.maxWidth : widget.box.bounds.width;
        final h = constraints.maxHeight.isFinite ? constraints.maxHeight : widget.box.bounds.height;
        _view = Size(w, h);
        final l = layout;
        _scroll = _clamp(_scroll);
        noteFlowPicture(
          widget.box,
          () => l.contentWidth > _view.width + 1 || l.contentHeight > _view.height + 1,
        );
        return ValueListenableBuilder<BoxFind?>(
          valueListenable: widget.box.find,
          builder: (context, find, _) {
            final place = editable ? _editorPlace() : null;
            final at = _dragAt;
            Widget chart = CustomPaint(
              size: Size.infinite,
              painter: RoadmapPainter(
                layout: l,
                data: _data,
                palette: palette,
                scroll: _scroll,
                selected: _selected,
                matches: _matches(find),
                editable: editable,
                hidden: {?place?.$2},
                drag: _dragId == null || at == null
                    ? null
                    : RoadmapDragShown(itemId: _dragId!, at: at, marker: _drag == _Drag.column ? _slotMarker : _drop?.marker),
              ),
            );
            if (!editable) return KeyedSubtree(key: const ValueKey('flow-roadmap'), child: chart);
            chart = GestureDetector(
              key: const ValueKey('flow-roadmap'),
              behavior: HitTestBehavior.opaque,
              // The pen inks over the box (0033): only mouse and touch reach
              // it. One finger on empty space scrolls, on a row or header it
              // drags.
              supportedDevices: const {PointerDeviceKind.mouse, PointerDeviceKind.touch},
              dragStartBehavior: DragStartBehavior.down,
              onTapUp: _onTapUp,
              onDoubleTapDown: (d) => _doubleTapAt = d.localPosition,
              onDoubleTap: _onDoubleTap,
              onPanStart: _onPanStart,
              onPanUpdate: _onPanUpdate,
              onPanEnd: _onPanEnd,
              onPanCancel: _onPanCancel,
              child: chart,
            );
            final children = <Widget>[Positioned.fill(child: chart)];
            // Each header bar's counts as a tooltip (the text above names
            // them too).
            for (final c in l.columns) {
              final bar = c.bar.inflate(4).shift(-_scroll);
              if (bar.right < 0 || bar.left > w || bar.bottom < 0 || bar.top > h) continue;
              final text = roadmapStatusText(_data, c.phase);
              if (text.isEmpty) continue;
              children.add(
                Positioned.fromRect(
                  rect: bar,
                  child: NotedTooltip(message: text, child: const SizedBox.expand()),
                ),
              );
            }
            if (place != null) {
              children.add(
                Positioned.fromRect(
                  rect: place.$1,
                  child: Material(
                    color: palette.background,
                    child: CallbackShortcuts(
                      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => _editDone(commit: false)},
                      child: TextField(
                        key: const ValueKey('flow-roadmap-editor'),
                        controller: _editor,
                        focusNode: _editorFocus,
                        autofocus: true,
                        style: TextStyle(fontSize: 12, color: palette.text),
                        decoration: InputDecoration(
                          isDense: true,
                          border: const OutlineInputBorder(),
                          hintText: switch (_edit) {
                            _AddStep() => 'Step title',
                            _AddPhase() => 'Phase title',
                            _ => null,
                          },
                        ),
                        onSubmitted: (_) => _editDone(commit: true),
                        onTapOutside: (_) => _editDone(commit: true),
                      ),
                    ),
                  ),
                ),
              );
            }
            return Focus(
              focusNode: _focus,
              onKeyEvent: _onKey,
              child: Listener(
                onPointerSignal: _onSignal,
                onPointerPanZoomStart: _onPanZoomStart,
                onPointerPanZoomUpdate: _onPanZoomUpdate,
                child: Stack(children: children),
              ),
            );
          },
        );
      },
    );
  }
}
