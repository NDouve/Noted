// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../model_model.dart';
import 'model_control.dart';
import 'model_drawing.dart';
import 'model_module.dart';
import 'model_navigation.dart';
import 'model_panel.dart';
import 'model_unit_dialog.dart';
import 'model_viewport.dart';

/// The least width of a box with the panel beside the drawing.
const double modelPanelBreakpoint = 720;

/// A Model box: the saved picture on the page; the model itself while the box is
/// selected, and in Focus view with its panel.
class ModelBoxView extends StatefulWidget {
  const ModelBoxView({super.key, required this.module, required this.box, this.editing = false});

  final ModelModule module;
  final BoxContext<ModelData> box;
  final bool editing;

  @override
  State<ModelBoxView> createState() => ModelBoxViewState();
}

class ModelBoxViewState extends State<ModelBoxView> {
  CanvasController? _canvas;
  ModelControl? _control;
  ModelNavigation? _navigation;
  bool _inFocusView = false;
  bool _isSelected = false;
  bool _onScreen = false;
  bool _wasActive = false;

  final FocusNode _root = FocusNode(debugLabel: 'Model', canRequestFocus: false, skipTraversal: true);
  late final FocusNode _surface = FocusNode(debugLabel: 'Model drawing')..addListener(_syncRing);
  bool _showsFocus = false;

  // The canvas around a box in Focus view: its Delete removes the box.
  FocusNode? _canvasFocus;
  bool _canvasSkipped = false;

