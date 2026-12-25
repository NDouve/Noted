// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../photos_model.dart';
import 'active_photos.dart';
import 'canvas_focus_hold.dart';
import 'photo_navigation.dart';
import 'photo_pane.dart';
import 'photo_pictures.dart';
import 'photo_viewport.dart';
import 'photos_adding.dart';
import 'photos_controls.dart';
import 'photos_details.dart';
import 'photos_keys.dart';
import 'photos_look.dart';
import 'photos_machine.dart';
import 'photos_module.dart';
import 'photos_overlay.dart';
import 'photos_session.dart';
import 'photos_strip.dart';

/// The key of the photo that is worked on.
const Key photosSurfaceKey = ValueKey('photos-surface');

/// The key of the line under it.
const Key photosLineKey = ValueKey('photos-line');

/// The key of how many photos have no room under a box on the page.
const Key photosMoreKey = ValueKey('photos-more');

/// The key of the button that ends an outline.
const Key photosFinishKey = ValueKey('photos-finish');

/// The key of `Compare photos`, or of `Add photos` in an empty box.
const Key photosOpenButtonKey = ValueKey('photos-open');
const Key photosFitButtonKey = ValueKey('photos-fit');

/// The key of the button under the photo that opens and closes the details.
const Key photosDetailsButtonKey = ValueKey('photos-details-button');

/// The least width of a box with the details beside the photo.
const double photosDetailsBreakpoint = 900;

/// A Photo comparison box: the newest photo, read-only, on the page; any photo,
/// with pan and zoom, in Focus view, which is worked on when it [isEditing].
class PhotosBoxView extends StatefulWidget {
  const PhotosBoxView({super.key, required this.module, required this.box, this.isEditing = false});

  final PhotosModule module;
  final BoxContext<PhotosData> box;
  final bool isEditing;

  @override
  State<PhotosBoxView> createState() => PhotosBoxViewState();
}

class PhotosBoxViewState extends State<PhotosBoxView> {
  CanvasController? _canvas;
  bool _inFocusView = false;

  /// There while the box is edited.
  ActivePhotos? _active;

  // The field that has got the keyboard.
  PhotosTextEntry? _entry;

  late final PhotoSight _sight = PhotoSight(widget.module.sessionOf(widget.box.boxId));
  late final PhotoNavigation _navigation = PhotoNavigation(
    _sight.view,
    // Without a tool there is nothing else for a drag to do.
    dragPans: (event) => _active?.input.pans(event) ?? !widget.isEditing,
  );

  // What is drawn.
  final PhotoTexts _texts = PhotoTexts(), _previewTexts = PhotoTexts();
  PhotoPane? _pane;

  // The pictures that are asked for: of the pane and of the tiles in view.
  final PhotoPictures _pictures = PhotoPictures();
  List<({Photo photo, int longSide})> _wanted = const [];
  AttachmentStore? _wantedFrom;
  List<Photo> _inStrip = const [];

  PhotosAdding? _adding;
  FileTaker? _taker;

  final FocusNode _root = FocusNode(debugLabel: 'Photos', canRequestFocus: false, skipTraversal: true);
  late final FocusNode _surface = FocusNode(debugLabel: 'Photo')..addListener(_onFocus);
  final FocusNode _field = FocusNode(debugLabel: 'Photo text');
  late final CanvasFocusHold _hold = CanvasFocusHold(
    root: _root,
    isShown: () => _inFocusView && _canvas?.focusViewId == widget.box.boxId,
    onLanded: () => (_overlayText != null ? _field : _surface).requestFocus(),
  );
  late final AppLifecycleListener _lifecycle;
  bool _spaceHeld = false;

  PhotosData get _data => _active?.data ?? widget.box.data;

  /// The photo in sight: on the page the newest one.
  Photo? get _photo => _inFocusView ? _sight.photo : newestPhoto(widget.box.data);

  /// What was drawn last.
  @visibleForTesting
  PhotoPane? get pane => _pane;
  @visibleForTesting
  FocusNode get surfaceFocus => _surface;
  @visibleForTesting
  ActivePhotos? get active => _active;
  @visibleForTesting
  PhotoPictures get pictures => _pictures;
  @visibleForTesting
  PhotosAdding? get adding => _adding;

  /// The pictures that are asked for now.
  @visibleForTesting
  List<({Photo photo, int longSide})> get wanted => _wanted;

