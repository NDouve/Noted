// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show TargetPlatform, ValueListenable, defaultTargetPlatform, listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'draft_hook.dart';
import 'flow_clock.dart';
import 'flow_codec.dart';
import 'flow_commands.dart' show newFlowBoxSize;
import 'flow_export.dart';
import 'flow_header.dart';
import 'flow_list.dart';
import 'flow_module.dart';
import 'flowchart_layout.dart';
import 'flowchart_painter.dart';
import 'link_router.dart' show RouteCache;
import 'org_chart_view.dart';
import 'roadmap_view.dart';
import 'timeline_layout.dart';
import 'timeline_painter.dart';
import 'tracker_bar.dart';
import 'tracker_item_dialog.dart';
import 'tracker_review_panel.dart';
import 'tracker_support.dart';

/// What the module's commands act on: the flow box that has keyboard focus.
abstract interface class FlowBoxTarget {
  /// Items are selected, or a row has focus.
  bool get hasSelection;

  /// Opens the status menu for the selected items.
  void showStatusMenu();

  /// Sets the status at [index] (by `order`) on the selected items.
  void setStatusAt(int index);

  /// Why Auto-arrange can't run now, or null when it can.
  String? get autoArrangeBlocked;

  /// Auto-arrange: places the items that aren't pinned by the layered layout,
  /// as one undo step (a Manual Flowchart).
  void autoArrange();

  /// Why Make tracker can't run now, or null when it can: the box is a
  /// tracker already, or can't be changed.
  String? get makeTrackerBlocked;

  /// Makes the box a tracker (`setTracker`), as one undo step.
  void makeTracker();
}

/// [target] is going away: it is no longer [module]'s focused box. Cleared after
/// the current frame, as the note does: during it, while the tree is torn down,
/// the toolbar can't be rebuilt, and would show the box's commands until the next
/// frame that something else asks for.
void releaseFlowFocus(FlowModule module, FlowBoxTarget target) {
  if (!identical(module.focused.value, target)) return;
  scheduleMicrotask(() {
    if (identical(module.focused.value, target)) module.focused.value = null;
  });
}

/// Why Make tracker is off for [data] ([editable] false: the box takes no
/// input), or null.
String? flowMakeTrackerBlocked(FlowData data, {required bool editable}) {
  if (!editable) return 'This box can\'t be changed';
  if (data.isTracker) return 'This box is a tracker already';
  return null;
}

/// Why a position can't be saved while a filter or a sort shows some other
/// layout than the stored one.
const String flowClearToMoveText = 'Clear the filter or sort to move items';

/// How long the Review panel's decision buttons ignore a click after a
/// decision: the next row slides under the pointer, and a double click would
/// decide it too.
const Duration flowDecisionCooldown = Duration(milliseconds: 500);

/// Why Auto-arrange is off in an Auto box.
const String flowArrangeAutoText = 'Already laid out automatically';

/// Why Auto-arrange is off outside the Flowchart.
const String flowArrangeFlowchartOnly = 'Open the Flowchart to arrange it';

/// Commits [ops] to [box] as one undo step: through the page's controller
/// with a [FlowEdit] when the box is on a page canvas, else through
/// [BoxContext.commit]. Returns the new data, or the refusal. The new data is what
/// the box holds: when it was sealed, the sealed content (what [ops] made is
/// recorded in the box).
///
/// The page can hold newer data than [data], the view's: sync replaces a box at
/// once, and its view hears of it at the next frame. [CanvasController.editBox]
/// then merges the change with it (0020), never writes it over it; what can't be
/// merged is kept as a conflict of the box.
///
/// Newer data this version can't read is never written: the change is refused,
/// and [typed], the text the user typed for it (by default the titles in [ops]),
/// goes to a new box below ([flowTypedBelow]). So does text that is refused as
/// such data arrives.
///
/// [now] is that newer data when [ops] were made for it: they put back what it
/// deletes, over the rest of it.
FlowOpsResult commitFlowOps(BuildContext context, BoxContext<FlowData> box, FlowData data, List<FlowOp> ops, {String? typed, FlowData? now}) =>
    _commitOn(context.findAncestorStateOfType<PageCanvasState>()?.controller, box.boxId, data, ops, typed: typed, now: now, orElse: box.commit);

// [orElse] commits when there is no controller.
FlowOpsResult _commitOn(CanvasController? c, String id, FlowData data, List<FlowOp> ops, {String? typed, FlowData? now, void Function(FlowData data)? orElse}) {
  final text = typed ?? _titlesIn(ops);
  if (c != null) {
    final why = _leaveUnreadable(c, id, text);
    if (why != null) return why;
  }
  final r = applyFlowOps(now ?? data, ops);
  if (r is! FlowOpsApplied) return _keepRefused(c, id, text) ?? r;
  // Every user commit runs the tracker's rules first; undo and redo don't (0204
  // refuses a step over an outside change).
  final why = flowTrackerUserRefusal(now ?? data, r.data);
  if (why != null) return _keepRefused(c, id, text) ?? FlowOpError(why);
  if (c == null) {
    orElse?.call(r.data);
    return r;
  }
  // Over [now] it is still an edit of [data], so the merge sees what it puts back
  // and records the deletion as a conflict (0051).
  final record = c.editBox(id, r.data, undo: now == null ? FlowEdit(r.inverse) : _FromFlow(data));
  if (record == null) return const FlowOpError('This box can\'t be changed now.');
  if (record.data != RawJson.encode(const FlowCodec().encode(r.data))) {
    if (_readFlow(c, record) case final now?) return FlowOpsApplied(now, r.inverse);
  }
  return r;
}

// Tells [CanvasController.editBox] that an edit was made from [_data].
final class _FromFlow implements BoxEdit {
  const _FromFlow(this._data);
  final FlowData _data;

  @override
  (Object?, BoxEdit) apply(Object? data) => (_data, _FromFlow(data! as FlowData));
}

String _titlesIn(List<FlowOp> ops) => [
  for (final o in ops)
    if (o is FlowWireOp)
      if (o.op == 'updateItem' ? o.args['fields'] : o.args case {'title': final String title} when title.isNotEmpty) title,
].join('\n');

// Sync brought a flow box this version can't read over the one [typed] was
// typed in: that box stays as it is (invariant 2), and the text goes to a new
// one below it. The refusal, or null when box [id] isn't such a box.
FlowOpError? _leaveUnreadable(CanvasController c, String id, String typed) {
  final box = _flowRecord(c, id);
  if (box == null || _readFlow(c, box) != null) return null;
  if (typed.trim().isEmpty) return const FlowOpError('This box can\'t be changed now.');
  return _putBelow(c, box, typed);
}

// Box [id] refused [typed] while a version newer than this one reads arrives: the
// text goes to a new box below it. Null when it stays with the user.
FlowOpError? _keepRefused(CanvasController? c, String id, String typed) {
  if (c == null || !c.isBeingOutdated(id) || typed.trim().isEmpty) return null;
  final box = _flowRecord(c, id);
  return box == null ? null : _putBelow(c, box, typed);
}

FlowOpError _putBelow(CanvasController c, BoxRecord box, String typed) {
  const codec = FlowCodec();
  final data = FlowData.fromJson({
    ...FlowData.empty().toJson(),
    'items': [
      {'id': newId(), 'title': typed},
    ],
  });
  c.insertBox(
    BoxRecord.create(
      id: newId(),
      typeId: codec.typeId,
      dataVersion: codec.dataVersion,
      bounds: Bounds(box.bounds.x, box.bounds.bottom + 16, newFlowBoxSize.width, newFlowBoxSize.height),
      data: RawJson.encode(codec.encode(data)),
      snapshotText: codec.snapshotText(data),
      rev: newId(),
      device: c.deviceName,
    ),
  );
  return const FlowOpError(flowTypedBelow);
}

// The flow box [id] as the page has it, or null when it can't be changed: gone,
// sealed, of another type, or its type switched off or disallowed.
BoxRecord? _flowRecord(CanvasController c, String id) => switch (c.page.node(id)) {
  final BoxRecord box
      when !c.readOnly &&
          !box.isSealed &&
          box.typeId == FlowCodec.id &&
          c.modules.codecs.codecFor(box.typeId) != null &&
          !c.disallowedTypes.contains(box.typeId) =>
    box,
  _ => null,
};

// The data of [box], or null when this build can't read it.
FlowData? _readFlow(CanvasController c, BoxRecord box) {
  final codec = c.modules.codecs.codecFor(box.typeId);
  if (codec == null || box.dataVersion > codec.dataVersion || hasEncryptionMark(box)) return null;
  try {
    return codec.decode(box.data?.decode(), box.dataVersion) as FlowData;
  } on Object {
    return null;
  }
}

enum _DragKind { scroll, move, resizeStart, resizeEnd, link }

/// A flow box on the canvas: the header with the view switch, then the
/// stored view: the list column and the timeline, the flowchart, the org
/// chart or the Roadmap. A drill-down from a Roadmap column shows one phase's
/// subtree in another view (memory only, never stored). With
/// [editable] false (the read view) it takes no input.
class FlowBoxView extends StatefulWidget {
  const FlowBoxView({super.key, required this.module, required this.box, required this.editable});

  final FlowModule module;
  final BoxContext<FlowData> box;
  final bool editable;


  @override
  State<FlowBoxView> createState() => FlowBoxViewState();
}

/// The state of a [FlowBoxView]: scroll, selection, the cell being edited and
/// the layout cache, all dropped with the view.
class FlowBoxViewState extends State<FlowBoxView> with DraftCommitHook<FlowBoxView> implements FlowBoxTarget {
  late FlowData _data;
  Offset? _scroll;
  final Set<String> _selected = {};
  FlowCell? _focusCell;
  FlowCell? _editing;
  final TextEditingController _editor = TextEditingController();
  // The focus of the open cell editor or flowchart title editor (one at a time).
  final FocusNode _editorFocus = FocusNode(debugLabel: 'flow editor');
  String? _filter;
  late int _today;
  Timer? _midnight;
  final FocusNode _focus = FocusNode(debugLabel: 'flow box');

  // The drag in progress on the timeline.
  _DragKind? _drag;
  String? _dragItem;
  double _dragDx = 0;
  BarPreview? _preview;
  Offset? _linkFrom;
  Offset? _linkTo;

  // The last layout and the inputs it was made from.
  TimelineLayout? _layout;
  FlowData? _layoutData;
  FlowZoom? _layoutZoom;
  int? _layoutToday;
  String? _layoutFilter;
  Set<String>? _layoutOnly;
  FlowTrackerSort? _layoutSort;

