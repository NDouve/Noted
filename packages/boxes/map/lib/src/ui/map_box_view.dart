// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../map_model.dart';
import 'imagery_gate.dart';
import 'imagery_note.dart';
import 'imagery_status.dart';
import 'imagery_text.dart';
import 'imagery_tiles.dart' show ImageryView;
import 'map_active.dart';
import 'map_controls.dart';
import 'map_dialogs.dart';
import 'map_files_store.dart';
import 'map_imagery.dart';
import 'map_keys.dart';
import 'map_loader.dart';
import 'map_module.dart';
import 'map_navigation.dart';
import 'map_overlay.dart';
import 'map_painting.dart';
import 'map_panel.dart';
import 'map_picture.dart';
import 'map_pins.dart';
import 'map_viewport.dart';
import 'map_words.dart';
import 'on_screen.dart';

const Key mapSurfaceKey = ValueKey('map-surface');
const Key mapPinsKey = ValueKey('map-pins');
const Key mapStatusKey = ValueKey('map-status');
const Key mapEditButtonKey = ValueKey('map-edit');
const Key mapFitButtonKey = ValueKey('map-fit');
const Key mapPanelButtonKey = ValueKey('map-panel-button');
const Key mapMeasureCardKey = ValueKey('map-measure');
const Key mapCreditKey = ValueKey('map-credit');
const Key mapImageryNoteKey = ValueKey('map-imagery-note');
const Key mapAskKey = ValueKey('map-ask');

/// The least width of a map with the panel beside the drawing.
const double mapPanelBreakpoint = 720;

/// The widest a scale bar is.
const double _scaleBarWidth = 100;

/// Gives the open map the files dropped on it, unread: it asks how to import
/// them itself.
final class _MapTaker with FileTaker {
  _MapTaker(this.map);

  final ActiveMap map;

  @override
  bool get readsFiles => true;

  @override
  Future<void> takeOffered(List<OfferedFile> files) => map.import(files);

  // Not asked of a box that reads its files itself.
  @override
  bool takesFile(String name) => false;
  @override
  int get maxFileBytes => 0;
  @override
  void takeFiles(FileBatch batch) {}
}

/// A Map box: the page's view of the map, read-only, on the page; a map that
/// pans, zooms, selects and measures in Focus view, which changes the data when
/// it is [editing].
class MapBoxView extends StatefulWidget {
  const MapBoxView({super.key, required this.module, required this.box, this.editing = false});

  final MapModule module;
  final BoxContext<MapData> box;
  final bool editing;

  @override
  State<MapBoxView> createState() => MapBoxViewState();
}

class MapBoxViewState extends State<MapBoxView> {
  CanvasController? _canvas;
  bool _inFocusView = false;
  bool _onScreen = false;

  /// There while the map is in Focus view.
  ActiveMap? _map;

  // What shows outside Focus view.
  late MapData _still = widget.box.data;
  MapData get _data => _map?.data ?? _still;

  late final MapViewController _view = MapViewController(
    onMoved: (place) => widget.module.keepPlace(widget.box.boxId, place),
  );
  late final MapNavigation _navigation = MapNavigation(
    _view,
    onClick: (at, kind) => _map?.click(at, isTouch: kind == PointerDeviceKind.touch),
    grab: (at, kind) => _map?.grabPin(at, isTouch: kind == PointerDeviceKind.touch) ?? false,
    drag: (by) => _map?.dragPin(by),
    release: ({required drop}) => _map?.releasePin(drop: drop),
  );
  late final MapLayerLoader _loader = MapLayerLoader(budget: widget.module.budget, runner: widget.module.runner);
  final MapPicture _picture = MapPicture();
  final MapSelectionPicture _selection = MapSelectionPicture();
  final MapPinWords _pinWords = MapPinWords();
  final ImageryStatus _imagery = ImageryStatus();
  PageMapFiles? _files;

  final FocusNode _root = FocusNode(debugLabel: 'Map', canRequestFocus: false, skipTraversal: true);
  late final FocusNode _surface = FocusNode(debugLabel: 'Map drawing')..addListener(_focusChanged);
  bool _showsFocus = false;

