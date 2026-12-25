// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../model/report_source.dart';
import '../model/visual_data.dart';
import '../source/page_report.dart';
import '../source/snapshot_keeper.dart';
import '../source/visual_reader.dart';
import '../source/visual_state.dart';
import 'source_picker.dart';
import 'visual_body.dart';
import 'visual_edits.dart';
import 'visual_module.dart';
import 'visual_setup.dart';

/// The key of the button under the chart that opens and closes the setup.
const Key visualSetupButtonKey = ValueKey('visual-setup-button');

/// The least width of a Visual with the setup beside the chart.
const double visualSetupBreakpoint = 720;

/// A Visual box: the chart on the page, and in Focus view with its setup beside
/// it while it is [editing].
class VisualBoxView extends StatefulWidget {
  const VisualBoxView({super.key, required this.module, required this.box, this.editing = false});

  final VisualModule module;
  final BoxContext<VisualData> box;
  final bool editing;

  @override
  State<VisualBoxView> createState() => _VisualBoxViewState();
}

class _VisualBoxViewState extends State<VisualBoxView> {
  CanvasController? _canvas;
  late VisualReader _reader;

  /// There on a page.
  VisualEdits? _edits;
  bool _hasReader = false;

  bool _inFocusView = false;
  bool _isReplacing = false;
  bool _isSettling = false;

  late final FocusNode _root = FocusNode(debugLabel: 'Visual', skipTraversal: true);
  final FocusNode _firstOffer = FocusNode(debugLabel: 'Visual first offer');

  // The canvas around a Visual in Focus view.
  FocusNode? _canvasFocus;
  bool _canvasSkipped = false;

  VisualData get _data => widget.box.data;