  // The drill-down: the phase whose subtree the other views show, in memory
  // only (never stored, never an undo step), and its ids and data.
  String? _scope;
  FlowView? _drillView;
  Set<String>? _scopeIds;
  FlowData? _scopeData;
  FlowData? _scopeFrom;
  String? _scopeOf;

  // The view's size, from the last build.
  double _timelineWidth = 0;
  double _rowsHeight = 0;

  // The flowchart: its scroll (the world point at the view's top-left), the
  // drag in progress, the title being edited and the layout cache.
  Offset? _fcScroll;
  _FcDrag? _fcDrag;
  Set<String> _fcMoving = const {};
  Offset _fcShift = Offset.zero;
  String? _fcLinkItem;
  String? _fcEditing;
  final TextEditingController _fcEditor = TextEditingController();
  Offset? _fcDoubleTapAt;
  FlowchartLayout? _fcLayout;
  // The direction an automatic direction last came to (memory only), so a
  // small edit doesn't turn the chart.
  FlowDirection? _autoDirection;
  FlowData? _fcLayoutData;
  Set<String>? _fcLayoutOnly;
  FlowTrackerSort? _fcLayoutSort;
  Size _fcSize = Size.zero;
  final RouteCache _routeCache = RouteCache();

  /// The routes reused and computed (for tests).
  RouteCache get routeCache => _routeCache;

  /// The data shown (for tests).
  FlowData get data => _data;

  /// The phase a drill-down shows, or null (for tests).
  String? get scope => _scope;

  // The ids the drill-down shows, or null for all.
  Set<String>? get _only {
    _scopeFor();
    return _scopeIds;
  }

  // The data drawn: only the drill-down's items and the links between them.
  FlowData get _shown {
    _scopeFor();
    return _scopeData ?? _data;
  }

  void _scopeFor() {
    if (identical(_scopeFrom, _data) && _scopeOf == _scope && _scopeView == _tview) return;
    _scopeFrom = _data;
    _scopeOf = _scope;
    _scopeView = _tview;
    final s = _scope;
    final scoped = s == null ? null : flowScopeOf(_data, s);
    final filtered = flowTrackerShownIds(_data, _tview);
    _scopeIds = scoped == null ? filtered : (filtered == null ? scoped : scoped.intersection(filtered));
    _scopeData = _scopeIds == null ? null : flowOnly(_data, _scopeIds!);
  }

  // The tracker's filter and sort (memory only), the Review panel, and the
  // proposals the app supplies (listened to while there are some).
  FlowTrackerView _tview = FlowTrackerView.none;
  FlowTrackerView? _scopeView;
  bool _review = false;
  ValueListenable<List<TrackerProposal>>? _records;

  /// The tracker's filter and sort (for tests).
  FlowTrackerView get trackerView => _tview;

  /// Whether the Review panel is open (for tests).
  bool get reviewOpen => _review;

  // The proposals' states: derived after the frame, once for each change of
  // what they depend on (the box's items and the records), never for a zoom or a
  // view switch. Until then the last ones are shown.
  List<TrackerProposalView>? _views;
  FlowData? _viewsData;
  List<TrackerProposal>? _viewsRecords;
  bool _viewsQueued = false;

  bool get _viewsFresh => _viewsData != null && flowSameForProposals(_viewsData!, _data) && listEquals(_viewsRecords, _records?.value ?? const <TrackerProposal>[]);