  // The canvas around a map in Focus view: its Delete removes the box.
  FocusNode? _canvasFocus;
  bool _canvasSkipped = false;

  FileTaker? _taker;

  @visibleForTesting
  MapViewController get view => _view;
  @visibleForTesting
  MapLayerLoader get loader => _loader;
  @visibleForTesting
  MapPicture get picture => _picture;
  @visibleForTesting
  MapSelectionPicture get selection => _selection;
  @visibleForTesting
  MapPinWords get pinWords => _pinWords;
  @visibleForTesting
  ActiveMap? get map => _map;
  @visibleForTesting
  FocusNode get surfaceFocus => _surface;

  /// For an export: the data this shows, and what it holds of [layer].
  MapData get boxData => widget.box.data;
  MapPreparedLayer? readyLayer(MapLayer layer) => _loader.readyFor(layer);

  @override
  void initState() {
    super.initState();
    widget.module.live.add(this);
    widget.module.imagery?.addListener(_permissionChanged);
    FocusManager.instance.addHighlightModeListener(_syncRing);
  }

  void _permissionChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // None in a preview.
    final canvas = context.findAncestorStateOfType<PageCanvasState>()?.controller;
    if (!identical(canvas, _canvas)) {
      _endMap();
      _canvas?.removeListener(_canvasChanged);
      _canvas = canvas?..addListener(_canvasChanged);
    }
    _syncFocusView();
  }

  @override
  void didUpdateWidget(MapBoxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.module, widget.module)) {
      _endMap(oldWidget.module);
      oldWidget.module.live.remove(this);
      widget.module.live.add(this);
      oldWidget.module.imagery?.removeListener(_permissionChanged);
      widget.module.imagery?.addListener(_permissionChanged);
    }
    _syncFocusView();
    final map = _map;
    if (map != null) {
      map.load(widget.box.data);
    } else {
      _still = widget.box.data;
    }
  }

  @override
  void dispose() {
    widget.module.live.remove(this);
    widget.module.imagery?.removeListener(_permissionChanged);
    FocusManager.instance.removeHighlightModeListener(_syncRing);
    _canvas?.removeListener(_canvasChanged);
    _letGoOfCanvas();
    _endMap();
    _loader.dispose();
    _picture.dispose();
    _selection.dispose();
    _pinWords.dispose();
    _imagery.dispose();
    _view.dispose();
    _surface.dispose();
    _root.dispose();
    super.dispose();
  }

  // A read-only page and a sealed box have Focus view too: the module's view is
  // in it then.
  void _syncFocusView() {
    final now = widget.editing || (_canvas != null && _canvas!.focusViewId == widget.box.boxId);
    _syncMap(now);
    if (now == _inFocusView) return;
    _inFocusView = now;
    _navigation.reset();
    if (now) {
      _view.restart(widget.module.placeOf(widget.box.boxId));
      _afterFrame(() {
        if (!_inFocusView) return;
        _holdCanvas();
        _surface.requestFocus();
      });
    } else {
      // The page shows its own view again.
      _view.restart();
      _letGoOfCanvas();
      if (!_root.hasFocus) return;
      // Back to the canvas, whose keys act on the box again.
      final canvas = _focusAround;
      _afterFrame(() {
        if (!_inFocusView) canvas?.requestFocus();
      });
    }
  }

  void _syncMap(bool isInFocusView) {
    final canvas = _canvas;
    if (!isInFocusView || canvas == null) return _endMap();
    final isReadOnly = widget.box.readOnly || canvas.readOnly;
    if (_map case final map?) return _setReadOnly(map, isReadOnly);
    final module = widget.module;
    final map = _map = ActiveMap(
      boxId: widget.box.boxId,
      codec: module.codec,
      data: widget.box.data,
      view: _view,
      loader: _loader,
      canvas: canvas,
      panel: module.panel,
      context: () => mounted ? context : null,
      store: () => mounted ? widget.box.attachments : null,
      permission: module.imagery,
      unavailable: module.imageryProblem,
      runner: module.runner,
      importer: module.importer,
      pickPage: module.pickPage,
      onAnnounce: _announce,
      isReadOnly: isReadOnly,
    )..addListener(_mapChanged);
    // The canvas itself drops nothing on a box that can't be changed.
    _taker = _MapTaker(map);
    canvas.addFileTaker(widget.box.boxId, _taker!);
    _afterFrame(() {
      if (!identical(map, _map)) return;
      module.active.enter(map);
      if (map.notice case final notice?) _announce(notice.text);
    });
  }

  void _setReadOnly(ActiveMap map, bool value) {
    if (value == map.isReadOnly) return;
    map.isReadOnly = value;
    // A page's own switch has written the name already; nothing is written
    // while the tree is built.
    if (value) {
      _afterFrame(() {
        if (identical(map, _map)) map.commitText();
      });
    }
  }

  void _endMap([MapModule? module]) {
    final map = _map, active = (module ?? widget.module).active;
    if (map == null) return;
    _map = null;
    _still = map.data;
    map.removeListener(_mapChanged);
    if (_taker case final taker?) _canvas?.removeFileTaker(widget.box.boxId, taker);
    _taker = null;
    // Its dialog is over whatever comes next: a page switch tells no one.
    map.endImport();
    // Others listen to it, and a name may still be open: nothing can change
    // while the tree is built.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      map.leave();
      active.leave(map);
      map.dispose();
    });
  }

  // What Focus view's end does is done at once, not at the next build.
  void _canvasChanged() {
    final canvas = _canvas, map = _map;
    if (canvas == null || map == null) return;
    if (canvas.focusViewId != widget.box.boxId) map.leave();
  }

  void _mapChanged() => setState(() {});

  FocusNode? get _focusAround =>
      _root.ancestors.where((node) => node.canRequestFocus && node is! FocusScopeNode).firstOrNull;

  // While the map is in Focus view the canvas has no keyboard of its own: Tab
  // goes past it, a focus that lands on it comes here, and Delete does nothing
  // in what the app puts beside the map.
  void _holdCanvas() {
    if (_canvasFocus != null) return;
    final canvas = _canvasFocus = _focusAround;
    if (canvas == null) return;
    _canvasSkipped = canvas.skipTraversal;
    canvas.skipTraversal = true;
    FocusManager.instance
      ..addListener(_focusMoved)
      ..addEarlyKeyEventHandler(_keyBeside);
  }

  void _letGoOfCanvas() {
    final canvas = _canvasFocus;
    if (canvas == null) return;
    _canvasFocus = null;
    canvas.skipTraversal = _canvasSkipped;
    FocusManager.instance
      ..removeListener(_focusMoved)
      ..removeEarlyKeyEventHandler(_keyBeside);
  }

  bool get _isShown => _inFocusView && _canvas?.focusViewId == widget.box.boxId;

  // On the canvas, or on nothing of the page: what had the focus is gone, or a
  // press was beside every control.
  void _focusMoved() {
    final now = FocusManager.instance.primaryFocus;
    if (now == null || !_isShown) return;
    for (final node in _root.ancestors) {
      if (identical(node, now)) return _surface.requestFocus();
      if (node is FocusScopeNode) return;
    }
  }

  KeyEventResult _keyBeside(KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.delete && key != LogicalKeyboardKey.backspace) return KeyEventResult.ignored;
    final canvas = _canvasFocus;
    if (canvas == null || !_isShown || !canvas.hasFocus || _root.hasFocus) return KeyEventResult.ignored;
    final at = FocusManager.instance.primaryFocus?.context;
    final isText = at?.widget is EditableText || at?.findAncestorWidgetOfExactType<EditableText>() != null;
    return isText ? KeyEventResult.ignored : KeyEventResult.handled;
  }

  void _focusChanged() {
    if (!_surface.hasPrimaryFocus) _map?.crosshair.value = false;
    _syncRing();
  }

  // Shown to who uses keys, as the controls' own marks are.
  void _syncRing([FocusHighlightMode? mode]) {
    final shows =
        _surface.hasPrimaryFocus && (mode ?? FocusManager.instance.highlightMode) == FocusHighlightMode.traditional;
    if (shows != _showsFocus && mounted) setState(() => _showsFocus = shows);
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

  void _edit() => _canvas?.enterFocusView(widget.box.boxId);

  bool get _canEdit => !_inFocusView && !widget.box.readOnly && _canvas != null && !_canvas!.readOnly;

  void _visibility(bool onScreen) {
    if (!mounted || onScreen == _onScreen) return;
    setState(() => _onScreen = onScreen);
    // A picture holds its layers, so it goes with the screen.
    if (!onScreen) {
      _picture.clear();
      _selection.clear();
    }
  }

  // Pointers and keys --------------------------------------------------------

  // After the press was told to all: a text field that hears it lets the focus
  // go, this request with it.
  void _focusDrawing() => scheduleMicrotask(() {
    if (mounted && _inFocusView) _surface.requestFocus();
  });

  void _onDown(PointerDownEvent event) {
    _focusDrawing();
    _map?.crosshair.value = false;
    _map?.pointer.value = event.localPosition;
    _navigation.down(event);
  }

  void _onMove(PointerMoveEvent event) {
    _map?.pointer.value = event.localPosition;
    _navigation.move(event);
  }

  // Build --------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    // Nothing is read for a picture that is drawn once, for an export.
    if (!widget.box.offscreen) {
      final attachments = widget.box.attachments;
      if (!identical(_files?.store, attachments)) _files = PageMapFiles.of(attachments);
      _loader.show(_data.shownLayers, _files, onScreen: _onScreen, focused: _inFocusView);
    }
    return Focus(
      focusNode: _root,
      canRequestFocus: false,
      skipTraversal: true,
      // On the page the canvas's keys act on the box, so nothing in it takes
      // the focus.
      descendantsAreFocusable: _inFocusView,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // A preview can leave a side open.
          final size = constraints.constrain(widget.box.bounds.size);
          return SizedBox.fromSize(size: size, child: _content(context, size));
        },
      ),
    );
  }

  MapPanel? _panel;

  // The same widget while nothing about it changes: it follows the map itself,
  // so a pan doesn't make it again.
  MapPanel _panelOf(ActiveMap map, {required bool isBelow}) {
    final last = _panel;
    if (last != null && identical(last.map, map) && last.isBelow == isBelow) return last;
    return _panel = MapPanel(map: map, isBelow: isBelow, onLeave: _surface.requestFocus);
  }

  Widget _content(BuildContext context, Size size) {
    final map = _map, isWide = size.width >= mapPanelBreakpoint;
    final showsPanel = map != null && map.panel.isOpen;
    final metrics = NotedMetrics.of(context);
    final Size main;
    if (!showsPanel) {
      main = size;
    } else if (isWide) {
      main = Size(size.width - metrics.detailsWidth, size.height);
    } else {
      main = Size(size.width, (size.height - math.min(360.0, size.height * 0.55)).floorToDouble());
    }
    return Stack(
      children: [
        // Keyed, so nothing under way ends when the panel comes, goes or moves.
        Positioned.fromRect(key: const ValueKey('map-area'), rect: Offset.zero & main, child: _main(context, main)),
        if (showsPanel)
          Positioned.fromRect(
            key: const ValueKey('map-area-panel'),
            rect: isWide
                ? Rect.fromLTRB(main.width, 0, size.width, size.height)
                : Rect.fromLTRB(0, main.height, size.width, size.height),
            child: _panelOf(map, isBelow: !isWide),
          ),
      ],
    );
  }

  static double _lineHeight(BuildContext context) {
    final metrics = NotedMetrics.of(context), small = NotedTypography.of(context).small;
    return math.max(
      metrics.controlSize,
      MediaQuery.textScalerOf(context).scale(small.fontSize!) * small.height! + 2 * metrics.space1,
    );
  }

  Widget _main(BuildContext context, Size size) {
    final lineHeight = _lineHeight(context);
    // A box too small for both shows the map.
    final hasStatus = size.height >= 3 * lineHeight && size.width >= 120;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: _surfaceOf(context)),
        if (hasStatus) SizedBox(height: lineHeight, child: _status(context, size.width)),
      ],
    );
  }

  Widget _surfaceOf(BuildContext context) {
    final map = _map;
    Widget drawing = LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        return ListenableBuilder(
          listenable: Listenable.merge([_view, _loader, _imagery, ?map]),
          builder: (context, _) => _layers(context, size),
        );
      },
    );
    if (!widget.box.offscreen) drawing = OnScreen(onChanged: _visibility, child: drawing);
    if (_inFocusView) {
      drawing = Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onDown,
        onPointerMove: _onMove,
        onPointerUp: _navigation.up,
        onPointerCancel: _navigation.up,
        onPointerHover: (event) => _map?.pointer.value = event.localPosition,
        onPointerSignal: _navigation.signal,
        onPointerPanZoomStart: _navigation.trackpadStart,
        onPointerPanZoomUpdate: _navigation.trackpadUpdate,
        child: MouseRegion(
          cursor: map == null || map.tool == MapTool.select ? SystemMouseCursors.grab : SystemMouseCursors.precise,
          onExit: (_) => _map?.pointer.value = null,
          child: drawing,
        ),
      );
    } else if (_canEdit) {
      // Only a double tap: the canvas pans, zooms and drags over a map.
      drawing = GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onDoubleTap: _edit,
        child: drawing,
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        ListenableBuilder(
          listenable: Listenable.merge([_loader, ?map]),
          builder: (context, child) =>
              Semantics(container: true, explicitChildNodes: true, label: _summary(), child: child),
          child: Focus(focusNode: _surface, onKeyEvent: _onKey, child: drawing),
        ),
        if (_showsFocus && _inFocusView)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(border: Border.all(color: Theme.of(context).colorScheme.primary, width: 2)),
            ),
          ),
        ..._cards(context),
      ],
    );
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) =>
      _inFocusView ? mapKey(_view, _map, event) : KeyEventResult.ignored;

  bool get _mayFetchImagery {
    final data = _data;
    return widget.module.imagery != null &&
        imageryMayFetch(
          data: data,
          boxId: widget.box.boxId,
          permission: widget.module.imagery,
          onScreen: _onScreen,
          foreground: true,
          offscreen: widget.box.offscreen,
          inEncryptedBox: false,
          unavailable: widget.module.imageryProblem,
        );
  }

  /// White over imagery, which is only where a tile is on the screen.
  MapLook _look(BuildContext context, {required bool overImagery}) {
    final colors = Theme.of(context).colorScheme, scaler = MediaQuery.textScalerOf(context);
    final type = NotedTypography.of(context).small;
    return MapLook(
      text: overImagery ? MapLook.imagery.text : colors.onSurface,
      halo: overImagery ? MapLook.imagery.halo : colors.surface,
      selection: overImagery ? MapLook.imagery.selection : colors.primary,
      scaler: scaler,
      fontFamily: type.fontFamily,
      fontFamilyFallback: type.fontFamilyFallback,
    );
  }

  Widget _layers(BuildContext context, Size size) {
    final data = _data, metrics = NotedMetrics.of(context);
    final style = NotedTypography.of(context).small;
    final all = mapContentBounds(data.shownLayers, _loader.stateOf, pins: data.shownPins);
    _view.layout(size, view: data.view, all: all);
    final camera = _view.camera;
    final imagery = !_mayFetchImagery
        ? ImageryPhase.none
        : _imagery.read(
            ImageryView.of(longitude: camera.longitude, latitude: camera.latitude, zoom: camera.zoom, size: size),
            size,
          );
    final overImagery = imagery == ImageryPhase.shown, look = _look(context, overImagery: overImagery);
    final scene = widget.box.offscreen ? const <MapSceneLayer>[] : _loader.scene;
    final map = _map, selected = map?.selected;
    if (_onScreen) _picture.show(camera, scene, look, pixelRatio: MediaQuery.devicePixelRatioOf(context));
    final permission = widget.module.imagery;
    final bar = all == null && !overImagery ? null : camera.scaleBar(data.units, _scaleBarWidth);
    final title = mapShown(data.title);
    final nothing = _nothing();
    return ClipRect(
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: Theme.of(context).colorScheme.surface),
          if (permission != null && !widget.box.offscreen)
            IgnorePointer(
              child: MapImagery(
                boxId: widget.box.boxId,
                data: data,
                permission: permission,
                offscreen: widget.box.offscreen,
                inEncryptedBox: false,
                longitude: camera.longitude,
                latitude: camera.latitude,
                zoom: camera.zoom,
                size: size,
                store: widget.module.imageryStore,
                status: _imagery,
              ),
            ),
          RepaintBoundary(
            child: CustomPaint(
              key: mapSurfaceKey,
              size: Size.infinite,
              painter: MapPainter(
                _picture,
                camera,
                look: look,
                selection: _selection,
                selected: selected,
                feature: map?.selectedFeature ?? -1,
              ),
            ),
          ),
          // Over the imagery and every layer.
          if (data.shownPins.isNotEmpty)
            RepaintBoundary(
              child: IgnorePointer(
                child: CustomPaint(
                  key: mapPinsKey,
                  size: Size.infinite,
                  painter: MapPinPainter(
                    data.shownPins,
                    camera,
                    look,
                    _pinWords,
                    selected: map?.selectedPin?.id,
                    dragged: map?.dragged,
                  ),
                ),
              ),
            ),
          if (map != null)
            RepaintBoundary(
              child: IgnorePointer(
                child: CustomPaint(size: Size.infinite, painter: MapOverlayPainter(map, camera, look)),
              ),
            ),
          if (nothing != null)
            IgnorePointer(
              child: Center(
                child: Padding(
                  padding: EdgeInsets.all(metrics.space2),
                  child: Text(
                    nothing,
                    textAlign: TextAlign.center,
                    maxLines: 6,
                    overflow: TextOverflow.ellipsis,
                    style: style.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
                ),
              ),
            ),
          // In Focus view the panel's field has it, where there is one.
          if (title.isNotEmpty && (map == null || map.isReadOnly))
            Positioned(
              left: metrics.space2,
              right: metrics.space2,
              top: metrics.space1,
              child: IgnorePointer(
                child: ExcludeSemantics(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: NotedTypography.of(context).bodyStrong.copyWith(color: look.text, shadows: mapHalo(look)),
                  ),
                ),
              ),
            ),
          if (bar != null && bar.pixels < size.width)
            Positioned(
              left: metrics.space2,
              bottom: metrics.space2,
              child: IgnorePointer(
                child: MapScaleBarView(bar: bar, look: look, style: style),
              ),
            ),
          if (imagery != ImageryPhase.none)
            Positioned(
              right: metrics.space2,
              bottom: metrics.space1,
              left: metrics.space2,
              child: IgnorePointer(
                child: ImageryNote(
                  phase: imagery,
                  canMove: _inFocusView,
                  bar: bar,
                  width: size.width,
                  gap: metrics.space2,
                  style: style,
                  look: look,
                  textKey: overImagery ? mapCreditKey : mapImageryNoteKey,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// In the middle of a map that draws nothing.
  String? _nothing() {
    final data = _data;
    if (data.layers.isNotEmpty) {
      if (widget.box.offscreen) return data.layers.map(mapLayerName).join(', ');
      return null;
    }
    if (data.shownPins.isNotEmpty) return null;
    if (data.problems.isNotEmpty) return 'Nothing on this map can be shown.';
    if (_map case final map? when !map.isReadOnly) {
      return map.canPick
          ? 'Add a layer to start: KML, KMZ or a shapefile.'
          : 'Drop a KML, KMZ or shapefile here to start.';
    }
    return _canEdit ? 'Nothing on this map yet. Select Edit map, then add a layer.' : 'Nothing on this map yet';
  }

  // The card is too short to say what showing does: the whole question does,
  // and only its answer allows this device to.
  Future<void> _askToShow() async {
    final boxId = widget.box.boxId;
    if (!await askImagery(context, isOn: true) || !mounted || widget.box.boxId != boxId) return;
    // The map may have changed while it was read.
    if (_data.isImageryOn && _data.isImageryKnown) widget.module.imagery?.allow(boxId);
  }

  // The question, the measurement and the notice are beside the drawing's one
  // node for assistive technology, not in it.
  List<Widget> _cards(BuildContext context) {
    final map = _map, metrics = NotedMetrics.of(context), text = NotedTypography.of(context);
    final data = _data, permission = widget.module.imagery;
    final asks =
        permission != null && !widget.box.offscreen && data.isImageryOn && !permission.isAllowed(widget.box.boxId);
    final why = widget.module.imageryProblem;
    final question = !asks
        ? null
        : why != null
        ? why.message
        : data.isImageryKnown
        ? imageryAskText
        : 'This map uses imagery this version of Noted doesn\'t know.';
    final notice = map?.notice;
    final cards = Column(
      mainAxisSize: MainAxisSize.min,
      spacing: metrics.space2,
      children: [
        if (question != null)
          MapCard(
            key: mapAskKey,
            child: Padding(
              padding: EdgeInsets.all(metrics.space2),
              child: Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: metrics.space2,
                children: [
                  Text(question, style: text.small),
                  if (why == null && data.isImageryKnown) MapTextButton(label: 'Show', onPressed: _askToShow),
                ],
              ),
            ),
          ),
        if (notice != null) MapNoticeCard(map: map!, notice: notice),
      ],
    );
    return [
      if (map != null && map.measure != null)
        Positioned(
          left: metrics.space2,
          right: metrics.space2,
          top: metrics.space2,
          child: Center(child: _measureCard(context, map)),
        ),
      if (question != null || notice != null)
        Positioned(
          left: metrics.space2,
          right: metrics.space2,
          // Over the scale bar.
          bottom: metrics.space8 + metrics.space2,
          top: metrics.space8,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              // Nothing on the page scrolls, so the wheel stays the canvas's:
              // a small box cuts the words over the button instead.
              child: _inFocusView
                  ? SingleChildScrollView(child: cards)
                  : ClipRect(
                      child: OverflowBox(
                        alignment: Alignment.bottomCenter,
                        maxHeight: double.infinity,
                        fit: OverflowBoxFit.deferToChild,
                        child: cards,
                      ),
                    ),
            ),
          ),
        ),
    ];
  }

  Widget _measureCard(BuildContext context, ActiveMap map) {
    final metrics = NotedMetrics.of(context), text = NotedTypography.of(context);
    return MapCard(
      key: mapMeasureCardKey,
      child: Padding(
        padding: EdgeInsets.all(metrics.space1),
        child: ListenableBuilder(
          listenable: map.pointer,
          builder: (context, _) {
            final measure = map.measure;
            if (measure == null) return const SizedBox.shrink();
            final at = map.pointer.value;
            final next = at == null || measure.points.isEmpty ? null : _view.camera.toLonLat(at.dx, at.dy);
            final count = measure.points.length;
            return Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: metrics.space1,
              children: [
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: metrics.space2),
                  child: Text(measure.words(map.data.units, next), style: text.body),
                ),
                // As one, so none of them ends on a line of its own.
                Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: metrics.space1,
                  children: [
                    MapIconButton(
                      label: 'Step back',
                      icon: Icons.undo_rounded,
                      onPressed: count == 0 ? null : map.stepBack,
                    ),
                    MapIconButton(
                      label: 'Finish measuring',
                      icon: Icons.check_rounded,
                      onPressed: measure.isFinished || count < (measure.isArea ? 3 : 2) ? null : map.finishMeasure,
                    ),
                    MapIconButton(
                      label: 'Clear the measurement',
                      icon: Icons.delete_outline_rounded,
                      onPressed: count == 0 ? null : map.clearMeasure,
                    ),
                    MapIconButton(
                      label: 'Stop measuring',
                      icon: Icons.close_rounded,
                      onPressed: () => map.setTool(MapTool.select),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  /// What the map shows and what is selected, for assistive technology.
  String _summary() {
    final data = _data, map = _map;
    final title = mapShown(data.title);
    final layers = [
      for (final layer in data.shownLayers)
        '${mapLayerName(layer)}, ${switch (layer.isVisible ? _loader.stateOf(layer.id) : null) {
          null => 'hidden',
          final state => mapStateWords(state) ?? mapCount(layer.summary.features, 'feature', 'features'),
        }}',
    ];
    final selected = map?.selected;
    return [
      title.isEmpty ? 'Map' : 'Map: $title',
      layers.isEmpty ? 'No layers' : '${mapCount(layers.length, 'layer', 'layers')}: ${layers.join('; ')}',
      if (data.shownPins.isNotEmpty) mapCount(data.shownPins.length, 'pin', 'pins'),
      if (data.isImageryOn) 'Imagery on',
      if (map?.selectedPin case final pin?) 'Selected pin: ${mapPinName(pin)}',
      if (selected != null)
        'Selected: ${mapFeatureName(selected, map!.selectedFeature)} in '
            '${mapLayerName(data[selected.id]! as MapLayer)}',
    ].join('. ');
  }

  // What is wrong or still coming, else what there is.
  String _state() {
    final data = _data;
    final parts = [
      for (final layer in data.shownLayers)
        if (layer.isVisible && !widget.box.offscreen)
          if (mapStateWords(_loader.stateOf(layer.id)) case final words?) '${mapLayerName(layer)}: $words',
      if (data.problems.isNotEmpty) '${mapCount(data.problems.length, 'entry needs', 'entries need')} repair',
    ];
    if (parts.isNotEmpty) return parts.join(' · ');
    return [
      data.layers.isEmpty ? 'No layers' : mapCount(data.layers.length, 'layer', 'layers'),
      if (data.shownPins.isNotEmpty) mapCount(data.shownPins.length, 'pin', 'pins'),
    ].join(' · ');
  }

  String? _coordinates() {
    final map = _map, camera = _view.camera;
    if (map == null || camera.isEmpty) return null;
    final at = map.crosshair.value ? Offset(camera.width / 2, camera.height / 2) : map.pointer.value;
    if (at == null) return null;
    final place = camera.toLonLat(at.dx, at.dy);
    return mapDegrees(place.longitude, place.latitude);
  }

  Widget _status(BuildContext context, double width) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    final style = NotedTypography.of(context).small.copyWith(color: colors.onSurfaceVariant);
    final map = _map;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      child: Padding(
        padding: EdgeInsets.only(left: metrics.space3, right: metrics.space1),
        child: Row(
          children: [
            Expanded(
              child: ListenableBuilder(
                listenable: Listenable.merge([_view, _loader, ?map, ?map?.pointer, ?map?.crosshair]),
                builder: (context, _) {
                  final words = [?_coordinates(), _state()].join(' · ');
                  return Tooltip(
                    // For words that have no room.
                    message: words,
                    excludeFromSemantics: true,
                    child: Text(words, key: mapStatusKey, style: style, maxLines: 1, overflow: TextOverflow.ellipsis),
                  );
                },
              ),
            ),
            if (_canEdit) _editButton(context, isNarrow: width < 280),
            if (_inFocusView)
              MapIconButton(
                key: mapFitButtonKey,
                label: 'Fit all',
                icon: Icons.fit_screen_rounded,
                onPressed: _view.fitAll,
              ),
            if (map != null)
              MapIconButton(
                key: mapPanelButtonKey,
                label: 'Layers and features',
                icon: Icons.layers_rounded,
                isOn: map.panel.isOpen,
                onPressed: map.togglePanel,
              ),
          ],
        ),
      ),
    );
  }

  // The keyboard gets to Focus view by the canvas's own command.
  Widget _editButton(BuildContext context, {required bool isNarrow}) {
    const label = 'Edit map';
    return isNarrow
        ? MapIconButton(key: mapEditButtonKey, label: label, icon: Icons.edit_rounded, onPressed: _edit)
        : MapTextButton(key: mapEditButtonKey, label: label, icon: Icons.edit_rounded, onPressed: _edit);
  }
}