  ModelControl get control => _control!;
  FocusNode get surfaceFocus => _surface;
  bool get isOnScreen => _onScreen;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addHighlightModeListener(_syncRing);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // None in a preview.
    final canvas = context.findAncestorStateOfType<PageCanvasState>()?.controller;
    if (_control == null || !identical(canvas, _canvas)) {
      _end();
      _canvas?.removeListener(_canvasChanged);
      _canvas = canvas?..addListener(_canvasChanged);
      _begin();
    }
    _sync();
  }

  @override
  void didUpdateWidget(ModelBoxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.module, widget.module)) {
      _end();
      _begin();
    }
    _sync();
  }

  String? _fileHash;

  // Where the user left the box's file in Focus view.
  ModelPlace? get _placeLeft => widget.module.placeOf(widget.box.boxId, _control!.data.fileHash);

  void _begin() {
    ModelControl? made;
    final control = made = _control = ModelControl(
      module: widget.module,
      boxId: widget.box.boxId,
      canvas: widget.box.offscreen ? null : _canvas,
      data: () => made?.edits?.current ?? widget.box.data,
      store: () => mounted ? widget.box.attachments : null,
      askUnit: (name) => mounted ? askModelUnit(context, name) : Future.value(),
    )..addListener(_changed);
    _navigation = ModelNavigation(control.viewport, measure: control.measure, onDoubleClick: _doubleClick);
  }

  void _end() {
    final control = _control;
    if (control == null) return;
    _control = null;
    widget.module.wantsFile.remove(control.boxId);
    control.removeListener(_changed);
    // After the frame: others listen to it.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      widget.module.active.leave(control);
      control.dispose();
    });
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_syncRing);
    _canvas?.removeListener(_canvasChanged);
    _letGoOfCanvas();
    _end();
    _surface.dispose();
    _root.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      _afterFrame(() => setState(() {}));
    } else {
      setState(() {});
    }
  }

  // What Focus view's end does is done at once, not at the next build.
  void _canvasChanged() {
    final canvas = _canvas, control = _control;
    if (canvas == null || control == null) return;
    if (_inFocusView && canvas.focusViewId != widget.box.boxId) control.edits?.flush();
    if ((canvas.selectedId == widget.box.boxId) != _isSelected) {
      _sync();
      _changed();
    }
  }

  void _sync() {
    final control = _control!;
    final inFocus = widget.editing || (_canvas != null && _canvas!.focusViewId == widget.box.boxId);
    _isSelected = _canvas?.selectedId == widget.box.boxId;
    control
      ..isInFocusView = inFocus
      ..isReadOnly = widget.box.readOnly || (_canvas?.readOnly ?? true);
    control.loader.share.isFocused = inFocus;
    // The box selected last is the last to lose its model.
    final isActive = inFocus || _isSelected;
    if (isActive && !_wasActive) control.loader.share.touch();
    _wasActive = isActive;
    // A view turned on the page lasts as long as the box is selected.
    if (!isActive) control.viewport.place = null;
    if (inFocus == _inFocusView) return;
    _inFocusView = inFocus;
    _navigation!.reset();
    // Focus view starts from the view as it was turned on the page.
    final turned = inFocus ? control.viewport.place : null;
    if (turned != null) widget.module.keepPlace(widget.box.boxId, control.loader.hash, turned);
    control.viewport.place = inFocus ? turned ?? _placeLeft : null;
    if (inFocus) {
      _afterFrame(() {
        if (!_inFocusView) return;
        widget.module.active.enter(this.control);
        _holdCanvas();
        _surface.requestFocus();
      });
    } else {
      _letGoOfCanvas();
      // After the frame: the commands listen to it.
      _afterFrame(control.measure.stop);
      _afterFrame(control.commitTitle);
      _afterFrame(control.commitLink);
      final hadFocus = _root.hasFocus, canvas = _focusAround;
      _afterFrame(() {
        widget.module.active.leave(this.control);
        if (hadFocus && !_inFocusView) canvas?.requestFocus();
      });
    }
  }

  FocusNode? get _focusAround =>
      _root.ancestors.where((node) => node.canRequestFocus && node is! FocusScopeNode).firstOrNull;

  // While the box is in Focus view the canvas has no keyboard of its own.
  void _holdCanvas() {
    if (_canvasFocus != null) return;
    final canvas = _canvasFocus = _focusAround;
    if (canvas == null) return;
    _canvasSkipped = canvas.skipTraversal;
    canvas.skipTraversal = true;
  }

  void _letGoOfCanvas() {
    _canvasFocus?.skipTraversal = _canvasSkipped;
    _canvasFocus = null;
  }

  void _syncRing([FocusHighlightMode? mode]) {
    final shows =
        _surface.hasPrimaryFocus && (mode ?? FocusManager.instance.highlightMode) == FocusHighlightMode.traditional;
    if (shows != _showsFocus && mounted) setState(() => _showsFocus = shows);
  }

  void _afterFrame(VoidCallback run) {
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) run();
      })
      ..scheduleFrame();
  }

  void _open() => _canvas?.enterFocusView(widget.box.boxId);

  bool get _canOpen => !_inFocusView && (_canvas?.canFocusView(widget.box.boxId) ?? false);

  void _doubleClick(Offset at) {
    if (_inFocusView) {
      unawaited(control.viewport.centerOn(at));
    } else {
      _open();
    }
  }

  void _visibility(bool onScreen) {
    if (mounted && onScreen != _onScreen) setState(() => _onScreen = onScreen);
  }

  @override
  Widget build(BuildContext context) {
    final control = _control!;
    if (!widget.box.offscreen) {
      final waiting = (control.edits?.isWaiting ?? false) || control.isExporting;
      // Nothing is read before the box is selected or opened.
      final wanted = waiting || (_onScreen && (_inFocusView || _isSelected) && _canvas != null);
      control.loader.update(control.data, widget.box.attachments, wanted: wanted);
      // A box that reads nothing says nothing of its new file itself.
      if (control.data.fileHash != _fileHash) {
        _fileHash = control.data.fileHash;
        // A view is of the file it was turned on.
        control.viewport.place = _inFocusView ? _placeLeft : null;
        widget.module.fileChanged();
      }
      if (widget.module.wantsFile.remove(widget.box.boxId)) {
        _afterFrame(() => unawaited(this.control.addFile()));
      }
    }
    return Focus(
      focusNode: _root,
      canRequestFocus: false,
      skipTraversal: true,
      // On the page the canvas's keys act on the box.
      descendantsAreFocusable: _inFocusView,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.constrain(widget.box.bounds.size);
          return SizedBox.fromSize(size: size, child: _content(context, size));
        },
      ),
    );
  }

  Widget _content(BuildContext context, Size size) {
    final showsPanel = _inFocusView && widget.module.panel.isOpen;
    final isWide = size.width >= modelPanelBreakpoint;
    final metrics = NotedMetrics.of(context);
    final main = !showsPanel
        ? size
        : isWide
        ? Size(size.width - metrics.detailsWidth, size.height)
        : Size(size.width, (size.height * 0.5).floorToDouble());
    final drawing = ModelDrawing(
      control: control,
      navigation: _navigation!,
      surfaceFocus: _surface,
      showsFocus: _showsFocus && _inFocusView,
      isLive: _inFocusView || _isSelected,
      onVisibility: widget.box.offscreen ? null : _visibility,
      onScreen: _onScreen,
      onOpen: _canOpen ? _open : null,
      onTogglePanel: _inFocusView ? _togglePanel : null,
      isPanelOpen: widget.module.panel.isOpen,
    );
    return Stack(
      children: [
        // Keyed, so nothing under way ends when the panel comes, goes or moves.
        Positioned.fromRect(key: const ValueKey('model-area'), rect: Offset.zero & main, child: drawing),
        if (showsPanel)
          Positioned.fromRect(
            key: const ValueKey('model-area-panel'),
            rect: isWide
                ? Rect.fromLTRB(main.width, 0, size.width, size.height)
                : Rect.fromLTRB(0, main.height, size.width, size.height),
            child: ModelPanel(
              control: control,
              isBelow: !isWide,
              onClose: _togglePanel,
              onLeave: _surface.requestFocus,
            ),
          ),
      ],
    );
  }

  void _togglePanel() => widget.module.panel.toggle();
}