  List<TrackerProposalView> _proposalViews() {
    if (!_viewsFresh && !_viewsQueued) {
      _viewsQueued = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _viewsQueued = false;
        if (!mounted || _viewsFresh) return;
        final records = _records?.value ?? const <TrackerProposal>[];
        setState(() {
          _views = trackerProposalViewsOf(_data, records, widget.box.boxId);
          _viewsData = _data;
          _viewsRecords = records;
        });
      });
    }
    return _views ?? const [];
  }

  /// Why every control that changes the tracker is off, or null.
  String? get trackerOffReason =>
      flowTrackerOffReason(_data, editable: widget.editable, readOnly: widget.box.readOnly);

  /// Sets the filter and sort: a view setting, never saved and never an undo
  /// step.
  void setTrackerView(FlowTrackerView v) => setState(() {
    _tview = v;
    final only = _only;
    if (only != null) _selected.retainAll(only);
    if (only != null && !only.contains(_focusCell?.itemId)) _focusCell = null;
  });

  /// Opens or closes the Review panel.
  void setReview(bool open) => setState(() => _review = open);

  /// The view shown: the drill-down's, else the saved one.
  FlowView get _view => _drillView ?? _data.view;

  /// Shows [phase]'s subtree in [view], for now: the view and the scope are
  /// memory only, nothing is saved (0243). Leaving the drill-down returns to
  /// the saved view.
  void drill(String phase, FlowView view) {
    if (!_data.itemsById.containsKey(phase)) return;
    if (view == FlowView.roadmap) {
      clearScope();
      return;
    }
    setState(() {
      _scope = phase;
      _drillView = view;
      // The keyboard acts on the focused item: never one that isn't shown.
      final only = _only!;
      _selected.retainAll(only);
      if (!only.contains(_focusCell?.itemId)) _focusCell = null;
    });
  }

  /// Ends the drill-down: back to the saved view, every item shown.
  void clearScope() => setState(() {
    _scope = null;
    _drillView = null;
  });

  // The drilled phase is gone: show everything again, in the saved view.
  void _dropGoneScope() {
    if (_scope != null && !_data.itemsById.containsKey(_scope)) {
      _scope = null;
      _drillView = null;
    }
  }

  /// The selected item ids (for tests).
  Set<String> get selected => Set.unmodifiable(_selected);

  /// The view's scroll offset into the content (for tests).
  Offset get scroll => _scroll ?? Offset.zero;

  /// The current layout (for tests and export).
  TimelineLayout get layout => _layoutFor(_data);

  /// The flowchart's layout (for tests and export).
  FlowchartLayout get flowchart => _flowchartFor(_data);

  /// The world point at the flowchart's top-left corner (for tests).
  Offset get flowchartScroll => _fcScroll ?? flowchart.bounds.topLeft;

  @override
  void initState() {
    super.initState();
    _data = widget.box.data;
    _today = flowToday(widget.module.clock);
    _scheduleMidnight();
    _focus.addListener(_focusChanged);
    _listenRecords();
  }

  CanvasController? _canvas;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final canvas = context.findAncestorStateOfType<PageCanvasState>()?.controller;
    if (identical(canvas, _canvas)) return;
    _canvas?.removeListener(_canvasChanged);
    _canvas = canvas?..addListener(_canvasChanged);
  }

  bool _checking = false;

  // The page changed while a draft is open. The draft is looked at before the
  // next frame gives the view the new data.
  void _canvasChanged() {
    if (_checking || !_canvas!.hasOpenEditorCommits) return;
    if (_editing == null && _fcEditing == null && _view != FlowView.roadmap) return;
    _checking = true;
    scheduleMicrotask(_draftMeetsPage);
  }

  // Sync changed what the open draft is on, or took it away: the draft ends
  // now, as a change of the data it was typed over, so both are kept. One on an
  // item that is as it was stays open; the Roadmap's always ends.
  void _draftMeetsPage() {
    _checking = false;
    final canvas = _canvas;
    if (!mounted || canvas == null) return;
    final record = _flowRecord(canvas, widget.box.boxId);
    if (record == null) return;
    final now = _readFlow(canvas, record);
    if (now == _data) return;
    bool same(String id, String? field) {
      final item = now?.itemsById[id];
      return item != null && flowJsonEquals(item.fields[field], _data.itemsById[id]?.fields[field]);
    }

    final cell = _editing, node = _fcEditing;
    if (cell != null && same(cell.itemId, cell.column.field)) return;
    if (cell == null && node != null && same(node, FlowColumn.title.field)) return;
    // Its item is gone: what was typed brings it back in the rest of the change.
    if (now != null) {
      setState(() => _dropGoneEdits(_data, now));
      commitLost(now: now);
      _rmKey?.currentState?.meetPage(now);
    }
    commitDraft();
  }

  // Takes in what the page has now, for a change of the whole box's settings.
  // False when that can't be changed or read here: it is never written over.
  bool _catchUp() {
    final canvas = _canvas;
    if (canvas == null) return true;
    final record = _flowRecord(canvas, widget.box.boxId);
    final now = record == null ? null : _readFlow(canvas, record);
    if (now == null) {
      _notice('This box can\'t be changed now.');
      return false;
    }
    if (now != _data) _data = now;
    return true;
  }

  @override
  void didUpdateWidget(FlowBoxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.module, oldWidget.module)) _listenRecords();
    // Compared with [_data] alone: a draft committed and set aside again in one
    // frame leaves the box with the data of the last build.
    if (!identical(widget.box.data, _data)) {
      final was = _data;
      _data = widget.box.data;
      _selected.removeWhere((id) => !_data.itemsById.containsKey(id));
      if (_focusCell != null && !_data.itemsById.containsKey(_focusCell!.itemId)) _focusCell = null;
      _dropGoneEdits(was, _data);
      _dropGoneScope();
    }
  }

  // The item being edited was deleted elsewhere: what was typed brings it back.
  void _dropGoneEdits(FlowData was, FlowData now) {
    final cell = _editing;
    if (cell != null && !now.itemsById.containsKey(cell.itemId)) {
      _editing = null;
      loseDraft(_lostCell(was, now, cell));
    }
    final node = _fcEditing;
    if (node != null && !now.itemsById.containsKey(node)) {
      _fcEditing = null;
      final text = _fcEditor.text;
      loseDraft(
        was.itemsById[node]?.title == text ? null : FlowPutBack.item(was, now, node, FlowWireOp.updateItem(node, {'title': text}), text),
      );
    }
  }

  @override
  void dispose() {
    _midnight?.cancel();
    _cooldown?.cancel();
    _canvas?.removeListener(_canvasChanged);
    unhookDraft();
    _focus.removeListener(_focusChanged);
    _reviewAsked?.removeListener(_onReviewAsked);
    _records?.removeListener(_onRecords);
    _panelFocus.dispose();
    _boxNode.dispose();
    releaseFlowFocus(widget.module, this);
    _focus.dispose();
    _editor.dispose();
    _editorFocus.dispose();
    _fcEditor.dispose();
    super.dispose();
  }

  void _focusChanged() {
    final f = widget.module.focused;
    // In the org chart its own view is the target, with its own selection.
    // In the org chart and the Roadmap their own view is the target.
    if (_focus.hasFocus && _view != FlowView.orgChart && _view != FlowView.roadmap) {
      f.value = this;
    } else if (identical(f.value, this)) {
      f.value = null;
    }
  }

  void _scheduleMidnight() {
    _midnight?.cancel();
    _midnight = Timer(untilMidnight(widget.module.clock), () {
      if (!mounted) return;
      setState(() => _today = flowToday(widget.module.clock));
      _scheduleMidnight();
    });
  }

  TimelineLayout _layoutFor(FlowData d) {
    final l = _layout;
    if (l != null &&
        identical(_layoutData, d) &&
        _layoutZoom == d.zoom &&
        _layoutToday == _today &&
        _layoutFilter == _filter &&
        _layoutSort == _tview.sort &&
        identical(_layoutOnly, _only)) {
      return l;
    }
    _layoutData = d;
    _layoutZoom = d.zoom;
    _layoutToday = _today;
    _layoutFilter = _filter;
    _layoutOnly = _only;
    _layoutSort = _tview.sort;
    return _layout = layoutTimeline(d, zoom: d.zoom, today: _today, statusFilter: _filter, only: _layoutOnly, sort: _tview.sort);
  }

  // Committing -----------------------------------------------------------

  /// Applies [ops] as one undo step. False (with a notice) when refused; [typed] is
  /// the text of the editor they are from, which the notice then keeps (see also
  /// [commitFlowOps]).
  bool apply(List<FlowOp> ops, {String typed = ''}) {
    if (ops.isEmpty || !widget.editable && typed.isEmpty) return false;
    final why = _commit(ops, typed: typed);
    if (why != null) {
      showFlowRefusal(ScaffoldMessenger.maybeOf(context), why, typed: typed);
      return false;
    }
    return true;
  }

  void _notice(String text) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));

  // Commits [ops]: null when done, else the reason (the tracker's rules ran).
  // A dialog that applies its own ops stays open with its text when refused.
  String? _commit(List<FlowOp> ops, {String typed = '', FlowData? now}) {
    if (!widget.editable) return 'This box can\'t be changed.';
    final r = commitFlowOps(context, widget.box, _data, ops, typed: typed, now: now);
    if (r is FlowOpError) return r.message;
    _committed((r as FlowOpsApplied).data);
    return null;
  }

  void _committed(FlowData data) => setState(() {
    _data = data;
    _selected.removeWhere((id) => !_data.itemsById.containsKey(id));
    _dropGoneScope();
  });

  // The tracker --------------------------------------------------------------

  /// An ordinary flow box with a proposal that makes it a tracker (it starts
  /// with `setTracker`) that waits: the box shows the tracker's row with the
  /// proposals only, so the proposal can be decided.
  bool get _asksTracker =>
      !_data.isTracker && (_records?.value ?? const <TrackerProposal>[]).any((p) => !p.isRejected && !p.isTombstone && startsWithSetTracker(p.ops));

  /// Whether the box shows the tracker's row: a tracker, or [_asksTracker].
  bool get _showsTrackerRow => _data.isTracker || _asksTracker;

  double get _headerHeight =>
      flowHeaderHeight +
      (!widget.editable
          ? 0
          : _data.isTracker
          ? flowTrackerExtraHeight(_data, strip: FlowTrackerBar.hasStrip(trackerChecksOf(_data), trackerOffReason))
          : _asksTracker
          ? flowTrackerBarHeight
          : 0);

  GlobalKey<RoadmapViewState> get _roadmapKey => _rmKey ??= GlobalKey<RoadmapViewState>();
  GlobalKey<OrgChartViewState> get _orgKey => _ocKey ??= GlobalKey<OrgChartViewState>();
  GlobalKey<RoadmapViewState>? _rmKey;
  GlobalKey<OrgChartViewState>? _ocKey;
  final FocusNode _panelFocus = FocusNode(debugLabel: 'flow review');
  // The whole box (bar, views and the Review panel), for the keys of a tracker
  // that no control handles.
  final FocusNode _boxNode = FocusNode(debugLabel: 'flow box root', canRequestFocus: false, skipTraversal: true);

  @override
  String? get makeTrackerBlocked => flowMakeTrackerBlocked(_data, editable: widget.editable);

  /// Makes the box a tracker: one undo step.
  @override
  void makeTracker() {
    if (makeTrackerBlocked != null) return;
    apply([FlowWireOp.setTracker()]);
  }

  /// The one selected item of the shown view, or null.
  String? get _selectedItem {
    final ids = switch (_view) {
      FlowView.roadmap => _roadmapKey.currentState?.selected,
      FlowView.orgChart => _orgKey.currentState?.selected,
      _ => _targets.toSet(),
    };
    return ids != null && ids.length == 1 ? ids.first : null;
  }

  /// Opens the item editor for the selected item (a notice when there is not
  /// exactly one).
  void editSelectedItem() {
    final id = _selectedItem;
    if (id == null) {
      _notice('Select one item to edit.');
      return;
    }
    editItem(id);
  }

  /// Opens the item editor for [id].
  Future<void> editItem(String id) {
    if (!_data.isTracker || !_data.itemsById.containsKey(id)) return Future.value();
    final page = context.findAncestorStateOfType<PageCanvasState>();
    final canvas = page?.controller;
    final boxId = widget.box.boxId;
    // The dialog outlives this view: when the page was locked meanwhile, the page
    // shows the box in another one.
    FlowData? live() => page != null && page.mounted && identical(page.controller, canvas) ? _liveData(canvas!, boxId) : null;
    return showTrackerItemDialog(
      context,
      itemId: id,
      data: () => mounted ? _data : live() ?? _data,
      apply: (ops) {
        if (mounted) return ops.isEmpty ? null : _commit(ops);
        final data = live();
        if (data == null) return 'This box is gone.'; // or its page was left
        final r = _commitOn(canvas, boxId, data, ops, typed: ''); // the dialog keeps the text
        return r is FlowOpError ? r.message : null;
      },
      offReason: trackerOffReason,
      canvas: canvas,
      boxId: boxId,
    );
  }

  // The data of box [id] as the page holds it.
  static FlowData? _liveData(CanvasController canvas, String id) {
    if (canvas.isDisposed || canvas.disallowedTypes.contains(FlowCodec.id)) return null;
    final box = canvas.page.node(id);
    if (box is! BoxRecord) return null;
    return switch (canvas.modules.codecs.resolve(box)) {
      LiveBox(:final FlowData data) => data,
      _ => null,
    };
  }

  void _openReview(bool open) {
    setReview(open);
    if (open) WidgetsBinding.instance.addPostFrameCallback((_) => mounted && _review ? _panelFocus.requestFocus() : null);
  }

  // A decision in the Review panel (Move, a brief's Now, Later or Cut, Approve,
  // Reject) moves the next row under the pointer. While one runs, and for
  // [flowDecisionCooldown] after it, another click on those buttons is ignored,
  // so a double click decides one.
  bool _deciding = false;
  Timer? _cooldown;

  bool get _mayDecide => !_deciding && _cooldown == null;

  void _decided() {
    _cooldown?.cancel();
    _cooldown = Timer(flowDecisionCooldown, () => _cooldown = null);
  }

  // Runs the decision [run] (true when it was made) unless one is running or
  // has just been made.
  Future<void> _decide(Future<bool> Function() run) async {
    if (!_mayDecide) return;
    _deciding = true;
    try {
      if (await run()) _decided();
    } finally {
      _deciding = false;
    }
  }

  bool _applyBuilt(TrackerOpsResult r) {
    if (r.ops == null) {
      _notice(r.refusal!);
      return false;
    }
    return apply(r.ops!);
  }

  String? get _approveBlocked => widget.module.proposals?.approveBlocked?.call(widget.box.boxId);

  Future<void> _approve(TrackerProposalView v) => _decide(() async {
    // What is typed in a cell or a title is the user's own edit: kept first, so
    // no editor is open under the approval (the app's commit asks for that).
    commitDraft();
    final data = _data;
    final ops = v.proposal.ops ?? const <Object?>[];
    final shown = trackerApprovalLines(ops, data);
    final shownDoes = trackerApprovalFingerprint(ops, data);
    final confirmed = await showTrackerApprovalDialog(context, view: v, data: data, lines: shown);
    if (confirmed == null || !mounted) return false;
    final src = widget.module.proposals;
    if (src == null) return false;
    // The record may have been rejected or withdrawn while the question was open.
    final now = (_records?.value ?? const <TrackerProposal>[]).where((p) => p.id == v.proposal.id).firstOrNull;
    if (now == null || now.isRejected || now.isTombstone) {
      _notice('That proposal is no longer waiting.');
      return false;
    }
    // The app commits (one undo step, saved, every reason it may be off) and
    // refuses a record that is another now than the one shown; the box takes
    // the committed data from the page, as for any outside change. Just before
    // it reads the box, a draft is kept and the changes are worded again on the
    // box as it is: other words than the question showed (a status or a lane
    // renamed or moved meanwhile, the draft itself) and nothing is approved (U-1).
    // The box is the page's own at that moment, not this view's copy, which can
    // be a frame behind (V-3); and what the ops would do is compared as well as
    // their words: a status's done flag or an item's place has no words (V-2).
    final why = await src.approve(widget.box.boxId, v.proposal, confirmed, (live) {
      commitDraft();
      final now = live();
      // The words are the same when the records are; worded again only when they differ (U-4).
      final same = trackerSameRecords(data, now) || listEquals(shown, trackerApprovalLines(ops, now));
      final does = trackerApprovalFingerprint(ops, now);
      return same && shownDoes != null && does != null && shownDoes == does ? null : 'The box changed. Look at it again.';
    });
    if (why != null) {
      if (mounted) _notice(why);
      return false;
    }
    if (mounted) _boxFocus();
    return true;
  });

  // Back in the box after the question: the box's own focus, as after any
  // command of the Review panel.
  void _boxFocus() {
    if (_review) {
      _panelFocus.requestFocus();
    } else {
      _focus.requestFocus();
    }
  }

  Future<void> _reject(TrackerProposalView v) => _decide(() async {
    final src = widget.module.proposals;
    if (src == null) return false;
    final why = await src.reject(widget.box.boxId, v.proposal);
    if (why != null && mounted) _notice(why);
    return why == null;
  });

  void _onRecords() {
    if (mounted) setState(() {});
  }

  // The app asked for the Review panel (Binder settings' Open).
  ValueNotifier<bool>? _reviewAsked;

  void _onReviewAsked() {
    final asked = _reviewAsked;
    if (asked == null || !asked.value) return;
    asked.value = false;
    if (mounted && widget.editable && _showsTrackerRow) _openReview(true);
  }

  void _listenRecords() {
    final src = widget.module.proposals;
    final next = src?.recordsFor(widget.box.boxId);
    if (!identical(next, _records)) {
      _records?.removeListener(_onRecords);
      _records = next?..addListener(_onRecords);
    }
    final asked = src?.reviewRequest?.call(widget.box.boxId);
    if (!identical(asked, _reviewAsked)) {
      _reviewAsked?.removeListener(_onReviewAsked);
      _reviewAsked = asked?..addListener(_onReviewAsked);
      // A request made before this box was on screen.
      if (asked != null && asked.value) WidgetsBinding.instance.addPostFrameCallback((_) => _onReviewAsked());
    }
  }

  /// Shows [zoom]: saved and synced, but not an undo step.
  void setZoom(FlowZoom zoom) => _setTop({'zoom': zoom.value});

  /// Shows [view]: saved and synced, but not an undo step. A deliberate
  /// switch ends a drill-down.
  void setView(FlowView view) {
    if (_scope != null || _drillView != null) {
      setState(() {
        _scope = null;
        _drillView = null;
      });
    }
    _setTop({'view': view.value});
  }

  void _setTop(Map<String, Object?> changes) {
    if (!widget.editable || !_catchUp()) return;
    _commitView(_data.withTop(changes), (d) => d.withTop(changes));
  }

  // Commits [next], where only what [show] does has changed: how the box is shown.
  void _commitView(FlowData next, FlowData Function(FlowData data) show) {
    widget.box.commit(next);
    context.findAncestorStateOfType<PageCanvasState>()?.controller.committedView(
      widget.box.boxId,
      show: (d) => show(d! as FlowData),
    );
    setState(() => _data = next);
  }

  // A child view saved [data] through its box context.
  void _childCommitted(FlowData data) {
    if (mounted) setState(() => _data = data);
  }

  // FlowBoxTarget -----------------------------------------------------------

  // The items an action applies to: never one a drill-down hides, though it
  // may still be selected from before.
  List<String> get _targets {
    final only = _only;
    final focus = _focusCell?.itemId;
    bool shown(String id) => only == null || only.contains(id);
    return _selected.isNotEmpty
        ? [for (final i in _data.items) if (_selected.contains(i.id) && shown(i.id)) i.id]
        : [if (focus != null && shown(focus)) focus];
  }

  @override
  bool get hasSelection => _targets.isNotEmpty;

  @override
  void setStatusAt(int index) {
    if (index < 0 || index >= _data.statuses.length || _targets.isEmpty) return;
    apply([FlowWireOp.setStatus(_targets, _data.statuses[index].id)]);
  }

  @override
  void showStatusMenu() {
    final ids = _targets;
    if (ids.isEmpty || !mounted) return;
    final box = context.findRenderObject() as RenderBox?;
    final at = box == null ? Offset.zero : box.localToGlobal(Offset(FlowColumn.title.width, _headerHeight + flowAxisHeight));
    _statusMenu(ids, at);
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

  static String _modifierLabel() =>
      defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS ? 'Cmd' : 'Ctrl';

  // Scrolling ------------------------------------------------------------

  Offset _clamp(Offset s) {
    final l = layout;
    final maxX = math.max(0.0, l.contentWidth - _timelineWidth);
    final maxY = math.max(0.0, l.contentHeight + flowRowHeight - _rowsHeight);
    return Offset(s.dx.clamp(0.0, maxX), s.dy.clamp(0.0, maxY));
  }

  /// Whether an item is outside the timeline as it is scrolled.
  bool _timelineCut() {
    final l = layout;
    bool outside(double left, double right) => left < scroll.dx - 1 || right > scroll.dx + _timelineWidth + 1;
    return l.contentHeight > _rowsHeight + 1 ||
        l.bars.values.any((r) => outside(r.left, r.right)) ||
        l.milestones.values.any((m) => outside(m.dx, m.dx));
  }

  bool _canScroll(Offset delta) => switch (_view) {
    FlowView.timeline => _clamp(scroll + delta) != scroll,
    FlowView.flowchart => _fcClamp(flowchartScroll + delta) != flowchartScroll,
    FlowView.orgChart || FlowView.roadmap => false,
  };

  void _scrollBy(Offset delta) {
    switch (_view) {
      case FlowView.timeline:
        final next = _clamp(scroll + delta);
        if (next != scroll) setState(() => _scroll = next);
      case FlowView.flowchart:
        final next = _fcClamp(flowchartScroll + delta);
        if (next != flowchartScroll) setState(() => _fcScroll = next);
      case FlowView.orgChart || FlowView.roadmap:
        break;
    }
  }

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || HardwareKeyboard.instance.isControlPressed) return;
    var delta = event.scrollDelta;
    if (HardwareKeyboard.instance.isShiftPressed && delta.dx == 0) delta = Offset(delta.dy, 0);
    // Only claim the wheel when the box actually scrolls; otherwise the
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

  // Timeline gestures -------------------------------------------------------

  Offset _toContent(Offset local) => Offset(local.dx + scroll.dx, local.dy - flowAxisHeight + scroll.dy);

  void _select(String id, {required bool toggle}) {
    setState(() {
      if (toggle) {
        if (!_selected.remove(id)) _selected.add(id);
      } else {
        _selected
          ..clear()
          ..add(id);
      }
      _focusCell = FlowCell(id, _focusCell?.column ?? FlowColumn.title);
    });
    _focus.requestFocus();
  }

  void _onTimelineTap(TapUpDetails d) {
    final id = layout.itemAt(_toContent(d.localPosition));
    if (id == null) {
      setState(_selected.clear);
      _focus.requestFocus();
      return;
    }
    final k = HardwareKeyboard.instance;
    _select(id, toggle: k.isControlPressed || k.isMetaPressed);
  }

  void _onPanStart(DragStartDetails d) {
    final p = _toContent(d.localPosition);
    final l = layout;
    _dragDx = 0;
    _drag = _DragKind.scroll;
    _dragItem = null;
    for (final id in _selected) {
      final h = l.handleOf(id);
      if (h != null && (h - p).distance <= flowLinkHandleRadius + 4) {
        _drag = _DragKind.link;
        _dragItem = id;
        _linkFrom = l.endOf(id);
        _linkTo = p;
        return;
      }
    }
    final id = l.itemAt(p);
    if (id == null) return;
    _dragItem = id;
    final bar = l.bars[id];
    if (bar == null) {
      _drag = _DragKind.move;
    } else if (p.dx - bar.left <= flowEdgeGrip) {
      _drag = _DragKind.resizeStart;
    } else if (bar.right - p.dx <= flowEdgeGrip) {
      _drag = _DragKind.resizeEnd;
    } else {
      _drag = _DragKind.move;
    }
  }

  void _onPanUpdate(DragUpdateDetails d) {
    switch (_drag) {
      case _DragKind.scroll:
        _scrollBy(-d.delta);
      case _DragKind.link:
        setState(() => _linkTo = _toContent(d.localPosition));
      case _DragKind.move || _DragKind.resizeStart || _DragKind.resizeEnd:
        _dragDx += d.delta.dx;
        final days = (_dragDx / layout.dayWidth).round();
        final preview = switch (_drag!) {
          _DragKind.resizeStart => BarPreview(_dragItem!, days, 0),
          _DragKind.resizeEnd => BarPreview(_dragItem!, 0, days),
          _ => BarPreview(_dragItem!, days, days),
        };
        setState(() => _preview = preview);
      case null:
        break;
    }
  }

  void _onPanEnd(DragEndDetails _) {
    final kind = _drag, id = _dragItem, preview = _preview, to = _linkTo;
    _onPanCancel();
    if (id == null) return;
    if (kind == _DragKind.link && to != null) {
      final target = layout.itemAt(to) ?? layout.rowAt(to.dy)?.item?.id;
      if (target != null && target != id) {
        apply([FlowWireOp.addLink({'from': id, 'to': target, 'kind': FlowLinkKind.depends})]);
      }
      return;
    }
    if (preview == null || (preview.startDelta == 0 && preview.endDelta == 0)) return;
    final op = barDragOp(_data, id, kind!, preview);
    if (op != null) apply([op]);
  }

  void _onPanCancel() {
    setState(() {
      _drag = null;
      _dragItem = null;
      _preview = null;
      _linkFrom = null;
      _linkTo = null;
    });
  }

  /// The op for dragging item [id]'s bar or milestone by [p]'s whole days:
  /// one commit on pointer-up. Null when nothing changes.
  static FlowOp? barDragOp(FlowData data, String id, Object kind, BarPreview p) {
    final item = data.itemsById[id];
    if (item == null) return null;
    final s = item.startDay, e = item.endDay;
    if (s != null && e != null) {
      var lo = math.min(s, e) + p.startDelta;
      var hi = math.max(s, e) + p.endDelta;
      if (lo > hi) {
        if (kind == _DragKind.resizeStart) {
          lo = hi;
        } else {
          hi = lo;
        }
      }
      return FlowWireOp.setDates(id, start: formatFlowDate(lo), end: formatFlowDate(hi));
    }
    if (s != null) return FlowWireOp.setDates(id, start: formatFlowDate(s + p.startDelta), end: null);
    if (e != null) return FlowWireOp.setDates(id, start: null, end: formatFlowDate(e + p.startDelta));
    return null;
  }

  // The list -----------------------------------------------------------------

  List<String> get _itemRows => [
    for (final r in layout.rows)
      ?r.item?.id,
  ];

  void _tapCell(FlowCell cell, {required bool toggle}) {
    _select(cell.itemId, toggle: toggle);
    setState(() => _focusCell = cell);
  }

  // Puts the keyboard in the editor that has just been opened, once it is there.
  void _focusEditor() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted && (_editing != null || _fcEditing != null)) _editorFocus.requestFocus();
  });

  void _startEdit(FlowCell cell) {
    if (!widget.editable) return;
    // Another cell is being edited: its draft is saved first (Escape is the
    // only way to drop a draft).
    if (_editing != null && _editing != cell) _editDone(commit: true, move: 0);
    final item = _data.itemsById[cell.itemId];
    if (item == null) return;
    if (cell.column == FlowColumn.status) {
      setState(() => _focusCell = cell);
      _statusMenu([cell.itemId], _cellGlobal(cell));
      return;
    }
    setState(() {
      _focusCell = cell;
      _editing = cell;
      _editor.text = flowCellEditText(item, cell.column);
      _editor.selection = TextSelection(baseOffset: 0, extentOffset: _editor.text.length);
    });
    _focusEditor();
    hookDraft();
  }

  @override
  String get draftBoxId => widget.box.boxId;

  /// The notebook is about to save and close the page, or an approval is about
  /// to look at the box: an open draft (a cell, a flowchart title, a Roadmap
  /// title or step) is committed now (R-2). The Roadmap commits its own.
  @override
  void commitDraft() {
    commitLost();
    if (_editing != null) _editDone(commit: true, move: 0, refocus: false);
    if (_fcEditing != null) _fcEditDone(commit: true, refocus: false);
    _rmKey?.currentState?.commitDraft();
  }

  @override
  bool get draftOpen => _editing != null || _fcEditing != null;

  @override
  String? commitDraftOps(List<FlowOp> ops, {FlowData? now}) => _commit(ops, typed: _titlesIn(ops), now: now);

  // What was typed in [cell], whose item [was] had and [now] hasn't; null when nothing was. A
  // value the column can't take is said, as when the editor closes.
  FlowPutBack? _lostCell(FlowData was, FlowData now, FlowCell cell) {
    final text = _editor.text;
    try {
      final op = cellEditOp(was, cell, text);
      return op == null ? null : FlowPutBack.item(was, now, cell.itemId, op, text);
    } on FlowOpError catch (e) {
      return FlowPutBack.refused(was.itemsById[cell.itemId]!, text, e.message);
    }
  }

  Offset _cellGlobal(FlowCell cell) {
    final box = context.findRenderObject() as RenderBox?;
    final row = layout.rowOf(cell.itemId);
    var x = 0.0;
    for (final c in FlowColumn.values) {
      if (c == cell.column) break;
      x += c.width;
    }
    final local = Offset(x, _headerHeight + flowAxisHeight + (row + 1) * flowRowHeight - scroll.dy);
    return box == null ? local : box.localToGlobal(local);
  }

  /// The op that saves [text] into [cell], or null when nothing changes.
  /// Throws [FlowOpError] for a value the column can't take.
  static FlowOp? cellEditOp(FlowData data, FlowCell cell, String text) {
    final item = data.itemsById[cell.itemId];
    final field = cell.column.field;
    if (item == null || field == null) return null;
    final t = cell.column == FlowColumn.title ? text : text.trim();
    final Object? value;
    switch (cell.column) {
      case FlowColumn.title:
        value = t;
      case FlowColumn.progress:
        if (t.isEmpty) {
          value = null;
        } else {
          final n = int.tryParse(t.replaceAll('%', ''));
          if (n == null) throw const FlowOpError('Progress is a whole number from 0 to 100.');
          value = n;
        }
      default:
        value = t.isEmpty ? null : t;
    }
    if (flowJsonEquals(item.fields[field], value)) return null;
    return FlowWireOp.updateItem(item.id, {field: value});
  }

  // The editor lost focus without a tap or key (a shortcut, another box):
  // the draft is saved, once, and focus is left where it went.
  void _editBlur(FlowCell cell) {
    if (_editing == null) return;
    // Not while the tree is being built or torn down; and not when focus
    // only moved to another cell's editor, which may not have it yet.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _editing != cell || _appAway) return;
      final next = FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<TextField>();
      if (next?.key == flowCellEditorKey) return;
      _editDone(commit: true, move: 0, refocus: false);
    });
  }

  // The same for a flowchart title's editor.
  void _fcEditBlur(String id) => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (!mounted || _fcEditing != id || _editorFocus.hasFocus || _appAway) return;
    _fcEditDone(commit: true, refocus: false);
  });

  // The user went to another app: Flutter takes the focus then and gives it
  // back later, so the editor stays open. (A page that closes saves the draft.)
  bool get _appAway => switch (WidgetsBinding.instance.lifecycleState) {
    null || AppLifecycleState.resumed => false,
    _ => true,
  };

  @override
  void deactivate() {
    // Removed with a draft open (a page switch): save it before the box goes.
    // The commit waits for the end of the frame: a box moved under a
    // GlobalKey (a window resize) is deactivated and reactivated within one
    // build, and keeps its editor. What the commit needs is read now.
    final cell = _editing;
    if (cell != null) {
      final text = _editor.text;
      final data = _data;
      final box = widget.box;
      final canvas = context.findAncestorStateOfType<PageCanvasState>()?.controller;
      final messenger = ScaffoldMessenger.maybeOf(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) return; // reactivated
        try {
          final op = cellEditOp(data, cell, text);
          if (op == null) return;
          final r = _commitOn(canvas, box.boxId, data, [op], typed: text, orElse: box.commit);
          if (r is FlowOpError) throw r;
        } on FlowOpError catch (e) {
          _refuseText(canvas, box.boxId, messenger, e, text);
        }
      });
    }
    super.deactivate();
  }

  // Says that [text], typed in a cell of box [id], isn't saved because of [why]. In a
  // box this version can't read, or as one arrives, it goes to a new box instead.
  static void _refuseText(CanvasController? canvas, String id, ScaffoldMessengerState? messenger, FlowOpError why, String text) {
    final moved = canvas == null || why.message == flowTypedBelow ? null : _leaveUnreadable(canvas, id, text) ?? _keepRefused(canvas, id, text);
    showFlowRefusal(messenger, (moved ?? why).message, typed: text);
  }

  void _editDone({required bool commit, required int move, bool refocus = true}) {
    final cell = _editing;
    if (cell == null) return;
    if (commit) {
      try {
        final op = cellEditOp(_data, cell, _editor.text);
        if (op != null) apply([op], typed: _editor.text);
      } on FlowOpError catch (e) {
        _refuseText(_canvas, widget.box.boxId, ScaffoldMessenger.maybeOf(context), e, _editor.text);
      }
    }
    setState(() => _editing = null);
    if (_fcEditing == null) unhookDraft();
    if (refocus) _focus.requestFocus();
    if (move != 0) {
      final next = _nextCell(cell, move);
      if (next != null) {
        setState(() => _focusCell = next);
        if (next.column != FlowColumn.status) _startEdit(next);
      }
    }
  }

  FlowCell? _nextCell(FlowCell from, int move) {
    final cols = FlowColumn.values;
    final rows = _itemRows;
    var r = rows.indexOf(from.itemId);
    var c = cols.indexOf(from.column) + move;
    if (c >= cols.length) {
      c = 0;
      r++;
    } else if (c < 0) {
      c = cols.length - 1;
      r--;
    }
    if (r < 0 || r >= rows.length) return null;
    return FlowCell(rows[r], cols[c]);
  }

  void _moveFocus(int rowDelta, int colDelta) {
    final rows = _itemRows;
    if (rows.isEmpty) return;
    final cur = _focusCell;
    var r = cur == null ? 0 : rows.indexOf(cur.itemId);
    if (r < 0) r = 0;
    r = (r + rowDelta).clamp(0, rows.length - 1);
    final cols = FlowColumn.values;
    final c = ((cur == null ? 0 : cols.indexOf(cur.column)) + colDelta).clamp(0, cols.length - 1);
    setState(() {
      _focusCell = FlowCell(rows[r], cols[c]);
      _selected
        ..clear()
        ..add(rows[r]);
    });
    _reveal(rows[r]);
  }

  void _reveal(String id) {
    final i = layout.rowOf(id);
    if (i < 0) return;
    final top = i * flowRowHeight;
    var y = scroll.dy;
    if (top < y) y = top;
    if (top + flowRowHeight > y + _rowsHeight) y = top + flowRowHeight - _rowsHeight;
    _scrollBy(Offset(0, y - scroll.dy));
  }

  /// Adds a row below the focused one (or at the end), focused and edited.
  void addRowBelow() {
    final at = _data.itemsById[_focusCell?.itemId];
    final id = newId();
    var parent = at == null ? null : _parentOf(at);
    String? after = at?.id;
    // In a drill-down the new row goes inside the drilled phase: at its end
    // when nothing (or the phase itself) is focused, else beside the focus.
    final scope = _data.itemsById.containsKey(_scope) ? _scope : null;
    if (scope != null && (at == null || at.id == scope)) {
      parent = scope;
      after = flowLastChildId(_data, scope);
    }
    final fields = <String, Object?>{
      'id': id,
      'title': '',
      'parent': ?parent,
      if (at != null && parent == null && _data.groupsById.containsKey(at.group)) 'group': at.group,
      'after': ?after,
      ...flowTrackerNewItemFields(_data, _tview),
    };
    if (!apply([FlowWireOp.addItem(fields)])) return;
    _ensureShown(id);
    setState(() {
      _selected
        ..clear()
        ..add(id);
    });
    _startEdit(FlowCell(id, FlowColumn.title));
    _reveal(id);
  }

  // A new item always has a row: when the filter would still hide [id], the
  // filter is cleared (an editor is never opened without a row).
  void _ensureShown(String id) {
    final only = _only;
    if (only == null || only.contains(id)) return;
    setState(() => _tview = FlowTrackerView(sort: _tview.sort));
    final shown = _only;
    if (shown != null && !shown.contains(id)) clearScope();
  }

  String? _parentOf(FlowItem i) {
    final p = i.parent;
    return p != null && p != i.id && _data.itemsById.containsKey(p) ? p : null;
  }

  List<FlowItem> _siblings(String? parent) => [
    for (final i in _data.items)
      if (_parentOf(i) == parent) i,
  ];

  void _removeSelected() {
    final ids = _targets;
    if (ids.isEmpty) return;
    final rows = _itemRows;
    final after = rows.indexOf(ids.last);
    final scope = _scope;
    if (apply([for (final id in ids) FlowWireOp.removeItem(id)])) {
      final rest = [for (final r in _itemRows) r];
      setState(() {
        // The drilled phase itself went, and the drill-down with it: [after]
        // counted rows of a list no longer shown.
        _focusCell = rest.isEmpty || (scope != null && ids.contains(scope)) ? null : FlowCell(rest[(after - ids.length + 1).clamp(0, rest.length - 1)], FlowColumn.title);
        _selected.clear();
        if (_focusCell != null) _selected.add(_focusCell!.itemId);
      });
    }
  }

  void _indent(bool inward) {
    final item = _data.itemsById[_focusCell?.itemId];
    if (item == null) return;
    final parent = _parentOf(item);
    if (inward) {
      final sibs = _siblings(parent);
      final i = sibs.indexWhere((s) => s.id == item.id);
      if (i <= 0) return;
      final prev = sibs[i - 1];
      final kids = _siblings(prev.id);
      apply([
        FlowWireOp.move(item.id, {'parent': prev.id, if (kids.isNotEmpty) 'after': kids.last.id}),
      ]);
    } else {
      if (parent == null) return;
      apply([
        FlowWireOp.move(item.id, {'parent': _parentOf(_data.itemsById[parent]!), 'after': parent}),
      ]);
    }
  }

  void _reorder(int delta) {
    final item = _data.itemsById[_focusCell?.itemId];
    if (item == null) return;
    final sibs = _siblings(_parentOf(item));
    final i = sibs.indexWhere((s) => s.id == item.id);
    if (delta < 0) {
      if (i <= 0) return;
      apply([FlowWireOp.move(item.id, {'after': i >= 2 ? sibs[i - 2].id : null})]);
    } else {
      if (i < 0 || i + 1 >= sibs.length) return;
      apply([FlowWireOp.move(item.id, {'after': sibs[i + 1].id})]);
    }
  }

  // Moves focus out of the list to the first control of the box (the last, going
  // [back]): the bar's, or the Review panel's when it is open.
  void _tabToControls({required bool back}) {
    // In reading order: by row (8 px bands), then from the left.
    final controls = [
      for (final n in _boxNode.traversalDescendants)
        if (!identical(n, _focus) && !identical(n, _panelFocus) && n.context != null) n,
    ]..sort((a, b) {
      final rows = (a.rect.top / 8).round().compareTo((b.rect.top / 8).round());
      return rows != 0 ? rows : a.rect.left.compareTo(b.rect.left);
    });
    if (controls.isEmpty) return;
    (back ? controls.last : controls.first).requestFocus();
  }

  // What no view or control of the box took. The canvas leaves Undo and Redo to
  // the box that has the keyboard: they run its commands. Delete and Backspace
  // in a tracker never reach the page canvas, which would remove the box. A text
  // field in the box needs all of them: Flutter's editing shortcuts sit above
  // this handler.
  KeyEventResult _boxKey(FocusNode node, KeyEvent e) {
    if (!widget.editable) return KeyEventResult.ignored;
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    if (FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() != null) return KeyEventResult.ignored;
    if (_undoKey(e)) return KeyEventResult.handled;
    if (!_showsTrackerRow) return KeyEventResult.ignored;
    final k = e.logicalKey;
    return k == LogicalKeyboardKey.delete || k == LogicalKeyboardKey.backspace ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  bool _undoKey(KeyEvent e) {
    final commands = context.findAncestorStateOfType<PageCanvasState>()?.commands;
    for (final id in const [CanvasCommands.undo, CanvasCommands.redo]) {
      final command = commands?[id];
      if (command != null && command.matches(e)) {
        command.run();
        return true;
      }
    }
    return false;
  }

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

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    // A control of the tracker bar or the Review panel has its own keys.
    if (!_focus.hasPrimaryFocus) return KeyEventResult.ignored;
    if (_editing != null || _fcEditing != null || !widget.editable) return KeyEventResult.ignored;
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = HardwareKeyboard.instance;
    final mod = k.isControlPressed || k.isMetaPressed;
    final key = e.logicalKey;
    final digit = _digits[key];
    if (mod && digit != null) {
      setStatusAt(digit);
      return KeyEventResult.handled;
    }
    // The list's keys are the timeline's; the other views take Delete and
    // Escape.
    if (_view != FlowView.timeline) {
      switch (key) {
        case LogicalKeyboardKey.delete || LogicalKeyboardKey.backspace:
          if (_selected.isEmpty) return KeyEventResult.ignored;
          _removeSelected();
        case LogicalKeyboardKey.escape:
          if (_selected.isEmpty) return KeyEventResult.ignored;
          setState(_selected.clear);
        default:
          return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    }
    if ((mod && (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter)) ||
        (key == LogicalKeyboardKey.insert && defaultTargetPlatform != TargetPlatform.macOS)) {
      addRowBelow();
      return KeyEventResult.handled;
    }
    if (k.isAltPressed && (key == LogicalKeyboardKey.arrowRight || key == LogicalKeyboardKey.arrowLeft)) {
      _indent(key == LogicalKeyboardKey.arrowRight);
      return KeyEventResult.handled;
    }
    if (mod && (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.arrowDown)) {
      _reorder(key == LogicalKeyboardKey.arrowUp ? -1 : 1);
      return KeyEventResult.handled;
    }
    switch (key) {
      case LogicalKeyboardKey.arrowUp:
        _moveFocus(-1, 0);
      case LogicalKeyboardKey.arrowDown:
        _moveFocus(1, 0);
      case LogicalKeyboardKey.arrowLeft:
        _moveFocus(0, -1);
      case LogicalKeyboardKey.arrowRight:
        _moveFocus(0, 1);
      case LogicalKeyboardKey.tab:
        final next = _focusCell == null ? null : _nextCell(_focusCell!, k.isShiftPressed ? -1 : 1);
        // A box that is no tracker keeps Tab in the list. In a tracker, past
        // the first or last cell Tab goes to the box's own controls.
        if (next == null) {
          if (_showsTrackerRow) _tabToControls(back: k.isShiftPressed);
          return KeyEventResult.handled;
        }
        setState(() => _focusCell = next);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        if (_focusCell != null) _startEdit(_focusCell!);
      case LogicalKeyboardKey.delete || LogicalKeyboardKey.backspace:
        _removeSelected();
      case LogicalKeyboardKey.escape:
        if (_selected.isEmpty) return KeyEventResult.ignored;
        setState(_selected.clear);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // The flowchart -------------------------------------------------------------

  FlowchartLayout _flowchartFor(FlowData d) {
    final l = _fcLayout;
    if (l != null && identical(_fcLayoutData, d) && identical(_fcLayoutOnly, _only) && _fcLayoutSort == _tview.sort) return l;
    _fcLayoutData = d;
    _fcLayoutOnly = _only;
    _fcLayoutSort = _tview.sort;
    final made = layoutFlowchart(d, only: _fcLayoutOnly, sort: _tview.sort, previousDirection: _autoDirection, routeCache: _routeCache);
    if (_only == null && d.layoutMode == FlowLayoutMode.auto && d.direction == FlowDirection.auto) _autoDirection = made.direction;
    return _fcLayout = made;
  }

  // The layout of the whole box (not a drill-down's part), as drawn. Positions
  // are saved from this, so it is the stored order's (a sort never reaches it:
  // a move is refused while one is on).
  FlowchartLayout get _fcWhole =>
      _only == null ? flowchart : layoutFlowchart(_data, previousDirection: _autoDirection, routeCache: _routeCache);

  // The fields a pin or unpin writes to [item], with its place from [at], or
  // null for none.
  Map<String, Object?>? _pinFields(FlowItem item, bool pin, {required bool unpin, (int, int)? at}) {
    final f = <String, Object?>{};
    if (pin && !item.pinned) f['pin'] = true;
    if (unpin && item.pinned) f['pin'] = null;
    if (at != null) f['pos'] = [at.$1, at.$2];
    return f.isEmpty ? null : f;
  }

  // The positions a change to a Manual box saves for the items that have none
  // (and for [moving], moved by [shift]): see [flowMaterializedPositions].
  Map<String, (int, int)> _materialized({Set<String> moving = const {}, Offset shift = Offset.zero, bool all = false}) =>
      flowMaterializedPositions(_data, _fcWhole, shown: _only == null ? null : flowchart, moving: moving, shift: shift, all: all);

  // The ops that make an Auto box Manual with nothing visible moving: the
  // shown items (a drill-down's part) where they are drawn, the rest where the
  // whole box draws them.
  List<FlowOp> _manualOps({Set<String> moving = const {}, Offset shift = Offset.zero}) =>
      flowManualOps(_data, _fcWhole, shown: _only == null ? null : flowchart, moving: moving, shift: shift);

  /// Shows [mode] on the Flowchart: saved and synced, not an undo step, in
  /// both directions. Auto to Manual writes every item's drawn position, so
  /// nothing jumps; Manual to Auto keeps the positions (ignored).
  void setLayoutMode(FlowLayoutMode mode) {
    if (!widget.editable || !_catchUp() || mode == _data.layoutMode) return;
    if (mode == FlowLayoutMode.auto) {
      _setTop({'layout': mode.value});
    } else if (_tview.active) {
      _notice(flowClearToMoveText);
    } else {
      // Only reachable with widget.editable (above), so the commit below
      // never meets a sealed or read-only box.
      final positions = _materialized(all: true);
      FlowData manual(FlowData d) {
        final r = applyFlowOps(d, [
          FlowWireOp.setLayout(mode),
          for (final i in d.items)
            if (positions[i.id] case (final x, final y))
              FlowWireOp.updateItem(i.id, {
                'pos': [x, y],
              }),
        ]);
        return r is FlowOpsApplied ? r.data : d;
      }

      final next = manual(_data);
      if (!identical(next, _data)) _commitView(next, manual);
    }
  }

  /// Shows the Flowchart in [direction]: saved and synced, not an undo step.
  void setDirection(FlowDirection direction) => _setTop({'direction': direction.value});

  @override
  String? get autoArrangeBlocked {
    if (!widget.editable) return 'This box can\'t be changed';
    if (_view != FlowView.flowchart) return flowArrangeFlowchartOnly;
    if (_data.layoutMode == FlowLayoutMode.auto) return flowArrangeAutoText;
    return null;
  }

  @override
  void autoArrange() {
    if (autoArrangeBlocked != null) return;
    apply(flowArrangeOps(_data));
  }

  // The layout drawn: with the items being dragged moved.
  FlowchartLayout get _fcShown =>
      flowchart.dragged(_fcMoving, _fcShift);

  Offset _fcClamp(Offset s) {
    final b = flowchart.bounds;
    final maxX = math.max(b.left, b.right - _fcSize.width);
    final maxY = math.max(b.top, b.bottom - _fcSize.height);
    return Offset(s.dx.clamp(b.left, maxX), s.dy.clamp(b.top, maxY));
  }

  Offset _fcWorld(Offset local) => local + flowchartScroll;

  void _fcTapUp(TapUpDetails d) {
    final p = _fcWorld(d.localPosition);
    final l = flowchart;
    final id = l.itemAt(p);
    if (id == null) {
      setState(_selected.clear);
      _focus.requestFocus();
      return;
    }
    final badge = l.badgeOf(id);
    if (badge != null && badge.inflate(2).contains(p)) {
      _focus.requestFocus();
      _statusMenu(_selected.contains(id) ? _targets : [id], d.globalPosition);
      return;
    }
    final k = HardwareKeyboard.instance;
    _select(id, toggle: k.isControlPressed || k.isMetaPressed);
  }

  /// A double-click on an item edits its title; on empty space it adds an
  /// item there and edits its title.
  void _fcDoubleTap() {
    final at = _fcDoubleTapAt;
    if (at == null) return;
    final p = _fcWorld(at);
    final hit = flowchart.itemAt(p);
    if (hit != null) {
      _fcStartEdit(hit);
      return;
    }
    final id = newId();
    final pos = [(p.dx - flowNodeWidth / 2).round(), (p.dy - flowNodeHeight / 2).round()];
    // An Auto box places the new item itself. In a drill-down it belongs to the
    // drilled phase, and the filter's Type and Priority keep it in view.
    final auto = _data.layoutMode == FlowLayoutMode.auto;
    final scope = _data.itemsById.containsKey(_scope) ? _scope : null;
    final fields = {
      'id': id,
      'title': '',
      if (!auto) 'pos': pos,
      'parent': ?scope,
      ...flowTrackerNewItemFields(_data, _tview),
    };
    if (!apply([FlowWireOp.addItem(fields)])) return;
    _ensureShown(id);
    setState(() {
      _selected
        ..clear()
        ..add(id);
    });
    _fcStartEdit(id);
  }

  void _fcStartEdit(String id) {
    if (!widget.editable) return;
    final item = _data.itemsById[id];
    if (item == null) return;
    setState(() {
      _fcEditing = id;
      _fcEditor.text = item.title;
      _fcEditor.selection = TextSelection(baseOffset: 0, extentOffset: _fcEditor.text.length);
    });
    _focusEditor();
    hookDraft();
  }

  void _fcEditDone({required bool commit, bool refocus = true}) {
    final id = _fcEditing;
    if (id == null) return;
    setState(() => _fcEditing = null);
    if (_editing == null) unhookDraft();
    final item = _data.itemsById[id];
    if (commit && item != null && item.title != _fcEditor.text) {
      apply([
        FlowWireOp.updateItem(id, {'title': _fcEditor.text}),
      ], typed: _fcEditor.text);
    }
    if (refocus) _focus.requestFocus();
  }

  Future<void> _fcShapeMenu(TapUpDetails d) async {
    final id = flowchart.itemAt(_fcWorld(d.localPosition));
    if (id == null) return;
    if (!_selected.contains(id)) _select(id, toggle: false);
    final ids = _targets;
    final manual = _data.layoutMode == FlowLayoutMode.manual;
    final g = d.globalPosition;
    final picked = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(g.dx, g.dy, g.dx, g.dy),
      items: [
        for (final (shape, label) in const [('box', 'Box'), ('decision', 'Decision'), ('terminal', 'Start or end'), ('note', 'Note')])
          NotedMenuItem<String>(key: ValueKey('flow-shape-$shape'), value: shape, label: label),
        // Pinned items keep their position in Auto-arrange; pins are for a Manual box.
        if (manual && ids.any((i) => !(_data.itemsById[i]?.pinned ?? false)))
          const NotedMenuItem<String>(key: ValueKey('flow-pin'), value: 'pin', label: 'Pin'),
        if (manual && ids.any((i) => _data.itemsById[i]?.pinned ?? false))
          const NotedMenuItem<String>(key: ValueKey('flow-unpin'), value: 'unpin', label: 'Unpin'),
      ],
    );
    if (picked == null || !mounted) return;
    if (picked == 'pin' || picked == 'unpin') {
      final pin = picked == 'pin';
      // Saving a pinned item's place must move nothing else: when pinning
      // needs a pos, every item without one saves where it is drawn (the
      // hidden ones of a drill-down clear of the shown ones).
      final needsPlaces = pin && ids.any((i) => _data.itemsById[i]?.pos == null);
      if (needsPlaces && _tview.active) {
        _notice(flowClearToMoveText);
        return;
      }
      final at = needsPlaces ? _materialized() : const <String, (int, int)>{};
      apply([
        for (final item in _data.items)
          if (_pinFields(item, pin && ids.contains(item.id), unpin: !pin && ids.contains(item.id), at: at[item.id]) case final f?)
            FlowWireOp.updateItem(item.id, f),
      ]);
      return;
    }
    final value = picked == 'box' ? null : picked;
    apply([
      for (final i in ids)
        if (!flowJsonEquals(_data.itemsById[i]?.fields['shape'], value)) FlowWireOp.updateItem(i, {'shape': value}),
    ]);
  }

  void _fcPanStart(DragStartDetails d) {
    final p = _fcWorld(d.localPosition);
    final l = flowchart;
    _fcDrag = _FcDrag.scroll;
    _fcShift = Offset.zero;
    for (final id in _selected) {
      for (final h in l.handlesOf(id)) {
        if ((h - p).distance <= flowNodeHandleRadius + 4) {
          _fcDrag = _FcDrag.link;
          _fcLinkItem = id;
          setState(() {
            _linkFrom = h;
            _linkTo = p;
          });
          return;
        }
      }
    }
    final id = l.itemAt(p);
    if (id == null) return;
    _fcDrag = _FcDrag.move;
    if (!_selected.contains(id)) _select(id, toggle: false);
    _fcMoving = {..._selected};
  }

  void _fcPanUpdate(DragUpdateDetails d) {
    switch (_fcDrag) {
      case _FcDrag.scroll:
        _scrollBy(-d.delta);
      case _FcDrag.link:
        setState(() => _linkTo = _fcWorld(d.localPosition));
      case _FcDrag.move:
        setState(() => _fcShift += d.delta);
      case null:
        break;
    }
  }

  /// A move is one commit on pointer-up (one undo step for every item
  /// moved); a link drag dropped on another item adds a leads link.
  void _fcPanEnd(DragEndDetails _) {
    final kind = _fcDrag, moving = _fcMoving, shift = _fcShift, from = _fcLinkItem, to = _linkTo;
    _fcPanCancel();
    if (kind == _FcDrag.link && from != null && to != null) {
      final target = flowchart.itemAt(to);
      if (target != null &&
          target != from &&
          !_data.links.any((k) => k.from == from && k.to == target && k.linkKind == FlowLinkKind.leads)) {
        apply([
          FlowWireOp.addLink({'from': from, 'to': target, 'kind': FlowLinkKind.leads}),
        ]);
      }
      return;
    }
    if (kind != _FcDrag.move || moving.isEmpty) return;
    final dx = shift.dx.round(), dy = shift.dy.round();
    if (dx == 0 && dy == 0) return;
    // The shown layout is a filter's or a sort's, not the stored one: saving
    // its places would move every item.
    if (_tview.active) {
      _notice(flowClearToMoveText);
      return;
    }
    // The first drag in an Auto box makes it Manual, one undo step, with every
    // item where it is drawn.
    if (_data.layoutMode == FlowLayoutMode.auto) {
      apply(_manualOps(moving: moving, shift: Offset(dx.toDouble(), dy.toDouble())));
      return;
    }
    // Items without a pos save where they are drawn too, or the next layout
    // would put them where the dragged item was.
    apply(flowMaterializeOps(_data, _fcWhole, shown: _only == null ? null : flowchart, moving: moving, shift: Offset(dx.toDouble(), dy.toDouble())));
  }

  void _fcPanCancel() {
    setState(() {
      _fcDrag = null;
      _fcMoving = const {};
      _fcShift = Offset.zero;
      _fcLinkItem = null;
      _linkFrom = null;
      _linkTo = null;
    });
  }

  // The frame and name of the cut group name under the mouse, or null.
  (Rect, String)? _titleTip;

  void _fcHoverTitle(Offset? at, FlowchartLayout l) {
    (Rect, String)? found;
    if (at != null) {
      final p = at + flowchartScroll;
      for (final f in l.frames) {
        final name = _shown.groupsById[f.group]?.name ?? '';
        if (name.isNotEmpty && flowFrameTitleCut(f.rect, name) && flowFrameTitleRect(f.rect, name).contains(p)) found = (f.rect, name);
      }
    }
    if (found?.$2 == _titleTip?.$2) return;
    setState(() => _titleTip = found);
  }

  Widget _buildFlowchart(FlowPalette palette, Set<String> matches, Size size) {
    _fcSize = size;
    _fcScroll = _fcClamp(_fcScroll ?? flowchart.bounds.topLeft);
    noteFlowPicture(widget.box, () {
      final shown = flowchartScroll & _fcSize;
      final all = flowchart.bounds.deflate(flowchartMargin);
      return !all.isEmpty && shown.expandToInclude(all) != shown;
    });
    final l = _fcShown;
    final editable = widget.editable;
    Widget chart = CustomPaint(
      size: Size.infinite,
      painter: FlowchartPainter(
        layout: l,
        data: _shown,
        palette: palette,
        scroll: flowchartScroll,
        selected: _selected,
        matches: matches,
        filter: _filter,
        linkFrom: _linkFrom,
        linkTo: _linkTo,
        showHandles: editable,
      ),
    );
    // A group's name cut short in its frame is read on hover (a mouse only; it takes
    // no tap or drag, which reach the chart).
    final tip = _titleTip;
    final tipAt = tip == null ? null : flowFrameTitleRect(tip.$1, tip.$2).shift(-flowchartScroll);
    Widget hover(Widget child) => MouseRegion(onHover: (e) => _fcHoverTitle(e.localPosition, l), onExit: (_) => _fcHoverTitle(null, l), child: child);
    final tipWidget = tipAt == null
        ? null
        : Positioned(
            left: tipAt.left,
            top: tipAt.bottom + 2,
            child: IgnorePointer(
              child: Material(
                elevation: 2,
                color: palette.background,
                borderRadius: BorderRadius.circular(3),
                child: Padding(padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3), child: Text(tip!.$2, style: TextStyle(fontSize: 11, color: palette.text))),
              ),
            ),
          );
    if (!editable) return Stack(key: const ValueKey('flow-flowchart'), children: [Positioned.fill(child: hover(chart)), ?tipWidget]);
    chart = GestureDetector(
      key: const ValueKey('flow-flowchart'),
      behavior: HitTestBehavior.opaque,
      supportedDevices: const {PointerDeviceKind.mouse, PointerDeviceKind.touch},
      dragStartBehavior: DragStartBehavior.down,
      onTapUp: _fcTapUp,
      onDoubleTapDown: (d) => _fcDoubleTapAt = d.localPosition,
      onDoubleTap: _fcDoubleTap,
      onSecondaryTapUp: _fcShapeMenu,
      onPanStart: _fcPanStart,
      onPanUpdate: _fcPanUpdate,
      onPanEnd: _fcPanEnd,
      onPanCancel: _fcPanCancel,
      child: chart,
    );
    final editing = _fcEditing;
    final r = editing == null ? null : l.nodes[editing];
    final at = r?.shift(-flowchartScroll);
    // The chart keeps its place in the tree with and without an editor, or a
    // double click that closes one would be lost.
    return Stack(
      children: [
        Positioned.fill(child: hover(chart)),
        ?tipWidget,
        if (at != null) Positioned(
          left: at.left + 6,
          top: at.center.dy - 16,
          width: math.max(40.0, at.width - 12),
          height: 32,
          child: Material(
            color: palette.background,
            child: CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.escape): () => _fcEditDone(commit: false),
                const SingleActivator(LogicalKeyboardKey.tab): () => _fcEditDone(commit: true),
                const SingleActivator(LogicalKeyboardKey.tab, shift: true): () => _fcEditDone(commit: true),
              },
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onFocusChange: (has) {
                  if (!has) _fcEditBlur(editing!);
                },
                child: TextField(
                  key: const ValueKey('flow-node-editor'),
                  controller: _fcEditor,
                  focusNode: _editorFocus,
                  autofocus: true,
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: palette.text),
                  decoration: const InputDecoration(isDense: true, border: OutlineInputBorder()),
                  onSubmitted: (_) => _fcEditDone(commit: true),
                  onTapOutside: (_) => _fcEditDone(commit: true),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  // Building -----------------------------------------------------------------

  Set<String> _matches(BoxFind? find) {
    if (find == null) return const {};
    return {
      for (final i in _data.items)
        if (find.query.rangesIn('${flowItemLine(_data, i)} ${i.notes ?? ''}') != null) i.id,
    };
  }

  Widget _buildTimeline(FlowPalette palette, Set<String> matches, double w) {
    final editable = widget.editable;
    final listW = math.min(flowListWidth, w * 0.6);
    final l = layout;
    Widget timeline = CustomPaint(
      size: Size.infinite,
      painter: TimelinePainter(
        layout: l,
        data: _shown,
        palette: palette,
        scroll: scroll,
        today: _today,
        weekStart: widget.module.weekStart,
        zoom: _data.zoom,
        selected: _selected,
        matches: matches,
        preview: _preview,
        linkFrom: _linkFrom,
        linkTo: _linkTo,
        showHandles: editable,
      ),
    );
    if (editable) {
      timeline = GestureDetector(
        key: const ValueKey('flow-timeline'),
        behavior: HitTestBehavior.opaque,
        supportedDevices: const {PointerDeviceKind.mouse, PointerDeviceKind.touch},
        // The drag starts where the pointer went down, so a press on a
        // bar's edge resizes it, and no movement is lost to the slop.
        dragStartBehavior: DragStartBehavior.down,
        onTapUp: _onTimelineTap,
        onPanStart: _onPanStart,
        onPanUpdate: _onPanUpdate,
        onPanEnd: _onPanEnd,
        onPanCancel: _onPanCancel,
        child: timeline,
      );
    } else {
      timeline = KeyedSubtree(key: const ValueKey('flow-timeline'), child: timeline);
    }
    final list = FlowList(
      data: _shown,
      layout: l,
      palette: palette,
      scrollY: scroll.dy,
      height: _rowsHeight,
      selected: _selected,
      matches: matches,
      editable: editable,
      focus: editable ? _focusCell : null,
      editing: editable ? _editing : null,
      editor: _editor,
      editorFocus: _editorFocus,
      onTapCell: editable ? _tapCell : null,
      onEditCell: editable ? _startEdit : null,
      onStatusTap: editable ? (id, g) => _statusMenu(_selected.contains(id) ? _targets : [id], g) : null,
      onEditDone: editable ? _editDone : null,
      onEditBlur: editable ? _editBlur : null,
      onAddRow: editable ? addRowBelow : null,
    );
    Widget listArea = list;
    if (editable) {
      listArea = GestureDetector(
        behavior: HitTestBehavior.translucent,
        supportedDevices: const {PointerDeviceKind.touch},
        onVerticalDragUpdate: (d) => _scrollBy(Offset(0, -d.delta.dy)),
        child: list,
      );
    }
    return Row(
      children: [
        SizedBox(width: listW, child: listArea),
        VerticalDivider(width: 1, thickness: 1, color: palette.grid),
        Expanded(child: timeline),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = FlowPalette.of(context);
    final editable = widget.editable;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth.isFinite ? constraints.maxWidth : widget.box.bounds.width;
        final h = constraints.maxHeight.isFinite ? constraints.maxHeight : widget.box.bounds.height;
        final view = _view;
        if (view == FlowView.timeline) {
          final listW = math.min(flowListWidth, w * 0.6);
          _timelineWidth = math.max(0.0, w - listW);
          _rowsHeight = math.max(0.0, h - _headerHeight - flowAxisHeight);
          _scroll ??= _clamp(Offset(layout.xOfDay(_today) - _timelineWidth / 3, 0));
          _scroll = _clamp(_scroll!);
          noteFlowPicture(widget.box, _timelineCut);
        }
        return ValueListenableBuilder<BoxFind?>(
          valueListenable: widget.box.find,
          builder: (context, find, _) {
            final matches = _matches(find);
            final Widget content = switch (view) {
              FlowView.timeline => _buildTimeline(palette, matches, w),
              FlowView.flowchart => _buildFlowchart(palette, matches, Size(w, math.max(0.0, h - _headerHeight))),
              FlowView.orgChart => OrgChartView(
                key: _orgKey,
                module: widget.module,
                box: _CurrentFlowBox(widget.box, _data, _childCommitted),
                editable: editable,
                showHeader: false,
                filter: _filter,
                only: _only,
                sort: _tview.sort,
              ),
              FlowView.roadmap => RoadmapView(
                key: _roadmapKey,
                module: widget.module,
                box: _CurrentFlowBox(widget.box, _data, _childCommitted),
                editable: editable,
                onDrill: editable ? drill : null,
                only: _only,
                sort: _tview.sort,
                trackerView: _tview,
                onEdit: editable && _data.isTracker ? editItem : null,
              ),
            };
            final scope = view == FlowView.roadmap ? null : _data.itemsById[_scope];
            final only = _only;
            final tracker = editable && _data.isTracker;
            final row = editable && _showsTrackerRow;
            // The last proposal that made the box a tracker is gone: the panel
            // closes, so a later "Make tracker" doesn't open it by itself.
            if (_review && !_showsTrackerRow) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && _review && !_showsTrackerRow) setReview(false);
              });
            }
            final checks = tracker ? trackerChecksOf(_data) : const <FlowTrackerCheck>[];
            final off = tracker ? trackerOffReason : null;
            final views = row && widget.module.proposals != null ? _proposalViews() : null;
            Widget body = Column(
              children: [
                FlowHeader(
                  // While drilled, the counts are the subtree's: what the view shows.
                  data: _drillView == null
                      ? (only == null ? _data : _shown)
                      : (scope == null ? _data : _shown).withTop({'view': _drillView!.value}),
                  total: only == null ? null : (tracker ? trackerItemCount(_data) : _data.items.length),
                  tracker: tracker,
                  palette: palette,
                  filter: _filter,
                  onFilter: editable ? (f) => setState(() => _filter = f) : null,
                  onZoom: editable ? setZoom : null,
                  onView: editable ? setView : null,
                  onLayout: editable ? setLayoutMode : null,
                  onDirection: editable ? setDirection : null,
                  onArrange: editable ? autoArrange : null,
                  arrangeBlocked: autoArrangeBlocked,
                  scope: scope?.title,
                  scopeLinks: scope == null || only == null ? 0 : flowLinksLeaving(_data, only),
                  onClearScope: editable && scope != null ? clearScope : null,
                ),
                if (row)
                  FlowTrackerBar(
                    palette: palette,
                    view: _tview,
                    onView: setTrackerView,
                    checks: checks,
                    offReason: off,
                    canEditItem: true,
                    onEditItem: editSelectedItem,
                    pending: views == null ? 0 : trackerPendingCount(views),
                    reviewOpen: _review,
                    onReview: () => _openReview(!_review),
                    ordinary: !tracker,
                  ),
                Expanded(
                  child: tracker && _tview.filtering && trackerItemCount(_shown) == 0 && trackerItemCount(_data) > 0
                      ? _NoMatch(
                          palette: palette,
                          onClear: () => setState(() {
                            _tview = _tview.withType(null).withPriority(null);
                            _filter = null;
                          }),
                        )
                      : content,
                ),
              ],
            );
            if (editable) {
              body = Focus(
                focusNode: _focus,
                onKeyEvent: _onKey,
                child: Listener(
                  onPointerSignal: _onSignal,
                  onPointerPanZoomStart: _onPanZoomStart,
                  onPointerPanZoomUpdate: _onPanZoomUpdate,
                  child: body,
                ),
              );
            }
            if (row && _review) {
              body = Stack(
                children: [
                  Positioned.fill(child: body),
                  Positioned(
                    top: _headerHeight,
                    right: 0,
                    bottom: 0,
                    width: math.min(360.0, w),
                    child: CallbackShortcuts(
                      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => setReview(false)},
                      child: Focus(
                        focusNode: _panelFocus,
                        child: FocusTraversalGroup(
                          child: TrackerReviewPanel(
                            data: _data,
                            review: trackerReviewOf(_data, _today),
                            palette: palette,
                            offReason: off,
                            proposals: views,
                            checking: !_viewsFresh,
                            approveBlocked: _approveBlocked,
                            ordinary: !tracker,
                            actions: TrackerReviewActions(
                              onClose: () => setReview(false),
                              onMove: (id, phase) => _decide(() async => _applyBuilt(trackerPromoteOps(_data, id, phase))),
                              onBrief: (id, decision, later) => _decide(() async => _applyBuilt(trackerBriefOps(_data, id, decision, laterPhase: later))),
                              onApprove: _approve,
                              onReject: _reject,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            }
            if (editable) body = Focus(focusNode: _boxNode, onKeyEvent: _boxKey, child: body);
            return ColoredBox(color: palette.background, child: body);
          },
        );
      },
    );
  }
}

enum _FcDrag { scroll, move, link }

/// [inner] with [data] as the box's current data. The canvas's context keeps
/// the data the box was built with (its commit doesn't rebuild), so a view
/// the box switches to would start from stale data; the flow box hands it
/// this instead. A commit through it also tells the flow box.
final class _CurrentFlowBox implements BoxContext<FlowData> {
  _CurrentFlowBox(this._inner, this.data, this._onCommit);

  final BoxContext<FlowData> _inner;
  final void Function(FlowData) _onCommit;

  @override
  final FlowData data;

  @override
  String get boxId => _inner.boxId;
  @override
  Rect get bounds => _inner.bounds;
  @override
  bool get readOnly => _inner.readOnly;
  @override
  bool get autoHeight => _inner.autoHeight;
  @override
  bool get autofocus => _inner.autofocus;
  @override
  void commit(FlowData data) {
    _inner.commit(data);
    _onCommit(data);
  }

  @override
  ValueListenable<BoxFind?> get find => _inner.find;
  @override
  void requestBounds(Rect bounds) => _inner.requestBounds(bounds);
  @override
  AttachmentStore? get attachments => _inner.attachments;
  @override
  void insertFilesBeside(List<IncomingFile> files) => _inner.insertFilesBeside(files);
  @override
  bool get offscreen => _inner.offscreen;
}

/// What a tracker's view shows when its Type or Priority filter keeps no item.
class _NoMatch extends StatelessWidget {
  const _NoMatch({required this.palette, required this.onClear});

  final FlowPalette palette;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text('No items match the filter.', key: const ValueKey('flow-no-match'), style: TextStyle(fontSize: 13, color: palette.mutedText)),
        const SizedBox(height: 6),
        OutlinedButton(key: const ValueKey('flow-clear-filter'), onPressed: onClear, child: const Text('Clear filter')),
      ],
    ),
  );
}
