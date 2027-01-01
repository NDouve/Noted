// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'flow_export.dart';
import 'flow_header.dart';
import 'flow_module.dart';
import 'flow_view.dart' show FlowBoxTarget, commitFlowOps, flowArrangeFlowchartOnly, flowMakeTrackerBlocked;
import 'org_layout.dart';
import 'org_painter.dart';
import 'timeline_painter.dart';
import 'tracker_support.dart';

/// The smallest and largest zoom inside the org chart.
const double orgMinScale = 0.25;
const double orgMaxScale = 2;

/// A flow box shown as an org chart: the header and a top-down tree of
/// cards built from `parent` alone, with `reports` links as dotted lines.
/// With [editable] false (the read view) it takes no input.
/// The height of the strip that holds the zoom control.
const double _zoomStripHeight = 30;

class OrgChartView extends StatefulWidget {
  const OrgChartView({
    super.key,
    required this.module,
    required this.box,
    required this.editable,
    this.showHeader = true,
    this.filter,
    this.only,
    this.sort = FlowTrackerSort.stored,
  });

  final FlowModule module;
  final BoxContext<FlowData> box;
  final bool editable;

  /// Show [FlowHeader] above the chart. False where the caller draws the
  /// header itself.
  final bool showHeader;

  /// The status id shown alone when [showHeader] is false and the caller's
  /// header holds the filter; null for all.
  final String? filter;

  /// The items shown (a drill-down from the Roadmap), or null for all.
  final Set<String>? only;

  /// How the work items under each parent are sorted (display only).
  final FlowTrackerSort sort;

  @override
  State<OrgChartView> createState() => OrgChartViewState();
}

/// The state of an [OrgChartView]: zoom, scroll, selection, collapsed
/// subtrees and the layout cache, all dropped with the view.
class OrgChartViewState extends State<OrgChartView> implements FlowBoxTarget {
  late FlowData _data;
  final Set<String> _selected = {};
  final Set<String> _collapsed = {};
  String? _filter;
  double _scale = 1;
  Offset _scroll = Offset.zero;
  Size _view = Size.zero;

  /// The height of the header and the zoom strip above the chart.
  double get _chromeHeight => (widget.showHeader ? flowHeaderHeight : 0) + (widget.editable ? _zoomStripHeight : 0);
  final FocusNode _focus = FocusNode(debugLabel: 'flow org chart');

  // The drag in progress: a card being re-parented, or a scroll.
  String? _dragId;
  Offset _grab = Offset.zero;
  OrgDrag? _drag;

  // The last layout and the inputs it was made from.
  OrgLayout? _layout;
  FlowData? _layoutData;
  int _collapseVersion = 0;
  int? _layoutCollapseVersion;
  Set<String>? _layoutOnly;
  FlowTrackerSort? _layoutSort;

  /// The data shown (for tests).
  FlowData get data => _data;

  /// The selected item ids that are shown (for tests).
  Set<String> get selected => Set.unmodifiable(_selected.where(_isShown));
  // The filter's ids: an item it hides is never acted on, though it may still
  // be selected from before.
  bool _isShown(String id) => widget.only?.contains(id) ?? true;

  void _dropHidden() => _selected.removeWhere((id) => !_isShown(id));


  /// The collapsed items (for tests).
  Set<String> get collapsed => Set.unmodifiable(_collapsed);

  /// The zoom inside the box.
  double get scale => _scale;

  /// The view's scroll offset, in screen pixels.
  Offset get scroll => _scroll;

  /// The current layout (for tests and export).
  OrgLayout get layout {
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
    return _layout = layoutOrgChart(_data, collapsed: _collapsed, only: widget.only, sort: widget.sort);
  }

  /// Where content point (0, 0) is drawn before scrolling: the chart is
  /// centred across when narrower than the view.
  Offset get origin => Offset(math.max(0.0, (_view.width - layout.contentWidth * _scale) / 2), 0);

  /// The chart-local position of content point [c].
  Offset contentToLocal(Offset c) => origin + c * _scale - _scroll;

  /// The content point at chart-local position [l].
  Offset localToContent(Offset l) => (l - origin + _scroll) / _scale;

  @override
  void initState() {
    super.initState();
    _data = widget.box.data;
    _focus.addListener(_focusChanged);
  }

