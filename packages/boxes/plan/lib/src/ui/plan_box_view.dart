// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../plan_model.dart';
import 'plan_frame.dart';
import 'plan_look.dart';
import 'plan_module.dart';
import 'plan_navigation.dart';
import 'plan_painter.dart';
import 'plan_scene.dart';
import 'plan_summary.dart';
import 'plan_viewport.dart';

/// The key of the drawing.
const Key planSurfaceKey = ValueKey('plan-surface');

/// The key of the line under it.
const Key planStatusKey = ValueKey('plan-status');

const Key planEditButtonKey = ValueKey('plan-edit');
const Key planFitButtonKey = ValueKey('plan-fit');

/// A Plan box: the whole plan, read-only, on the page; a view that pans and
/// zooms in Focus view, which is worked in when it is [editing].
class PlanBoxView extends StatefulWidget {
  const PlanBoxView({super.key, required this.module, required this.box, this.editing = false});

  final PlanModule module;
  final BoxContext<PlanData> box;
  final bool editing;

  @override
  State<PlanBoxView> createState() => PlanBoxViewState();
}

class PlanBoxViewState extends State<PlanBoxView> {
  late PlanScene _scene = PlanScene(widget.box.data);
  final PlanTexts _texts = PlanTexts();
  PlanFrame? _frame;

  CanvasController? _canvas;
  bool _inFocusView = false;

  late final PlanViewController _view = PlanViewController(
    onMoved: (place) => widget.module.keepPlace(widget.box.boxId, place),
  )..addListener(_moved);
  late final PlanNavigation _navigation = PlanNavigation(
    _view,
    // Without a tool there is nothing else for a drag to do.
    dragPans: (_) => !widget.editing,
  );

  final FocusNode _root = FocusNode(debugLabel: 'Plan', canRequestFocus: false, skipTraversal: true);
  final FocusNode _surface = FocusNode(debugLabel: 'Plan drawing');
  bool _spaceHeld = false;