  @override
  void initState() {
    super.initState();
    widget.module.setupIsOpen.addListener(_changed);
    if (widget.box.autofocus) {
      _afterFrame(() {
        if (_offersOnPage && _firstOffer.context != null) _firstOffer.requestFocus();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // None in a preview.
    final canvas = context.findAncestorStateOfType<PageCanvasState>()?.controller;
    if (!_hasReader || !identical(canvas, _canvas)) {
      _leaveReader();
      _canvas = canvas;
      _hasReader = true;
      final report = canvas == null ? PageReport.withoutPage() : PageReport.of(canvas.boxes);
      _reader = VisualReader(report)..addListener(_changed);
      if (canvas != null) {
        _edits = VisualEdits(
          canvas: canvas,
          boxId: widget.box.boxId,
          reader: _reader,
          files: () => mounted ? widget.box.attachments : null,
        );
      }
    }
    _show();
    _syncFocusView();
  }

  @override
  void didUpdateWidget(VisualBoxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.module, widget.module)) {
      oldWidget.module.setupIsOpen.removeListener(_changed);
      widget.module.setupIsOpen.addListener(_changed);
    }
    if (oldWidget.box.data.source != _data.source) _isReplacing = false;
    if (!_inFocusView && _root.hasFocus && !_offersOnPage) {
      // The offers go: the canvas has the keyboard again, for the box as a whole.
      final canvas = _focusAround;
      _afterFrame(() => canvas?.requestFocus());
    }
    _show();
    _syncFocusView();
  }

  @override
  void dispose() {
    widget.module.setupIsOpen.removeListener(_changed);
    _letGoOfCanvas();
    _leaveReader();
    _firstOffer.dispose();
    _root.dispose();
    super.dispose();
  }

  void _leaveReader() {
    if (!_hasReader) return;
    _reader
      ..removeListener(_changed)
      ..dispose();
    _edits?.dispose();
    _edits = null;
  }

  void _show() {
    _reader.show(_data, attachments: widget.box.attachments);
    _settleSoon();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    _settleSoon();
  }

  // After the build: a snapshot is a commit.
  void _settleSoon() {
    if (_isSettling || _canvas == null) return;
    _isSettling = true;
    scheduleMicrotask(() {
      _isSettling = false;
      if (!mounted) return;
      _settle();
      if (_showsSetup) unawaited(_edits?.look(_data));
    });
  }

  void _settle() {
    final canvas = _canvas, box = widget.box;
    if (canvas == null || canvas.isDisposed) return;
    final node = canvas.page.node(box.boxId);
    // The page can have other data already, which is on its way here.
    if (node is! BoxRecord || canvas.boxes[box.boxId]?.data != box.data) return;
    SnapshotKeeper(_reader.report, box.boxId).settleVisual(
      box.data,
      _reader.settled,
      stored: node.snapshotText,
      isReadOnly: canvas.readOnly,
      isSealed: node.isSealed,
      commit: box.commit,
    );
  }

  // Focus view ----------------------------------------------------------------

  bool get _canEdit => _canvas != null && !_canvas!.readOnly && !widget.box.readOnly && !_data.isNewer;

  /// Whether it offers its sources on the page, where they take the keyboard.
  bool get _offersOnPage => !_inFocusView && _canEdit && _data.source == null;

  bool get _showsSetup => widget.editing && _canEdit && _data.source != null && widget.module.setupIsOpen.value;

  // A read-only page and a sealed box have Focus view too, without the setup.
  void _syncFocusView() {
    final now = widget.editing || (_canvas != null && _canvas!.focusViewId == widget.box.boxId);
    if (now == _inFocusView) return;
    _inFocusView = now;
    if (now) {
      _afterFrame(() {
        if (!_inFocusView) return;
        _holdCanvas();
        _root.requestFocus();
      });
    } else {
      _isReplacing = false;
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

  // While the chart is in Focus view the canvas has no keyboard of its own: Tab
  // goes past it, and a focus that lands on it comes here.
  void _holdCanvas() {
    if (_canvasFocus != null) return;
    final canvas = _canvasFocus = _focusAround;
    if (canvas == null) return;
    _canvasSkipped = canvas.skipTraversal;
    canvas.skipTraversal = true;
    FocusManager.instance.addListener(_focusMoved);
  }

  void _letGoOfCanvas() {
    final canvas = _canvasFocus;
    if (canvas == null) return;
    _canvasFocus = null;
    canvas.skipTraversal = _canvasSkipped;
    FocusManager.instance.removeListener(_focusMoved);
  }

  // What had the focus is gone, or a press was beside every control.
  void _focusMoved() {
    final now = FocusManager.instance.primaryFocus;
    if (now == null || !_inFocusView || _canvas?.focusViewId != widget.box.boxId) return;
    if (identical(now, _canvasFocus) || identical(now, _root.enclosingScope)) _root.requestFocus();
  }

  void _afterFrame(VoidCallback run) {
    SchedulerBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) run();
      })
      ..scheduleFrame();
  }

