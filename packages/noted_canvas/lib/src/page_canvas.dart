// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io' show FileSystemException;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:noted_core/noted_core.dart';

import 'box_host.dart';
import 'box_pick_list.dart';
import 'box_scroll.dart';
import 'canvas_commands.dart';
import 'canvas_context_menu.dart';
import 'canvas_target_guard.dart';
import 'canvas_controller.dart';
import 'canvas_tool.dart';
import 'canvas_view.dart';
import 'attachment_store.dart';
import 'command_host.dart';
import 'command_toolbar.dart';
import 'export_target.dart';
import 'file_taker.dart';
import 'find_bar.dart';
import 'commands.dart';
import 'geometry.dart';
import 'import_target.dart';
import 'new_box_place.dart';
import 'noted_colors.dart';
import 'noted_theme.dart';
import 'page_background.dart';
import 'issue_tap_target.dart';
import 'page_ai_merge.dart';
import 'noted_link_host.dart';
import 'page_find.dart';
import 'page_issues_dialog.dart';
import 'toolbar_layout.dart';
import 'toolbar_placeholders.dart';
import 'type_to_start.dart';

/// Auto-pan during a tool session: the edge zone, in screen pixels.
const double autoPanEdge = 40;

/// The outer part of [autoPanEdge] in which a pen or a finger pans also toward
/// a side where the page has nothing further, if the canvas meets the edge of
/// the window there.
const double autoPanTouchBand = 16;

/// Auto-pan speed (screen pixels per second) at the very edge, and the cap
/// once the pointer is far past it.
const double autoPanSpeedAtEdge = 600;
const double autoPanMaxSpeed = 3000;

/// Said when ink starts in the encrypted box the user is working in (0024).
const String inkInPrivateBoxNotice =
    'Handwriting can\'t be encrypted yet, so nothing was drawn. To draw over this box, lock it first.';

/// A page's freeform canvas (0002, 0003).
///
/// Built on [InteractiveViewer] for the transform, with its own pan and zoom
/// gestures switched off. All view changes go through [CanvasGeometry], so
/// pan bounds and zoom limits are enforced in one place. Input, with the
/// select/type tool (0033):
/// - click empty canvas: new note box (0015)
/// - wheel: scroll; Shift+wheel: scroll sideways; Ctrl+wheel: zoom
/// - middle-drag or two-finger touchpad: pan; pinch: zoom
/// - two fingers on a touch screen: pan and pinch-zoom around the fingers
///   (one finger does what the tool does, 0033)
/// - drag a box's grip to move it, its edges to resize it
///
/// With a module's canvas tool active (0033: the tool decides what input
/// does, not the device), every pointer except the middle button goes to
/// the tool and boxes receive none; wheel, Ctrl+wheel, middle-drag and the
/// touchpad still pan and zoom.
class PageCanvas extends StatefulWidget {
  const PageCanvas({
    super.key,
    required this.controller,
    this.tools,
    this.readOnly = false,
    this.toolbar = contextualToolbarLayout,
    this.findRequests,
    this.revealRequests,
    this.extraCommands,
    this.attachments,
    this.disallowedTypes = const {},
    this.aiMerge,
    this.unlockToKeep,
    this.issueSilence,
    this.boxTypeName,
    this.snapshotLabel,
    this.onCommandsChanged,
    this.sidePanel,
    this.overlayPanel,
    this.header,
    this.notices = const [],
    this.footer,
    this.contextMenuStyle = ContextMenuStyle.list,
    this.onExportBox,
  });

  final CanvasController controller;

  /// Host only. Exports the selected box (the File menu's Export…): the
  /// canvas registers `canvas.exportBox` only while this is set. It is given
  /// this canvas's state, which holds the page and its controller.
  final Future<void> Function(PageCanvasState canvas)? onExportBox;

  /// Host only. How the canvas's context menus are drawn; the radial ring
  /// opens only for a mouse press, the list for everything else.
  final ContextMenuStyle contextMenuStyle;

  /// Host only. Called after the frame in which this canvas made a new
  /// command registry (the page, the tool selection or the allowed box types
  /// changed), and with null in the frame after the canvas is disposed. The
  /// replaced registry is disposed one frame after the call, so a holder
  /// never reads a disposed one.
  final ValueChanged<CommandRegistry?>? onCommandsChanged;

  /// Host only. A panel built with this canvas's live registry, shown right of
  /// the canvas and below the toolbar; null shows none.
  final Widget Function(BuildContext context, CommandRegistry registry)? sidePanel;

  /// Host only. A band between the toolbar and the canvas viewport, in the
  /// canvas column (left of [sidePanel]): the host's page title. Offstage in
  /// Focus view. Null shows none.
  final Widget? header;

  /// Host only. Full-width bands under [header] that say something is wrong
  /// with the page. They stay in Focus view, and one that comes or goes never
  /// moves the canvas in the tree.
  final List<Widget> notices;

  /// Host only. A strip under the canvas, in the canvas column (left of
  /// [sidePanel]): the host's status. Null shows none.
  final Widget? footer;

  /// Host only. A panel drawn over the canvas area (below the toolbar, so the
  /// toolbar stays uncovered), built with the canvas's live registry; null shows
  /// none. It fills the area: it brings its own scrim and position.
  final Widget Function(BuildContext context, CommandRegistry registry)? overlayPanel;

  /// The name of a box type for the list of boxes under a point ("Note"),
  /// or null for a type the app has no name for (it then reads "Unsupported
  /// box", or "Box" for a registered type).
  final String? Function(String typeId)? boxTypeName;

  /// Host only. The label over the saved snapshot of a box this canvas has no
  /// module for, by type; null (also from the function) keeps "Editable on other
  /// devices".
  final String? Function(String typeId)? snapshotLabel;

  /// The page AI's help with conflicts; null never shows the option.
  final PageAiMerge? aiMerge;

  /// Host only. Unlocks an encrypted box before the issue dialog keeps one of
  /// its versions (0020); null disables keeping a version of an encrypted box.
  final ConflictUnlock? unlockToKeep;

  /// Which pages' issue sequences the user silenced during this app run. The
  /// app passes one shared object; without it a page opened again shows its
  /// sequence again.
  final IssueSilence? issueSilence;

  /// Box types this page doesn't allow (module availability per page and
  /// binder). Such a type behaves as a switched-off module here (0035): its
  /// boxes show their saved snapshot read-only, its tools and commands are
  /// disabled, and files for it are refused. Nothing is changed in the page.
  /// A type that isn't a registered, switchable module is ignored: the
  /// always-on type can't be disallowed.
  final Set<String> disallowedTypes;

  /// The page's images and files (Box API 0.7), handed to the modules;
  /// null where the page has none (nothing can be pasted or dropped then).
  final AttachmentStore? attachments;

  /// Asks this canvas to open Find on page (for example from the results of
  /// a search of all pages). A request for another page is left alone; one
  /// for this page is taken (the notifier is set back to null).
  final ValueNotifier<FindRequest?>? findRequests;

  /// Host only. Asks this canvas to select a box and bring it into view (a
  /// box link was opened). A request for another page is left alone; one for
  /// this page is taken (the notifier is set back to null).
  final ValueNotifier<BoxRevealRequest?>? revealRequests;

  /// Commands the app adds to this canvas's registry, so they have shortcuts
  /// and can be placed on the toolbar (for example "Search all pages"). Called
  /// each time the registry is made; the registry owns and disposes them.
  final List<Command> Function()? extraCommands;

  /// The toolbar along the top: which commands it shows, where and when
  /// (one of the built-in [ToolbarStyle] layouts; the app passes the one
  /// chosen in the settings). It is built only from this canvas's
  /// [PageCanvasState.commands].
  ///
  /// Host only: null shows no toolbar at all (a page that is only read).
  final ToolbarArrangement? toolbar;

  /// Show the page without any way to change it: boxes use their module's
  /// read-only view, with no grip, handles or editing; there is no toolbar
  /// and no tool, no box creation on click and no delete or undo keys. Panning
  /// and zooming still work. A controller that is itself read-only
  /// ([CanvasController.readOnly]) gets the same canvas.
  final bool readOnly;

  /// The clipped overlay that shows a tool session's live feedback.
  static const Key overlayKey = ValueKey('PageCanvas.toolOverlay');

  /// The clipped overlay above every box that outlines the box the pick list
  /// points at (dimming the rest) and a selected box that another covers.
  static const Key pickOverlayKey = ValueKey('PageCanvas.pickOverlay');

  /// The strip above a box in Focus view.
  static const Key focusStripKey = ValueKey('PageCanvas.focusStrip');

  /// The active tool, shared across pages. If null the canvas keeps its own.
  final CanvasToolSelection? tools;

  @override
  State<PageCanvas> createState() => PageCanvasState();
}