  @override
  void initState() {
    super.initState();
    _sight.view.addListener(_moved);
    _lifecycle = AppLifecycleListener(
      onInactive: () {
        _letGoOfSpace();
        _active?.input.suspend();
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // None in a preview.
    final canvas = context.findAncestorStateOfType<PageCanvasState>()?.controller;
    if (!identical(canvas, _canvas)) {
      _endActive();
      _endAdding();
      _canvas?.removeListener(_canvasChanged);
      _canvas = canvas?..addListener(_canvasChanged);
    }
    _syncFocusView();
    _syncTaker();
  }

  @override
  void didUpdateWidget(PhotosBoxView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.module, widget.module)) _endActive(oldWidget.module);
    _syncFocusView();
    _active?.load(widget.box.data);
    // On the page the newest shows, and Focus view begins with that one.
    if (_active == null && _inFocusView) _sight.sync(widget.box.data);
    _syncTaker();
  }

  @override
  void dispose() {
    _canvas?.removeListener(_canvasChanged);
    _hold.letGo();
    _endActive();
    _endAdding();
    _lifecycle.dispose();
    _sight.view.dispose();
    _pictures.dispose();
    _field.dispose();
    _surface.dispose();
    _root.dispose();
    super.dispose();
  }

  // A read-only page and a sealed box have Focus view too: the module's view is
  // in it then.
  void _syncFocusView() {
    _syncActive();
    final now = widget.isEditing || (_canvas != null && _canvas!.focusViewId == widget.box.boxId);
    if (now == _inFocusView) return;
    _inFocusView = now;
    _navigation.reset();
    _spaceHeld = false;
    if (now) {
      _sight.sync(_data);
      _afterFrame(() {
        if (!_inFocusView) return;
        _hold.hold();
        _surface.requestFocus();
      });
    } else {
      _hold.letGo();
      if (!_root.hasFocus) return;
      // Back to the canvas, whose keys act on the box again.
      final canvas = _hold.around;
      _afterFrame(() {
        if (!_inFocusView) canvas?.requestFocus();
      });
    }
  }

  void _syncActive() {
    final canvas = _canvas;
    if (!widget.isEditing || canvas == null) return _endActive();
    if (_active != null) return;
    final module = widget.module;
    final active = _active = ActivePhotos(
      boxId: widget.box.boxId,
      codec: module.codec,
      data: widget.box.data,
      sight: _sight,
      navigation: _navigation,
      canvas: canvas,
      details: module.details,
      pencilOnly: module.pencilOnly,
      onAnnounce: _announce,
      onAdd: () => _adding?.pick,
    )..addListener(_activeChanged);
    _afterFrame(() {
      if (!identical(active, _active)) return;
      module.active.enter(active);
      final session = _sight.session, added = session.added;
      session.added = const [];
      if (added.isNotEmpty) active.added(added);
      if (active.notice case final notice?) _announce(notice.text);
    });
  }

  void _endActive([PhotosModule? module]) {
    final box = _active, active = (module ?? widget.module).active;
    if (box == null) return;
    _active = null;
    box.removeListener(_activeChanged);
    // Others listen to it, and a text may still be open: nothing can change
    // while the tree is built.
    afterFrame(() {
      box.leave();
      active.leave(box);
      box.dispose();
    });
  }

  // What Focus view's end or a page that turns read-only does is done at once,
  // not at the next build.
  void _canvasChanged() {
    final canvas = _canvas!, active = _active;
    if (active != null && (canvas.focusViewId != widget.box.boxId || canvas.readOnly)) active.leave();
    _syncTaker();
  }

  // Files ------------------------------------------------------------------------

  bool get _canAdd {
    final canvas = _canvas;
    return canvas != null && !canvas.readOnly && !widget.box.readOnly && widget.box.attachments != null;
  }

  // Files are taken while photos can be added.
  void _syncTaker() {
    final canvas = _canvas;
    if (!_canAdd) return _dropTaker();
    if (_taker != null) return;
    final adding = _adding ??= PhotosAdding(
      canvas: canvas!,
      boxId: widget.box.boxId,
      codec: widget.module.codec,
      store: () => mounted ? widget.box.attachments : null,
      isMounted: () => mounted,
      notify: (message) {
        if (mounted) widget.box.attachments?.notify(message);
      },
      onAdded: _added,
    )..isBusy.addListener(_busyChanged);
    canvas!.addFileTaker(widget.box.boxId, _taker = adding.taker);
  }

