// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../plan_model.dart';
import 'active_plan.dart';
import 'plan_controls.dart';
import 'plan_details.dart';
import 'plan_frame.dart';
import 'plan_image_loader.dart';
import 'plan_keys.dart';
import 'plan_look.dart';
import 'plan_machine.dart';
import 'plan_module.dart';
import 'plan_navigation.dart';
import 'plan_overlay.dart';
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

/// The key of the button under the drawing that opens and closes the details.
const Key planDetailsButtonKey = ValueKey('plan-details-button');

/// The least width of a plan with the details beside the drawing.
const double planDetailsBreakpoint = 900;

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
  // What shows while the plan isn't edited.
  late PlanScene _still = PlanScene(widget.box.data);
  PlanScene get _scene => _plan?.scene ?? _still;

  final PlanTexts _texts = PlanTexts(), _overlayTexts = PlanTexts();
  PlanFrame? _frame;
  final PlanImageLoader _image = PlanImageLoader();

  CanvasController? _canvas;

  // A name can be lost after the view is gone.
  ScaffoldMessengerState? _messenger;
  bool _inFocusView = false;

  /// There while the plan is edited.
  ActivePlan? _plan;

  // The field that has got the keyboard, and the one that is about to: until
  // then the keys come here.
  PlanTextEntry? _entry, _coming;
  late final PlanKeyQueue _early = PlanKeyQueue(_pressInTurn);
  bool _isPressing = false;

  late final PlanViewController _view = PlanViewController(
    onMoved: (place) => widget.module.keepPlace(widget.box.boxId, place),
  )..addListener(_moved);
  late final PlanNavigation _navigation = PlanNavigation(
    _view,
    // Without a tool there is nothing else for a drag to do.
    dragPans: (event) => _plan?.input.pans(event) ?? !widget.editing,
  );

  final FocusNode _root = FocusNode(debugLabel: 'Plan', canRequestFocus: false, skipTraversal: true);
  late final FocusNode _surface = FocusNode(debugLabel: 'Plan drawing')..addListener(_onFocus);
  final FocusNode _field = FocusNode(debugLabel: 'Plan text');
  late final AppLifecycleListener _lifecycle;
  bool _spaceHeld = false;

  // The canvas around a plan in Focus view: its Delete removes the box.
  FocusNode? _canvasFocus;
  bool _canvasSkipped = false;

  /// What was drawn last.
  @visibleForTesting
  PlanFrame? get frame => _frame;
  @visibleForTesting
  PlanViewController get view => _view;
  @visibleForTesting
  FocusNode get surfaceFocus => _surface;
  @visibleForTesting
  ActivePlan? get plan => _plan;
  @visibleForTesting
  PlanImageLoader get image => _image;

  @override
  void initState() {
    super.initState();
    _image.addListener(() => setState(() {}));
    _lifecycle = AppLifecycleListener(
      onInactive: () {
        _letGoOfSpace();
        _plan?.input.suspend();
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.maybeOf(context);
    // None in a preview.
    final canvas = context.findAncestorStateOfType<PageCanvasState>()?.controller;
    if (!identical(canvas, _canvas)) {
      _endPlan();
      _canvas?.removeListener(_canvasChanged);
      _canvas = canvas?..addListener(_canvasChanged);
    }
    _syncFocusView();
    _syncImage();
  }

  @override
  void didUpdateWidget(PlanBoxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.module, widget.module)) _endPlan(oldWidget.module);
    _syncFocusView();
    _plan?.load(widget.box.data);
    // An edit of another box hands over the same plan, read again.
    if (_plan == null && widget.box.data != _still.data) _still = PlanScene(widget.box.data);
    _syncImage();
  }

  void _syncImage() => _image.show(_scene.image, widget.box.attachments);

  @override
  void dispose() {
    _canvas?.removeListener(_canvasChanged);
    _letGoOfCanvas();
    _endPlan();
    _lifecycle.dispose();
    _view.dispose();
    _image.dispose();
    _texts.dispose();
    _overlayTexts.dispose();
    _field.dispose();
    _surface.dispose();
    _root.dispose();
    super.dispose();
  }

  // A read-only page and a sealed box have Focus view too: the module's view is
  // in it then.
  void _syncFocusView() {
    _syncPlan();
    final now = widget.editing || (_canvas != null && _canvas!.focusViewId == widget.box.boxId);
    if (now == _inFocusView) return;
    _inFocusView = now;
    _navigation.reset();
    _spaceHeld = false;
    if (now) {
      _view.restart(widget.module.placeOf(widget.box.boxId));
      _afterFrame(() {
        if (!_inFocusView) return;
        _holdCanvas();
        _surface.requestFocus();
      });
    } else {
      _letGoOfCanvas();
      if (!_root.hasFocus) return;
      // Back to the canvas, whose keys act on the box again.
      final canvas = _focusAround;
      _afterFrame(() {
        if (!_inFocusView) canvas?.requestFocus();
      });
    }
  }

  FocusNode? get _focusAround =>
      _root.ancestors.where((node) => node.canRequestFocus && node is! FocusScopeNode).firstOrNull;

  // While the plan is in Focus view the canvas has no keyboard of its own: Tab
  // goes past it, a focus that lands on it comes here, and Delete does nothing
  // in what the app puts beside the plan.
  void _holdCanvas() {
    if (_canvasFocus != null) return;
    final canvas = _canvasFocus = _focusAround;
    if (canvas == null) return;
    _canvasSkipped = canvas.skipTraversal;
    canvas.skipTraversal = true;
    FocusManager.instance
      ..addListener(_focusMoved)
      ..addEarlyKeyEventHandler(_keyFirst);
  }

  void _letGoOfCanvas() {
    final canvas = _canvasFocus;
    if (canvas == null) return;
    _canvasFocus = null;
    canvas.skipTraversal = _canvasSkipped;
    FocusManager.instance
      ..removeListener(_focusMoved)
      ..removeEarlyKeyEventHandler(_keyFirst);
  }

  bool get _isShown => _inFocusView && _canvas?.focusViewId == widget.box.boxId;

  // On the canvas, or on nothing of the page: what had the focus is gone, or a
  // press was beside every control.
  void _focusMoved() {
    final now = FocusManager.instance.primaryFocus;
    if (now == null || !_isShown) return;
    for (final node in _root.ancestors) {
      if (identical(node, now)) return (_overlayText != null ? _field : _surface).requestFocus();
      if (node is FocusScopeNode) return;
    }
  }

  // Before what has the keyboard gets the key, whatever that is.
  KeyEventResult _keyFirst(KeyEvent event) {
    if (_isShown && _isFieldComing && event is! KeyUpEvent) return _earlyKey(PlanFieldKey(event));
    return _keyBeside(event);
  }

  // Whether a field is open that hasn't got the keyboard yet, or a key pressed
  // before then isn't done.
  bool get _isFieldComing =>
      _early.isWaiting || (_coming != null && identical(_coming, _overlayText)) || (_plan?.asksScale ?? false);

  // Such a key does in the field what it does there.
  KeyEventResult _earlyKey(PlanFieldKey key) {
    if (!key.isForField) return KeyEventResult.ignored;
    _early.add(key);
    return KeyEventResult.handled;
  }

  Future<void>? _pressInTurn(PlanFieldKey key) {
    _isPressing = true;
    try {
      return _press(key);
    } finally {
      _isPressing = false;
    }
  }

  Future<void>? _press(PlanFieldKey key) {
    final plan = _plan!, text = _overlayText;
    if (plan.asksScale && text == null) {
      plan.keepScaleKey(key);
    } else if (text == null) {
      // One before it ended the field.
      key.press(plan);
    } else if (key.isEnter || key.key == LogicalKeyboardKey.tab || key.key == LogicalKeyboardKey.escape) {
      if (key.isRepeat) return null;
      key.key == LogicalKeyboardKey.escape ? plan.escape() : plan.commitText();
      if (_overlayText == null) _surface.requestFocus();
    } else {
      return key.edit(text.controller, start: text.start, isOpen: () => identical(text, _overlayText));
    }
    return null;
  }

  KeyEventResult _keyBeside(KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.delete && key != LogicalKeyboardKey.backspace) return KeyEventResult.ignored;
    final canvas = _canvasFocus;
    if (canvas == null || !_isShown || !canvas.hasFocus || _root.hasFocus) return KeyEventResult.ignored;
    return _isText(FocusManager.instance.primaryFocus?.context) ? KeyEventResult.ignored : KeyEventResult.handled;
  }

  void _syncPlan() {
    final canvas = _canvas;
    if (!widget.editing || canvas == null) return _endPlan();
    if (_plan != null) return;
    final module = widget.module;
    final plan = _plan = ActivePlan(
      boxId: widget.box.boxId,
      codec: module.codec,
      data: widget.box.data,
      view: _view,
      navigation: _navigation,
      canvas: canvas,
      details: module.details,
      pencilOnly: module.pencilOnly,
      onAnnounce: _announce,
      onTextLost: _textLost,
      choosePage: module.pickPage == null ? null : _choosePage,
      files: () => mounted ? widget.box.attachments : null,
      picture: _image,
    )..addListener(_planChanged);
    _afterFrame(() {
      if (!identical(plan, _plan)) return;
      if (plan.notice case final notice?) _announce(notice.text);
      module.active.enter(plan);
    });
  }

  void _textLost(String why, String typed) {
    void show() => showTypedTextNotice(_messenger, message: why, text: typed);
    // An outside change arrives while the tree is built.
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => show());
    } else {
      show();
    }
  }

  void _endPlan([PlanModule? module]) {
    final plan = _plan, active = (module ?? widget.module).active;
    if (plan == null) return;
    _early.clear();
    _plan = null;
    _still = plan.scene;
    plan.removeListener(_planChanged);
    // Others listen to it, and a name may still be open: nothing can change
    // while the tree is built.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      plan.leave();
      active.leave(plan);
      plan.dispose();
    });
  }

  // What Focus view's end or a page that turns read-only does is done at once,
  // not at the next build.
  void _canvasChanged() {
    final canvas = _canvas, plan = _plan;
    if (canvas == null || plan == null) return;
    if (canvas.focusViewId != widget.box.boxId || canvas.readOnly) plan.leave();
  }

  // The field over the drawing; the panel has its own.
  PlanTextEntry? get _overlayText => switch (_plan?.text) {
    final text? when !text.isInPanel => text,
    _ => null,
  };

  void _planChanged() {
    setState(_syncImage);
    final text = _overlayText;
    // The keys that wait are the field's: they end with it, unless one of them
    // ended it.
    if (!identical(text, _entry) && !_isPressing) _early.clear();
    if (text != null && !identical(text, _entry)) {
      _coming = text;
      _afterFrame(() {
        if (identical(text, _overlayText)) _field.requestFocus();
        // It has the keyboard then.
        scheduleMicrotask(() {
          if (identical(text, _coming)) _coming = null;
        });
      });
    }
    _entry = text;
    if (_plan?.asksScale ?? false) {
      // A field that isn't there with the next frame isn't coming.
      _afterFrame(() => _plan?.takeScaleRequest());
    }
    // Its field goes with the next frame.
    if (text == null && _field.hasFocus) {
      _afterFrame(() {
        if (_inFocusView && _overlayText == null) _surface.requestFocus();
      });
    }
  }

  Future<LinkablePage?> _choosePage() async {
    final pick = widget.module.pickPage, host = notedLinkHost;
    return pick == null || host == null || !mounted ? null : pick(context, host);
  }

  void _announce(String words) {
    if (!mounted || !SemanticsBinding.instance.semanticsEnabled || !MediaQuery.supportsAnnounceOf(context)) return;
    SemanticsService.sendAnnouncement(View.of(context), words, TextDirection.ltr);
  }

  void _afterFrame(VoidCallback run) {
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) run();
      })
      ..scheduleFrame();
  }

  void _moved() {
    setState(() {});
    _plan?.input.refresh();
  }

  void _edit() => _canvas?.enterFocusView(widget.box.boxId);

  bool get _canEdit => !_inFocusView && !widget.box.readOnly && _canvas != null && !_canvas!.readOnly;

  // Pointers and keys --------------------------------------------------------

  // After the press was told to all: a text field that hears it lets the focus
  // go, this request with it.
  void _focusDrawing() => scheduleMicrotask(() {
    // An open field keeps the keyboard until the press is over.
    if (mounted && _inFocusView && _plan?.text == null) _surface.requestFocus();
  });

  void _onDown(PointerDownEvent event) {
    _focusDrawing();
    final plan = _plan;
    plan == null ? _navigation.down(event) : plan.input.down(event);
  }

  void _onMove(PointerMoveEvent event) {
    final plan = _plan;
    plan == null ? _navigation.move(event) : plan.input.move(event);
  }

  void _onUp(PointerUpEvent event) {
    final plan = _plan;
    final wasOpen = plan?.text?.isInPanel ?? false;
    plan == null ? _navigation.up(event) : plan.input.up(event);
    if (wasOpen) _focusDrawing();
  }

  void _onCancel(PointerCancelEvent event) {
    final plan = _plan;
    plan == null ? _navigation.up(event) : plan.input.cancel(event);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (_isFieldComing && event is! KeyUpEvent) return KeyEventResult.ignored;
    final plan = _plan;
    if (event.logicalKey != LogicalKeyboardKey.space || (plan != null && plan.input.isTyping && !_spaceHeld)) {
      if (plan == null) return KeyEventResult.ignored;
      final hadSelection = !plan.selection.isEmpty, result = planKey(plan, event);
      final isBack = event.logicalKey == LogicalKeyboardKey.tab && HardwareKeyboard.instance.isShiftPressed;
      if (result != KeyEventResult.ignored || !isBack || !hadSelection || !plan.selection.isEmpty) return result;
      // Back past the first item: the panel's fields of it go with the next
      // frame, and the last of them would get the keyboard.
      _afterFrame(() {
        if (_surface.hasPrimaryFocus && plan.selection.isEmpty) _surface.previousFocus();
      });
      return KeyEventResult.handled;
    }
    final held = event is! KeyUpEvent;
    if (held != _spaceHeld) setState(() => _spaceHeld = held);
    return KeyEventResult.handled;
  }

  // A key that no control beside the drawing took.
  KeyEventResult _onKeyBeside(FocusNode node, KeyEvent event) {
    final plan = _plan, at = FocusManager.instance.primaryFocus?.context;
    if (plan == null || _surface.hasPrimaryFocus || _isFieldComing || _isText(at)) return KeyEventResult.ignored;
    return planKeyBeside(
      plan,
      event,
      isInPanel: at?.findAncestorWidgetOfExactType<PlanDetailsPanel>() != null,
      toDrawing: _surface.requestFocus,
    );
  }

  static bool _isText(BuildContext? at) =>
      at?.widget is EditableText || at?.findAncestorWidgetOfExactType<EditableText>() != null;

  // The key's release goes to what has the focus then.
  void _onFocus() {
    if (_surface.hasPrimaryFocus) return;
    _letGoOfSpace();
    _plan?.input.loseKeys();
  }

  void _letGoOfSpace() {
    if (_spaceHeld) setState(() => _spaceHeld = false);
  }

  // Build --------------------------------------------------------------------

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _root,
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _onKeyBeside,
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

  PlanDetailsPanel? _panel;

  // The same widget while nothing about it changes: it follows the plan itself,
  // so a pan doesn't make it again.
  PlanDetailsPanel _panelOf(ActivePlan plan, {required bool isBelow}) {
    final last = _panel;
    if (last != null && identical(last.plan, plan) && last.isBelow == isBelow) return last;
    return _panel = PlanDetailsPanel(plan: plan, isBelow: isBelow, onLeave: _surface.requestFocus);
  }

  Widget _content(BuildContext context, Size size) {
    final plan = _plan, isWide = size.width >= planDetailsBreakpoint;
    plan?.isWide = isWide;
    if (plan == null || !plan.showsDetails) return Stack(children: [_place('plan', Offset.zero & size, _main(context, size))]);
    // The panel takes its room from the drawing, so it covers nothing of it: no
    // notice, no field and no selected item.
    final metrics = NotedMetrics.of(context);
    final Size main;
    if (isWide) {
      main = Size(size.width - metrics.detailsWidth, size.height);
    } else {
      final line = _lineHeight(context);
      // With the keyboard up a field still fits, and so does a notice.
      final most = math.max(size.height - line - 96, math.min(2 * line + metrics.space6, size.height * 0.6));
      main = Size(size.width, size.height - math.min(math.min(360, size.height / 2), most).floorToDouble());
    }
    final all = Offset.zero & size;
    return Stack(
      children: [
        _place('plan', Offset.zero & main, _main(context, main)),
        _place(
          'details',
          isWide ? Rect.fromLTRB(main.width, 0, all.right, all.bottom) : Rect.fromLTRB(0, main.height, all.right, all.bottom),
          _panelOf(plan, isBelow: !isWide),
        ),
      ],
    );
  }

  // Keyed, so nothing under way ends when the panel comes, goes or moves.
  static Widget _place(String name, Rect rect, Widget child) =>
      Positioned.fromRect(key: ValueKey('plan-area-$name'), rect: rect, child: child);

  static double _lineHeight(BuildContext context) {
    final metrics = NotedMetrics.of(context), small = NotedTypography.of(context).small;
    return math.max(
      metrics.controlSize,
      MediaQuery.textScalerOf(context).scale(small.fontSize!) * small.height! + 2 * metrics.space1,
    );
  }

  Widget _main(BuildContext context, Size size) {
    final look = PlanLook.of(context, onCanvas: _inFocusView);
    final lineHeight = _lineHeight(context);
    // A box too small for both shows the plan.
    final hasStatus = size.height >= (_plan == null ? 3 : 2) * lineHeight && size.width >= 120;
    final statusHeight = hasStatus ? _statusHeight(context, look, size, lineHeight) : 0.0;
    final drawing = Size(size.width, size.height - statusHeight);
    final frame = _frameOf(drawing, look);
    // One semantics node a box: the status line names it and owns its tooltip.
    return Semantics(
      container: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(child: _drawing(frame, hasStatus: hasStatus)),
          if (hasStatus) SizedBox(height: statusHeight, child: _status(context, frame, size.width)),
        ],
      ),
    );
  }

  // What the plan needs next is said in full, on more lines if it must.
  double _statusHeight(BuildContext context, PlanLook look, Size size, double lineHeight) {
    final kept = planStatus(
      _scene.data,
      showsAreas: false,
      hiddenLabels: 0,
      tool: _plan?.toolInUse,
      isEdited: _plan != null,
    );
    if (!kept.any((part) => part.kind == PlanStatusKind.step)) return lineHeight;
    final metrics = NotedMetrics.of(context), hasProblem = kept.any((part) => part.kind.isProblem);
    // Beside its two buttons.
    final width = size.width - metrics.space3 - metrics.space1 - 2 * metrics.controlSize;
    final painter = TextPainter(
      text: _statusSpan(look, partsThatFit(kept, (_) => false)),
      textDirection: TextDirection.ltr,
      textScaler: look.scaler,
    )..layout(maxWidth: math.max(0, width - (hasProblem ? _signWidth(look) : 0)));
    final height = painter.height + 2 * metrics.space1;
    painter.dispose();
    return height > size.height / 2 ? lineHeight : math.max(lineHeight, height);
  }

  PlanFrame _frameOf(Size size, PlanLook look) {
    final PlanViewport viewport;
    if (_inFocusView) {
      // The panel or the keyboard came: what is worked on stays in view.
      final plan = _plan, before = _view.isLaidOut ? _view.viewport.size : size;
      final shrinks = size.width < before.width || size.height < before.height;
      if (shrinks && plan != null && plan.isSelectionInView) {
        _afterFrame(() {
          if (identical(plan, _plan)) plan.showSelection();
        });
      }
      _view.layout(size, _scene.content);
      viewport = _view.viewport;
    } else {
      viewport = PlanViewport.fitted(size, _scene.content);
    }
    if (_plan case final plan?) {
      plan
        ..look = look
        ..isTouch = NotedMetrics.of(context).touch;
      return _frame = plan.frame;
    }
    final last = _frame;
    if (last != null && identical(last.scene, _scene) && last.viewport == viewport && last.look == look) return last;
    return _frame = PlanFrame(scene: _scene, viewport: viewport, marks: const PlanMarks(), look: look, texts: _texts);
  }

  // The field and the notice are beside the drawing's one node for assistive
  // technology, not in it.
  Widget _drawing(PlanFrame frame, {required bool hasStatus}) {
    final plan = _plan, text = _overlayText, notice = plan?.notice;
    return Stack(
      fit: StackFit.expand,
      children: [
        _surfaceOf(frame, hasStatus: hasStatus),
        if (text != null) PlanTextField(key: ObjectKey(text), plan: plan!, entry: text, frame: frame, focus: _field),
        if (notice != null) PlanNoticeCard(plan: plan!, notice: notice),
      ],
    );
  }

  String? _nothing({required bool hasStatus}) {
    if (_scene.shapes.isNotEmpty || _scene.image != null) return null;
    if (!isPlanEmpty(_scene.data)) return whyNothingShows(_scene.data);
    if (_plan case final plan?) {
      if (plan.tool != PlanTool.select) return null;
      return 'Pick the Wall tool, then ${NotedMetrics.of(context).touch ? 'tap' : 'click'} where a wall starts.'
          '${plan.canAddImage ? ' Or add an image to trace.' : ''}';
    }
    return _canEdit && hasStatus ? 'Nothing is drawn yet. Select Edit plan to draw.' : 'Nothing is drawn yet';
  }

  MouseCursor get _cursor => _spaceHeld
      ? SystemMouseCursors.grab
      : switch (_plan?.tool) {
          null => widget.editing ? MouseCursor.defer : SystemMouseCursors.grab,
          PlanTool.select => MouseCursor.defer,
          PlanTool.pan => SystemMouseCursors.grab,
          PlanTool.zoom => SystemMouseCursors.zoomIn,
          PlanTool.moveImage => SystemMouseCursors.move,
          _ => SystemMouseCursors.precise,
        };

  Widget _surfaceOf(PlanFrame frame, {required bool hasStatus}) {
    Widget drawing = RepaintBoundary(
      child: CustomPaint(
        key: planSurfaceKey,
        size: Size.infinite,
        painter: PlanPainter(frame, showGrid: _inFocusView, picture: _image.picture, pictureState: _image.state),
      ),
    );
    final plan = _plan, nothing = _nothing(hasStatus: hasStatus);
    if (nothing != null || plan != null) {
      drawing = Stack(
        fit: StackFit.expand,
        children: [
          drawing,
          if (nothing != null) IgnorePointer(child: ExcludeSemantics(child: _Nothing(frame.look, nothing))),
          if (plan != null)
            RepaintBoundary(
              child: IgnorePointer(
                child: CustomPaint(size: Size.infinite, painter: PlanOverlayPainter(plan, frame, _overlayTexts)),
              ),
            ),
        ],
      );
    }
    if (_inFocusView) {
      drawing = Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onDown,
        onPointerMove: _onMove,
        onPointerUp: _onUp,
        onPointerCancel: _onCancel,
        onPointerHover: (event) => _plan?.input.hover(event),
        onPointerSignal: _navigation.signal,
        onPointerPanZoomStart: _navigation.trackpadStart,
        onPointerPanZoomUpdate: _navigation.trackpadUpdate,
        child: MouseRegion(
          cursor: _cursor,
          onExit: (_) => _plan?.input.leave(),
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
      label: [_scene.summary, ?_image.state.text].join('. '),
      child: Focus(focusNode: _surface, onKeyEvent: _onKey, child: drawing),
    );
  }

  Widget _status(BuildContext context, PlanFrame frame, double width) {
    final metrics = NotedMetrics.of(context), look = frame.look;
    final parts = planStatus(
      _scene.data,
      showsAreas: frame.shapes.any((shape) => shape is RoomShape && shape.face?.area != null),
      hiddenLabels: frame.hiddenLabels,
      tool: _plan?.toolInUse,
      isEdited: _plan != null,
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
              child: NotedTooltip(
                // The status line names the node around it (the whole box): a node of
                // its own would leave that one without a label.
                ownNode: false,
                // For parts that have no room.
                message: parts.map((part) => part.text).join(' · '),
                excludeFromSemantics: true,
                child: LayoutBuilder(builder: (context, constraints) => _statusLine(look, parts, constraints.maxWidth)),
              ),
            ),
            if (_canEdit) _editButton(context, isNarrow: width < 280),
            if (_plan case final plan?)
              Semantics(
                toggled: plan.showsDetails,
                child: IconButton(
                  key: planDetailsButtonKey,
                  tooltip: 'Details',
                  iconSize: metrics.icon,
                  constraints: BoxConstraints.tightFor(width: metrics.controlSize, height: metrics.controlSize),
                  padding: EdgeInsets.zero,
                  color: plan.showsDetails ? Theme.of(context).colorScheme.primary : null,
                  icon: const Icon(Icons.tune_rounded),
                  onPressed: () => plan.showsDetails = !plan.showsDetails,
                ),
              ),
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

  static TextSpan _statusSpan(PlanLook look, List<PlanStatus> shown) => TextSpan(
    style: look.small.copyWith(color: look.muted),
    children: [
      for (final (i, part) in shown.indexed) ...[
        if (i > 0) const TextSpan(text: ' · '),
        TextSpan(
          text: part.text,
          style: part.kind.isProblem ? TextStyle(color: look.error) : null,
        ),
      ],
    ],
  );

  static double _signWidth(PlanLook look) => look.scaler.scale(look.small.fontSize!) + 4;

  Widget _statusLine(PlanLook look, List<PlanStatus> parts, double width) {
    final sign = _signWidth(look), wraps = parts.any((part) => part.kind == PlanStatusKind.step);
    bool dropsProblem(List<PlanStatus> shown) => parts.any((part) => part.kind.isProblem && !shown.contains(part));
    final shown = partsThatFit(parts, (shown) {
      final painter = TextPainter(text: _statusSpan(look, shown), textDirection: TextDirection.ltr, textScaler: look.scaler)
        ..layout();
      final needed = painter.width + (dropsProblem(shown) ? sign : 0);
      painter.dispose();
      return needed <= width;
    });
    return Row(
      children: [
        // A problem without room for its words.
        if (dropsProblem(shown)) ...[
          Icon(Icons.warning_rounded, size: sign - 4, color: look.error),
          const SizedBox(width: 4),
        ],
        Expanded(
          child: Text.rich(
            key: planStatusKey,
            _statusSpan(look, shown),
            semanticsLabel: parts.map((part) => part.text).join(' · '),
            maxLines: wraps ? null : 1,
            softWrap: wraps,
          ),
        ),
      ],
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
  const _Nothing(this.look, this.text);

  final PlanLook look;
  final String text;

  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(8),
      child: Text(
        text,
        textAlign: TextAlign.center,
        overflow: TextOverflow.ellipsis,
        maxLines: 6,
        style: look.small.copyWith(color: look.muted, backgroundColor: look.background),
      ),
    ),
  );
}