class PageCanvasState extends State<PageCanvas>
    with SingleTickerProviderStateMixin
    implements ToolContext, CanvasCommandTarget {
  final TransformationController _transform = TransformationController();
  CommandRegistry _commands = CommandRegistry();

  /// The zoom the toolbar was last built with.
  double? _toolbarScale;
  final FocusNode _focus = FocusNode(debugLabel: 'PageCanvas');
  final CanvasToolSelection _ownTools = CanvasToolSelection();
  final _OverlayRepaint _overlay = _OverlayRepaint();

  /// The box the open pick list points at, outlined on the top overlay.
  final ValueNotifier<String?> _pickHighlight = ValueNotifier(null);
  bool _pickOpen = false;

  /// Set when the canvas goes away, turns read-only or gets another controller:
  /// closes an open pick list (it holds this canvas's controller).
  final ValueNotifier<bool> _pickClose = ValueNotifier(false);
  bool _disposedWhileOpen = false;

  /// Counts the stylus pointers that went down and the tool sessions that
  /// started: a touch hold during which it changed was not a plain hold.
  int _inkSerial = 0;

  /// The id of the box the open pick list points at, or null.
  String? get pickHighlightId => _pickHighlight.value;

  // The context menus (section "Context menus" of the canvas design) -------

  /// Set when the canvas goes away, gets another controller or registry, or
  /// the target box goes or changes under an open context menu: the menu
  /// closes and runs nothing. Not the pick list's signal (a read-only flip
  /// doesn't set this one).
  final ValueNotifier<bool> _contextClose = ValueNotifier(false);
  final ValueNotifier<bool> _contextOpen = ValueNotifier(false);
  _ContextSession? _contextSession;
  bool _contextDisposed = false;

  /// Host only. True while a context menu (list or ring) is open: the app
  /// leaves its own keys alone then.
  ValueListenable<bool> get contextMenuOpen => _contextOpen;

  /// Test hook: awaited when a chosen entry's deferred frame arrives, before
  /// its target is checked, so a test can change the world in that window.
  @visibleForTesting
  Future<void> Function()? debugBeforeContextRun;

  /// Pointer events per tool session, for the debug readout.
  final ValueNotifier<_InputStats?> _stats = ValueNotifier(null);

  CanvasView? _view;
  CanvasGeometry? _geometry;
  Rect? _content;
  int? _middlePointer;
  // A touchpad pinch: the zoom the view had when it started, and the
  // two-finger pan applied so far (to move only by what is new).
  double _pinchStartScale = 1;
  Offset _pinchPan = Offset.zero;

  // Touch screens: the fingers down now (canvas-local, in the order they
  // landed), and whether the current touch gesture ever had two. Set until
  // the next pointer goes down; no tool session starts while it is set.
  final Map<int, Offset> _touches = {};
  bool _multiTouch = false;
  // Fingers that landed during a pen stroke or were down when it began: a
  // resting hand. Its lift selects and makes nothing. _upWasPalm is whether
  // the pointer that just lifted was one (the page tap that follows reads it).
  final Set<int> _palmPointers = {};
  bool _upWasPalm = false;
  Offset? _touchFocal;
  double? _touchSpan;
  double? _touchStartScale;

  /// True from the second finger until all fingers lift; boxes stop moving
  /// or resizing under a finger while it is.
  final ValueNotifier<bool> _multiTouchActive = ValueNotifier(false);

  /// Where the mouse last was over the canvas, null when it is elsewhere.
  Offset? _hover;
  ToolSession? _session;
  int? _sessionPointer;
  PointerEvent? _lastToolEvent;
  Duration _sampleTime = Duration.zero;

  /// Everything the view has shown during the current tool session; pan
  /// bounds include it, so auto-pan can reach new space.
  Rect? _sessionArea;
  Ticker? _autoPan;
  Duration _lastTick = Duration.zero;

  CanvasController get _c => widget.controller;
  bool get _readOnly => widget.readOnly || _c.readOnly;
  CanvasToolSelection get _tools => widget.tools ?? _ownTools;

  @override
  CanvasToolSelection get tools => _tools;

  @override
  bool get isReadOnly => _readOnly;

  @override
  Future<void> Function()? get exportBoxHandler {
    final h = widget.onExportBox;
    return h == null ? null : () => h(this);
  }

  @override
  void focusCanvas() => _focus.requestFocus();

  // Whether the letters that pick a tool work. Off from the start and whenever
  // the keyboard leaves the page (for the title, a menu, a dialog): it comes back
  // by itself, and words typed then would pick a tool unseen. A press on the page,
  // Tab to it, Escape out of a box or a picked tool turns them on.
  bool _toolLetters = false;
  FocusNode? _focusSeen;

  // Whether [node] is the canvas or in one of its boxes, not in its header, a
  // panel or the find bar.
  bool _onPage(FocusNode? node) {
    if (node == null) return false;
    if (node == _focus) return true;
    final at = node.context;
    return at != null && at.mounted && at.findAncestorWidgetOfExactType<BoxHost>() != null;
  }

  void _focusMoved() {
    final now = FocusManager.instance.primaryFocus;
    // The window is behind another one: the focus comes back where it was.
    if (now == _focusSeen || now == FocusManager.instance.rootScope) return;
    if (_handingOver && now == _focus.enclosingScope) return;
    if (now != _focus) _endTypingUnmade();
    final was = _pageHadFocus;
    _focusSeen = now;
    _pageHadFocus = _onPage(now);
    if (!_pageHadFocus) {
      if (was) _toolLetters = false;
      return;
    }
    final keys = HardwareKeyboard.instance.logicalKeysPressed;
    if (keys.contains(LogicalKeyboardKey.tab) || (was && keys.contains(LogicalKeyboardKey.escape))) {
      _toolLetters = true;
    }
  }

  bool _pageHadFocus = false;

  // True while an insert passes the keyboard through the scope: it hasn't left
  // the page then.
  bool _handingOver = false;

  // The box selected at the last change.
  String? _lastSelected;

  // The inserted box a user who went on while it was made keeps the keyboard
  // from, until the selection moves on.
  String? _wentOnFrom;

  // A box selected while the keyboard is outside the page (a picture just added
  // from the toolbar, with the page list focused) gets the keys: Delete, Escape
  // and Ctrl+Z are meant for it. A box that opens takes them itself, and a field
  // being typed in or a dialog keeps them.
  void _followSelection() {
    final id = _c.selectedId;
    if (id == _lastSelected) return;
    _lastSelected = id;
    if (id != _wentOnFrom) _wentOnFrom = null;
    if (id == null || _onPage(FocusManager.instance.primaryFocus)) return;
    final c = _c;
    // Asked for before the new box is built, so an editor that asks too wins.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(c, _c) || c.selectedId != id || _wentOnFrom == id) return;
      if (_onPage(FocusManager.instance.primaryFocus) || _fieldOwnsKey()) return;
      if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
      _focus.requestFocus();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  @override
  AttachmentStore? get attachments => widget.attachments;

  /// The page point in the middle of the view. In Focus view, of the page's
  /// view that comes back: what is inserted there is seen.
  Offset? get _viewCentre {
    final v = _pageView ?? _view;
    final g = _geometry;
    if (v == null || g == null) return null;
    return v.toWorld(g.viewport.center(Offset.zero));
  }

  /// The middle of the view, for a module's insert command. It is remembered: a
  /// box centred on it was meant for the view, not for a point the user chose,
  /// so [_placeInserted] finds it a free place.
  @override
  Offset? get viewCentre => _centreGiven = _viewCentre;

  Offset? _centreGiven;

  // New boxes are moved clear of the ones there, but not on a managed page: its
  // layout does the placing (0276).
  bool get _placesFreely => !_c.page.meta.isManaged;

  // [CanvasController.placeInserted]: a box a command centred in the view goes
  // to a free place, and the view follows it there.
  Bounds _placeInserted(BoxRecord box) {
    final at = box.bounds;
    final given = _centreGiven;
    // A tool's box is where its strokes are.
    if (given == null || !_placesFreely || _c.isInteracting) return at;
    // Modules round the corner to whole units.
    if ((at.rect.center - given).distance > 1) return at;
    final free = freePlaceFor(_c.page, at, view: _seenSize);
    if (free != at || _startsOutside(free)) _panTo(box.id);
    return free;
  }

  // A new note in the middle of the view, or the nearest free place, open for
  // typing.
  void _insertNote() {
    final (at, free) = _newNotePlace();
    if (at == null || free == null || _readOnly) return;
    final box = _c.createBoxAt(free);
    if (free != at) _panTo(box.id);
  }

  // Where a new note was meant to go (the middle of the view) and where it goes.
  (Bounds?, Bounds?) _newNotePlace() {
    final centre = _viewCentre;
    if (centre == null) return (null, null);
    final at = Bounds(centre.dx - newBoxWidth / 2, centre.dy - newBoxHeight / 2, newBoxWidth, newBoxHeight);
    return (at, _placesFreely ? freePlaceFor(_c.page, at, view: _seenSize) : at);
  }

  // Typing starts a note (0318) ----------------------------------------------

  // Set from [typeToStart] until the note's editor has what was typed, or the
  // user went elsewhere; with the page it was typed on.
  TypeToStart? _typing;
  CanvasController? _typingOn;
  AppLifecycleListener? _typingLifecycle;

  // The note made for what is typed, until its editor takes the text.
  String? _typingBox;
  bool _makingTyped = false;

  // The note's editor waits for a composition that started before it connected.
  bool _openAfterComposing = false;

  // What is being composed before there is a note, as the note it will be: shown
  // as its module shows it, and not in the page.
  BoxRecord? _typedPreview;

  // A press that made a note of a composition makes no second note.
  bool _keptByPress = false;

  // The note that press was on, as its preview: a click opens it.
  String? _pressedPreview;

  bool get _canTypeToStart {
    final type = _c.modules.defaultTypeId;
    final module = type == null ? null : _c.modules.moduleFor(type);
    return module != null &&
        !_readOnly &&
        !_focusOn &&
        _tools.active == null &&
        module.hostDataForTypedText('') != null &&
        !_off.contains(type) &&
        !_c.disallowedTypes.contains(type) &&
        (ModalRoute.of(context)?.isCurrent ?? true);
  }

  /// Host only. The page was just named: the canvas has the keyboard, and the
  /// first character typed makes a note, where Insert > Note would (0318).
  /// Nothing is added to the page before that. A click, a selection, a tool,
  /// Escape or the keyboard leaving the canvas ends it; what an input method
  /// was still composing then becomes a note, except on Escape.
  void typeToStart() {
    _endTyping();
    if (!_canTypeToStart) return;
    _c.select(null);
    _focus.requestFocus();
    final typing = TypeToStart(onText: _typed, onClosed: _endTyping)..attach(context);
    _typing = typing;
    _typingOn = _c;
    // A press anywhere, not only where it moves the focus.
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pressedWhileTyping);
    // A window that loses the focus may lose the composition.
    _typingLifecycle = AppLifecycleListener(
      onInactive: () {
        if (_typedPreview != null) _endTyping();
      },
    );
    _placeInput();
  }

  Object? _typedData(String text) => _c.modules.defaultModule.hostDataForTypedText(text);

  void _typed() {
    final typing = _typing;
    if (typing == null) return;
    final composing = typing.composing;
    final data = _typedData(typing.text);
    if (data == null) return _endTyping(keep: false);
    final id = _typingBox;
    if (id != null) {
      // The box holds the text while its editor isn't there yet.
      _makingTyped = true;
      _c.commit(id, data);
      _makingTyped = false;
      if (composing) {
        if (!_openAfterComposing && _c.takeAutofocus(id)) _openAfterComposing = true;
      } else if (_openAfterComposing) {
        _openAfterComposing = false;
        openBox(id);
        _limitTyping(id);
      }
      return;
    }
    if (!composing && typing.text.isEmpty) return _showPreview(null);
    if (!_canTypeToStart) return _endTyping(keep: false);
    var box = _typedPreview;
    final first = box == null;
    if (box == null) {
      final at = _newNotePlace().$2;
      if (at == null) return _endTyping(keep: false);
      box = _c.newTypedBox(at, data);
    } else {
      box = _c.withTypedData(box, data);
    }
    if (composing) {
      _showPreview(_c.laidOut(box));
      if (first) _showTyped();
      return;
    }
    _showPreview(null);
    _makingTyped = true;
    _c.addTypedBox(box, open: true);
    _makingTyped = false;
    final made = box.id;
    _typingBox = made;
    _c.offerTypedText(made, () {
      final text = typing.text;
      _endTyping(taken: true);
      return text;
    });
    // Until its editor has the keyboard, no key is the canvas's.
    FocusManager.instance.addEarlyKeyEventHandler(_keyBeforeEditor);
    if (first) _showTyped(made);
    _limitTyping(made);
  }

  void _showPreview(BoxRecord? box) {
    final on = _typingOn;
    // A page about to be saved and left takes the composition in first.
    box == null ? on?.removeEditorCommit(_endTyping) : on?.addEditorCommit(_endTyping);
    if (box == null && _typedPreview == null) return;
    setState(() => _typedPreview = box);
  }

  // Brings the note being typed into view: its left edge, where the text
  // starts, when it is wider than the view.
  void _showTyped([String? id]) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final bounds = id == null ? _typedPreview?.bounds : _c.page.node(id)?.bounds;
      if (bounds != null) _panToRect(bounds.rect);
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  // Where the input method shows its candidates: under the note's text.
  void _placeInput() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final area = _areaKey.currentContext?.findRenderObject();
      final v = _view;
      final at = _typedPreview?.bounds ?? _newNotePlace().$2;
      if (!mounted || area is! RenderBox || v == null || at == null) return;
      final height = newBoxHeight * v.scale;
      _typing?.place(area, v.toScreen(at.rect.bottomLeft) - Offset(0, height) & Size(1, height));
    });
  }

  // A measurement of the preview's view.
  void _measuredPreview(Bounds bounds) {
    final box = _typedPreview;
    if (mounted && box != null) setState(() => _typedPreview = box.withBounds(bounds));
  }

  /// Ends it. With [keep], a composition under way becomes a note on the page it
  /// was typed on, one undo step; [later] when the tree or a controller's
  /// listeners are being told.
  void _endTyping({bool keep = true, bool later = false, bool taken = false}) {
    final typing = _typing;
    if (typing == null) return;
    final on = _typingOn!;
    final shown = _typedPreview != null;
    final box = keep && typing.composing ? _typedPreview : null;
    _typing = null;
    _typingOn = null;
    _typedPreview = null;
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pressedWhileTyping);
    FocusManager.instance.removeEarlyKeyEventHandler(_keyBeforeEditor);
    _typingLifecycle?.dispose();
    _typingLifecycle = null;
    on.removeEditorCommit(_endTyping);
    if (_typingBox != null && !taken) on.dropTypedText();
    _typingBox = null;
    _openAfterComposing = false;
    typing.close();
    void add() {
      if (box != null) on.addTypedBox(box, open: false);
    }

    later ? scheduleMicrotask(add) : add();
    if (!later && mounted && shown) setState(() {});
  }

  // Unless the note is already made and its editor about to take over. One that
  // waits for a composition holds the text, and must not keep the keys.
  void _endTypingUnmade() {
    if (_typingBox == null || _openAfterComposing) _endTyping();
  }

  void _pressedWhileTyping(PointerEvent event) {
    if (event is! PointerDownEvent) return;
    final box = _typedPreview;
    final area = _areaKey.currentContext?.findRenderObject();
    final v = _view;
    _keptByPress = box != null;
    if (box != null && v != null && area is RenderBox) {
      if (box.bounds.rect.contains(v.toWorld(area.globalToLocal(event.position)))) _pressedPreview = box.id;
    }
    _endTypingUnmade();
  }

  // The editor takes the text within a frame; one that never does must not keep
  // the keys.
  void _limitTyping(String id) {
    final binding = SchedulerBinding.instance;
    void after(int frames) {
      binding.addPostFrameCallback((_) {
        if (frames > 0) return after(frames - 1);
        if (mounted && _typingBox == id && !_openAfterComposing) _endTyping();
      });
      binding.scheduleFrame();
    }

    after(3);
  }

  KeyEventResult _keyBeforeEditor(KeyEvent event) {
    final typing = _typing;
    if (typing == null) return KeyEventResult.ignored;
    // The text input's: the input method's keys, text and Enter.
    final key = event.logicalKey;
    if (typing.composing ||
        event is KeyUpEvent ||
        _isTyping(event) ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        _modifierKeys.contains(key)) {
      return KeyEventResult.skipRemainingHandlers;
    }
    // The caret is at the end.
    if (key == LogicalKeyboardKey.backspace) typing.deleteBack();
    return KeyEventResult.handled;
  }

  static final Set<LogicalKeyboardKey> _modifierKeys = {
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.capsLock,
  };

  // Ends it when the page or the selection no longer is what it was for.
  void _checkTyping() {
    if (_typing == null || _makingTyped) return;
    final id = _typingBox;
    final gone = id == null
        ? _c.selectedId != null || _c.multiSelection.isNotEmpty
        : _c.selectedId != id || _c.page.node(id) == null;
    if (_readOnly || gone) _endTyping(keep: !_readOnly, later: true);
  }

  // Whether [event] is text for the note to come, not a key of the canvas:
  // AltGr (Ctrl+Alt on Windows) and macOS's Option type characters too.
  static bool _isTyping(KeyEvent event) {
    final c = event.character;
    if (c == null || c.isEmpty || c.codeUnitAt(0) < 0x20 || c.codeUnitAt(0) == 0x7f) return false;
    final k = HardwareKeyboard.instance;
    if (k.isMetaPressed) return false;
    if (k.isControlPressed) return k.isAltPressed;
    return !k.isAltPressed || defaultTargetPlatform == TargetPlatform.macOS;
  }

  final Map<String, VoidCallback> _openers = {};

  /// Does with box [id], just added, what Enter on its strip does: its editor
  /// takes the focus, or a box without one is selected. Waits until the box is
  /// built and has taken the focus itself, if it does. Nothing happens if by then
  /// it is no longer the selected box, a dialog is open, or the user went on
  /// while the box was made.
  void openBox(String id) {
    final c = _c;
    final binding = SchedulerBinding.instance;
    binding.addPostFrameCallback((_) {
      binding.addPostFrameCallback((_) {
        if (!mounted || !identical(c, _c) || _readOnly || c.selectedId != id || _wentOnFrom == id) return;
        if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
        _openers[id]?.call();
      });
      binding.scheduleFrame();
    });
    binding.scheduleFrame();
  }

  // A box the keyboard opened comes into view; one already in view, or that
  // covers it, leaves the view alone.
  void _showOpened(String id) {
    final (g, v, rect) = (_geometry, _view, _c.page.node(id)?.bounds?.rect);
    if (g == null || v == null || rect == null) return;
    final screen = Rect.fromPoints(v.toScreen(rect.topLeft), v.toScreen(rect.bottomRight));
    final view = Offset.zero & g.viewport;
    final fits = screen.width <= view.width && screen.height <= view.height;
    if (fits || !screen.overlaps(view)) _panTo(id);
  }

  // Whether the start of a box at [b] is left of or above the view: one larger
  // than the view, centred in it.
  bool _startsOutside(Bounds b) {
    final at = _view?.toScreen(b.rect.topLeft);
    return at != null && (at.dx < 0 || at.dy < 0);
  }

  // How much of the page the view shows, in page units.
  Size get _seenSize {
    final v = _view, g = _geometry;
    return v == null || g == null ? Size.zero : g.viewport / v.scale;
  }

  /// After the next frame, pans by the least that shows box [id] (its start, if
  /// it is larger than the view). The zoom stays.
  void _panTo(String id) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      final rect = mounted ? _c.page.node(id)?.bounds?.rect : null;
      if (rect != null) _panToRect(rect);
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  void _panToRect(Rect box) {
    if (_focusOn) return;
    final rect = box.inflate(canvasChromePadding);
    double axis(double start, double end, double extent) {
      if (start < 0 || end - start > extent) return -start;
      return end > extent ? extent - end : 0;
    }

    _setView((g, v) {
      final a = v.toScreen(rect.topLeft), b = v.toScreen(rect.bottomRight);
      return g.pan(v, Offset(axis(a.dx, b.dx, g.viewport.width), axis(a.dy, b.dy, g.viewport.height)));
    });
  }

  @override
  Future<void> insertFiles(List<IncomingFile> files, {Offset? at}) async {
    final target = _pasteTarget(at);
    if (target == null || files.isEmpty) return;
    await _insertFilesInto(target, _handOver(target, files));
  }

  /// What a paste or drop keeps from the moment it starts to the last box it
  /// makes: the controller object, its page, the store, and the point. A page
  /// opened meanwhile must not get the boxes (they would show files of the
  /// other page's folder). With [drop] the files are dropped at [at], so on the
  /// page the box there may take them.
  _PasteTarget? _pasteTarget(Offset? at, {bool drop = false}) {
    final store = widget.attachments;
    if (store == null || _readOnly) return null;
    final centre = _viewCentre;
    return _PasteTarget(
      _c,
      _c.page.id,
      store,
      at ?? centre ?? Offset.zero,
      _off,
      _takerAt(drop ? at : null),
      Zone.current[_startKey] as _Keyboard? ?? _keyboardNow(),
      inView: at == null && centre != null && _placesFreely,
    );
  }

  /// The box whose file taker is asked: the one in Focus view, else the topmost
  /// box under the page point [dropped] (never one below it), or null. A box
  /// that reads its files itself is asked for a drop in Focus view only.
  _BoxTaker? _takerAt(Offset? dropped) {
    final id = _c.focusViewId ?? (dropped == null ? null : nodesAtPoint(_c.page, dropped).firstOrNull);
    final taker = id == null ? null : _c.fileTakerOf(id);
    if (taker == null || !_canTakeFiles(id!)) return null;
    final bool reads;
    try {
      reads = taker.readsFiles;
    } on Object catch (e) {
      debugPrint('A file taker failed: ${e.runtimeType}');
      return null;
    }
    if (reads && (dropped == null || _c.focusViewId != id)) return null;
    return (boxId: id, taker: taker, reads: reads);
  }

  /// Whether box [id] can be changed here: not sealed, its module on, its type
  /// allowed and its data version one the codec reads.
  bool _canTakeFiles(String id) {
    final box = _c.page.node(id);
    return box is BoxRecord && !box.isSealed && !_off.contains(box.typeId) && _c.canFocusView(id);
  }

  /// Whether [t] still holds, and the box that takes its files, if any, still
  /// has the same taker and can still be changed.
  bool _takerHolds(_PasteTarget t) {
    if (!_pasteHolds(t)) return false;
    final to = t.taker;
    return to == null || (identical(_c.fileTakerOf(to.boxId), to.taker) && _canTakeFiles(to.boxId));
  }

  /// Gives [target]'s file taker the [files] it takes, as one batch, and
  /// returns the others. They are in memory, so there is nothing to wait for.
  List<IncomingFile> _handOver(_PasteTarget target, List<IncomingFile> files) {
    final taker = target.taker?.taker;
    if (target.taker?.reads ?? false) {
      unawaited(
        _takeOffered(target, taker!, [
          for (final f in files) OfferedFile(f.name, length: f.bytes.length, read: () async => f.bytes),
        ]),
      );
      return const [];
    }
    final batch = taker == null ? null : _BatchMaker.of(taker);
    if (taker == null || batch == null) return files;
    final rest = <IncomingFile>[];
    for (final f in files) {
      _takesFile(taker, f.name) ? batch.add(f) : rest.add(f);
    }
    if (rest.length < files.length) _giveBatch(target, taker, batch);
    return rest;
  }

  /// Whether [taker] takes a file called [name]; one that throws doesn't.
  bool _takesFile(FileTaker taker, String name) {
    try {
      return taker.takesFile(name);
    } on Object catch (e) {
      debugPrint('A file taker failed: ${e.runtimeType}');
      return false;
    }
  }

  /// Hands [batch] over. A taker that throws doesn't stop the files it
  /// declined; the user is told once.
  void _giveBatch(_PasteTarget target, FileTaker taker, _BatchMaker batch) {
    try {
      taker.takeFiles(batch.batch);
    } on Object catch (e) {
      debugPrint('A file taker failed: ${e.runtimeType}');
      target.store.notify('The files could not be added to the box.');
    }
  }

  /// Host only. Offers [files] to the file taker of the box [target] was
  /// captured for, before an import, and returns those to import as usual: the
  /// ones it declined, or all of them if there is no taker. Each name is asked
  /// for first; a file it takes is read only if its size is within the taker's
  /// limits. A box that reads its files itself gets them all unread.
  ///
  /// The target, the box and the taker are checked after every wait. If they no
  /// longer hold, nothing is handed over, the user is told once and nothing is
  /// left to import.
  Future<List<T>> offerFiles<T extends UnreadFile>(ImportTarget target, List<T> files) async {
    final paste = target.wrapped as _PasteTarget;
    final to = paste.taker;
    final taker = to?.taker;
    if (taker == null || files.isEmpty) return files;
    if (to!.reads) {
      await _offerUnread(paste, to, files);
      return const [];
    }
    List<T> stop() {
      paste.store.notify(importStoppedNotice);
      return const [];
    }

    // The command's open dialog was a wait too.
    if (!_takerHolds(paste)) return stop();
    final batch = _BatchMaker.of(taker);
    if (batch == null) return files;
    final accepted = <T>[];
    final rest = <T>[];
    for (final f in files) {
      (_takesFile(taker, f.name) ? accepted : rest).add(f);
    }
    if (accepted.isEmpty) return rest;
    for (final f in accepted) {
      try {
        final size = await f.length();
        if (!_takerHolds(paste)) return stop();
        if (!batch.admits(f.name, size)) continue;
        final bytes = await f.read();
        if (!_takerHolds(paste)) return stop();
        // Checked again: the file may have grown since its size was asked.
        batch.add(IncomingFile(f.name, bytes));
      } on Object catch (e) {
        debugPrint('Reading a file for a box failed: ${e.runtimeType}');
        if (!_takerHolds(paste)) return stop();
        batch.unreadable.add(f.name);
      }
    }
    _giveBatch(paste, taker, batch);
    return rest;
  }

  /// [offerFiles] for a box that reads its files itself. All or none: files can
  /// belong together (a shapefile's parts), so one whose size can't be had
  /// keeps the rest out too, and is named.
  Future<void> _offerUnread(_PasteTarget paste, _BoxTaker to, List<UnreadFile> files) async {
    final offered = <OfferedFile>[];
    for (final f in files) {
      try {
        offered.add(OfferedFile(f.name, length: await f.length(), read: f.read));
      } on Object catch (e) {
        debugPrint('Reading the size of a dropped file failed: ${e.runtimeType}');
        final why = f.isFolder ? 'is a folder' : 'could not be read';
        paste.store.notify('"${f.name}" $why. Nothing was added.');
        return;
      }
    }
    // The box may have left Focus view, or the page changed, meanwhile.
    if (!_takerHolds(paste) || _c.focusViewId != to.boxId) {
      paste.store.notify(importStoppedNotice);
      return;
    }
    await _takeOffered(paste, to.taker, offered);
  }

  /// Hands unread [files] over; a failure is told.
  Future<void> _takeOffered(_PasteTarget target, FileTaker taker, List<OfferedFile> files) async {
    try {
      await taker.takeOffered(files);
    } on Object catch (e) {
      debugPrint('A file taker failed: ${e.runtimeType}');
      target.store.notify('The files could not be added.');
    }
  }

  // Where [box], made of a file, goes: its corner at [point], if the user chose
  // one. In the middle of the view the first box is centred on [point], and
  // each goes to a free place; the view follows the first one there.
  BoxRecord _placeFile(_PasteTarget t, Offset point, BoxRecord box) {
    final size = box.bounds;
    if (!t.inView) return box;
    final first = !t.placed;
    t.placed = true;
    final at = Bounds(
      first ? point.dx - size.width / 2 : point.dx,
      first ? point.dy - size.height / 2 : point.dy,
      size.width,
      size.height,
    );
    final free = freePlaceFor(t.controller.page, at, view: _seenSize);
    if (first && (free != at || _startsOutside(free))) _panTo(box.id);
    return box.withBounds(free);
  }

  bool _pasteHolds(_PasteTarget t) =>
      mounted &&
      // A page that was left is closed before the next frame takes its canvas away.
      !t.controller.isDisposed &&
      identical(_c, t.controller) &&
      _c.page.id == t.pageId &&
      identical(widget.attachments, t.store) &&
      !_readOnly;

  /// Stores each file in [target]'s own store and adds its box to [target]'s
  /// page. Before each file is stored and again before each box is added, the
  /// target is checked: if it no longer holds, nothing more is stored or
  /// added (what is stored stays unreferenced in the original page's folder)
  /// and the user is told once.
  Future<void> _insertFilesInto(_PasteTarget target, List<IncomingFile> files) async {
    final store = target.store;
    var point = target.point;
    String? last;
    var stopped = false;
    for (final f in files) {
      if (!_pasteHolds(target)) {
        stopped = true;
        break;
      }
      // The module is chosen under the types allowed when the paste started; if
      // it was disallowed since, the paste stops (no other module takes the file).
      final module = target.controller.modules.moduleForFile(f, exclude: target.off);
      if (module == null) continue;
      if (_off.contains(module.codec.typeId)) {
        stopped = true;
        break;
      }
      (Object?, Size)? made;
      try {
        made = await module.hostCreateFromFile(f, store);
      } on FileSystemException {
        // No copy could be stored: no box, so none points at a missing file.
        // The other files still go in. A page closed meanwhile refuses the
        // file: that is the stop, not a folder problem.
        if (!_pasteHolds(target)) {
          stopped = true;
          break;
        }
        store.notify('"${f.name}" could not be added: the page\'s folder could not be written.');
        continue;
      }
      if (made == null) continue;
      if (!_pasteHolds(target) || _off.contains(module.codec.typeId)) {
        stopped = true;
        break;
      }
      final (data, size) = made;
      final codec = module.codec;
      final box = _placeFile(
        target,
        point,
        commitBox(
          createBox(
            codec,
            Bounds(point.dx, point.dy, size.width, size.height),
            device: _c.deviceName,
          ),
          codec,
          data,
          device: _c.deviceName,
        ).withFixedHeight(true),
      );
      _known.add(box.id);
      _c.insertBox(box);
      last = box.id;
      point = Offset(box.bounds.x, box.bounds.y + size.height + newBoxGap);
    }
    if (stopped) {
      store.notify(
        'The paste stopped; nothing was added to another page.',
      );
    }
    // Here, not as the selection changes: the last file may have made no box.
    if (last != null && _pasteHolds(target)) {
      _c.select(last);
      _keyboardToInserted(target.start);
    }
  }

  /// Host only. Captures where an import goes, before anything is asked or
  /// read: the controller, page, store, the page point [at] (the middle of
  /// the view if null) and the disallowed types. Null on a page that can't
  /// be changed or has no store. [ImportTarget.holds] says whether it still
  /// does. A non-null [at] is where files were dropped: on the page the box
  /// there may take them ([offerFiles]).
  ImportTarget? captureImportTarget(Offset? at) {
    final t = _pasteTarget(at, drop: true);
    if (t == null) return null;
    return ImportTarget.internal(
      wrapped: t,
      pageId: t.pageId,
      store: t.store,
      point: t.point,
      disallowed: Set.unmodifiable(t.off),
      check: () => _pasteHolds(t),
      hasTaker: t.taker != null,
      takerReadsFiles: t.taker?.reads ?? false,
    );
  }

  /// Host only. The page this canvas shows now, for an export: its controller
  /// (the box records the editor has committed), attachment store and
  /// disallowed box types. Taken again before the bytes are made, so a box
  /// deleted or disallowed meanwhile is found.
  ExportTarget captureExportTarget() {
    final c = _c;
    final id = c.page.id;
    final store = widget.attachments;
    return ExportTarget.internal(
      controller: c,
      pageId: id,
      store: store,
      disallowed: Set.unmodifiable(_off),
      check: () => mounted && identical(_c, c) && c.page.id == id && identical(widget.attachments, store),
    );
  }

  /// Host only (not on [CommandHost]: its `insertFiles` is Box API 0.7).
  /// Makes a box of the module [module] (a type id; null picks by file, as
  /// [insertFiles] does) for each of [files], in [target]'s page. A module
  /// whose box grows with its content (the note) isn't given a fixed height
  /// and its boxes go side by side, 24 px apart, left to right from
  /// [ImportTarget.point]; other boxes are stacked downward by their sizes.
  /// Files are stored through [storeVia] if given (a wrapper of the page's own,
  /// for an import that forces the folder), else the target's store.
  /// [target] moves on past what was placed.
  ///
  /// As a paste does, it checks the target before each file is stored and
  /// before each box is added; when it no longer holds, nothing more is
  /// stored or added and the user is told once, with [stopNotice].
  Future<ImportInsert> insertImportInto(
    ImportTarget target,
    List<IncomingFile> files, {
    String? module,
    String stopNotice = importStoppedNotice,
    AttachmentStore? storeVia,
  }) async {
    final paste = target.wrapped as _PasteTarget;
    final store = paste.store;
    final fixed = module == null ? null : paste.controller.modules.moduleFor(module);
    if (module != null && (fixed == null || paste.off.contains(module))) {
      return const ImportInsert(refused: true);
    }
    var point = target.point;
    String? last;
    var added = 0;
    var stopped = false;
    final failed = <String>[];
    final unwritable = <String>[];
    for (final f in files) {
      if (!target.holds) {
        stopped = true;
        break;
      }
      final m = fixed ?? paste.controller.modules.moduleForFile(f, exclude: paste.off);
      if (m == null) {
        failed.add(f.name);
        continue;
      }
      if (_off.contains(m.codec.typeId)) {
        stopped = true;
        break;
      }
      (Object?, Size)? made;
      try {
        made = await m.hostCreateFromFile(f, storeVia ?? store);
      } on FileSystemException {
        if (!target.holds) {
          stopped = true;
          break;
        }
        unwritable.add(f.name);
        continue;
      }
      if (made == null) {
        if (!target.holds) {
          stopped = true;
          break;
        }
        failed.add(f.name);
        continue;
      }
      if (!target.holds || _off.contains(m.codec.typeId)) {
        stopped = true;
        break;
      }
      final (data, size) = made;
      final codec = m.codec;
      final grows = codec.sizing == BoxSizing.growsWithContent;
      var box = commitBox(
        createBox(codec, Bounds(point.dx, point.dy, size.width, size.height), device: _c.deviceName),
        codec,
        data,
        device: _c.deviceName,
      );
      if (!grows) box = box.withFixedHeight(true);
      box = _placeFile(paste, point, box);
      _known.add(box.id);
      _c.insertBox(box);
      added++;
      last = box.id;
      final at = Offset(box.bounds.x, box.bounds.y);
      point = grows ? at.translate(size.width + _importGap, 0) : at.translate(0, size.height + newBoxGap);
    }
    target.point = point;
    if (stopped) store.notify(stopNotice);
    if (last != null && target.holds) {
      _c.select(last);
      _keyboardToInserted(paste.start);
    }
    return ImportInsert(added: added, failed: failed, unwritable: unwritable, stopped: stopped);
  }

  /// Gap between the note boxes of one import, in page units.
  static const double _importGap = 24;

  /// Boxes for [files] to the right of box [boxId], top-aligned with it. The
  /// box asked for new boxes, so no file taker is asked.
  void _insertFilesBeside(String boxId, List<IncomingFile> files) {
    final b = _c.page.node(boxId)?.bounds;
    final target = _pasteTarget(b == null ? null : Offset(b.x + b.width + newBoxGap * 1.5, b.y));
    if (target == null || files.isEmpty) return;
    unawaited(_insertFilesInto(target, files));
  }

  @override
  Future<bool> pasteFiles() {
    final h = _hover;
    return pasteFilesAt(h == null || _focusOn ? null : _view?.toWorld(h));
  }

  /// Host only. Pastes the clipboard's files at the page point [at] (the
  /// middle of the view if null). The target (controller, page, store, point)
  /// is taken before the clipboard is read, and checked again before every
  /// box: a page opened meanwhile gets nothing (the paste target of the
  /// context menu's design, R-1). False if there was nothing to paste.
  Future<bool> pasteFilesAt(Offset? at) async {
    final target = _pasteTarget(at);
    if (target == null) return false;
    final files = await FileClipboard.read();
    if (files.isEmpty) return false;
    if (!_takerHolds(target)) {
      target.store.notify('The paste stopped; nothing was added to another page.');
      return false;
    }
    await _insertFilesInto(target, _handOver(target, files));
    return true;
  }

  /// Find on page for the open page (the find bar's model), for tests and
  /// the app shell.
  PageFind get find => _find;

  late PageFind _find;
  final FocusNode _findFocus = FocusNode(debugLabel: 'FindBar');

  @override
  bool get isFindOpen => _find.isOpen;

  @override
  void openFind() => _find.open();

  @override
  void closeFind() {
    final hadFocus = _findFocus.hasFocus;
    _find.close();
    if (hadFocus) _focus.requestFocus();
  }

  @override
  void stepFind(int delta) => _find.step(delta);

  PageFind _makeFind() =>
      PageFind(page: () => _c.page, onReveal: _revealBox);

  void _takeFindRequest() {
    final r = widget.findRequests?.value;
    if (r == null || r.pageId != _c.page.id) return;
    widget.findRequests!.value = null;
    // After the first layout, so the view can be moved.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) _find.open(text: r.text, boxId: r.boxId, occurrence: r.occurrence);
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  void _takeRevealRequest() {
    final r = widget.revealRequests?.value;
    if (r == null || r.pageId != _c.page.id) return;
    widget.revealRequests!.value = null;
    // After the first layout, so the view can be moved.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _c.page.node(r.boxId) == null) return;
      _c.select(r.boxId);
      _revealBox(r.boxId);
      _focus.requestFocus();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  /// Brings the box [id] into view: scrolls to it, and zooms out only if it
  /// doesn't fit at the current zoom (never in, so never past where the
  /// user already is). Does nothing if it is already fully in view. The zoom
  /// floor is [CanvasGeometry.lowestScale], so a box wider than ten screens
  /// is shown whole.
  void _revealBox(String id) {
    // Focus view already shows its box; another one is on the page.
    if (_c.focusViewId == id) return;
    if (_focusOn) _c.leaveFocusView();
    final g = _geometry;
    final v = _view;
    final rect = _c.page.node(id)?.bounds?.rect;
    if (rect == null) return;
    if (g == null || v == null) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _revealBox(id);
      });
      return;
    }
    final target = rect.inflate(canvasChromePadding);
    final fit = math.min(
      g.viewport.width / target.width,
      g.viewport.height / target.height,
    );
    final scale = math.min(v.scale, fit).clamp(g.lowestScale, g.maxScale).toDouble();
    if (scale == v.scale && v.visible(g.viewport).contains(target.topLeft) &&
        v.visible(g.viewport).contains(target.bottomRight)) {
      return;
    }
    final center = g.viewport.center(Offset.zero) - target.center * scale;
    // A box taller than the view (at the zoom floor) shows its top.
    final dy = target.height * scale > g.viewport.height
        ? -target.top * scale
        : center.dy;
    final dx = target.width * scale > g.viewport.width
        ? -target.left * scale
        : center.dx;
    setState(() => _view = g.clamp(CanvasView(scale, Offset(dx, dy))));
  }

  /// This canvas's commands: its own, its modules' tools and the modules'
  /// commands (Box API 0.4). Key presses and the toolbar go through it.
  /// Made again when the page or the tool selection changes.
  CommandRegistry get commands => _commands;

  // The ids of the "coming later" placeholders and of the commands made
  // unavailable for a disallowed type, in the registry made last.
  Set<String> _placeholderIds = const {};
  final Set<String> _notAllowedIds = {};

  void _buildCommands() {
    _notAllowedIds.clear();
    // A registry made again: an open context menu holds the old one.
    if (_contextSession != null) _contextClose.value = true;
    final old = _commands;
    _commands = CommandRegistry()
      ..registerAll(_forAvailability(buildCanvasCommands(this)))
      ..registerAll([
        Command(
          id: 'canvas.showIssues',
          label: 'Show page issues',
          icon: Icons.warning_amber_rounded,
          shortcut: const SingleActivator(LogicalKeyboardKey.f8),
          whileEditing: true,
          enabled: () => !_readOnly && _issues.isNotEmpty,
          invoke: () => unawaited(openIssues()),
        ),
        Command(
          id: CanvasCommands.insertNote,
          label: 'Note',
          icon: Icons.notes_rounded,
          enabled: () => !_readOnly,
          listenable: _c,
          invoke: _insertNote,
        ),
      ])
      ..registerAll(_moduleCommands().map(_tracked))
      ..registerAll((widget.extraCommands?.call() ?? const <Command>[]).map(_tracked));
    // Last, so a real command with a placeholder's id wins.
    final placeholders = placeholderCommands(_commands);
    _placeholderIds = {for (final p in placeholders) p.id};
    _commands.registerAll(placeholders);
    if (old.commands.isEmpty) {
      old.dispose();
      _announceCommands();
      return;
    }
    // A holder may still read the old registry until it has the new one: tell
    // it after this frame, and dispose the old one a frame later.
    _announceCommands();
    SchedulerBinding.instance.addPostFrameCallback((_) {
      SchedulerBinding.instance.addPostFrameCallback((_) => old.dispose());
      SchedulerBinding.instance.scheduleFrame();
    });
  }

  // Tells the host about the registry that is current after this frame.
  void _announceCommands() {
    final callback = widget.onCommandsChanged;
    if (callback == null) return;
    final made = _commands;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_commands, made)) callback(made);
    });
  }

  // The switchable modules whose type this page disallows.
  Set<String> get _off => {
    for (final id in widget.disallowedTypes)
      if (_c.modules.isSwitchable(id)) id,
  };

  // The commands of the modules that are on, those of a disallowed module
  // disabled (and saying why in their tooltip).
  List<Command> _moduleCommands() {
    final off = _off;
    return [
      for (final m in _c.modules.enabled)
        ...off.contains(m.codec.typeId) ? m.commands(this).map(_notAllowed) : m.commands(this),
    ];
  }

  // The canvas's own commands, with the tool command of a disallowed module
  // disabled.
  List<Command> _forAvailability(List<Command> commands) {
    final off = _off;
    if (off.isEmpty) return commands;
    final toolIds = {
      for (final m in _c.modules.enabled)
        if (off.contains(m.codec.typeId))
          for (final t in m.tools) t.id,
    };
    return [for (final c in commands) toolIds.contains(c.id) ? _notAllowed(c) : c];
  }

  Command _notAllowed(Command c) {
    _notAllowedIds.add(c.id);
    final disabled = Command(
      id: c.id,
      label: '${c.label} (not allowed on this page)',
      icon: c.icon,
      iconBuilder: c.iconBuilder,
      showLabel: c.showLabel,
      // The button keeps its text (only the tooltip says why it's off).
      text: c.text,
      shortcut: c.shortcut,
      enabled: () => false,
      invoke: () {},
      menu: c.menu,
    );
    c.dispose();
    return disabled;
  }

  // A tool that is active but not allowed here (the selection is shared by
  // pages), or not by the box in Focus view, goes back to Select and type.
  void _dropDisallowedTool() {
    final active = _tools.active;
    if (active == null) return;
    final off = _off;
    if (toolAllowedNow(_c, active) &&
        !_c.modules.enabled.any((m) => off.contains(m.codec.typeId) && m.tools.any((t) => identical(t, active)))) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && identical(_tools.active, active)) _tools.select(null);
    });
  }

  /// The current view, for tests and the app shell.
  CanvasView? get view => _view;

  /// The running tool session, for tests.
  ToolSession? get toolSession => _session;

  @override
  CanvasController get controller => _endingOn ?? _c;

  @override
  double get scale => _view?.scale ?? 1;

  @override
  Brightness get brightness => _brightness;

  @override
  NotedColors get colors => _colors;

  NotedColors _colors = NotedColors.light;

  Brightness _brightness = Brightness.light;

  @override
  void repaintOverlay() => _overlay.repaint();

  @override
  void initState() {
    super.initState();
    _rememberNodes();
    FocusManager.instance.addListener(_trackKeyboard);
    _c.addListener(_changed);
    _c.boxes.typeName = widget.boxTypeName;
    _c.placeInserted = _placeInserted;
    _c.areaShower = _showArea;
    _c.privateBoxChanges.addListener(_checkInkNotice);
    _tools.addListener(_toolChanged);
    FocusManager.instance.addListener(_focusMoved);
    _lastSelected = _c.selectedId;
    _find = _makeFind();
    _buildCommands();
    _focusShown = _c.focusViewId;
    _dropDisallowedTool();
    widget.findRequests?.addListener(_takeFindRequest);
    _takeFindRequest();
    widget.revealRequests?.addListener(_takeRevealRequest);
    _takeRevealRequest();
    _showIssuesOnOpen();
  }

  final IssueSilence _ownSilence = IssueSilence();
  IssueSilence get _silence => widget.issueSilence ?? _ownSilence;
  bool _issuesOpen = false;

  /// Set when the canvas goes away or turns read-only: closes an open dialog.
  final ValueNotifier<bool> _issuesClose = ValueNotifier(false);

  List<PageIssue> get _issues => _c.issues(disallowedTypes: _off);

  /// A page with issues shows them one after another when it opens, unless
  /// the user silenced them during this run.
  void _showIssuesOnOpen() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _readOnly || _silence.isSilenced(_c.page.id)) return;
      if (_issues.isNotEmpty) unawaited(openIssues());
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  /// Opens the issue sequence at the first unresolved issue, or, with
  /// [onlyBox], just that box's issues.
  Future<void> openIssues({String? onlyBox}) async {
    if (_issuesOpen || !mounted || _readOnly) return;
    // A choice in the dialog replaces a box: what is typed in one goes first.
    _c.commitOpenEditors();
    setState(() => _issuesOpen = true);
    _issuesClose.value = false;
    final end = await showPageIssues(
      context,
      _c,
      closeSignal: _issuesClose,
      disallowedTypes: _off,
      aiMerge: widget.aiMerge,
      unlockToKeep: widget.unlockToKeep,
      onlyBox: onlyBox,
      onPlace: (id) {
        // Placed on the page, so not from Focus view.
        _c.leaveFocusView();
        _c.select(id);
        _revealBox(id);
        _focus.requestFocus();
      },
    );
    if (end == IssueDialogEnd.silenced && onlyBox == null) {
      _silence.silence(_c.page.id);
    }
    if (mounted) setState(() => _issuesOpen = false);
  }

  @override
  void didUpdateWidget(PageCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    _c.boxes.typeName = widget.boxTypeName;
    if (oldWidget.controller != widget.controller || (widget.readOnly && !oldWidget.readOnly)) {
      _issuesClose.value = true;
      _pickClose.value = true;
    }
    if (oldWidget.controller != widget.controller) {
      _contextClose.value = true;
    }
    if (oldWidget.controller != widget.controller) {
      _showIssuesOnOpen();
      _cancelSession(on: oldWidget.controller);
      oldWidget.controller.removeListener(_changed);
      if (oldWidget.controller.placeInserted == _placeInserted) oldWidget.controller.placeInserted = null;
      if (oldWidget.controller.areaShower == _showArea) oldWidget.controller.areaShower = null;
      widget.controller.addListener(_changed);
      _rememberNodes();
      widget.controller.placeInserted = _placeInserted;
      widget.controller.areaShower = _showArea;
      _centreGiven = null;
      _emptied = null;
      _hadContent = false;
      _lastSelected = _c.selectedId;
      _toolLetters = false;
      oldWidget.controller.privateBoxChanges.removeListener(_checkInkNotice);
      widget.controller.privateBoxChanges.addListener(_checkInkNotice);
      _checkInkNotice();
      _view = null;
      _pageView = null;
      _focusShown = _c.focusViewId;
      _fitKey = null;
      _find.dispose();
      _find = _makeFind();
    }
    // A page that turns read-only (or editable) under an open menu: the edit
    // commands read it, so they are re-read now.
    if (oldWidget.readOnly != widget.readOnly) {
      _commands.refresh();
      _checkContextTarget();
    }
    if (oldWidget.onCommandsChanged != widget.onCommandsChanged) _announceCommands();
    if (oldWidget.revealRequests != widget.revealRequests) {
      oldWidget.revealRequests?.removeListener(_takeRevealRequest);
      widget.revealRequests?.addListener(_takeRevealRequest);
      _takeRevealRequest();
    }
    if (oldWidget.findRequests != widget.findRequests) {
      oldWidget.findRequests?.removeListener(_takeFindRequest);
      widget.findRequests?.addListener(_takeFindRequest);
      _takeFindRequest();
    }
    if (oldWidget.attachments != widget.attachments) {
      _hostsRevision++;
      _hostPerBox.clear();
    }
    if (oldWidget.tools != widget.tools) {
      (oldWidget.tools ?? _ownTools).removeListener(_toolChanged);
      _tools.addListener(_toolChanged);
    }
    final disallowedChanged = !setEquals(oldWidget.disallowedTypes, widget.disallowedTypes);
    // Of the types, only the one typing makes matters to it.
    final typeGone = disallowedChanged && widget.disallowedTypes.contains(_c.modules.defaultTypeId);
    if (oldWidget.controller != widget.controller || (widget.readOnly && !oldWidget.readOnly) || typeGone) {
      _endTyping(keep: !widget.readOnly && !typeGone, later: true);
    }
    if (disallowedChanged) {
      _hostsRevision++;
      _hostPerBox.clear();
    }
    if (oldWidget.controller != widget.controller ||
        oldWidget.tools != widget.tools ||
        disallowedChanged) {
      _buildCommands();
      _dropDisallowedTool();
    }
  }

  @override
  void dispose() {
    _issuesClose.value = true;
    // An open context menu closes (first, so it is gone before the registry
    // it holds is disposed) and gives its focus hold back at once.
    _contextClose.value = true;
    _contextDisposed = true;
    _contextSession?.releaseHold();
    widget.findRequests?.removeListener(_takeFindRequest);
    widget.revealRequests?.removeListener(_takeRevealRequest);
    _find.dispose();
    _findFocus.dispose();
    // The host may read the registry until the next frame; it is told then
    // that there is none, and the registry is disposed with that.
    final registry = _commands;
    final callback = widget.onCommandsChanged;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      callback?.call(null);
      registry.dispose();
    });
    // Listeners first: ending a session notifies the controller, and a
    // canvas being disposed must not rebuild.
    _c.removeListener(_changed);
    FocusManager.instance.removeListener(_trackKeyboard);
    if (_c.placeInserted == _placeInserted) _c.placeInserted = null;
    if (_c.areaShower == _showArea) _c.areaShower = null;
    _c.privateBoxChanges.removeListener(_checkInkNotice);
    _checkInkNotice();
    _tools.removeListener(_toolChanged);
    FocusManager.instance.removeListener(_focusMoved);
    _cancelSession();
    _endTyping(later: true);
    _autoPan?.dispose();
    _multiTouchActive.dispose();
    _transform.dispose();
    _focus.dispose();
    _ownTools.dispose();
    _overlay.dispose();
    // The open list (if any) closes on its own and may still read the
    // notifier until then; it is disposed when the list is gone.
    _pickClose.value = true;
    if (_pickOpen) {
      _disposedWhileOpen = true;
    } else {
      _pickHighlight.dispose();
    }
    _pickClose.dispose();
    _contextClose.dispose();
    _contextOpen.dispose();
    _stats.dispose();
    super.dispose();
  }

  // Focus view ---------------------------------------------------------------

  bool get _focusOn => _c.focusViewId != null;

  /// Whether the box in Focus view fills the area, so the view can't move.
  bool get _filled => focusViewFills(_c);

  /// The box this canvas last laid out in Focus view, to see a change.
  String? _focusShown;

  /// The page's view while Focus view is on: put back when it ends. Null
  /// while it is off.
  CanvasView? _pageView;

  /// What the view was last fitted to (a box that keeps its own size).
  (String, Size, Bounds)? _fitKey;

  /// The view should be fitted again, but a tool or a pointer is at work: it
  /// waits until that ends, so nothing moves under a stroke.
  bool _fitWaits = false;

  bool get _handsBusy => _session != null || _c.isInteracting || _touches.isNotEmpty || _middlePointer != null;

  // Lays the canvas out again once the hands are off it, if a fit waits.
  void _fitAfter() {
    if (_fitWaits && !_handsBusy && mounted) setState(() {});
  }

  // Follows [CanvasController.focusViewId]: keeps the page's view and puts it
  // back, and drops what belongs to the other layout.
  void _syncFocusView() {
    final now = _c.focusViewId;
    final before = _focusShown;
    if (now == before) return;
    _focusShown = now;
    // A stroke under way was drawn in the view that goes: it ends here, so its
    // ink is kept.
    _finishSession();
    _endPinch();
    _middlePointer = null;
    _fitKey = null;
    // Measured again by the next layout.
    _geometry = null;
    if (before == null) {
      _pageView = _view;
    } else if (now == null) {
      _view = _pageView;
      _pageView = null;
    }
    final active = _tools.active;
    if (active != null && !toolAllowedNow(_c, active)) _tools.select(null);
  }

  // The view that shows [box] as large as the area allows, up to the maximum
  // zoom. The margin keeps a pen at the box's edge out of the auto-pan zone.
  static CanvasView _fitted(CanvasGeometry g, Rect box) {
    final v = g.viewport;
    final s = math.min(
      math.max(1, v.width - 2 * autoPanEdge) / math.max(1, box.width),
      math.max(1, v.height - 2 * autoPanEdge) / math.max(1, box.height),
    ).clamp(g.lowestScale, g.maxScale).toDouble();
    return g.clamp(CanvasView(s, v.center(Offset.zero) - box.center * s));
  }

  // The strip above a box in Focus view: its type and the way back. A click on
  // it takes no focus and is no click outside a text field, so a draft stays
  // open.
  Widget _focusStrip(ColorScheme scheme) {
    final id = _c.focusViewId;
    final box = id == null ? null : _c.page.node(id);
    if (box is! BoxRecord) return const SizedBox.shrink();
    final m = NotedMetrics.of(context);
    final type = NotedTypography.of(context);
    return TextFieldTapRegion(
      child: ExcludeFocus(
        child: DecoratedBox(
          key: PageCanvas.focusStripKey,
          decoration: BoxDecoration(
            color: scheme.surface,
            border: Border(bottom: BorderSide(color: scheme.outline)),
          ),
          child: Padding(
            // The name lines up with the text of a box that fills the area.
            padding: EdgeInsets.symmetric(horizontal: m.space2, vertical: m.space1),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.boxTypeName?.call(box.typeId) ?? 'Box',
                    style: type.body.copyWith(color: scheme.onSurfaceVariant),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton.icon(
                  key: const ValueKey('leave-focus-view'),
                  onPressed: _c.leaveFocusView,
                  style: TextButton.styleFrom(
                    minimumSize: Size(m.controlSize, m.controlSize),
                    padding: const EdgeInsets.symmetric(horizontal: 14),
                    textStyle: type.bodyStrong,
                  ),
                  icon: Icon(Icons.fullscreen_exit_rounded, size: m.icon),
                  label: const Text(leaveFocusViewLabel),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // The host's header, footer or panel: offstage in Focus view, its state kept.
  Widget _aside(Widget child) => Offstage(
    offstage: _focusOn,
    child: ExcludeFocus(excluding: _focusOn, child: child),
  );

  void _toolChanged() {
    // A tool that acts on another box than the one in Focus view.
    if (_tools.active case final t? when !toolAllowedNow(_c, t)) {
      _tools.select(null);
      return;
    }
    _cancelSession();
    if (_tools.active != null) _endTyping();
    // Picking a tool ends text editing and drops the selection: the tool gets
    // every pointer, and the letters are the tools' (see [_typedAtBox]).
    if (_tools.active != null) {
      _toolLetters = true;
      _focus.requestFocus();
      _c.select(null);
    }
    setState(() {});
  }

  ToolPointer _toolPointer(PointerEvent e) => ToolPointer(
    position: _view!.toWorld(e.localPosition),
    kind: e.kind,
    time: e.timeStamp,
    pressure:
        e.kind == PointerDeviceKind.mouse || e.pressureMax <= e.pressureMin
        ? null
        : ((e.pressure - e.pressureMin) / (e.pressureMax - e.pressureMin))
              .clamp(0.0, 1.0),
  );

  /// The tool a pen's pointer uses (0033): with Select and type picked, the
  /// stylus inks and its eraser end erases, whatever box is under it. A
  /// picked tool is kept, except that the eraser end erases while the pen is
  /// picked. Null when the module that supplies the tool is off or missing.
  CanvasTool? _stylusTool(PointerDeviceKind kind) {
    final active = _tools.active;
    final StylusRole role;
    if (kind == PointerDeviceKind.stylus) {
      if (active != null) return active;
      role = StylusRole.pen;
    } else if (kind == PointerDeviceKind.invertedStylus) {
      if (active != null && active.stylusRole != StylusRole.pen) return active;
      role = StylusRole.eraser;
    } else {
      return active;
    }
    final off = _off;
    for (final m in _c.modules.enabled) {
      if (off.contains(m.codec.typeId)) continue;
      for (final t in m.tools) {
        if (t.stylusRole == role && toolAllowedNow(_c, t)) return t;
      }
    }
    return active;
  }

  /// True if a click by [e] is no click on a box: a pen going to a tool, or
  /// a resting hand.
  bool _boxIgnores(PointerEvent e) =>
      _palmPointers.contains(e.pointer) ||
      _inkedBy(e.kind) ||
      (e is PointerDownEvent && (_mousePicks(e) || _ctrlPrimary(e) || _multiClick(e)));

  /// True if the pointer [kind] goes to a tool (and so to no box) here.
  bool _inkedBy(PointerDeviceKind kind) =>
      !_readOnly && _stylusTool(kind) != null;

  void _toolDown(PointerDownEvent e) {
    final tool = _stylusTool(e.kind);
    if (_readOnly || tool == null || _session != null || _refusedPen != null || _view == null || _geometry == null) return;
    final usable = e.kind == PointerDeviceKind.mouse
        ? e.buttons & kPrimaryButton != 0
        : e.buttons & kMiddleMouseButton == 0;
    if (!usable) return;
    if (tool.stylusRole != StylusRole.eraser) {
      if (_openedBoxAt(_toolPointer(e).position, tool) case final box?) {
        if (e.kind != PointerDeviceKind.touch) _refusedPen = e.pointer;
        _sayInkRefused(box);
        return;
      }
    }
    // The mark comes first: a tool's start can already change the page (the
    // eraser's first erase), and its undo step is built from what it saw then.
    _c.beginToolMark();
    final session = tool.start(this, _toolPointer(e));
    if (session == null) {
      _c.abandonToolMark();
      return;
    }
    _c.beginToolSession();
    _inkSerial++;
    _session = session;
    _sessionPointer = e.pointer;
    _lastToolEvent = e;
    _sampleTime = e.timeStamp;
    _sessionArea = _view!.visible(_geometry!.viewport);
    _stats.value = _InputStats.start(e.timeStamp);
    _updateAutoPan();
    _overlay.repaint();
  }

  // The pen or mouse whose ink was refused, until it lifts: a finger that lands
  // meanwhile is a resting hand, as during a stroke.
  int? _refusedPen;

  bool get _penHolds => _refusedPen != null || (_session != null && _lastToolEvent?.kind != PointerDeviceKind.touch);

  // The box with private text the user is working in that [tool] would write over at
  // [world]. The tool's own boxes (drawings) are looked through: it writes on them.
  String? _openedBoxAt(Offset world, CanvasTool tool) {
    final opened = _c.openedPrivateBoxes;
    if (opened.isEmpty || _focusOn) return null;
    for (final n in _c.page.nodes.reversed) {
      if (n.bounds?.rect.contains(world) != true) continue;
      final module = n is BoxRecord ? _c.modules.moduleFor(n.typeId) : null;
      if (module != null && module.tools.any((t) => identical(t, tool))) continue;
      return opened.contains(n.id) ? n.id : null;
    }
    return null;
  }

  // The notice of the last refusal.
  _InkNotice? _inkNotice;

  // The notice goes once its box is no longer opened, or its page no longer shown:
  // its Lock would do nothing, and it would hold up the next one. After the frame: a
  // lock can come from a build, and a box can come back in the same frame.
  void _checkInkNotice() {
    if (_inkNotice == null) return;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        final notice = _inkNotice;
        if (notice == null) return;
        if (mounted && identical(notice.canvas, _c) && _c.openedPrivateBoxes.contains(notice.box)) return;
        _inkNotice = null;
        notice.withdraw();
      })
      ..ensureVisualUpdate();
  }

  void _sayInkRefused(String box) {
    if (_inkNotice case final n? when identical(n.canvas, _c) && n.box == box) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    // Its Lock is for one box: the notice about another box goes first.
    _inkNotice?.withdraw();
    final notice = _inkNotice = _InkNotice(messenger, _c, box);
    final bar = messenger.showSnackBar(
      SnackBar(
        // Its own: the next notice would take over the state of a pressed Lock.
        key: UniqueKey(),
        duration: const Duration(seconds: 10),
        persist: MediaQuery.accessibleNavigationOf(context),
        showCloseIcon: true,
        content: Builder(
          builder: (_) {
            notice.shown();
            return const Text(inkInPrivateBoxNotice);
          },
        ),
        action: SnackBarAction(label: 'Lock', onPressed: () => notice.canvas.lockPrivateBox(box)),
      ),
    );
    bar.closed.then((_) {
      notice.closed = true;
      if (identical(_inkNotice, notice)) _inkNotice = null;
    });
  }

  // A press that no tool takes, until it lifts: a click if it hasn't moved.
  (int, Offset)? _press;

  void _pressUp(PointerUpEvent e) {
    final press = _press, v = _view;
    if (press == null || press.$1 != e.pointer) return;
    _press = null;
    if (v == null || _focusOn || _upWasPalm || _multiTouch || (e.localPosition - press.$2).distance > kTouchSlop) return;
    final c = _c;
    final under = nodesAtPoint(c.page, v.toWorld(e.localPosition));
    if (under.firstOrNull case final id?) c.openPrivateBox(id);
    // A box is left by a click outside it only, whatever lies over it, and not while
    // the caret stays in it: two frames show where this click took the caret.
    final except = {...under, ...nodesAtPoint(c.page, v.toWorld(press.$2))};
    final click = _lastClick = Object();
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        WidgetsBinding.instance
          ..addPostFrameCallback((_) {
            if (identical(click, _lastClick)) c.leavePrivateBoxes(except: except);
          })
          ..scheduleFrame();
      })
      ..scheduleFrame();
  }

  // The last click, until the next press.
  Object? _lastClick;

  void _toolMove(PointerMoveEvent e) {
    if (e.pointer != _sessionPointer) return;
    _lastToolEvent = e;
    if (e.timeStamp > _sampleTime) _sampleTime = e.timeStamp;
    _session!.update(_toolPointer(e));
    _stats.value = _stats.value?.add(e.timeStamp);
    _updateAutoPan();
  }

  void _toolUp(PointerUpEvent e) {
    if (e.pointer == _sessionPointer) _finishSession();
  }

  void _finishSession() {
    final session = _session;
    if (session == null) return;
    _endSession();
    // The session commits and the overlay clears in the same frame, so the
    // finished stroke never disappears for a frame.
    session.end();
    _c.endToolSession();
    _overlay.repaint();
  }

  // The controller the tool session that is ending runs on, while it ends:
  // the one that opened it (a swapped-in controller has no mark for it).
  CanvasController? _endingOn;

  void _cancelSession({CanvasController? on}) {
    final session = _session;
    if (session == null) return;
    _endSession();
    _endingOn = on;
    try {
      session.cancel();
    } finally {
      _endingOn = null;
    }
    (on ?? _c).endToolSession();
    _overlay.repaint();
  }

  void _endSession() {
    _session = null;
    _sessionPointer = null;
    _lastToolEvent = null;
    _sessionArea = null;
    _autoPan?.stop();
  }

  /// Auto-scroll while a tool is in use, like a text selection in a document:
  /// with the pointer within [autoPanEdge] of the canvas edge, or past it,
  /// the canvas pans toward that edge, faster the further out the pointer
  /// is. Toward a side where the page has nothing further it pans only once
  /// the pointer is at the edge or past it, so a line that ends near the edge
  /// stays as drawn. Each tick also gives the session a sample at the pointer's
  /// screen position, so a stroke keeps following the pointer while it scrolls.
  void _updateAutoPan() {
    final e = _lastToolEvent;
    final g = _geometry;
    final view = _view;
    final moving =
        e != null &&
        g != null &&
        view != null &&
        !_filled &&
        _autoPanVelocity(e, g.viewport, view) != Offset.zero;
    final ticker = _autoPan ??= createTicker(_autoPanTick);
    if (moving && !ticker.isActive) {
      _lastTick = Duration.zero;
      ticker.start();
    } else if (!moving && ticker.isActive) {
      ticker.stop();
    }
  }

  /// Screen pixels per second to pan, per axis, toward the edges [local]
  /// is near or past.
  Offset _autoPanVelocity(PointerEvent e, Size viewport, CanvasView view) {
    final local = e.localPosition;
    // What counts as the edge itself. A mouse gets to the last pixel, but can't
    // pass the screen's; a pen or a finger may never get that near the bezel,
    // where the canvas meets the edge of the window.
    final canReach = switch (e.kind) {
      PointerDeviceKind.touch || PointerDeviceKind.stylus || PointerDeviceKind.invertedStylus => false,
      _ => true,
    };
    double band(double gap) => canReach || gap > 1 ? 1 : autoPanTouchBand;
    final window = View.of(context);
    final windowSize = window.physicalSize / window.devicePixelRatio;
    final origin = e.position - local;
    // [before] and [after]: the page goes on past that end of the view. [start]
    // is where the canvas begins in the window, [whole] the window's extent.
    double axis(double p, double extent, bool before, bool after, double start, double whole) {
      if (p < autoPanEdge) return before || p < band(start) ? -_autoPanSpeed(autoPanEdge - p) : 0;
      if (p > extent - autoPanEdge) {
        return after || p >= extent - band(whole - start - extent) ? _autoPanSpeed(p - (extent - autoPanEdge)) : 0;
      }
      return 0;
    }

    final seen = view.visible(viewport);
    final page = _toolExtent;
    // Half a unit: a box that ends at the edge isn't further.
    return Offset(
      axis(
        local.dx,
        viewport.width,
        page != null && page.left < seen.left - 0.5,
        page != null && page.right > seen.right + 0.5,
        origin.dx,
        windowSize.width,
      ),
      axis(
        local.dy,
        viewport.height,
        page != null && page.top < seen.top - 0.5,
        page != null && page.bottom > seen.bottom + 0.5,
        origin.dy,
        windowSize.height,
      ),
    );
  }

  // What the page holds for a running session: its boxes (in Focus view the one
  // shown) and everything the view has shown since the session began.
  Rect? get _toolExtent {
    final focus = _c.focusViewId;
    final boxes = focus == null ? _content : _c.page.node(focus)?.bounds?.rect;
    final area = _sessionArea;
    return area == null ? boxes : boxes?.expandToInclude(area) ?? area;
  }

  /// Speed for a pointer [depth] pixels into the edge zone (more than
  /// [autoPanEdge] once it is past the edge).
  static double _autoPanSpeed(double depth) =>
      (depth / autoPanEdge * autoPanSpeedAtEdge)
          .clamp(0, autoPanMaxSpeed)
          .toDouble();

  void _autoPanTick(Duration elapsed) {
    final e = _lastToolEvent;
    final session = _session;
    final view = _view;
    final g = _geometry;
    if (e == null || session == null || view == null || g == null) {
      _autoPan?.stop();
      return;
    }
    final dt = elapsed - _lastTick;
    _lastTick = elapsed;
    final v = _autoPanVelocity(e, g.viewport, view);
    if (v == Offset.zero) {
      _autoPan?.stop();
      return;
    }
    final seconds = dt.inMicroseconds / 1e6;
    // Moving the view toward an edge shows what lies beyond it. Pan bounds
    // grow with everything shown during the session, so the stroke can go
    // into new space; the build won't clamp the view back.
    final next = CanvasView(view.scale, view.offset - v * seconds);
    _sessionArea = _sessionArea!.expandToInclude(next.visible(g.viewport));
    _sampleTime += dt;
    setState(() => _view = next);
    session.update(
      ToolPointer(
        position: next.toWorld(e.localPosition),
        kind: e.kind,
        time: _sampleTime,
        pressure: _toolPointer(e).pressure,
      ),
    );
    _overlay.repaint();
  }

  // The nodes the page had before the changes now being told of: a selected box
  // that is not among them has just been inserted.
  Set<String?> _known = {};
  bool _knownDue = false;

  void _rememberNodes() => _known = {for (final n in _c.page.nodes) n.id};

  // Every insert that selects what it made (a command, an import, a paste, a
  // duplicate) comes through here; one by a steward, a sync or an AI selects
  // nothing, so it never takes the keyboard.
  void _checkInserted() {
    final id = _c.selectedId;
    if (id != null && !_known.contains(id) && _c.page.node(id) != null) {
      _known.add(id);
      _keyboardToInserted(Zone.current[_startKey] as _Keyboard?);
    }
    if (_knownDue) return;
    _knownDue = true;
    // After the insert and its select, which are one synchronous run.
    scheduleMicrotask(() {
      _knownDue = false;
      if (mounted) _rememberNodes();
    });
  }

  // Where the keyboard last was on the page's own route: a box (its id) or
  // another node. A menu's or a dialog's focus is lent, so it doesn't count.
  Object? _place;
  FocusNode? _placeNode;

  static final Object _startKey = Object();

  void _trackKeyboard() {
    if (!mounted) return;
    final node = FocusManager.instance.primaryFocus;
    final at = node?.context;
    if (node == null || node is FocusScopeNode || at == null || !at.mounted) return;
    if (_c.editorFocusHeld.value || ModalRoute.of(at) != ModalRoute.of(context)) return;
    _placeNode = node;
    _place = at.findAncestorWidgetOfExactType<BoxHost>()?.node.id ?? node;
  }

  // The text and selection of the field that has the keyboard, null if none does.
  (String, TextSelection)? get _field {
    final at = _placeNode?.context;
    if (at == null || !at.mounted) return null;
    final value = at.findAncestorStateOfType<EditableTextState>()?.textEditingValue;
    return value == null ? null : (value.text, value.selection);
  }

  String? _savedText(Object? place) {
    final node = place is String ? _c.page.node(place) : null;
    return node is BoxRecord ? node.snapshotText : null;
  }

  _Keyboard _keyboardNow() {
    _trackKeyboard();
    final keyboard = _Keyboard(_place, _savedText(_place), _field);
    scheduleMicrotask(() => keyboard.waited = true);
    return keyboard;
  }

  // Whether the user has moved or typed since [start], or may have: what is
  // typed in an encrypted box shows nowhere outside it, so after a wait it
  // always counts as typed in. Without a start the user asked just now, and the
  // page title, the find bar or another field outside the boxes keeps what it
  // has: a new editor takes the keyboard itself.
  bool _wentOn(_Keyboard? start) {
    final field = _field;
    if (start == null) return _place is FocusNode && field != null;
    final place = _place;
    final box = place is String ? _c.page.node(place) : null;
    return place != start.place ||
        field != start.field ||
        _savedText(place) != start.saved ||
        (start.waited && box is BoxRecord && isEncryptedBox(box));
  }

  // A command's insert may end long after it started (a dialog, a file to
  // store): it runs in a zone that keeps where the keyboard was then.
  Command _tracked(Command command) => _TrackedCommand(
    command,
    () => runZoned(command.run, zoneValues: {_startKey: _keyboardNow()}),
  );

  // The box edited before ends its editing (its editor writes its draft as it
  // loses the focus). The new box's editor, if it opens one, takes the
  // keyboard; else the canvas has it, with the box selected. [start] is where
  // the keyboard was when an insert that may have waited began: a user who has
  // moved or typed since keeps it.
  void _keyboardToInserted(_Keyboard? start) {
    // Under a menu or dialog the focus is not the page's to move.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    _trackKeyboard();
    if (_wentOn(start)) {
      // Nor may the new box's editor ask for it when it is built. Without a wait
      // the user asked for this box just now (a click on empty canvas while the
      // title has the keyboard): its editor takes it.
      if (start?.waited ?? false) {
        _wentOnFrom = _c.selectedId;
        if (_c.selectedId case final id?) _c.takeAutofocus(id);
      }
      return;
    }
    // The next box of the same insert finds it where this one leaves it.
    start
      ?..place = _focus
      ..saved = null
      ..field = null;
    _place = _focus;
    _placeNode = _focus;
    // To the scope, not to the canvas: an editor's autofocus is ignored while
    // another node of the scope has the focus.
    _handingOver = true;
    _focus.requestFocus();
    _focus.unfocus();
    final binding = SchedulerBinding.instance;
    binding.addPostFrameCallback((_) {
      binding.addPostFrameCallback((_) {
        if (!mounted) return;
        _handingOver = false;
        final now = FocusManager.instance.primaryFocus;
        if (now == null || now == _focus.enclosingScope) _focus.requestFocus();
      });
      binding.scheduleFrame();
    });
    binding.scheduleFrame();
  }

  void _changed() {
    _checkInserted();
    // The page turned read-only under a running tool: end it.
    if (_readOnly) {
      _cancelSession();
      _pickClose.value = true;
    }
    _syncFocusView();
    _checkTyping();
    _checkContextTarget();
    _keepFocusOfRemoved();
    _followSelection();
    // Once the page has no issues left, a later one is shown again.
    if (_silence.isSilenced(_c.page.id) && _issues.isEmpty) _silence.clear(_c.page.id);
    _find.refresh();
    _hostsRevision++;
    setState(() {});
  }

  // The box that was being edited at the last change.
  String? _lastEditing;

  // The box being edited was removed (its creation undone): the keyboard focus
  // falls to a scope above the canvas, where Ctrl+Y reaches nobody. The canvas
  // takes it, unless something else has it.
  void _keepFocusOfRemoved() {
    final last = _lastEditing;
    _lastEditing = _c.editingId;
    if (last == null || _c.page.node(last) != null) return;
    _takeIdleFocus();
  }

  // After the next frame, takes the keyboard if nothing has it: the focus is on
  // a scope above the canvas, where no key reaches the page or the app.
  void _takeIdleFocus() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final now = FocusManager.instance.primaryFocus;
      if (now == null || (now is FocusScopeNode && _focus.ancestors.contains(now))) _focus.requestFocus();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  /// Page bounds follow the content, except during a drag or resize: they
  /// update when the gesture ends, never under the pointer (0016).
  Rect? _contentRect() {
    if (!_c.isInteracting) _content = _c.page.contentBounds?.rect;
    return _content;
  }

  void _setView(CanvasView Function(CanvasGeometry g, CanvasView v) f) {
    final g = _geometry;
    final v = _view;
    if (g == null || v == null) return;
    setState(() => _view = f(g, v));
  }

  /// Whether a trackpad gesture is moving the view.
  bool _trackpadPans = false;

  /// See [CanvasController.showArea].
  bool _showArea(Rect area) {
    final g = _geometry;
    final v = _view;
    final box = _areaKey.currentContext?.findRenderObject();
    if (g == null || v == null || box is! RenderBox || !box.hasSize) return false;
    if (_focusOn || _handsBusy || _trackpadPans) return false;
    final at = Rect.fromPoints(box.globalToLocal(area.topLeft), box.globalToLocal(area.bottomRight));
    // The start of an area larger than the view.
    double by(double start, double end, double size) {
      if (start < 0 || end - start > size - 2 * _areaMargin) return start < 0 || end > size ? _areaMargin - start : 0;
      return end > size ? size - _areaMargin - end : 0;
    }

    final delta = Offset(by(at.left, at.right, g.viewport.width), by(at.top, at.bottom, g.viewport.height));
    if (delta == Offset.zero) return false;
    final next = g.pan(v, delta);
    if (next.offset == v.offset) return false;
    setState(() => _view = next);
    return true;
  }

  // What is left between the edge of the view and an area that was brought in.
  static const double _areaMargin = 16;

  /// What the view showed when the page's last box went away. The pan bounds
  /// surround it while the page stays empty, instead of the page's origin, so
  /// the view doesn't move and undo shows the box where it was.
  Rect? _emptied;
  bool _hadContent = false;

  void _trackEmptied(Rect? page, Size viewport) {
    if (page != null) {
      _emptied = null;
    } else if (_hadContent) {
      _emptied = _view?.visible(viewport);
    }
    _hadContent = page != null;
  }

  @override
  void fitAll() {
    // An emptied page goes back to its origin, where an empty page opens.
    if (_emptied != null && _content == null) {
      setState(() {
        _emptied = null;
        _view = CanvasView.identity;
      });
      return;
    }
    // In Focus view the box is all there is.
    final box = _focusOn ? _c.page.node(_c.focusViewId!)?.bounds?.rect : null;
    _setView((g, _) => box == null ? g.fitAll(_content) : _fitted(g, box));
  }

  /// Zooms around the mouse if it is over the canvas, else around the
  /// centre of the view.
  @override
  void zoomBy(double factor) => _setView(
    (g, v) => g.zoomAt(
      v,
      _hover ?? g.viewport.center(Offset.zero),
      factor,
    ),
  );

  /// Zooms to [scale] around the centre of the view.
  @override
  void zoomTo(double scale) => _setView(
    (g, v) =>
        g.zoomAt(v, g.viewport.center(Offset.zero), scale / v.scale),
  );

  void _onSignal(PointerSignalEvent event) {
    if (event.kind == PointerDeviceKind.mouse) _hover = event.localPosition;
    // Registering lets a scrollable box claim the wheel first.
    GestureBinding.instance.pointerSignalResolver.register(event, (e) {
      if (e is PointerScrollEvent) {
        if (HardwareKeyboard.instance.isControlPressed) {
          _setView(
            (g, v) =>
                g.zoomAt(v, e.localPosition, math.exp(-e.scrollDelta.dy / 300)),
          );
        } else {
          var d = e.scrollDelta;
          if (HardwareKeyboard.instance.isShiftPressed && d.dx == 0) {
            d = Offset(d.dy, 0);
          }
          _setView((g, v) => g.pan(v, -d));
        }
      } else if (e is PointerScaleEvent) {
        _setView((g, v) => g.zoomAt(v, e.localPosition, e.scale));
      }
    });
  }

  /// The two first fingers' centre and distance, or null with fewer.
  (Offset, double)? _touchPair() {
    if (_touches.length < 2) return null;
    final it = _touches.values.iterator;
    it.moveNext();
    final a = it.current;
    it.moveNext();
    final b = it.current;
    return ((a + b) / 2, (a - b).distance);
  }

  void _touchDown(PointerDownEvent e) {
    if (_touches.isEmpty) _multiTouch = false;
    if (e.kind != PointerDeviceKind.touch) return;
    // A finger that lands during a pen stroke is a resting hand.
    if (_penHolds) _palmPointers.add(e.pointer);
    _touches[e.pointer] = e.localPosition;
    _startPinch();
  }

  /// Starts the two-finger gesture once two fingers are down and no pen or
  /// mouse session holds the input (a resting palm must not interrupt a
  /// stroke; the next finger to land starts the pinch).
  void _startPinch() {
    if (_touches.length < 2 || _multiTouch) {
      if (_multiTouch) _resetPair();
      return;
    }
    if (_penHolds) return;
    // The first finger was only the start of a pinch: a tool session it
    // began (an ink stroke) is dropped.
    _multiTouch = true;
    _multiTouchActive.value = true;
    _touchStartScale = _view?.scale;
    _cancelSession();
    _resetPair();
  }

  /// Ends the two-finger gesture without waiting for the fingers to lift.
  void _endPinch() {
    _multiTouch = false;
    _multiTouchActive.value = false;
    _touchFocal = null;
    _touchSpan = null;
    _touchStartScale = null;
  }

  /// Takes the fingers' current centre and distance as the basis for the
  /// next move, so a change of which two fingers count never jumps the view.
  void _resetPair() {
    final pair = _touchPair();
    _touchFocal = pair?.$1;
    _touchSpan = pair?.$2;
  }

  /// Handles a touch move; true if it belongs to a two-finger gesture.
  bool _touchMove(PointerMoveEvent e) {
    if (e.kind != PointerDeviceKind.touch || !_touches.containsKey(e.pointer)) {
      return false;
    }
    _touches[e.pointer] = e.localPosition;
    if (!_multiTouch) return false;
    final pair = _touchPair();
    final focal = _touchFocal;
    final span = _touchSpan;
    if (pair == null || focal == null || span == null) return true;
    _touchFocal = pair.$1;
    _touchSpan = pair.$2;
    // The content under the fingers stays under them: pan by the focal
    // point's move, zoom by the change of their distance around it.
    final factor = span > 0 && pair.$2 > 0 ? pair.$2 / span : 1.0;
    final start = _touchStartScale;
    _setView(
      (g, v) => g.zoomAt(
        v,
        pair.$1,
        factor,
        pan: pair.$1 - focal,
        floor: start == null
            ? null
            : math.min(g.minScale, math.max(start, g.lowestScale)),
      ),
    );
    return true;
  }

  void _touchEnd(PointerEvent e) {
    if (_touches.remove(e.pointer) == null) return;
    // With one finger left the gesture is over; that finger does nothing
    // more until it lifts.
    _resetPair();
    if (_touches.isEmpty) _multiTouchActive.value = false;
  }

  // The pick list (0024, 0129) ---------------------------------------------

  /// Whether the mouse press [e] picks among the boxes under it: a primary
  /// click with Alt (Option) held, Select and type, a page that can be
  /// changed, boxes under the point, and no link under it in the topmost one.
  bool _mousePicks(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.mouse || e.buttons != kPrimaryButton) return false;
    if (_readOnly || _focusOn || _tools.active != null || !pickModifierHeld(HardwareKeyboard.instance)) {
      return false;
    }
    final world = pageAtGlobal(e.position);
    if (world == null) return false;
    final rows = nodesAtPoint(_c.page, world);
    return rows.isNotEmpty && !_linkAt(rows.first, e.position);
  }

  /// Whether box [id], when it is live (module on and allowed here), has a
  /// link at the screen point [global] (Box API 0.15).
  bool _linkAt(String id, Offset global) {
    final node = _c.page.node(id);
    if (node is! BoxRecord || _off.contains(node.typeId)) return false;
    if (_c.modules.codecs.resolve(node) is! LiveBox) return false;
    return _c.modules.moduleFor(node.typeId)?.linkAt(id, global) ?? false;
  }

  /// Whether the touch [e] may start a hold: no tool, a page that can be
  /// changed and boxes under the finger. On a desktop platform a finger in
  /// the box being edited is the editor's (it moves the caret at once).
  bool _touchJoins(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.touch || _readOnly || _focusOn || _tools.active != null) return false;
    final world = pageAtGlobal(e.position);
    if (world == null || nodesAtPoint(_c.page, world).isEmpty) return false;
    final editing = _c.editingId;
    if (editing != null && _desktop) {
      final b = _c.page.node(editing)?.bounds;
      if (b != null && b.rect.contains(world)) return false;
    }
    return true;
  }

  static bool get _desktop => switch (defaultTargetPlatform) {
    TargetPlatform.windows || TargetPlatform.linux || TargetPlatform.macOS => true,
    _ => false,
  };

  /// What the list says for [node]: its type, then its first words.
  String _pickLabel(CanvasNode node) => pickRowLabel(
    node,
    typeName: (id) => widget.boxTypeName?.call(id),
    known: node is BoxRecord && _c.modules.codecs.codecFor(node.typeId) != null,
  );

  void _openPickList(Offset global) {
    if (!mounted || _readOnly || _focusOn || _pickOpen || _contextOpen.value) return;
    final world = pageAtGlobal(global);
    final area = _areaKey.currentContext?.findRenderObject();
    if (world == null || area is! RenderBox || !area.hasSize) return;
    if (nodesAtPoint(_c.page, world).isEmpty) return;
    _pickOpen = true;
    _pickClose.value = false;
    _pickHighlight.value = null;
    unawaited(
      showBoxPickList(
        context,
        controller: _c,
        world: world,
        anchor: global,
        within: area.localToGlobal(Offset.zero) & area.size,
        highlight: _pickHighlight,
        closeSignal: _pickClose,
        label: _pickLabel,
      ).then((choice) {
        _pickOpen = false;
        if (!mounted) {
          if (_disposedWhileOpen) _pickHighlight.dispose();
          return;
        }
        _pickHighlight.value = null;
        final id = choice?.id;
        if (id != null && _c.page.node(id) != null) _c.select(id);
        // The route's own focus scope goes with the next frame. A row's More
        // opens that box's menu in the same callback, after the canvas has
        // the focus (so the canvas is the menu's origin and the menu keeps
        // the focus it takes).
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (!mounted) return;
          _focus.requestFocus();
          if (choice != null && choice.more && _c.page.node(choice.id) != null) {
            _openContextAt(global, boxId: choice.id);
          }
        });
        SchedulerBinding.instance.scheduleFrame();
      }),
    );
  }

  void _onBackgroundTap(TapUpDetails d) {
    final v = _view;
    // A tap with two fingers never gets here: the gesture arena (the
    // InteractiveViewer's scale recognizer) suppresses it; the "pinch then
    // lift" test guards that.
    if (v == null || _readOnly || _focusOn || _tools.active != null) return;
    if (d.kind == PointerDeviceKind.touch && _upWasPalm) return;
    // An Alt click that picks among boxes (or finds none) makes no box.
    if (d.kind == PointerDeviceKind.mouse && pickModifierHeld(HardwareKeyboard.instance)) return;
    if (_pressedPreview case final id?) {
      _c.select(id);
      openBox(id);
      return;
    }
    final world = v.toWorld(d.localPosition);
    // A click that lands on a box's chrome or snapshot isn't a canvas click.
    if (nodesAtPoint(_c.page, world).isNotEmpty) return;
    if (_keptByPress) return;
    // A blank click ends a multi-selection first and makes no box.
    if (_c.multiSelection.isNotEmpty) {
      _c.clearMulti();
      return;
    }
    // Place the box so the caret lands near the click.
    _c.createBoxAt(Bounds(world.dx - 10, world.dy - 14, 0, 0));
  }

  // Context menus ----------------------------------------------------------

  /// Whether a secondary press of a mouse opens a menu: a secondary button
  /// alone, or on macOS a primary press with Ctrl (the system's secondary
  /// click), on the page area.
  bool _mouseOpens(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.mouse || _view == null) return false;
    if (e.buttons != kSecondaryMouseButton && !_ctrlPrimary(e)) return false;
    return pageAtGlobal(e.position) != null;
  }

  /// macOS's Ctrl+click: a primary press with Ctrl, which means nothing else
  /// there (links use Cmd).
  bool _ctrlPrimary(PointerDownEvent e) =>
      defaultTargetPlatform == TargetPlatform.macOS &&
      e.kind == PointerDeviceKind.mouse &&
      e.buttons == kPrimaryButton &&
      HardwareKeyboard.instance.isControlPressed &&
      !HardwareKeyboard.instance.isAltPressed &&
      !HardwareKeyboard.instance.isMetaPressed;

  // Multi-select ------------------------------------------------------------

  /// Whether the multi-select modifiers are held: Ctrl+Shift, or Cmd+Shift on
  /// macOS (where Ctrl+click is the secondary click), without Alt.
  bool get _multiChord {
    final k = HardwareKeyboard.instance;
    final mac = defaultTargetPlatform == TargetPlatform.macOS;
    final primary = mac ? k.isMetaPressed && !k.isControlPressed : k.isControlPressed && !k.isMetaPressed;
    return primary && k.isShiftPressed && !k.isAltPressed;
  }

  /// Whether the press [e] is a multi-select click that boxes must not take as
  /// their own: one that toggles a box, or, with a set, the same chord on a link
  /// (which opens, and leaves the set alone).
  bool _multiClick(PointerDownEvent e) {
    if (_multiTarget(e) != null) return true;
    return _c.multiSelection.isNotEmpty &&
        e.kind == PointerDeviceKind.mouse &&
        e.buttons == kPrimaryButton &&
        _multiChord;
  }

  /// The box a Ctrl+Shift click (Cmd+Shift on macOS, where Ctrl+click is the
  /// secondary click) at [e] would add to the multi-selection or remove, or
  /// null: only a primary mouse press on the topmost box with no link under
  /// it, with no tool, drag, menu or editor in the way.
  String? _multiTarget(PointerDownEvent e) {
    if (e.kind != PointerDeviceKind.mouse || e.buttons != kPrimaryButton || _view == null) {
      return null;
    }
    if (_readOnly || _tools.active != null || _pickOpen || _contextSession != null) return null;
    if (!_multiChord) return null;
    final world = pageAtGlobal(e.position);
    if (world == null) return null;
    final rows = nodesAtPoint(_c.page, world);
    if (rows.isEmpty) return null;
    // A link opens as it does with Ctrl or Cmd alone; nothing toggles.
    if (_linkAt(rows.first, e.position)) return null;
    return _c.canToggleMulti(rows.first) ? rows.first : null;
  }



  bool _targetChanged(_ContextTarget t) {
    final id = t.boxId;
    if (id == null) return false;
    final n = _c.page.node(id);
    if (n == null || (n is BoxRecord) != t.isRecord) return true;
    if (n is BoxRecord && (n.typeId != t.typeId || _off.contains(n.typeId) != t.off)) return true;
    return false;
  }

  // The box half of the revalidation while a menu is open: the target box
  // goes, or changes kind, type or disallowed state.
  void _checkContextTarget() {
    final s = _contextSession;
    if (s == null) return;
    // A change of writability closes the menu: what it offered (and what is
    // selected) was for the other state.
    if (_targetChanged(s.target) || _readOnly != s.target.readOnly) _contextClose.value = true;
  }

  /// Opens the context menu at the screen point [global]: for the box at the
  /// point (or [boxId] when given), else for the empty canvas ([forceCanvas]
  /// skips the lookup). With a note being edited, a menu for that note or the
  /// canvas takes the editor focus hold and gives focus back to the editor.
  void _openContextAt(
    Offset global, {
    String? boxId,
    bool forceCanvas = false,
    bool mouse = false,
  }) {
    if (!mounted || _pickOpen || _contextSession != null) return;
    final world = pageAtGlobal(global);
    final area = _areaKey.currentContext?.findRenderObject();
    if (world == null || area is! RenderBox || !area.hasSize) return;
    // In Focus view the box shown is the target wherever the press is.
    String? id = _c.focusViewId ?? boxId;
    if (id == null && !forceCanvas) {
      final rows = nodesAtPoint(_c.page, world);
      if (rows.isNotEmpty) id = rows.first;
    }
    final node = id == null ? null : _c.page.node(id);
    if (id != null && node == null) return;

    final c = _c;
    final editing = c.editingId;
    // A note being edited keeps its editor and selection through a hold, for
    // any target. Another box is selected only when an entry is chosen (the
    // note leaves its editor then), never on open.
    final hold = editing != null;
    final origin = hold ? FocusManager.instance.primaryFocus : _focus;

    final target = _ContextTarget(
      controller: c,
      registry: _commands,
      pageId: c.page.id,
      world: world,
      boxId: id,
      isRecord: node is BoxRecord,
      typeId: node is BoxRecord ? node.typeId : null,
      off: node is BoxRecord && _off.contains(node.typeId),
      readOnly: _readOnly,
    );

    final boxesHere = Command(
      id: contextPickId,
      label: 'Pick overlapping box…',
      icon: Icons.layers_rounded,
      listenable: Listenable.merge([c, _tools]),
      // Select tool, a writable page, no link under the point and at least two
      // boxes there (§6).
      enabled: () {
        if (_readOnly || _focusOn || _tools.active != null) return false;
        final rows = nodesAtPoint(c.page, world);
        return rows.length >= 2 && !_linkAt(rows.first, global);
      },
      invoke: () => _openPickList(global),
    );
    final paste = Command(
      id: CanvasCommands.paste,
      label: 'Paste',
      icon: Icons.content_paste_rounded,
      listenable: c,
      enabled: () => !_readOnly && widget.attachments != null,
      invoke: () => pasteFilesAt(world),
    );
    final spec = node == null || _readOnly
        ? canvasContextSpec(
            registry: _commands,
            paste: paste,
            readOnly: _readOnly,
            hidden: _placeholderIds,
            notAllowed: _notAllowedIds,
            listenable: c,
            focusView: node == null || target.off ? null : () => _c.canFocusView(id!),
            inFocusView: _focusOn,
          )
        : boxContextSpec(
            registry: _commands,
            boxesHere: boxesHere,
            disallowed: target.off,
            listenable: c,
            enabledFor: (commandId) => _boxEntryOn(id!, commandId),
            managed: c.page.meta.isManaged,
            inFocusView: _focusOn,
            // They act on the box that is worked in, so another box's menu
            // doesn't have them.
            tools: _c.editingId == id || _focusOn ? _toolsFor(target.typeId) : const [],
          );
    // The point commands the spec didn't take are not needed.
    for (final p in [boxesHere, paste]) {
      if (!spec.points.contains(p)) p.dispose();
    }
    // Nothing to offer (an empty target with nothing enabled, a disallowed box
    // that can't be deleted): no popup.
    if ((node == null || _readOnly || target.off) && !spec.entries.any((e) => e.enabled)) {
      for (final p in spec.points) {
        p.dispose();
      }
      return;
    }

    final session = _ContextSession(
      target,
      spec,
      origin,
      hold ? c : null,
      area: ValueNotifier(area.localToGlobal(Offset.zero) & area.size),
      selectedAtOpen: c.selectedId,
      editingAtOpen: editing,
      multiAtOpen: List.of(c.multiSelection),
    );
    session.holdNow();
    _contextSession = session;
    _watchContextRect(session);
    _contextClose.value = false;
    if (!_contextDisposed) _contextOpen.value = true;
    unawaited(
      showContextMenu(
        context,
        spec: spec,
        anchor: global,
        within: session.area,
        // A disallowed box and a read-only page always get the list.
        radial: mouse && !target.off && !_readOnly && widget.contextMenuStyle == ContextMenuStyle.radial,
        closeSignal: _contextClose,
      ).then((entry) => _contextDone(session, entry)),
    );
  }

  // The groups of [boxTools] for a box of [typeId], a dropdown given as its own
  // commands; none while all of them are off.
  List<List<Command>> _toolsFor(String? typeId) {
    final groups = [
      for (final group in resolveToolbarLayout(_commands, boxTools))
        [
          for (final c in group)
            if (typeId != null && c.id.startsWith('$typeId.') && !_notAllowedIds.contains(c.id))
              if (c.menu.isEmpty) c else ...c.menu.map((id) => _commands[id]).nonNulls,
        ],
    ];
    return [
      if (groups.any((g) => g.any((c) => c.enabled)))
        for (final g in groups)
          if (g.isNotEmpty) g,
    ];
  }

  /// Test hook: how many times the open-menu rect check has run.
  @visibleForTesting
  int contextRectChecks = 0;

  /// While [s] is the open menu, runs after each frame: the menu is laid out
  /// against the canvas rect as it is now (it moves with the toolbar wrapping, a
  /// bar appearing, a panel), so it is told the new rect. It closes only when
  /// the canvas is gone. Each run arms the next; nothing is armed once the menu
  /// ends or the canvas is disposed.
  void _watchContextRect(_ContextSession s) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !identical(_contextSession, s) || _contextClose.value) return;
      contextRectChecks++;
      _checkContextRect(s);
      _watchContextRect(s);
    });
  }

  void _checkContextRect(_ContextSession s) {
    final area = _areaKey.currentContext?.findRenderObject();
    if (area is! RenderBox || !area.hasSize) {
      _contextClose.value = true;
      return;
    }
    final rect = area.localToGlobal(Offset.zero) & area.size;
    if (rect != s.area.value) s.area.value = rect;
  }

  void _contextDone(_ContextSession s, ContextEntry? entry) {
    if (identical(_contextSession, s)) _contextSession = null;
    if (!_contextDisposed) _contextOpen.value = false;
    final binding = SchedulerBinding.instance;
    // The route's own focus scope goes with the next frame: focus goes back
    // to the origin after it, then the chosen entry runs, and the hold ends
    // after the frame that applied the focus.
    binding.addPostFrameCallback((_) {
      if (mounted) _focusOrigin(s.origin);
      // The chosen entry runs in the frame after the focus restore (task 6 order),
      // and the hold ends with it.
      binding.addPostFrameCallback((_) {
        s.releaseHold();
        final run = entry == null ? Future<void>.value() : _runContextEntry(s, entry);
        unawaited(
          run.whenComplete(() {
            for (final p in s.spec.points) {
              p.dispose();
            }
          }),
        );
      });
      binding.scheduleFrame();
    });
    binding.scheduleFrame();
  }

  void _focusOrigin(FocusNode? origin) {
    var usable = false;
    try {
      usable = origin != null && origin.context?.mounted == true && origin.canRequestFocus;
    } on Object {
      usable = false;
    }
    if (usable) {
      origin!.requestFocus();
    } else {
      _focus.requestFocus();
    }
  }

  Future<void> _runContextEntry(_ContextSession s, ContextEntry entry) async {
    final gate = debugBeforeContextRun;
    if (gate != null) await gate();
    if (!mounted) return;
    final t = s.target;
    final guard = CanvasTargetGuard(
      controller: t.controller,
      pageId: t.pageId,
      registry: t.registry,
    );
    if (!guard.holds(_c, _c.page.id, registry: _commands)) return;
    if (t.boxId != null && _targetChanged(t)) return;
    if (!entry.onTarget) {
      await _startWithInvocation(t, guard, entry.command.run);
      return;
    }
    // A box entry: select the target, look up the live command (it acts on the
    // selection) and check it is on for the target now. If not, nothing runs
    // and the selection goes back to what it was when the menu opened.
    final id = t.boxId!;
    final live = t.registry[entry.command.id];
    _c.select(id);
    if (live == null || !live.enabled) {
      final prior = s.selectedAtOpen;
      _c.select(prior != null && _c.page.node(prior) != null ? prior : null);
      // A refused choice leaves the multi-selection as it was.
      _c.restoreMulti(s.multiAtOpen);
      // The note that was being edited gets its editor back.
      final editing = s.editingAtOpen;
      if (editing != null && _c.page.node(editing) != null && _c.editingId != editing) {
        _focusOrigin(s.origin);
      }
      return;
    }
    // Choosing an entry for another box ends the edit of the note (0092).
    final editing = _c.editingId;
    if (editing != null && editing != id) _focus.requestFocus();
    await _startWithInvocation(t, guard, live.run);
  }

  CommandInvocation? _invocation;

  @override
  CommandInvocation? get invocation => _invocation;

  /// Calls [run] with [invocation] set for the point the menu opened at. Only
  /// the synchronous start of [run] sees it: it is cleared before the first
  /// await of the command returns here, and after a throw.
  Future<Object?> _startWithInvocation(
    _ContextTarget t,
    CanvasTargetGuard guard,
    Future<Object?> Function() run,
  ) {
    _invocation = CommandInvocation(
      t.world,
      () => mounted && !_readOnly && guard.holds(_c, _c.page.id, registry: _commands),
    );
    try {
      return run();
    } finally {
      _invocation = null;
    }
  }

  // Whether the box entry [commandId] is on for the box [id] (its arrange
  // moves, Delete): read for the menu's target, not for the selection.
  bool _boxEntryOn(String id, String commandId) {
    if (_readOnly) return false;
    final move = switch (commandId) {
      CanvasCommands.bringToFront => StackMove.front,
      CanvasCommands.bringForward => StackMove.forward,
      CanvasCommands.sendBackward => StackMove.backward,
      CanvasCommands.sendToBack => StackMove.back,
      _ => null,
    };
    if (move != null) return _c.canRestack(id, move);
    final node = _c.page.node(id);
    final layout = node is BoxRecord ? node.layout : null;
    switch (commandId) {
      case CanvasCommands.layoutPin:
        return _c.canLayout(id) && layout != null && !layout.pinned;
      case CanvasCommands.layoutUnpin:
        return _c.canLayout(id) && layout != null && layout.pinned;
      case CanvasCommands.layoutFull:
      case CanvasCommands.layoutMain:
      case CanvasCommands.layoutSide:
        return _c.canLayout(id) && layout != null;
      case CanvasCommands.layoutReturn:
        return _c.canReturnToLayout(id);
    }
    if (commandId == CanvasCommands.focusView) return _c.canFocusView(id);
    if (commandId.startsWith('${CanvasCommands.label}.')) return labelCommandsOn(_c, id);
    return commandId == CanvasCommands.delete && _c.canDelete(id);
  }

  /// Whether the focused thing is a text field of its own (a sticky label, an
  /// image caption, the title, the find bar): it keeps Shift+F10 and the Menu
  /// key.
  final GlobalKey _headerKey = GlobalKey();
  final GlobalKey _noticesKey = GlobalKey();

  // Whether the focus is inside the host's header (its page title) or notices.
  bool _headerOwnsFocus() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    var inside = false;
    ctx.visitAncestorElements((e) {
      if (e.widget.key == _headerKey || e.widget.key == _noticesKey) {
        inside = true;
        return false;
      }
      return true;
    });
    return inside;
  }

  bool _fieldOwnsKey() {
    if (_findFocus.hasFocus) return true;
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  static bool _isContextKey(KeyEvent e) {
    if (e.logicalKey == LogicalKeyboardKey.contextMenu) return true;
    final k = HardwareKeyboard.instance;
    return e.logicalKey == LogicalKeyboardKey.f10 &&
        k.isShiftPressed &&
        !k.isControlPressed &&
        !k.isAltPressed &&
        !k.isMetaPressed;
  }

  /// Opens the menu for the box being edited, else the selected box, else the
  /// canvas, anchored in the box or at the hover point or the middle of the
  /// view. A box outside the view is brought in first and the anchor is taken
  /// from the view after that frame.
  void _openContextFromKeyboard() {
    final id = _c.editingId ?? _c.selectedId;
    final node = id == null ? null : _c.page.node(id);
    final boxId = node?.bounds != null ? id : null;
    if (boxId != null) _revealBox(boxId);
    final binding = SchedulerBinding.instance;
    binding.addPostFrameCallback((_) {
      if (!mounted) return;
      final at = _keyboardAnchor(boxId);
      if (at == null) return;
      _openContextAt(at, boxId: boxId, forceCanvas: boxId == null);
    });
    binding.scheduleFrame();
  }

  /// The screen point a keyboard-opened menu is anchored at.
  Offset? _keyboardAnchor(String? boxId) {
    final area = _areaKey.currentContext?.findRenderObject();
    final v = _view;
    final g = _geometry;
    if (area is! RenderBox || !area.hasSize || v == null || g == null) return null;
    final viewport = Offset.zero & g.viewport;
    Offset local;
    final rect = boxId == null ? null : _c.page.node(boxId)?.bounds?.rect;
    if (rect != null) {
      final screen = Rect.fromPoints(v.toScreen(rect.topLeft), v.toScreen(rect.bottomRight));
      final vis = screen.intersect(viewport);
      if (vis.isEmpty) {
        local = viewport.center;
      } else {
        final corner = vis.topLeft + const Offset(12, 12);
        final ok =
            vis.contains(corner) && nodesAtPoint(_c.page, v.toWorld(corner)).firstOrNull == boxId;
        local = ok ? corner : vis.center;
      }
    } else {
      final h = _hover;
      local = h != null && nodesAtPoint(_c.page, v.toWorld(h)).isEmpty ? h : viewport.center;
    }
    return area.localToGlobal(local);
  }

  // V, or the plain letter of a tool.
  bool _isToolLetter(Command command) =>
      command.id == CanvasCommands.select || _c.modules.tools.any((t) => t.id == command.id);

  // Whether [command] picks a tool (its key is a plain letter) while a box is
  // selected: the letter was typed at the box, and a tool picked unseen makes
  // the next click ink or erase. V always works: it only puts a tool away. While
  // a tool is active the letters switch tools, also with a box selected since
  // (one just inserted). In Focus view the tools left are the shown box's own,
  // so their keys work.
  bool _typedAtBox(Command command) {
    if (_tools.active != null || _focusOn) return false;
    if (_c.selectedId == null && _c.multiSelection.isEmpty) return false;
    return _c.modules.tools.any((t) => t.id == command.id);
  }

  /// Keys are looked up in the command registry. Keys bubble up from a
  /// focused editor: only the commands that work while editing (zoom,
  /// Escape) answer them, the rest is left to the editor. A read-only page
  /// answers only to the commands that work there (zoom).
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    // While a context menu is open no key acts on the canvas (Delete, Ctrl+Z,
    // V, P and E would change the page or the tool under the menu).
    if (_contextSession != null) return KeyEventResult.ignored;
    // Shift+F10 and the Menu key open the context menu, also from a note being
    // edited; a text field of its own (a label, a caption, the find bar) keeps
    // them.
    if (event is KeyDownEvent && _isContextKey(event)) {
      if (_fieldOwnsKey()) return KeyEventResult.ignored;
      if (_pickOpen) return KeyEventResult.handled;
      _openContextFromKeyboard();
      return KeyEventResult.handled;
    }
    if (_typing != null) {
      // Left to the text input, so no letter picks a tool.
      if (_isTyping(event)) return KeyEventResult.ignored;
      if (event.logicalKey == LogicalKeyboardKey.escape) _endTyping(keep: false);
    }
    final command = _commands.resolve(
      event,
      // The find bar's text field, and any other (the host's page title), own
      // the keys like a box's editor does.
      editing: _c.editingId != null || _fieldOwnsKey(),
      readOnly: _readOnly,
    );
    // Escape in the host's own header (its page title) is the field's;
    // it never clears the selection. A box's own fields still reach the canvas.
    if (command != null && command.id == CanvasCommands.escape && _c.editingId == null && _headerOwnsFocus()) {
      return KeyEventResult.ignored;
    }
    if (command == null) return KeyEventResult.ignored;
    if (!_toolLetters && _isToolLetter(command)) return KeyEventResult.ignored;
    if (_typedAtBox(command)) return KeyEventResult.ignored;
    // In Focus view a key never removes the box shown: Delete there is meant for
    // something in the box. The menus and the toolbar still delete it.
    if (_focusOn && command.id == CanvasCommands.delete) return KeyEventResult.handled;
    command.run();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    assert(
      setEquals(_off, _c.disallowedTypes),
      'The owner of the controller sets controller.disallowedTypes to the '
      'same set it gives PageCanvas.disallowedTypes.',
    );
    final scheme = Theme.of(context).colorScheme;
    _brightness = Theme.of(context).brightness;
    _colors = NotedColors.of(context);
    _toolbarScale = _view?.scale;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The toolbar takes no focus, but a click on it ends a text field
          // outside the page's boxes (the host's page title).
          if (widget.toolbar case final layout?) Listener(
            onPointerDown: (_) => _takeIdleFocus(),
            child: CommandToolbar(
              registry: _commands,
              layout: layout,
              readOnly: _readOnly,
              activeTool: _readOnly ? null : _tools.active?.id,
            ),
          ),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (widget.sidePanel == null)
                  _canvasColumn(scheme)
                else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(child: _canvasColumn(scheme)),
                      _aside(widget.sidePanel!(context, _commands)),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // The canvas area between the host's header and footer, if it has them. The
  // overlay panel covers the header and the area but not the footer (the
  // status strip stays visible under it).
  Widget _canvasColumn(ColorScheme scheme) {
    final (header, footer) = (widget.header, widget.footer);
    final overlay = widget.overlayPanel;
    // The canvas area's place never changes when Focus view starts or ends: a
    // box moved in the tree would end its editing.
    final band = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (header != null) KeyedSubtree(key: _headerKey, child: _aside(header)),
        KeyedSubtree(
          key: _noticesKey,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: widget.notices),
        ),
        KeyedSubtree(key: const ValueKey('focus-strip-slot'), child: _focusStrip(scheme)),
        Expanded(key: const ValueKey('canvas-area-slot'), child: _canvasArea(scheme)),
      ],
    );
    // A Stack either way, so the header keeps its state when the overlay comes.
    final covered = Stack(
      fit: StackFit.expand,
      children: [band, if (overlay != null) _aside(overlay(context, _commands))],
    );
    if (footer == null) return covered;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [Expanded(child: covered), _aside(footer)],
    );
  }

  // The note being composed, as its module shows it, above the boxes.
  Widget _previewHost(BoxRecord box, Offset childOrigin) => Positioned.fill(
    key: const ValueKey('typed-preview'),
    child: IgnorePointer(
      child: ExcludeFocus(
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            BoxHost(
              key: ValueKey(box.id),
              node: box,
              controller: _c,
              childOrigin: childOrigin,
              scaleOf: () => scale,
              onGripTap: () {},
              readOnly: true,
              attachments: widget.attachments,
              onRequestBounds: _measuredPreview,
            ),
          ],
        ),
      ),
    ),
  );

  // The boxes' widgets, kept while nothing they show has changed. Panning and
  // zooming rebuild this widget on every frame, but a BoxHost reads the zoom
  // when it needs it (BoxHost.scaleOf), so the same widget instances can be
  // handed to the Stack again and Flutter then skips every box (editors
  // included). The list is made again whenever the controller notifies (the
  // page, the selection, editing, read-only), and when the canvas child's
  // origin, the read-only state, the find model or the controller change.
  //
  // Each box's widget is also kept on its own while what that box shows is
  // unchanged: its node (the page replaces the node object of a box that
  // changes and keeps the others; compared by identity), whether it is
  // selected or being edited, and the read-only state. So when one note grows
  // with its text, only that box rebuilds, not every box on the page.
  List<Widget>? _hostWidgets;
  int _hostsRevision = 0;
  (int, CanvasController, Offset, bool, PageFind, String?, Size?)? _hostsKey;
  final Map<String, ((CanvasNode, bool, bool, bool, bool, BoxPresentation, Size?), BoxHost)> _hostPerBox = {};

  // [fill] is the size the box in Focus view is laid out at, or null.
  List<Widget> _boxHosts(Offset childOrigin, bool readOnly, Size? fill) {
    final shown = _c.focusViewId;
    final key = (_hostsRevision, _c, childOrigin, readOnly, _find, shown, fill);
    final cached = _hostWidgets;
    if (cached != null && _hostsKey == key) return cached;
    final previous = _hostsKey;
    // Something every box uses changed: make every widget again.
    if (previous == null || (previous.$2, previous.$3, previous.$4, previous.$5) != (key.$2, key.$3, key.$4, key.$5)) {
      _hostPerBox.clear();
    }
    _hostsKey = key;
    final kept = <String, ((CanvasNode, bool, bool, bool, bool, BoxPresentation, Size?), BoxHost)>{};
    final hosts = <Widget>[];
    for (final node in _c.page.nodes) {
      final presentation = shown == null
          ? BoxPresentation.normal
          : shown == node.id
          ? BoxPresentation.focused
          : BoxPresentation.hidden;
      final size = presentation == BoxPresentation.focused ? fill : null;
      final boxKey = (
        node,
        _c.selectedId == node.id,
        _c.editingId == node.id,
        _c.readOnly,
        _c.multiSelection.contains(node.id),
        presentation,
        size,
      );
      final old = _hostPerBox[node.id];
      final host = old != null && old.$1 == boxKey
          ? old.$2
          : BoxHost(
              key: ValueKey(node.id),
              node: node,
              controller: _c,
              childOrigin: childOrigin,
              scaleOf: () => scale,
              multiTouch: _multiTouchActive,
              inkedBy: _boxIgnores,
              typeName: widget.boxTypeName,
              toolActive: () => _tools.active != null,
              onGripTap: _focus.requestFocus,
              onKeyboardOpen: () => _showOpened(node.id),
              openers: _openers,
              readOnly: readOnly,
              find: _find,
              attachments: widget.attachments,
              insertFilesBeside: _readOnly ? null : _insertFilesBeside,
              disallowedTypes: _off,
              snapshotLabel: widget.snapshotLabel,
              onIssueTap: (id) => unawaited(openIssues(onlyBox: id)),
              presentation: presentation,
              fillSize: size,
            );
      kept[node.id] = (boxKey, host);
      hosts.add(host);
    }
    _hostPerBox
      ..clear()
      ..addAll(kept);
    return _hostWidgets = hosts;
  }

  Widget _canvasArea(ColorScheme scheme) {
    return Listener(
      key: _areaKey,
      onPointerDown: (_) {
        _toolLetters = true;
        _keptByPress = false;
        _pressedPreview = null;
      },
      child: _canvasLayout(scheme),
    );
  }

  final GlobalKey _areaKey = GlobalKey();

  /// The page point under the screen point [global], or null if the canvas
  /// isn't laid out. In Focus view it is the point of the page's view that comes
  /// back, so files dropped there are seen.
  Offset? pageAtGlobal(Offset global) {
    final box = _areaKey.currentContext?.findRenderObject();
    final v = _pageView ?? _view;
    if (box is! RenderBox || !box.hasSize || v == null) return null;
    return v.toWorld(box.globalToLocal(global));
  }

  /// Whether the screen point [global] is over the canvas viewport (not the
  /// toolbar, the host's header or footer, or a side panel), and no overlay
  /// panel (with its scrim) is open.
  bool viewportContains(Offset global) {
    final box = _areaKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return false;
    // The overlay panel and its scrim cover the whole canvas area.
    if (widget.overlayPanel != null && !_focusOn) return false;
    return (Offset.zero & box.size).contains(box.globalToLocal(global));
  }

  /// Creates boxes for files dropped at the screen point [global], or gives
  /// them to the file taker of the box there.
  Future<void> dropFiles(List<IncomingFile> files, Offset global) async {
    final target = _pasteTarget(pageAtGlobal(global), drop: true);
    if (target == null || files.isEmpty) return;
    await _insertFilesInto(target, _handOver(target, files));
  }

  Widget _canvasLayout(ColorScheme scheme) {
    return LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          final page = _contentRect();
          _trackEmptied(page, size);
          final focusId = _c.focusViewId;
          final shown = focusId == null ? null : _c.page.node(focusId)?.bounds;
          final fill = shown != null && _filled ? Size(math.max(1, size.width), math.max(1, size.height)) : null;
          // In Focus view the box is the content. One that fills the area makes
          // the canvas child exactly the area (the geometry adds the chrome
          // padding), so a click anywhere in it reaches the box.
          final content = fill != null
              ? (Offset(shown!.x, shown.y) & fill).deflate(canvasChromePadding)
              : shown?.rect ?? page ?? _emptied;
          // What must be reachable besides the boxes.
          final area = _sessionArea ?? _typedPreview?.bounds.rect;
          final g = CanvasGeometry.compute(
            content: area == null
                ? content
                : (content?.expandToInclude(area) ?? area),
            viewport: size,
          );
          _geometry = g;
          if (_typing != null) _placeInput();
          final CanvasView view;
          if (fill != null) {
            view = CanvasView(1, -g.child.topLeft);
          } else if (shown != null && _fitKey != (focusId!, size, shown) && (_fitKey == null || !_handsBusy)) {
            _fitKey = (focusId, size, shown);
            _fitWaits = false;
            view = _fitted(g, shown.rect);
          } else {
            _fitWaits = shown != null && _fitKey != (focusId!, size, shown);
            view = g.clamp(_view ?? g.initial(content));
          }
          _view = view;
          // The toolbar is built before this runs: if the view settled on a
          // zoom it doesn't show, rebuild once so its percentage is right.
          if (view.scale != _toolbarScale) {
            SchedulerBinding.instance.addPostFrameCallback((_) {
              if (mounted) setState(() {});
            });
          }
          final matrix = g.matrixFor(view);
          if (_transform.value != matrix) _transform.value = matrix;

          final readOnly = _readOnly;
          final issueCount = readOnly ? 0 : _issues.length;
          final showIssueIcon = issueCount > 0 && !_issuesOpen;
          // A tool picked on another page does nothing on a read-only one.
          final tool = readOnly ? null : _tools.active;
          return Stack(
            children: [
              Positioned.fill(
                child: Listener(
                  onPointerSignal: _onSignal,
                  onPointerDown: (e) {
                    _lastClick = null;
                    if (e.buttons & kMiddleMouseButton != 0) {
                      _middlePointer = e.pointer;
                    } else {
                      if (e.kind == PointerDeviceKind.stylus ||
                          e.kind == PointerDeviceKind.invertedStylus) {
                        _inkSerial++;
                      }
                      _touchDown(e);
                      if (e.kind == PointerDeviceKind.touch) {
                        // A second finger never starts a tool session.
                        if (!_multiTouch) _toolDown(e);
                      } else {
                        // A pen or mouse takes the input over: resting
                        // fingers stop panning and zooming.
                        _endPinch();
                        _toolDown(e);
                        // A finger already down is a resting hand.
                        if (_session != null || _refusedPen != null) _palmPointers.addAll(_touches.keys);
                      }
                      if (e.buttons == kPrimaryButton && !_inkedBy(e.kind)) _press = (e.pointer, e.localPosition);
                    }
                  },
                  onPointerMove: (e) {
                    if (e.pointer == _middlePointer) {
                      _setView((g, v) => g.pan(v, e.delta));
                    } else if (!_touchMove(e)) {
                      _toolMove(e);
                    }
                  },
                  onPointerUp: (e) {
                    if (e.pointer == _middlePointer) _middlePointer = null;
                    _upWasPalm = _palmPointers.remove(e.pointer);
                    _pressUp(e);
                    _touchEnd(e);
                    _toolUp(e);
                    if (e.pointer == _refusedPen) _refusedPen = null;
                    _fitAfter();
                  },
                  onPointerCancel: (e) {
                    if (e.pointer == _middlePointer) _middlePointer = null;
                    _palmPointers.remove(e.pointer);
                    _touchEnd(e);
                    if (e.pointer == _sessionPointer) _cancelSession();
                    if (e.pointer == _refusedPen) _refusedPen = null;
                    _fitAfter();
                  },
                  onPointerHover: (e) {
                    if (e.kind == PointerDeviceKind.mouse) {
                      _hover = e.localPosition;
                    }
                  },
                  onPointerPanZoomStart: (_) {
                    _trackpadPans = true;
                    _pinchStartScale = _view?.scale ?? 1;
                    _pinchPan = Offset.zero;
                  },
                  onPointerPanZoomUpdate: (e) {
                    // A box that scrolls has claimed this gesture's panning
                    // (BoxScrollScope); a pinch still zooms the canvas.
                    final claimed = TrackpadClaims.isClaimed(e.pointer);
                    // The focal point is where the fingers are now: the
                    // gesture's start plus its pan so far. The scale is
                    // the start scale times the gesture's cumulative scale,
                    // so it never drifts; the content under the fingers
                    // stays under them at every step.
                    // (e.pan, not e.localPan: Flutter transforms that as a
                    // position, so it would include the canvas's offset.)
                    final pan = claimed ? Offset.zero : e.pan;
                    final step = pan - _pinchPan;
                    _pinchPan = pan;
                    _setView(
                      (g, v) => g.zoomAt(
                        v,
                        e.localPosition + pan,
                        _pinchStartScale * e.scale / v.scale,
                        pan: step,
                        floor: math.min(
                          g.minScale,
                          math.max(_pinchStartScale, g.lowestScale),
                        ),
                      ),
                    );
                  },
                  onPointerPanZoomEnd: (e) {
                    _trackpadPans = false;
                    TrackpadClaims.release(e.pointer);
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: _onBackgroundTap,
                    // A pen's pointer wins the arena at once, so no box under
                    // it moves, resizes or places a caret: it inks (0033).
                    child: RawGestureDetector(
                      behavior: HitTestBehavior.translucent,
                      gestures: {
                        _PenClaim:
                            GestureRecognizerFactoryWithHandlers<_PenClaim>(
                              _PenClaim.new,
                              (r) => r.inks = _inkedBy,
                            ),
                        _PickClaim:
                            GestureRecognizerFactoryWithHandlers<_PickClaim>(
                              _PickClaim.new,
                              (r) => r
                                ..picks = _mousePicks
                                ..joins = _touchJoins
                                ..serial = (() => _inkSerial)
                                ..blocked = (() => _upWasPalm || _multiTouch)
                                ..onPick = _openPickList,
                            ),
                        _MultiClaim:
                            GestureRecognizerFactoryWithHandlers<_MultiClaim>(
                              _MultiClaim.new,
                              (r) => r
                                ..target = _multiTarget
                                ..onToggle = ((id) {
                                  if (_c.toggleMulti(id)) _focus.requestFocus();
                                }),
                            ),
                        _ContextClaim:
                            GestureRecognizerFactoryWithHandlers<_ContextClaim>(
                              _ContextClaim.new,
                              (r) => r
                                ..opensMouse = _mouseOpens
                                ..ctrlPrimary = _ctrlPrimary
                                ..onOpen = ((global, {required mouse}) =>
                                    _openContextAt(global, mouse: mouse)),
                            ),
                      },
                      child: MouseRegion(
                      onExit: (_) => _hover = null,
                      cursor: tool?.cursor ?? MouseCursor.defer,
                      child: ColoredBox(
                        color: scheme.surfaceContainerLowest,
                        child: CustomPaint(
                          painter: PageBackgroundPainter(
                            background: _c.page.meta.background,
                            view: view,
                            pitch: NotedMetrics.of(context).paperPitch,
                            lineColor: _colors.paperLine,
                            dotColor: _colors.paperDot,
                            marginColor: _colors.paperMargin,
                            devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
                          ),
                          child: InteractiveViewer(
                          transformationController: _transform,
                          constrained: false,
                          panEnabled: false,
                          scaleEnabled: false,
                          boundaryMargin: g.boundaryMargin,
                          minScale: g.lowestScale,
                          maxScale: g.maxScale,
                          child: SizedBox(
                            width: g.child.width,
                            height: g.child.height,
                            // With a tool active, input goes to the tool only.
                            child: IgnorePointer(
                              ignoring: tool != null,
                              child: CanvasZoomStep(
                                scale: view.scale,
                                child: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    ..._boxHosts(g.child.topLeft, readOnly, fill),
                                    if (_typedPreview case final box?) _previewHost(box, g.child.topLeft),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        ),
                      ),
                    ),
                    ),
                  ),
                ),
              ),
              // The box the pick list points at, outlined with the rest dimmed,
              // and a selected box that another covers (BoxFrame).
              Positioned.fill(
                child: IgnorePointer(
                  child: ClipRect(
                    key: PageCanvas.pickOverlayKey,
                    child: CustomPaint(
                      painter: _PickOverlayPainter(
                        this,
                        Listenable.merge([_pickHighlight, _overlay]),
                      ),
                    ),
                  ),
                ),
              ),
              // The tool session's live feedback, in page coordinates, above
              // every box (0016: the stroke in progress is on a top overlay).
              Positioned.fill(
                child: IgnorePointer(
                  // Clipped to the canvas: ink in progress never paints
                  // over the sidebar or other UI.
                  child: ClipRect(
                    key: PageCanvas.overlayKey,
                    child: CustomPaint(
                      painter: _ToolOverlayPainter(this, _overlay),
                    ),
                  ),
                ),
              ),
              // The multi-selection's count, announced when it changes.
              Positioned(
                left: 0,
                top: 0,
                child: ListenableBuilder(
                  listenable: _c,
                  builder: (context, _) {
                    final n = _c.multiSelection.length;
                    return n < 2
                        ? const SizedBox.shrink()
                        : Semantics(
                            container: true,
                            liveRegion: true,
                            label: '$n boxes selected',
                            child: const SizedBox(width: 1, height: 1),
                          );
                  },
                ),
              ),
              // The find bar, top right under the toolbar.
              Positioned(
                top: NotedMetrics.of(context).space2,
                right: NotedMetrics.of(context).space4 + (showIssueIcon ? _issueIconSize + 8 : 0),
                child: ListenableBuilder(
                  listenable: _find,
                  builder: (context, _) => _find.isOpen
                      ? FindBar(
                          find: _find,
                          focusNode: _findFocus,
                          onClose: closeFind,
                        )
                      : const SizedBox.shrink(),
                ),
              ),
              // The page's issues, folded into a red circle in the corner.
              if (showIssueIcon)
                Positioned(
                  top: NotedMetrics.of(context).space2,
                  right: NotedMetrics.of(context).space4,
                  child: _IssuesIcon(
                    count: issueCount,
                    onTap: () => unawaited(openIssues()),
                  ),
                ),
              if (kDebugMode)
                Positioned(
                  left: 12,
                  bottom: 12,
                  child: _InputReadout(stats: _stats),
                ),
            ],
          );
        },
    );
  }
}

/// Wins the gesture arena at once for a pen's pointer (when [inks] says it
/// inks), so boxes under it see no tap or drag.
class _PenClaim extends OneSequenceGestureRecognizer {
  _PenClaim()
    : super(
        supportedDevices: {
          PointerDeviceKind.stylus,
          PointerDeviceKind.invertedStylus,
        },
      );

  bool Function(PointerDeviceKind kind) inks = (_) => false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (!inks(event.kind)) return;
    startTrackingPointer(event.pointer, event.transform);
    resolve(GestureDisposition.accepted);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      stopTrackingPointer(event.pointer);
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'pen claim';
}

/// Takes a Ctrl+Shift click (Cmd+Shift on macOS) on a box at once, so no box
/// sees a click, a drag or a caret from it, and adds or removes that box on
/// the release (unless the pointer moved past [kTouchSlop]).
class _MultiClaim extends OneSequenceGestureRecognizer {
  _MultiClaim() : super(supportedDevices: {PointerDeviceKind.mouse});

  String? Function(PointerDownEvent e) target = (_) => null;
  void Function(String id) onToggle = (_) {};

  final Map<int, (String, Offset)> _downs = {};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    final id = target(event);
    if (id == null) return;
    _downs[event.pointer] = (id, event.position);
    startTrackingPointer(event.pointer, event.transform);
    resolvePointer(event.pointer, GestureDisposition.accepted);
  }

  @override
  void handleEvent(PointerEvent event) {
    final down = _downs[event.pointer];
    if (down == null) return;
    if (event is PointerUpEvent) {
      _downs.remove(event.pointer);
      stopTrackingPointer(event.pointer);
      if ((event.position - down.$2).distance <= kTouchSlop) onToggle(down.$1);
    } else if (event is PointerCancelEvent) {
      _downs.remove(event.pointer);
      stopTrackingPointer(event.pointer);
    }
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'multi-select claim';
}

/// What a [_PickClaim] knows of one pointer.
class _PickHold {
  _PickHold(this.down, this.serial, {required this.mouse});

  final Offset down;
  final int serial;
  final bool mouse;
  double far = 0;
  bool fired = false;
  Timer? timer;
}

/// Picks among overlapping boxes (0024).
///
/// A mouse press that [picks] wins the arena at once, so the grip, the light
/// view, an editor and the background tap all lose; on release without a
/// drag it opens the list. A touch that [joins] never wins at down: it waits
/// for the release and accepts then only if it was a hold ([kLongPressTimeout]
/// by its own timer, no movement past [kTouchSlop], no palm, second finger or
/// stylus meanwhile). A recognizer that won earlier (a drag, a scroll, a
/// long-press of a box's own) has already rejected it, so a hold followed by a
/// drag still moves, resizes or scrolls. When it accepts, every tap under the
/// finger loses. Otherwise it rejects itself and the tap goes as before.
class _PickClaim extends OneSequenceGestureRecognizer {
  _PickClaim()
    : super(
        supportedDevices: {PointerDeviceKind.mouse, PointerDeviceKind.touch},
      );

  bool Function(PointerDownEvent e) picks = (_) => false;
  bool Function(PointerDownEvent e) joins = (_) => false;
  int Function() serial = () => 0;
  bool Function() blocked = () => false;
  void Function(Offset global) onPick = (_) {};

  final Map<int, _PickHold> _holds = {};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    final mouse = event.kind == PointerDeviceKind.mouse;
    if (mouse ? !picks(event) : !joins(event)) return;
    final hold = _PickHold(event.position, serial(), mouse: mouse);
    if (!mouse) hold.timer = Timer(kLongPressTimeout, () => hold.fired = true);
    _holds[event.pointer] = hold;
    startTrackingPointer(event.pointer, event.transform);
    if (mouse) resolvePointer(event.pointer, GestureDisposition.accepted);
  }

  @override
  void handleEvent(PointerEvent event) {
    final hold = _holds[event.pointer];
    if (hold == null) return;
    hold.far = math.max(hold.far, (event.position - hold.down).distance);
    if (event is PointerUpEvent) {
      final pointer = event.pointer;
      if (hold.mouse) {
        _forget(pointer);
        if (hold.far <= kTouchSlop) onPick(event.position);
      } else {
        final ok =
            hold.fired && hold.far < kTouchSlop && serial() == hold.serial && !blocked();
        _forget(pointer);
        resolvePointer(pointer, ok ? GestureDisposition.accepted : GestureDisposition.rejected);
        if (ok) onPick(event.position);
      }
    } else if (event is PointerCancelEvent) {
      final pointer = event.pointer;
      final mouse = hold.mouse;
      _forget(pointer);
      if (!mouse) resolvePointer(pointer, GestureDisposition.rejected);
    }
  }

  void _forget(int pointer) {
    _holds.remove(pointer)?.timer?.cancel();
    stopTrackingPointer(pointer);
  }

  @override
  void rejectGesture(int pointer) {
    _forget(pointer);
    super.rejectGesture(pointer);
  }

  @override
  void dispose() {
    for (final h in _holds.values) {
      h.timer?.cancel();
    }
    _holds.clear();
    super.dispose();
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'pick claim';
}

/// What a paste or drop keeps from its start: the controller object, its
/// page, the store and the point (the context menus' paste target).
class _PasteTarget {
  _PasteTarget(this.controller, this.pageId, this.store, this.point, this.off, this.taker, this.start, {required this.inView});

  final CanvasController controller;
  final String pageId;
  final AttachmentStore store;
  final Offset point;

  /// The box types the page disallowed when the paste started.
  final Set<String> off;

  /// The box whose file taker is asked first, or null.
  final _BoxTaker? taker;

  /// Where the keyboard was when the paste started.
  final _Keyboard start;

  /// [point] is the middle of the view, not a point the user chose: the boxes
  /// go to free places around it.
  final bool inView;

  /// A box was placed for this target already.
  bool placed = false;
}

typedef _BoxTaker = ({String boxId, FileTaker taker, bool reads});

/// Collects the files for one [FileTaker.takeFiles] call within its limits.
class _BatchMaker {
  _BatchMaker._(this.maxFile, this.maxTotal);

  /// For [taker]'s limits, or null if it throws when asked for them.
  static _BatchMaker? of(FileTaker taker) {
    try {
      return _BatchMaker._(taker.maxFileBytes, taker.maxBatchBytes);
    } on Object catch (e) {
      debugPrint('A file taker failed: ${e.runtimeType}');
      return null;
    }
  }

  final int maxFile;
  final int maxTotal;
  final List<IncomingFile> files = [];
  final List<({String name, int bytes})> tooLarge = [];
  final List<({String name, int bytes})> overTotal = [];
  final List<String> unreadable = [];
  int _total = 0;

  /// Whether the file [name] of [bytes] fits; one that doesn't is noted. Once
  /// a file would pass the total, no later one fits.
  bool admits(String name, int bytes) {
    if (bytes > maxFile) {
      tooLarge.add((name: name, bytes: bytes));
    } else if (overTotal.isNotEmpty || _total + bytes > maxTotal) {
      overTotal.add((name: name, bytes: bytes));
    } else {
      return true;
    }
    return false;
  }

  void add(IncomingFile f) {
    if (!admits(f.name, f.bytes.length)) return;
    _total += f.bytes.length;
    files.add(f);
  }

  FileBatch get batch =>
      FileBatch(files, tooLarge: tooLarge, overTotal: overTotal, unreadable: unreadable);
}

/// What the open context menu was made for: the canvas objects, the page, the
/// point, and for a box its id, kind, type and whether the page disallows it.
class _ContextTarget {
  _ContextTarget({
    required this.controller,
    required this.registry,
    required this.pageId,
    required this.world,
    required this.boxId,
    required this.isRecord,
    required this.typeId,
    required this.off,
    required this.readOnly,
  });

  final CanvasController controller;
  final CommandRegistry registry;
  final String pageId;
  final Offset world;
  final String? boxId;
  final bool isRecord;
  final String? typeId;
  final bool off;


  /// Whether the page could not be changed when the menu opened.
  final bool readOnly;
}

/// One open context menu: its target, entries, the focus to give back, and
/// the editor focus hold it took (released once).
class _ContextSession {
  _ContextSession(this.target, this.spec, this.origin, this._holder, {required this.area, this.selectedAtOpen, this.editingAtOpen, this.multiAtOpen = const []});

  /// The multi-selection when the menu opened: put back when a chosen entry is
  /// refused.
  final List<String> multiAtOpen;

  /// The canvas rect (global), kept current while the menu is open.
  final ValueNotifier<Rect> area;

  final _ContextTarget target;
  final ContextMenuSpec spec;
  final FocusNode? origin;
  /// The selection when the menu opened: put back when a chosen entry is
  /// refused.
  final String? selectedAtOpen;

  /// The note being edited when the menu opened (its editor is the origin).
  final String? editingAtOpen;
  CanvasController? _holder;

  void holdNow() => _holder?.editorFocusHold.hold();

  void releaseHold() {
    final h = _holder;
    _holder = null;
    h?.editorFocusHold.release();
  }
}

/// What a [_ContextClaim] knows of one pointer.
class _ContextHold {
  _ContextHold(this.down);

  final Offset down;
  double far = 0;
  bool up = false;
  bool accepted = false;
}

/// Opens a context menu with the mouse (a touch hold on empty canvas opens
/// none: it behaves as before 0168).
///
/// A mouse press with the secondary button never resolves itself as accepted:
/// it joins the arena, rejects itself on movement past [kTouchSlop], and
/// opens only when the arena hands it the gesture and the pointer has come up
/// within slop. A recognizer deeper in the tree (a text field's, the note
/// editor's own secondary tap) is earlier in the arena and wins first, so
/// those keep their behaviour. On macOS a primary press with Ctrl is the
/// system's secondary click: it accepts at once (so no box sees a click) and
/// opens on the release.
class _ContextClaim extends OneSequenceGestureRecognizer {
  _ContextClaim()
    : super(
        supportedDevices: {PointerDeviceKind.mouse},
        allowedButtonsFilter: (_) => true,
      );

  bool Function(PointerDownEvent e) opensMouse = (_) => false;
  bool Function(PointerDownEvent e) ctrlPrimary = (_) => false;
  void Function(Offset global, {required bool mouse}) onOpen = (_, {required mouse}) {};

  final Map<int, _ContextHold> _holds = {};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (!opensMouse(event)) return;
    _holds[event.pointer] = _ContextHold(event.position);
    startTrackingPointer(event.pointer, event.transform);
    if (ctrlPrimary(event)) resolvePointer(event.pointer, GestureDisposition.accepted);
  }

  @override
  void handleEvent(PointerEvent event) {
    final hold = _holds[event.pointer];
    if (hold == null) return;
    hold.far = math.max(hold.far, (event.position - hold.down).distance);
    final pointer = event.pointer;
    if (event is PointerUpEvent) {
      stopTrackingPointer(pointer);
      hold.up = true;
      if (hold.far > kTouchSlop) {
        _holds.remove(pointer);
        resolvePointer(pointer, GestureDisposition.rejected);
      } else if (hold.accepted) {
        _holds.remove(pointer);
        onOpen(event.position, mouse: true);
      } else {
        _upAt[pointer] = event.position;
      }
    } else if (event is PointerCancelEvent) {
      stopTrackingPointer(pointer);
      _holds.remove(pointer);
      _upAt.remove(pointer);
      resolvePointer(pointer, GestureDisposition.rejected);
    } else if (hold.far > kTouchSlop && !hold.accepted) {
      // Dragging is no click.
      stopTrackingPointer(pointer);
      _holds.remove(pointer);
      resolvePointer(pointer, GestureDisposition.rejected);
    }
  }

  // Where a mouse pointer came up while the arena still held it.
  final Map<int, Offset> _upAt = {};

  @override
  void acceptGesture(int pointer) {
    final hold = _holds[pointer];
    if (hold != null) {
      hold.accepted = true;
      if (hold.up) {
        _holds.remove(pointer);
        final at = _upAt.remove(pointer);
        if (at != null && hold.far <= kTouchSlop) onOpen(at, mouse: true);
      }
    }
    super.acceptGesture(pointer);
  }

  @override
  void rejectGesture(int pointer) {
    _holds.remove(pointer);
    _upAt.remove(pointer);
    stopTrackingPointer(pointer);
    super.rejectGesture(pointer);
  }

  @override
  void dispose() {
    _holds.clear();
    _upAt.clear();
    super.dispose();
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  String get debugDescription => 'context claim';
}

const double _issueIconSize = 34;

/// The red circular warning icon that reopens the issue sequence; a count
/// badge shows when there is more than one issue.
class _IssuesIcon extends StatelessWidget {
  const _IssuesIcon({required this.count, required this.onTap});

  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    return IssueTapTarget(
      key: const ValueKey('issues-icon'),
      circle: true,
      label: count == 1
          ? '1 issue on this page. Open it.'
          : '$count issues on this page. Open them.',
      onTap: onTap,
      child: SizedBox(
            width: _issueIconSize,
            height: _issueIconSize,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                DecoratedBox(
                  decoration: BoxDecoration(color: scheme.error, shape: BoxShape.circle),
                  // A bold "!" in the app's own font: it can't go missing the
                  // way an icon-font glyph did in a release build.
                  child: SizedBox.expand(
                    child: Center(
                      child: Text(
                        '!',
                        key: const ValueKey('issues-icon-glyph'),
                        style: type.body.copyWith(
                          fontSize: 20,
                          height: 1,
                          fontWeight: FontWeight.w800,
                          color: scheme.onError,
                        ),
                      ),
                    ),
                  ),
                ),
                if (count > 1)
                  Positioned(
                    right: -4,
                    top: -4,
                    child: DecoratedBox(
                      key: const ValueKey('issues-icon-count'),
                      decoration: BoxDecoration(
                        color: scheme.surface,
                        shape: BoxShape.circle,
                        border: Border.all(color: scheme.error),
                      ),
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: Center(
                          child: Text(
                            '$count',
                            style: type.small.copyWith(
                              fontSize: 12,
                              height: 1,
                              fontWeight: FontWeight.w700,
                              color: scheme.error,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
    );
  }
}

class _OverlayRepaint extends ChangeNotifier {
  void repaint() => notifyListeners();
}

/// Paints the running tool session in page coordinates.
class _ToolOverlayPainter extends CustomPainter {
  _ToolOverlayPainter(this._canvas, Listenable repaint)
    : super(repaint: repaint);

  final PageCanvasState _canvas;

  @override
  void paint(Canvas canvas, Size size) {
    final session = _canvas._session;
    final view = _canvas._view;
    if (session == null || view == null) return;
    canvas.save();
    canvas.translate(view.offset.dx, view.offset.dy);
    canvas.scale(view.scale);
    session.paint(canvas, view.scale);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_ToolOverlayPainter oldDelegate) => true;
}

/// Paints the box the pick list points at (the rest of the canvas dimmed, a
/// 2px `accent` outline on top) and the 1px `accent` outline of a selected
/// box that another box covers, in screen coordinates.
class _PickOverlayPainter extends CustomPainter {
  _PickOverlayPainter(this._canvas, Listenable repaint) : super(repaint: repaint);

  final PageCanvasState _canvas;

  @override
  void paint(Canvas canvas, Size size) {
    final view = _canvas._view;
    if (view == null || _canvas._focusOn) return;
    final page = _canvas._c.page;
    final scheme = Theme.of(_canvas.context).colorScheme;
    final radius = Radius.circular(NotedMetrics.of(_canvas.context).radiusLg * view.scale);
    RRect screen(Bounds b) => RRect.fromRectAndRadius(
      Rect.fromLTWH(
        view.offset.dx + b.x * view.scale,
        view.offset.dy + b.y * view.scale,
        b.width * view.scale,
        b.height * view.scale,
      ),
      radius,
    );

    final lit = _canvas._pickHighlight.value;
    final litBounds = lit == null ? null : page.node(lit)?.bounds;
    if (litBounds != null) {
      final path = Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRRect(screen(litBounds));
      canvas.drawPath(
        path,
        Paint()..color = scheme.surfaceContainerLowest.withValues(alpha: 0.6),
      );
      canvas.drawRRect(
        screen(litBounds),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = scheme.primary,
      );
    }

    // A selected box, or a member of the multi-selection (2 px), that another
    // box covers keeps its outline on top.
    final ids = [
      if (_canvas._c.selectedId case final s?) (s, 1.0),
      for (final m in _canvas._c.multiSelection) (m, 2.0),
    ];
    for (final (id, width) in ids) {
      final sb = id == lit ? null : page.node(id)?.bounds;
      if (sb == null) continue;
      final i = page.indexOf(id);
      var covered = false;
      for (var j = i + 1; j < page.nodes.length && !covered; j++) {
        final o = page.nodes[j].bounds;
        covered = o != null && boundsOverlap(sb, o);
      }
      if (covered) {
        canvas.drawRRect(
          screen(sb),
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = width
            ..color = scheme.primary,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_PickOverlayPainter oldDelegate) => true;
}

/// Pointer events received during the latest tool session.
@immutable
final class _InputStats {
  const _InputStats(this.points, this.first, this.last);

  const _InputStats.start(Duration t) : this(1, t, t);

  final int points;
  final Duration first;
  final Duration last;

  _InputStats add(Duration t) => _InputStats(points + 1, first, t);

  @override
  String toString() {
    final seconds = (last - first).inMicroseconds / 1e6;
    final rate = seconds > 0 ? (points - 1) / seconds : 0;
    return 'Input: ${rate.round()} pts/s · $points pts · ${seconds.toStringAsFixed(2)} s';
  }
}

/// Debug builds only: how many pointer events the last stroke received, to
/// check that no input is lost on the device being tested.
class _InputReadout extends StatelessWidget {
  const _InputReadout({required this.stats});

  final ValueListenable<_InputStats?> stats;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    final colors = NotedColors.of(context);
    return ValueListenableBuilder<_InputStats?>(
      valueListenable: stats,
      builder: (context, s, _) => s == null
          ? const SizedBox.shrink()
          : DecoratedBox(
              decoration: BoxDecoration(
                color: colors.readoutBackground,
                borderRadius: metrics.borderSm,
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: metrics.space2,
                  vertical: metrics.space1,
                ),
                child: Text(
                  s.toString(),
                  style: NotedTypography.of(context).small.copyWith(
                    color: colors.onReadout,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ),
    );
  }
}

// Where the keyboard was: [place], the saved text of the box there and the
// text and selection of the field.
class _Keyboard {
  _Keyboard(this.place, this.saved, this.field);

  Object? place;
  String? saved;
  (String, TextSelection)? field;

  /// Whether the insert has been waiting since: set by the next microtask.
  bool waited = false;
}

// A command as its module gave it, run through the canvas. Everything a
// module's own kind of command may answer differently is asked of it.
class _TrackedCommand extends Command {
  _TrackedCommand(Command command, this._run)
    : _command = command,
      super(
        id: command.id,
        label: command.label,
        icon: command.icon,
        invoke: command.run,
        iconBuilder: command.iconBuilder,
        text: command.text,
        showLabel: command.showLabel,
        readout: command.readout,
        shortcut: command.shortcut,
        alternateShortcuts: command.alternateShortcuts,
        whileEditing: command.whileEditing,
        whileReadOnly: command.whileReadOnly,
        menu: command.menu,
        listenable: command,
      );

  final Command _command;
  final Future<bool> Function() _run;

  @override
  Future<bool> run() => _run();

  @override
  bool get enabled => _command.enabled;

  @override
  bool? get checked => _command.checked;

  @override
  String get tooltip => _command.tooltip;

  @override
  bool matches(KeyEvent event) => _command.matches(event);

  @override
  void dispose() {
    super.dispose();
    _command.dispose();
  }
}

/// The notice of refused ink about [box] on [canvas]. A messenger can only take away
/// the bar on screen, so one withdrawn while it waits for its turn goes when it comes.
class _InkNotice {
  _InkNotice(this.messenger, this.canvas, this.box);

  final ScaffoldMessengerState messenger;
  final CanvasController canvas;
  final String box;
  bool closed = false;
  bool _onScreen = false;
  bool _withdrawn = false;

  void withdraw() {
    _withdrawn = true;
    if (_onScreen) _remove();
  }

  /// Called while the bar is built: only the one on screen is.
  void shown() {
    _onScreen = true;
    if (_withdrawn) WidgetsBinding.instance.addPostFrameCallback((_) => _remove());
  }

  void _remove() {
    if (closed || !messenger.mounted) return;
    closed = true;
    messenger.removeCurrentSnackBar();
  }
}