  // On the page it waits until Focus view is entered.
  void _added(List<String> ids) {
    if (_active case final active?) return active.added(ids);
    final session = _sight.session;
    session.added = [...session.added, ...ids];
  }

  void _dropTaker() {
    final taker = _taker;
    if (taker == null) return;
    _taker = null;
    _canvas?.removeFileTaker(widget.box.boxId, taker);
  }

  void _endAdding() {
    _dropTaker();
    _adding
      ?..isBusy.removeListener(_busyChanged)
      ..dispose();
    _adding = null;
  }

  void _busyChanged() {
    if (mounted) setState(() {});
  }

  // Changes ----------------------------------------------------------------------

  // The field over the photo; the panel has its own.
  PhotosTextEntry? get _overlayText => switch (_active?.text) {
    final text? when !text.isInPanel => text,
    _ => null,
  };

  void _activeChanged() {
    setState(() {});
    final text = _overlayText;
    if (text != null && !identical(text, _entry)) {
      _afterFrame(() {
        if (identical(text, _overlayText)) _field.requestFocus();
      });
    }
    _entry = text;
    // Its field goes with the next frame.
    if (text == null && _field.hasFocus) {
      _afterFrame(() {
        if (_inFocusView && _overlayText == null) _surface.requestFocus();
      });
    }
  }

  void _announce(String words) {
    if (!mounted || !SemanticsBinding.instance.semanticsEnabled || !MediaQuery.supportsAnnounceOf(context)) return;
    SemanticsService.sendAnnouncement(View.of(context), words, TextDirection.ltr);
  }

  void _afterFrame(VoidCallback run) => afterFrame(() {
    if (mounted) run();
  });

  void _moved() {
    setState(() {});
    _active?.input.refresh();
  }

  void _compare() => _canvas?.enterFocusView(widget.box.boxId);

  bool get _canCompare => !_inFocusView && !widget.box.readOnly && _canvas != null && !_canvas!.readOnly;

  void _choose(String id) {
    if (_active case final active?) {
      active.choosePhoto(id);
    } else {
      setState(() => _sight.choose(id, _data));
    }
    _surface.requestFocus();
  }

  // Pointers and keys --------------------------------------------------------

  // After the press was told to all: a text field that hears it lets the focus
  // go, this request with it.
  void _focusSurface() => scheduleMicrotask(() {
    // An open field keeps the keyboard until the press is over.
    if (mounted && _inFocusView && _active?.text == null) _surface.requestFocus();
  });

  void _onDown(PointerDownEvent event) {
    _focusSurface();
    final active = _active;
    active == null ? _navigation.down(event) : active.input.down(event);
  }

  void _onMove(PointerMoveEvent event) {
    final active = _active;
    active == null ? _navigation.move(event) : active.input.move(event);
  }

  void _onUp(PointerUpEvent event) {
    final active = _active;
    final wasOpen = active?.text?.isInPanel ?? false;
    active == null ? _navigation.up(event) : active.input.up(event);
    if (wasOpen) _focusSurface();
  }

  void _onCancel(PointerCancelEvent event) {
    final active = _active;
    active == null ? _navigation.up(event) : active.input.cancel(event);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final active = _active;
    if (event.logicalKey == LogicalKeyboardKey.space) {
      final held = event is! KeyUpEvent;
      if (held != _spaceHeld) setState(() => _spaceHeld = held);
      return KeyEventResult.handled;
    }
    if (active != null) return photosKey(active, event);
    // Looking is by keyboard too.
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final by = switch (event.logicalKey) {
      LogicalKeyboardKey.pageUp => -1,
      LogicalKeyboardKey.pageDown => 1,
      _ => 0,
    };
    final photos = _data.shown.photos;
    final to = photos.indexWhere((photo) => photo.id == _sight.photo?.id) + by;
    if (by == 0 || photos.isEmpty) return KeyEventResult.ignored;
    if (to >= 0 && to < photos.length) _choose(photos[to].id);
    return KeyEventResult.handled;
  }