  /// What was drawn last.
  @visibleForTesting
  PlanFrame? get frame => _frame;
  @visibleForTesting
  PlanViewController get view => _view;
  @visibleForTesting
  FocusNode get surfaceFocus => _surface;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _canvas = widget.box.offscreen ? null : context.findAncestorStateOfType<PageCanvasState>()?.controller;
    _syncFocusView();
  }

  @override
  void didUpdateWidget(PlanBoxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    // An edit of another box hands over the same plan, read again.
    if (widget.box.data != _scene.data) _scene = PlanScene(widget.box.data);
    _syncFocusView();
  }

  @override
  void dispose() {
    _view.dispose();
    _texts.dispose();
    _surface.dispose();
    _root.dispose();
    super.dispose();
  }

  // A read-only page and a sealed box have Focus view too: the module's view is
  // in it then.
  void _syncFocusView() {
    final now = widget.editing || (_canvas != null && _canvas!.focusViewId == widget.box.boxId);
    if (now == _inFocusView) return;
    _inFocusView = now;
    _navigation.reset();
    _spaceHeld = false;
    if (now) {
      _view.restart(widget.module.placeOf(widget.box.boxId));
      // Without the keyboard here the canvas's Delete would take the box away.
      _afterFrame(() {
        if (_inFocusView) _surface.requestFocus();
      });
    } else if (_root.hasFocus) {
      // Back to the canvas, whose keys act on the box again.
      final canvas = _root.ancestors.where((node) => node.canRequestFocus && node is! FocusScopeNode).firstOrNull;
      _afterFrame(() {
        if (!_inFocusView) canvas?.requestFocus();
      });
    }
  }

  void _afterFrame(VoidCallback run) {
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) run();
      })
      ..scheduleFrame();
  }

  void _moved() => setState(() {});

  void _edit() => _canvas?.enterFocusView(widget.box.boxId);

  bool get _canEdit => !_inFocusView && !widget.box.readOnly && _canvas != null && !_canvas!.readOnly;

  // Pointers and keys --------------------------------------------------------

  void _onDown(PointerDownEvent event) {
    // After the press was told to all: a text field that hears it lets the focus
    // go, this request with it.
    scheduleMicrotask(() {
      if (mounted && _inFocusView) _surface.requestFocus();
    });
    _navigation.down(event);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_surface.hasPrimaryFocus || event.logicalKey != LogicalKeyboardKey.space) return KeyEventResult.ignored;
    final held = event is! KeyUpEvent;
    if (held != _spaceHeld) setState(() => _spaceHeld = held);
    return KeyEventResult.handled;
  }

  // Build --------------------------------------------------------------------

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _root,
    canRequestFocus: false,
    skipTraversal: true,
    // On the page the canvas's keys act on the box, so nothing in it takes the
    // focus. What had it stays in the tree when Focus view is left: the host
    // hears of a focus that ends only from a widget that is still there.
    descendantsAreFocusable: _inFocusView,
    child: LayoutBuilder(
      builder: (context, constraints) {
        // A preview can leave a side open.
        final size = constraints.constrain(widget.box.bounds.size);
        return SizedBox.fromSize(size: size, child: _content(context, size));
      },
    ),
  );

  Widget _content(BuildContext context, Size size) {
    final look = PlanLook.of(context, onCanvas: _inFocusView);
    final metrics = NotedMetrics.of(context);
    final small = NotedTypography.of(context).small;
    final lineHeight = math.max(
      metrics.controlSize,
      look.scaler.scale(small.fontSize!) * small.height! + 2 * metrics.space1,
    );
    // A box too small for both shows the plan.
    final hasStatus = size.height >= 3 * lineHeight && size.width >= 120;
    final drawing = Size(size.width, hasStatus ? size.height - lineHeight : size.height);
    final frame = _frameOf(drawing, look);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: _drawing(frame)),
        if (hasStatus) SizedBox(height: lineHeight, child: _status(context, frame, size.width)),
      ],
    );
  }

  PlanFrame _frameOf(Size size, PlanLook look) {
    final PlanViewport viewport;
    if (_inFocusView) {
      _view.layout(size, _scene.content);
      viewport = _view.viewport;
    } else {
      viewport = PlanViewport.fitted(size, _scene.content);
    }
    final last = _frame;
    if (last != null && identical(last.scene, _scene) && last.viewport == viewport && last.look == look) return last;
    return _frame = PlanFrame(scene: _scene, viewport: viewport, marks: const PlanMarks(), look: look, texts: _texts);
  }

  Widget _drawing(PlanFrame frame) {
    Widget drawing = RepaintBoundary(
      child: CustomPaint(
        key: planSurfaceKey,
        size: Size.infinite,
        painter: PlanPainter(frame, showGrid: _inFocusView),
      ),
    );
    if (_scene.shapes.isEmpty) {
      drawing = Stack(
        fit: StackFit.expand,
        children: [
          drawing,
          IgnorePointer(
            child: ExcludeSemantics(child: _Nothing(frame.look, isEmpty: isPlanEmpty(_scene.data))),
          ),
        ],
      );
    }
    if (_inFocusView) {
      drawing = Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onDown,
        onPointerMove: _navigation.move,
        onPointerUp: _navigation.up,
        onPointerCancel: _navigation.up,
        onPointerSignal: _navigation.signal,
        onPointerPanZoomStart: _navigation.trackpadStart,
        onPointerPanZoomUpdate: _navigation.trackpadUpdate,
        child: MouseRegion(
          cursor: _spaceHeld || !widget.editing ? SystemMouseCursors.grab : MouseCursor.defer,
          child: drawing,
        ),
      );
    } else if (_canEdit) {
      drawing = GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onDoubleTap: _edit,
        child: drawing,
      );
    }
    return Semantics(
      container: true,
      label: _scene.summary,
      child: Focus(focusNode: _surface, onKeyEvent: _onKey, child: drawing),
    );
  }

  Widget _status(BuildContext context, PlanFrame frame, double width) {
    final metrics = NotedMetrics.of(context), look = frame.look;
    final parts = planStatus(
      _scene.data,
      showsAreas: frame.shapes.any((shape) => shape is RoomShape && shape.face?.area != null),
      hiddenLabels: frame.hiddenLabels,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(top: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
      ),
      child: Padding(
        padding: EdgeInsets.only(left: metrics.space3, right: metrics.space1),
        child: Row(
          children: [
            Expanded(
              child: Tooltip(
                // For a line that is cut.
                message: parts.map((part) => part.text).join(' · '),
                excludeFromSemantics: true,
                child: Text.rich(
                  key: planStatusKey,
                  TextSpan(
                    children: [
                      for (final (i, part) in parts.indexed) ...[
                        if (i > 0) const TextSpan(text: ' · '),
                        TextSpan(
                          text: part.text,
                          style: part.isProblem ? TextStyle(color: look.error) : null,
                        ),
                      ],
                    ],
                  ),
                  style: look.small.copyWith(color: look.muted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
            if (_canEdit) _editButton(context, isNarrow: width < 280),
            if (!widget.box.offscreen)
              Visibility(
                visible: _inFocusView,
                maintainState: true,
                child: IconButton(
                  key: planFitButtonKey,
                  tooltip: 'Show the whole plan',
                  iconSize: metrics.icon,
                  constraints: BoxConstraints.tightFor(width: metrics.controlSize, height: metrics.controlSize),
                  padding: EdgeInsets.zero,
                  icon: const Icon(Icons.fit_screen_rounded),
                  onPressed: _view.fit,
                ),
              ),
          ],
        ),
      ),
    );
  }

  // The keyboard gets to Focus view by the canvas's own command.
  Widget _editButton(BuildContext context, {required bool isNarrow}) {
    final metrics = NotedMetrics.of(context);
    const label = 'Edit plan';
    final icon = Icon(Icons.edit_rounded, size: metrics.icon);
    return isNarrow
        ? IconButton(key: planEditButtonKey, tooltip: label, icon: icon, onPressed: _edit)
        : TextButton.icon(
            key: planEditButtonKey,
            onPressed: _edit,
            style: TextButton.styleFrom(
              minimumSize: Size(0, metrics.controlSize),
              padding: EdgeInsets.symmetric(horizontal: metrics.space2),
              textStyle: NotedTypography.of(context).small.copyWith(fontWeight: FontWeight.w600),
            ),
            icon: icon,
            label: const Text(label),
          );
  }
}

/// In the middle of a plan that shows nothing.
class _Nothing extends StatelessWidget {
  const _Nothing(this.look, {required this.isEmpty});

  final PlanLook look;
  final bool isEmpty;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(8),
      child: Text(
        isEmpty ? 'Nothing is drawn yet' : 'Nothing in this plan can be shown',
        textAlign: TextAlign.center,
        overflow: TextOverflow.ellipsis,
        maxLines: 2,
        style: look.small.copyWith(color: look.muted, backgroundColor: look.background),
      ),
    ),
  );
}