  // The canvas runs no command by its shortcut while a box is edited.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final canvas = _canvas, key = event.logicalKey;
    if (canvas == null || event is KeyUpEvent) return KeyEventResult.ignored;
    final at = FocusManager.instance.primaryFocus?.context;
    if (at?.widget is EditableText || at?.findAncestorWidgetOfExactType<EditableText>() != null) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.escape && _isReplacing) {
      setState(() => _isReplacing = false);
      return KeyEventResult.handled;
    }
    final keys = HardwareKeyboard.instance;
    final isApple = defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS;
    if (!(isApple ? keys.isMetaPressed : keys.isControlPressed) || keys.isAltPressed || canvas.readOnly) {
      return KeyEventResult.ignored;
    }
    switch (key) {
      case LogicalKeyboardKey.keyZ:
        keys.isShiftPressed ? canvas.redo() : canvas.undo();
      case LogicalKeyboardKey.keyY:
        canvas.redo();
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // Build ---------------------------------------------------------------------

  void _setUp() => widget.module.showSetup(_canvas!, widget.box.boxId);

  void _setReplacing(bool value) {
    if (mounted) setState(() => _isReplacing = value);
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _root,
    canRequestFocus: _inFocusView,
    skipTraversal: true,
    // Read aloud, it is what the canvas has around the box.
    includeSemantics: false,
    // On the page the canvas's keys act on the box, so nothing in it takes the
    // focus but the offers of an empty one.
    descendantsAreFocusable: _inFocusView || _offersOnPage,
    onKeyEvent: _onKey,
    child: Semantics(
      container: true,
      explicitChildNodes: true,
      label: 'Chart',
      child: LayoutBuilder(
        builder: (context, constraints) {
          // A preview can leave a side open.
          final size = constraints.constrain(widget.box.bounds.size);
          return SizedBox.fromSize(size: size, child: _content(context, size));
        },
      ),
    ),
  );

  Widget _content(BuildContext context, Size size) {
    final all = Offset.zero & size;
    if (!_showsSetup) {
      return Stack(children: [_place('chart', all, _main(context))]);
    }
    final metrics = NotedMetrics.of(context), isWide = size.width >= visualSetupBreakpoint;
    final Size main;
    if (isWide) {
      main = Size(size.width - metrics.detailsWidth, size.height);
    } else {
      // With the keyboard up a field still fits.
      final most = math.max(size.height - 128, size.height * 0.6);
      main = Size(size.width, size.height - math.min(math.min(400, size.height * 0.55), most).floorToDouble());
    }
    return Stack(
      children: [
        _place('chart', Offset.zero & main, _main(context)),
        _place(
          'setup',
          isWide
              ? Rect.fromLTRB(main.width, 0, all.right, all.bottom)
              : Rect.fromLTRB(0, main.height, all.right, all.bottom),
          VisualSetupPanel(
            data: _data,
            edits: _edits!,
            sourceName: switch (_reader.state) {
              VisualReady(:final sourceName) => sourceName,
              _ => null,
            },
            isBelow: !isWide,
            onClose: () => widget.module.setupIsOpen.value = false,
          ),
        ),
      ],
    );
  }

  // Keyed, so nothing under way ends when the setup comes, goes or moves.
  static Widget _place(String name, Rect rect, Widget child) =>
      Positioned.fromRect(key: ValueKey('visual-area-$name'), rect: rect, child: child);

  Widget _main(BuildContext context) {
    final edits = _edits;
    final body = VisualBody(
      data: _data,
      state: _shown,
      help: _canEdit ? (replace: () => _setReplacing(true), setUp: _setUp) : null,
      button: _canEdit && _data.source != null ? _setupButton(context) : null,
      instead: _canEdit && edits != null && (_data.source == null || _isReplacing)
          ? BoxScrollScope(
              child: SingleChildScrollView(
                child: SourcePicker(
                  edits: edits,
                  first: _firstOffer,
                  onPicked: () => _setReplacing(false),
                  onCancel: _isReplacing ? () => _setReplacing(false) : null,
                ),
              ),
            )
          : null,
    );
    if (_inFocusView || !_canEdit || _data.source == null) return body;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onDoubleTap: _setUp,
      child: body,
    );
  }

  // A chart of a Sheet can't be worked out away from its page.
  VisualState? get _shown =>
      _canvas == null && _data.source is SheetRef ? const CannotDraw('The chart shows on its page.') : _reader.state;

  Widget _setupButton(BuildContext context) {
    final metrics = NotedMetrics.of(context), isOpen = _showsSetup;
    return Semantics(
      toggled: widget.editing ? isOpen : null,
      child: IconButton(
        key: visualSetupButtonKey,
        tooltip: 'Set up chart',
        iconSize: metrics.icon,
        constraints: BoxConstraints.tightFor(width: metrics.controlSize, height: metrics.controlSize),
        padding: EdgeInsets.zero,
        color: isOpen ? Theme.of(context).colorScheme.primary : null,
        icon: const Icon(Icons.tune_rounded),
        onPressed: _setUp,
      ),
    );
  }
}