  @override
  void didUpdateWidget(OrgChartView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.box.data, oldWidget.box.data) && !identical(widget.box.data, _data)) {
      _data = widget.box.data;
      _selected.removeWhere((id) => !_data.itemsById.containsKey(id));
    }
    if (!identical(widget.only, oldWidget.only)) _dropHidden();
  }

  @override
  void dispose() {
    _focus.removeListener(_focusChanged);
    if (identical(widget.module.focused.value, this)) widget.module.focused.value = null;
    _focus.dispose();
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

  /// Applies [ops] as one undo step. False (with a notice) when refused.
  bool apply(List<FlowOp> ops) {
    if (!widget.editable || ops.isEmpty) return false;
    final r = commitFlowOps(context, widget.box, _data, ops);
    if (r is FlowOpError) {
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(r.message)));
      return false;
    }
    setState(() {
      _data = (r as FlowOpsApplied).data;
      _selected.removeWhere((id) => !_data.itemsById.containsKey(id));
    });
    return true;
  }

  /// Makes [target] the parent of [id] through the `move` op: one undo
  /// step. The op refuses a target that is [id] or inside its subtree.
  bool reparent(String id, String target) => apply([
    FlowWireOp.move(id, {'parent': target}),
  ]);

  /// Hides or shows [id]'s subtree. View state: not saved, no undo step.
  void toggleCollapsed(String id) {
    if (!layout.withChildren.contains(id)) return;
    setState(() {
      if (!_collapsed.remove(id)) _collapsed.add(id);
      _collapseVersion++;
      _selected.removeWhere((s) => !layout.cards.containsKey(s));
    });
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
    final badge = layout.badgeOf(ids.first);
    final local = badge == null ? Offset.zero : contentToLocal(badge.bottomLeft);
    final box = context.findRenderObject() as RenderBox?;
    final top = _chromeHeight;
    final at = box == null ? Offset.zero : box.localToGlobal(local + Offset(0, top));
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

  // Zoom and scroll ---------------------------------------------------------

  Offset _clamp(Offset s) {
    final l = layout;
    final maxX = math.max(0.0, l.contentWidth * _scale - _view.width);
    final maxY = math.max(0.0, l.contentHeight * _scale - _view.height);
    return Offset(s.dx.clamp(0.0, maxX), s.dy.clamp(0.0, maxY));
  }

  bool _canScroll(Offset delta) => _clamp(_scroll + delta) != _scroll;

  void _scrollBy(Offset delta) {
    final next = _clamp(_scroll + delta);
    if (next != _scroll) setState(() => _scroll = next);
  }

  /// Zooms to [scale] (clamped), keeping the content under the view's
  /// centre in place.
  void setScale(double scale) {
    final s = scale.clamp(orgMinScale, orgMaxScale).toDouble();
    if (s == _scale) return;
    final centre = Offset(_view.width / 2, _view.height / 2);
    final c = localToContent(centre);
    setState(() {
      _scale = s;
      // Solve contentToLocal(c) == centre for the scroll.
      _scroll = _clamp(origin + c * _scale - centre);
    });
  }

  /// Fits the whole chart in the view (never above 100%).
  void fit() {
    final l = layout;
    if (_view.isEmpty) return;
    final s = math.min(1.0, math.min(_view.width / l.contentWidth, _view.height / l.contentHeight));
    setState(() {
      _scale = s.clamp(orgMinScale, orgMaxScale).toDouble();
      _scroll = _clamp(Offset.zero);
    });
  }

  void _onSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || HardwareKeyboard.instance.isControlPressed) return;
    var delta = event.scrollDelta;
    if (HardwareKeyboard.instance.isShiftPressed && delta.dx == 0) delta = Offset(delta.dy, 0);
    // Only claim the wheel when the chart actually scrolls; otherwise the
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
    final p = localToContent(d.localPosition);
    final l = layout;
    final toggle = l.toggleAt(p);
    if (toggle != null) {
      toggleCollapsed(toggle);
      return;
    }
    final badge = l.badgeAt(p);
    if (badge != null) {
      _statusMenu(_selected.contains(badge) ? _targets : [badge], d.globalPosition);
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

  void _onPanStart(DragStartDetails d) {
    final p = localToContent(d.localPosition);
    final l = layout;
    final id = l.toggleAt(p) == null ? l.itemAt(p) : null;
    _dragId = id;
    if (id != null) _grab = p - l.cards[id]!.center;
  }

  void _onPanUpdate(DragUpdateDetails d) {
    final id = _dragId;
    if (id == null) {
      _scrollBy(-d.delta);
      return;
    }
    final p = localToContent(d.localPosition);
    final hit = layout.itemAt(p);
    final target = hit == id ? null : hit;
    setState(() {
      _drag = OrgDrag(
        itemId: id,
        at: p - _grab,
        target: target,
        refused: target != null && flowIsAncestor(_data, id, target),
      );
    });
  }

  void _onPanEnd(DragEndDetails _) {
    final drag = _drag;
    _onPanCancel();
    final target = drag?.target;
    if (drag == null || target == null) return;
    final item = _data.itemsById[drag.itemId];
    if (item == null || item.parent == target) return;
    // A target inside the item's subtree is refused by the move op itself.
    reparent(drag.itemId, target);
  }

  void _onPanCancel() {
    setState(() {
      _dragId = null;
      _drag = null;
    });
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
    if (!widget.editable) return KeyEventResult.ignored;
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) return KeyEventResult.ignored;
    final k = HardwareKeyboard.instance;
    final mod = k.isControlPressed || k.isMetaPressed;
    final digit = _digits[e.logicalKey];
    if (mod && digit != null) {
      setStatusAt(digit);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape && _selected.isNotEmpty) {
      setState(_selected.clear);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // Building -----------------------------------------------------------------

  Set<String> _matches(BoxFind? find) {
    if (find == null) return const {};
    return {
      for (final i in _data.items)
        if (find.query.rangesIn('${flowItemLine(_data, i)} ${i.notes ?? ''}') != null) i.id,
    };
  }

  Widget _zoomButton(String key, String label, VoidCallback onTap, FlowPalette palette) => GestureDetector(
    key: ValueKey(key),
    onTap: onTap,
    behavior: HitTestBehavior.opaque,
    child: Container(
      constraints: const BoxConstraints(minWidth: 28),
      height: 24,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Text(label, style: TextStyle(fontSize: 12, color: palette.text)),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final palette = FlowPalette.of(context);
    final editable = widget.editable;
    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth.isFinite ? constraints.maxWidth : widget.box.bounds.width;
        final h = constraints.maxHeight.isFinite ? constraints.maxHeight : widget.box.bounds.height;
        _view = Size(w, math.max(0.0, h - _chromeHeight));
        final l = layout;
        _scroll = _clamp(_scroll);
        noteFlowPicture(
          widget.box,
          () => l.contentWidth * _scale > _view.width + 1 || l.contentHeight * _scale > _view.height + 1,
        );
        return ValueListenableBuilder<BoxFind?>(
          valueListenable: widget.box.find,
          builder: (context, find, _) {
            Widget chart = CustomPaint(
              size: Size.infinite,
              painter: OrgChartPainter(
                layout: l,
                data: _data,
                palette: palette,
                scroll: _scroll,
                scale: _scale,
                origin: origin,
                selected: _selected,
                matches: _matches(find),
                filter: widget.showHeader ? _filter : widget.filter,
                drag: _drag,
                showToggles: editable,
              ),
            );
            if (editable) {
              chart = GestureDetector(
                key: const ValueKey('flow-org-chart'),
                behavior: HitTestBehavior.opaque,
                // The pen inks over the box (0033): only mouse and touch
                // reach it. One finger on empty space scrolls, on a card it
                // drags.
                supportedDevices: const {PointerDeviceKind.mouse, PointerDeviceKind.touch},
                dragStartBehavior: DragStartBehavior.down,
                onTapUp: _onTapUp,
                onPanStart: _onPanStart,
                onPanUpdate: _onPanUpdate,
                onPanEnd: _onPanEnd,
                onPanCancel: _onPanCancel,
                child: chart,
              );
            } else {
              chart = KeyedSubtree(key: const ValueKey('flow-org-chart'), child: chart);
            }
            Widget body = Column(
              children: [
                if (widget.showHeader)
                  FlowHeader(
                    data: _data,
                    palette: palette,
                    filter: _filter,
                    onFilter: editable ? (f) => setState(() => _filter = f) : null,
                    onZoom: null,
                  ),
                // The zoom control has a strip of its own above the chart, so
                // it never covers a card.
                if (editable)
                  SizedBox(
                    height: _zoomStripHeight,
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: palette.axis,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: palette.grid),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              _zoomButton('flow-org-zoom-out', '−', () => setScale(_scale / 1.25), palette),
                              _zoomButton('flow-org-fit', 'Fit', fit, palette),
                              _zoomButton('flow-org-zoom-in', '+', () => setScale(_scale * 1.25), palette),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                Expanded(child: chart),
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
            return ColoredBox(color: palette.background, child: body);
          },
        );
      },
    );
  }
}