  // A key that no control beside the photo took.
  KeyEventResult _onKeyBeside(FocusNode node, KeyEvent event) {
    final active = _active, at = FocusManager.instance.primaryFocus?.context;
    if (active == null || _surface.hasPrimaryFocus || CanvasFocusHold.isInText(at)) return KeyEventResult.ignored;
    return photosKeyBeside(
      active,
      event,
      isInPanel: at?.findAncestorWidgetOfExactType<PhotosDetailsPanel>() != null,
      toPhoto: _surface.requestFocus,
    );
  }

  // The key's release goes to what has the focus then.
  void _onFocus() {
    if (_surface.hasPrimaryFocus) return;
    _letGoOfSpace();
    _active?.input.loseKeys();
  }

  void _letGoOfSpace() {
    if (_spaceHeld) setState(() => _spaceHeld = false);
  }

  // Pictures ---------------------------------------------------------------------

  void _stripShows(List<Photo> photos) {
    if (listEquals(photos, _inStrip)) return;
    _inStrip = photos;
    _askForPictures();
  }

  // Asks for what is on the screen, when that isn't what was asked for last.
  void _askForPictures() {
    if (!mounted) return;
    final ratio = MediaQuery.devicePixelRatioOf(context), pane = _pane, store = widget.box.attachments;
    final sizes = {for (final photo in _inStrip) photo: PhotosStripSize.longSide(photo, ratio)};
    if (pane != null) {
      final photo = pane.photo, step = (pane.longSide(ratio) / 256).ceil() * 256;
      sizes[photo] = math.min(math.max(step, sizes[photo] ?? 0), math.max(photo.width, photo.height));
    }
    final wanted = [for (final MapEntry(:key, :value) in sizes.entries) (photo: key, longSide: value)];
    if (listEquals(wanted, _wanted) && identical(store, _wantedFrom)) return;
    _wanted = wanted;
    _wantedFrom = store;
    _pictures.show(wanted, store);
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
        _afterFrame(_askForPictures);
        // A preview can leave a side open.
        final size = constraints.constrain(widget.box.bounds.size);
        return SizedBox.fromSize(size: size, child: _content(context, size));
      },
    ),
  );

  PhotosDetailsPanel? _panel;

  // The same widget while nothing about it changes: it follows the box itself,
  // so a pan doesn't make it again.
  PhotosDetailsPanel _panelOf(ActivePhotos active, {required bool isBelow}) {
    final last = _panel;
    if (last != null && identical(last.box, active) && last.isBelow == isBelow) return last;
    return _panel = PhotosDetailsPanel(box: active, isBelow: isBelow, onLeave: _surface.requestFocus);
  }

  Widget _content(BuildContext context, Size size) {
    final active = _active, isWide = size.width >= photosDetailsBreakpoint;
    active?.isWide = isWide;
    if (active == null || !active.showsDetails) {
      return Stack(children: [_place('main', Offset.zero & size, _main(context, size))]);
    }
    // The panel takes its room from the photo, so it covers nothing of it.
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
        _place('main', Offset.zero & main, _main(context, main)),
        _place(
          'details',
          isWide
              ? Rect.fromLTRB(main.width, 0, all.right, all.bottom)
              : Rect.fromLTRB(0, main.height, all.right, all.bottom),
          _panelOf(active, isBelow: !isWide),
        ),
      ],
    );
  }

  // Keyed, so nothing under way ends when the panel comes, goes or moves.
  static Widget _place(String name, Rect rect, Widget child) =>
      Positioned.fromRect(key: ValueKey('photos-area-$name'), rect: rect, child: child);

  static double _lineHeight(BuildContext context) {
    final metrics = NotedMetrics.of(context), small = NotedTypography.of(context).small;
    return math.max(
      metrics.controlSize,
      MediaQuery.textScalerOf(context).scale(small.fontSize!) * small.height! + 2 * metrics.space1,
    );
  }

  /// The least height of a photo that still has the dates below it.
  static const double _leastWithStrip = 120;

  Widget _main(BuildContext context, Size size) {
    final look = PhotosLook.of(context, onCanvas: _inFocusView), line = _lineHeight(context);
    // A box too small for all of it shows the photo.
    final hasLine =
        (_active != null || _isBusy || _photo != null) &&
        size.height >= (_active == null ? 3 : 2) * line &&
        size.width >= 120;
    final strip = PhotosStripSize.of(context), below = hasLine ? line : 0.0;
    final hasStrip =
        _data.shown.photos.isNotEmpty && size.height >= below + strip.height + _leastWithStrip && size.width >= 120;
    if (!hasStrip || !_inFocusView) _inStrip = const [];
    final view = Size(size.width, size.height - below - (hasStrip ? strip.height : 0));
    final pane = _paneOf(view, look);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: _view(pane, look)),
        if (hasLine) SizedBox(height: line, child: _line(context, look, size.width)),
        if (hasStrip)
          SizedBox(
            height: strip.height,
            child: ColoredBox(
              color: look.surface,
              child: _inFocusView
                  ? PhotosStrip(
                      data: _data,
                      chosen: _photo?.id,
                      pictures: _pictures,
                      onChosen: _choose,
                      onAdd: _active == null || !_canAdd ? null : _active!.addPhotos,
                      onShown: _stripShows,
                    )
                  : _lastDates(strip, size.width),
            ),
          ),
      ],
    );
  }

  // On the page nothing scrolls: the one that is shown large, those without a
  // date after it, and the latest before it, as many as fit.
  Widget _lastDates(PhotosStripSize strip, double width) {
    final look = PhotosLook.of(context, onCanvas: false), room = look.scaler.scale(look.small.fontSize! * 3.5);
    final photos = _data.shown.photos, newest = _photo!, at = photos.indexOf(newest);
    final isAll = _data.shown.morePhotos == 0 && photos.length * strip.tile <= width;
    final count = isAll ? photos.length : math.max(1, (width - room) ~/ strip.tile);
    final end = math.min(photos.length, at + count);
    final shown = photos.sublist(math.max(0, end - count), end);
    final more = photos.length + _data.shown.morePhotos - shown.length;
    _inStrip = shown;
    return IgnorePointer(
      child: Row(
        children: [
          for (final photo in shown)
            SizedBox(
              width: strip.tile,
              child: PhotosTile(photo: photo, data: _data, isChosen: photo.id == newest.id, pictures: _pictures),
            ),
          if (more > 0)
            Expanded(
              child: Text(
                '+$more more',
                key: photosMoreKey,
                textAlign: TextAlign.center,
                style: look.small.copyWith(color: look.muted),
              ),
            ),
        ],
      ),
    );
  }

  PhotoPane? _paneOf(Size size, PhotosLook look) {
    final photo = _photo;
    if (photo == null) return _pane = null;
    final PhotoViewport viewport;
    if (_inFocusView) {
      // The panel or the keyboard came: what is worked on stays in view.
      final active = _active, view = _sight.view, before = view.isLaidOut ? view.viewport.size : size;
      final shrinks = size.width < before.width || size.height < before.height;
      if (shrinks && active != null && active.isSelectionInView) {
        _afterFrame(() {
          if (identical(active, _active)) active.showSelection();
        });
      }
      view.layout(size);
      viewport = view.viewport;
    } else {
      viewport = PhotoViewport.fitted(size, Rect.fromLTWH(0, 0, photo.width.toDouble(), photo.height.toDouble()));
    }
    if (_active case final active?) {
      active
        ..look = look
        ..isTouch = NotedMetrics.of(context).touch;
      return _pane = active.pane;
    }
    final next = PhotoPane(
      photo: photo,
      marks: _data.shown.marksOf(photo),
      unit: _data.unit,
      viewport: viewport,
      look: look,
      texts: _texts,
    );
    return _pane?.isLike(next) ?? false ? _pane : _pane = next;
  }

  // The field and the notice are beside the photo's one node for assistive
  // technology, not in it.
  Widget _view(PhotoPane? pane, PhotosLook look) {
    final active = _active, text = _overlayText, notice = active?.notice;
    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: look.background),
        _surfaceOf(pane, look),
        if (pane == null && _canAdd && !_isBusy) _empty(look),
        if (text != null && pane != null)
          PhotosTextField(key: ObjectKey(text), box: active!, entry: text, pane: pane, focus: _field),
        if (notice != null) PhotosNoticeCard(box: active!, notice: notice),
      ],
    );
  }

  bool get _isBusy => _adding?.isBusy.value ?? false;

  Widget _empty(PhotosLook look) {
    final metrics = NotedMetrics.of(context), type = NotedTypography.of(context);
    final button = FilledButton.icon(
      key: _inFocusView ? null : photosOpenButtonKey,
      onPressed: _adding?.pick,
      style: FilledButton.styleFrom(minimumSize: Size(0, metrics.controlSize)),
      icon: Icon(Icons.add_photo_alternate_outlined, size: metrics.icon),
      label: const Text('Add photos'),
    );
    return Padding(
      padding: EdgeInsets.all(metrics.space3),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final line = look.scaler.scale(type.body.fontSize! * type.body.height!);
          // What it is for shows where it has room.
          if (constraints.maxWidth < 14 * line || constraints.maxHeight < 7 * line + metrics.controlSize) {
            return Center(child: button);
          }
          return Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IgnorePointer(
                child: Column(
                  children: [
                    Text('Photo comparison', style: type.bodyStrong.copyWith(color: look.text)),
                    SizedBox(height: metrics.space1),
                    Text(
                      'Add photos of the same thing over time to compare and measure them.',
                      textAlign: TextAlign.center,
                      style: look.small.copyWith(color: look.muted),
                    ),
                  ],
                ),
              ),
              SizedBox(height: metrics.space3),
              button,
            ],
          );
        },
      ),
    );
  }

  MouseCursor get _cursor => _spaceHeld
      ? SystemMouseCursors.grab
      : switch (_active?.tool) {
          null => widget.isEditing ? MouseCursor.defer : SystemMouseCursors.grab,
          PhotosTool.select => MouseCursor.defer,
          PhotosTool.pan => SystemMouseCursors.grab,
          _ => SystemMouseCursors.precise,
        };

  Widget _surfaceOf(PhotoPane? pane, PhotosLook look) {
    final active = _active;
    Widget view = Stack(
      key: photosSurfaceKey,
      fit: StackFit.expand,
      children: [
        if (pane != null) ...[
          RepaintBoundary(
            child: CustomPaint(
              size: Size.infinite,
              painter: PhotoPanePainter(pane, (photo) => _pictures.of(photo).image, pictures: _pictures),
            ),
          ),
          if (active != null)
            RepaintBoundary(
              child: IgnorePointer(
                child: CustomPaint(size: Size.infinite, painter: PhotosOverlayPainter(active, pane, _previewTexts)),
              ),
            ),
        ],
        IgnorePointer(
          child: ExcludeSemantics(
            child: ListenableBuilder(
              listenable: _pictures,
              builder: (context, _) =>
                  _Said(look, pane == null ? _whyEmpty ?? '' : _stateOf(pane), isInMiddle: pane == null),
            ),
          ),
        ),
      ],
    );
    if (_inFocusView) {
      view = Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onDown,
        onPointerMove: _onMove,
        onPointerUp: _onUp,
        onPointerCancel: _onCancel,
        onPointerHover: (event) => _active?.input.hover(event),
        onPointerSignal: pane == null ? null : _navigation.signal,
        onPointerPanZoomStart: pane == null ? null : _navigation.trackpadStart,
        onPointerPanZoomUpdate: pane == null ? null : _navigation.trackpadUpdate,
        child: MouseRegion(cursor: _cursor, onExit: (_) => _active?.input.leave(), child: view),
      );
    } else if (_canCompare) {
      view = GestureDetector(
        behavior: HitTestBehavior.opaque,
        excludeFromSemantics: true,
        onDoubleTap: _compare,
        child: view,
      );
    }
    return ListenableBuilder(
      listenable: _pictures,
      builder: (context, child) => Semantics(container: true, label: _summary(pane), child: child),
      child: Focus(focusNode: _surface, onKeyEvent: _onKey, child: view),
    );
  }

  // Without a button in its place.
  String? get _whyEmpty => _isBusy
      ? 'Adding photos…'
      : _canAdd
      ? null
      : 'There are no photos yet';

  // Why there is no picture; empty when there is one.
  String _stateOf(PhotoPane pane) => _pictures.of(pane.photo.id).state.text;

  String _summary(PhotoPane? pane) => pane == null
      ? 'Photo comparison. ${_whyEmpty ?? 'There are no photos yet'}'
      : [
          'Photo comparison',
          photoWordsOf(pane.photo, _data),
          switch (pane.marks.length) {
            0 => 'No marks',
            1 => '1 mark',
            final count => '$count marks',
          },
          if (_stateOf(pane) case final state when state.isNotEmpty) state,
        ].join('. ');

  // What the photo is, or what the tool waits for.
  String get _lineText {
    if (_isBusy) return 'Adding photos…';
    final active = _active, photo = _photo;
    if (photo == null) return '';
    final presses = NotedMetrics.of(context).touch ? 'tap' : 'click';
    final step = switch (active?.tool) {
      PhotosTool.pin => 'Pin: $presses the photo',
      PhotosTool.arrow => 'Arrow: drag, or $presses both ends',
      PhotosTool.line => 'Line: drag, or $presses both ends',
      PhotosTool.outline when NotedMetrics.of(context).touch => 'Draw, or tap corners, then Finish',
      PhotosTool.outline => 'Outline: draw it, or click its corners; Enter or a double click ends it',
      PhotosTool.text => 'Text: $presses the photo',
      PhotosTool.setScale => 'Scale: draw along a known length. The unit is for the whole box.',
      PhotosTool.select || PhotosTool.pan || null => null,
    };
    final caption = oneLine(photo.caption, PhotosLimits.captionLength);
    return step ?? [photo.date?.text ?? noDateText, if (caption.isNotEmpty) caption].join(' · ');
  }

  Widget _line(BuildContext context, PhotosLook look, double width) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme, text = _lineText;
    final active = _active;
    IconButton button(Key key, String tooltip, IconData icon, VoidCallback run, {Color? color}) => IconButton(
      key: key,
      tooltip: tooltip,
      iconSize: metrics.icon,
      constraints: BoxConstraints.tightFor(width: metrics.controlSize, height: metrics.controlSize),
      padding: EdgeInsets.zero,
      color: color,
      icon: Icon(icon),
      onPressed: run,
    );
    return DecoratedBox(
      key: photosLineKey,
      decoration: BoxDecoration(
        color: look.surface,
        border: Border(top: BorderSide(color: colors.outlineVariant)),
      ),
      child: Padding(
        padding: EdgeInsets.only(left: metrics.space3, right: metrics.space1),
        child: Row(
          children: [
            Expanded(
              child: Tooltip(
                // For what has no room.
                message: text,
                excludeFromSemantics: true,
                child: Text(
                  text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: look.small.copyWith(color: look.text),
                ),
              ),
            ),
            if (_canCompare && _photo != null) _openButton(context, isNarrow: width < 280),
            if (active != null && metrics.touch)
              ListenableBuilder(
                listenable: active.input,
                builder: (context, _) => active.input.canFinishOutline
                    ? TextButton(
                        key: photosFinishKey,
                        onPressed: active.input.finishOutline,
                        child: const Text('Finish'),
                      )
                    : const SizedBox.shrink(),
              ),
            if (active != null)
              Semantics(
                toggled: active.showsDetails,
                child: button(
                  photosDetailsButtonKey,
                  'Details',
                  Icons.tune_rounded,
                  () => active.showsDetails = !active.showsDetails,
                  color: active.showsDetails ? colors.primary : null,
                ),
              ),
            if (_inFocusView && _photo != null)
              button(photosFitButtonKey, 'Show the whole photo', Icons.fit_screen_rounded, _sight.view.fit),
          ],
        ),
      ),
    );
  }

  // The keyboard gets to Focus view by the canvas's own command.
  Widget _openButton(BuildContext context, {required bool isNarrow}) {
    final metrics = NotedMetrics.of(context);
    const label = 'Compare photos';
    final icon = Icon(Icons.compare_rounded, size: metrics.icon);
    return isNarrow
        ? IconButton(key: photosOpenButtonKey, tooltip: label, icon: icon, onPressed: _compare)
        : TextButton.icon(
            key: photosOpenButtonKey,
            onPressed: _compare,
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

/// Words on a view that has no picture.
class _Said extends StatelessWidget {
  const _Said(this.look, this.text, {required this.isInMiddle});

  final PhotosLook look;
  final String text;
  final bool isInMiddle;

  @override
  Widget build(BuildContext context) => text.isEmpty
      ? const SizedBox.shrink()
      : Align(
          // Over what is marked as little as can be.
          alignment: isInMiddle ? Alignment.center : Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Text(
              text,
              textAlign: TextAlign.center,
              style: look.small.copyWith(color: look.muted, backgroundColor: look.empty),
            ),
          ),
        );
}
