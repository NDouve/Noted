// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/foundation.dart' show ValueListenable, listEquals;
import 'package:flutter/services.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart' show EncryptedModule;
import 'package:noted_box_steward/noted_box_steward.dart' show StewardBoxModule;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show BoxRecord;
import 'package:noted_sync/noted_sync.dart' show GuardQuestion;

import 'ai_access_note.dart';
import 'app_commands.dart';
import 'app_settings.dart';
import 'binder_cover.dart';
import 'context_panel.dart';
import 'device_storage.dart';
import 'export/export_flow.dart';
import 'export/export_roots.dart';
import 'icloud_folders.dart';
import 'folder_wait_note.dart';
import 'getting_started.dart';
import 'import/import_flow.dart';
import 'load_error_view.dart';
import 'menu_bar.dart';
import 'notebook.dart';
import 'notebook_link_host.dart';
import 'notebook_search.dart';
import 'page_title_field.dart';
import 'save_trouble.dart' show KeptNotice, TroubleKind;
import 'save_trouble_bar.dart';
import 'search_panel.dart';
import 'settings_panel.dart';
import 'status_strip.dart';
import 'page_tree_view.dart';
import 'microsoft_account.dart';
import 'onedrive_guard_dialog.dart';
import 'cloud_sync.dart';
import 'onedrive_sync.dart';
import 'webdav_sync.dart' show WebDavScope;
import 'settings_menu.dart';
import 'sidebar_geometry.dart';
import 'update/app_update.dart';
import 'update/old_copies_ui.dart';
import 'update/update_ui.dart';
import 'window_channel.dart';

/// The snack bar for an attachment notice. A long one (it names a file and
/// says where a copy went) stays 20 seconds and can be closed; a short one
/// keeps the default time.
SnackBar attachmentNoticeBar(String message) {
  final long = message.length > 90;
  return SnackBar(
    content: Text(message),
    duration: long ? const Duration(seconds: 20) : const Duration(milliseconds: 4000),
    showCloseIcon: long,
  );
}

/// The snack bar of a title that gave way: it stays until it is closed, and
/// [useMine] gives the page the title that gave way. On a narrow screen, or with large
/// text, the action is below the text, which then has the whole width; text that
/// is still too high scrolls, so the action stays in reach.
SnackBar titleNoticeBar(BuildContext context, TitleNotice n, VoidCallback useMine) {
  final action = SnackBarAction(label: n.action, onPressed: useMine);
  final wide = MediaQuery.sizeOf(context).width >= MediaQuery.textScalerOf(context).scale(560);
  Widget text(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.65),
    child: SingleChildScrollView(child: Text(n.message)),
  );
  if (wide) return SnackBar(content: Builder(builder: text), persist: true, showCloseIcon: true, action: action);
  return SnackBar(
    persist: true,
    content: Builder(
      builder: (context) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          text(context),
          Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              action,
              IconButton(
                icon: const Icon(Icons.close),
                iconSize: 24,
                color: Theme.of(context).snackBarTheme.closeIconColor ?? Theme.of(context).colorScheme.onInverseSurface,
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                onPressed: () => ScaffoldMessenger.of(context).hideCurrentSnackBar(reason: SnackBarClosedReason.dismiss),
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

/// Sidebar with the page tree, and the open page's canvas.
class Home extends StatefulWidget {
  const Home({super.key, required this.notebook, this.settings, this.search, this.microsoft, this.window, this.update});

  /// The app's own updating (Windows); null: none.
  final AppUpdate? update;

  /// The Windows runner's custom frame, when it is on (its title bar is above
  /// the Navigator): a press on it closes menus, the drawer and Details. Null
  /// elsewhere.
  final WindowChannel? window;

  final Notebook notebook;

  /// Search over all pages. Null: the home makes its own.
  final NotebookSearch? search;

  /// This device's settings; the settings menu is shown when given.
  final AppSettings? settings;

  /// The Microsoft account of a build with a client id (hidden sign-in); null otherwise.
  final MicrosoftAccount? microsoft;

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final _tree = GlobalKey<PageTreeViewState>();
  final _scaffold = GlobalKey<ScaffoldState>();
  final _menu = GlobalKey<AppMenuBarState>();
  final _drawer = GlobalKey();
  bool _narrow = false;
  String? _lastChoice;

  /// The open page canvas's command registry (for the menu bar); null with no
  /// canvas.
  final ValueNotifier<CommandRegistry?> _registry = ValueNotifier<CommandRegistry?>(null);

  /// Whether the open canvas has a context menu open (the menu bar and the
  /// app's keys leave their keys alone then).
  final ValueNotifier<bool> _contextOpen = ValueNotifier<bool>(false);
  ValueListenable<bool>? _canvasContextOpen;

  void _followContextMenu() {
    final next = _canvasKey?.currentState?.contextMenuOpen;
    if (identical(next, _canvasContextOpen)) return;
    _canvasContextOpen?.removeListener(_syncContextOpen);
    _canvasContextOpen = next;
    next?.addListener(_syncContextOpen);
    _syncContextOpen();
  }

  void _syncContextOpen() => _contextOpen.value = _canvasContextOpen?.value ?? false;

  // The contextual panel, for this session only (it is not saved). Inline from
  // [_panelInlineWidth] wide, shown unless hidden; narrower it is an overlay
  // that View > Details opens, closed again by a page switch or by widening the
  // window to the inline width. Desktop only.
  static const double _panelInlineWidth = DesignMetrics.detailsBreakpoint;
  bool? _panelChoice;
  bool _overlayOpen = false;
  String? _overlayPage;
  final ValueNotifier<bool> _panelShown = ValueNotifier<bool>(false);
  final ValueNotifier<bool> _overlayShown = ValueNotifier<bool>(false);

  // The width of the inline sidebar: [DesignMetrics.sidebarWidth] until the
  // user drags its edge; always within [clampSidebarWidth]'s range. Saved when a drag ends.
  late double _sidebarWidth = widget.settings?.sidebarWidth ?? DesignMetrics.sidebarWidth;

  // Folded rows; kept here so they outlast the narrow-layout drawer.
  final Set<String> _folded = {};
  int _seenFocusTick = 0;

  Notebook get notebook => widget.notebook;

  late final NotebookSearch _search = widget.search ?? NotebookSearch(notebook);
  late final CommandRegistry _searchCommands = CommandRegistry()..register(searchCommand(_search));

  /// Asks the open page's canvas to open Find on page (from a search result).
  final ValueNotifier<FindRequest?> _findRequests = ValueNotifier<FindRequest?>(null);

  /// Asks the open page's canvas to select a box and bring it into view (a box
  /// link was opened).
  final ValueNotifier<BoxRevealRequest?> _reveals = ValueNotifier<BoxRevealRequest?>(null);

  // The page open when the notebook last changed: a reveal request that waits
  // for a page is dropped when another page opens.
  String? _revealPage;

  void _dropStaleReveal() {
    if (notebook.currentId == _revealPage) return;
    _revealPage = notebook.currentId;
    _reveals.value = null;
  }

  /// What links to pages and boxes open through, while this home is shown.
  late final NotebookLinkHost _linkHost = NotebookLinkHost(
    notebook,
    reveals: _reveals,
    beforeOpen: _closeDrawer,
    onProblem: (message) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
    },
  );

  // Pages whose issue sequence the user silenced during this run.
  final IssueSilence _issueSilence = IssueSilence();

  /// The matched range of the title to show in the title field (from a
  /// title result). Only decoration; it never touches the title text.
  final ValueNotifier<TitleHighlight?> _titleHighlight = ValueNotifier<TitleHighlight?>(null);

  /// The open page's canvas, for files dropped on it.
  GlobalKey<PageCanvasState>? _canvasKey;
  String? _canvasKeyFor;

  StreamSubscription<String>? _notices;
  StreamSubscription<TitleNotice>? _titles;

  // The notice handed to the messenger ([_showNotice]), and those that wait.
  // They wait here, not there: `clearSnackBars` drops what waits in the
  // messenger, and never says so.
  _Notice? _notice;
  final List<_Notice> _nextNotices = [];
  Timer? _noticeTimer;
  bool _noticeCheck = false;
  StreamSubscription<KeptNotice>? _kept;
  StreamSubscription<String>? _keptCleared;
  String? _keptShownFor;
  _KeptBar? _keptBar;

  @override
  void initState() {
    super.initState();
    _seenFocusTick = _search.focusTick;
    notedLinkHost = _linkHost;
    FocusManager.instance.addListener(_keepFocus);
    _revealPage = notebook.currentId;
    notebook.addListener(_dropStaleReveal);
    widget.window?.onNcPointerDown = _ncPointerDown;
    _search.addListener(_searchChanged);
    _notices = notebook.attachmentNotices.listen(_showNotice);
    _titles = notebook.titleNotices.listen((n) => _showNotice(n.message, title: n));
    _kept = notebook.keptNotices.listen(_showKept);
    _keptCleared = notebook.keptNoticesCleared.listen(_hideKept);
    widget.update?.addListener(_updateChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _updateChanged());
    final settings = widget.settings;
    if (settings != null) {
      unawaited(
        notebook.loaded.then((_) {
          if (!mounted) return;
          // After the next frame, with the loaded notebook on screen.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(showAiAccessNoteIfNeeded(context, notebook, settings));
          });
          WidgetsBinding.instance.ensureVisualUpdate();
        }),
      );
    }
  }

  // Edits put in recovery on leaving a page: about 30 seconds, with Show.
  void _showKept(KeptNotice n) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    _keptShownFor = n.pageId;
    final kept = _KeptBar();
    final bar = messenger.showSnackBar(
      keptNoticeBar(
        n,
        () => unawaited(_showKeptPage(n.pageId)),
        largeText: MediaQuery.textScalerOf(context).scale(10) > 13,
        onVisible: () {
          kept.visible = true;
          // The edit landed while it was still sliding in or queued.
          if (kept.landed) kept.controller?.close();
        },
      ),
    );
    kept.controller = bar;
    _keptBar = kept;
    // However it closes (time, X, Show, replaced), it is no longer ours.
    unawaited(
      bar.closed.then((_) {
        if (identical(_keptBar, kept)) {
          _keptBar = null;
          _keptShownFor = null;
        }
      }),
    );
  }

  // The edits of [pageId] landed: its kept notice no longer holds. Only that
  // notice is taken down: now if it is showing, else as soon as it shows.
  void _hideKept(String pageId) {
    final kept = _keptBar;
    if (kept == null || _keptShownFor != pageId) return;
    _keptShownFor = null;
    kept.landed = true;
    if (kept.visible) kept.controller?.close();
  }

  Future<void> _showKeptPage(String id) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await notebook.open(id);
    } on NotebookException catch (e) {
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  // Why an update didn't happen, until it is closed or tried again.
  final _updateNotice = UpdateNoticeBar();

  void _updateChanged() {
    final update = widget.update;
    if (mounted && update != null) _updateNotice.changed(ScaffoldMessenger.maybeOf(context), update);
  }

  // A one-line notice about attachments (a file too large to embed). With
  // [title] it holds the only copy of a title the user typed: it stays until it
  // is closed, hides nothing, and no later notice hides it.
  void _showNotice(String message, {TitleNotice? title}) {
    if (!mounted) return;
    final titles = title != null || _notice?.title != null || _nextNotices.any((n) => n.title != null);
    if (!titles) ScaffoldMessenger.maybeOf(context)?.hideCurrentSnackBar();
    _nextNotices.add(_Notice(message, title: title));
    _checkNotices();
  }

  // Puts up the next notice once no message is on screen. Asked after a frame,
  // when the tree holds the bar of whatever was shown before it, and again until
  // nothing waits: nothing says when another feature's bar ends.
  void _checkNotices() {
    if (!mounted || _noticeCheck) return;
    _noticeCheck = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _noticeCheck = false;
        if (!mounted) return;
        final free = !_barOnScreen();
        final up = _notice;
        // Dropped by the messenger without a word.
        if (up != null && free) _noticeEnded(up, SnackBarClosedReason.remove);
        if (_notice == null && free && _nextNotices.isNotEmpty) _putUp(_nextNotices.removeAt(0));
        _noticeTimer?.cancel();
        final wait = _nextNotices.isNotEmpty || _notice?.title != null;
        _noticeTimer = wait ? Timer(const Duration(milliseconds: 250), _checkNotices) : null;
      })
      ..ensureVisualUpdate();
  }

  void _putUp(_Notice notice) {
    final bar = ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      switch (notice.title) {
        null => attachmentNoticeBar(notice.message),
        final title => titleNoticeBar(context, title, () => unawaited(_useTitle(title))),
      },
    );
    if (bar == null) return;
    _notice = notice;
    unawaited(bar.closed.then((why) => _noticeEnded(notice, why)));
  }

  Future<void> _useTitle(TitleNotice n) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    // Answered: a message that comes while its bar slides out does not bring it
    // back.
    if (identical(_notice?.title, n)) _notice = null;
    if (_nextNotices.isNotEmpty) _checkNotices();
    void say(String message, {bool persist = false}) => messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message), persist: persist, showCloseIcon: persist));
    // Still the only copy: it comes back after the message.
    void again(TitleNotice n) {
      if (!mounted) return;
      _nextNotices.insert(0, _Notice(n.message, title: n));
      _checkNotices();
    }

    try {
      final not = await notebook.useTitle(n);
      if (not == null) return;
      say(not.said);
      if (not.again case final now?) again(now);
    } on NotebookException catch (e) {
      say(e.message, persist: e.needsAction);
      again(n);
    }
  }

  void _noticeEnded(_Notice notice, SnackBarClosedReason why) {
    if (!mounted || !identical(_notice, notice)) return;
    _notice = null;
    // Another message took its place, not the user or its time: a title comes
    // back after that one.
    if (notice.title != null && (why == SnackBarClosedReason.hide || why == SnackBarClosedReason.remove)) {
      _nextNotices.insert(0, notice);
    }
    if (_nextNotices.isNotEmpty) _checkNotices();
  }

  // Whether the messenger shows a bar, anyone's: it is a child of the
  // Scaffold, beside the body and the drawer (which are not searched).
  bool _barOnScreen() {
    final scaffold = _scaffold.currentContext;
    if (scaffold == null) return false;
    final Scaffold(:body, :drawer) = scaffold.widget as Scaffold;
    var found = false;
    void look(Element e) {
      if (found || identical(e.widget, body) || drawer != null && identical(e.widget, drawer)) return;
      if (e.widget is SnackBar) {
        found = true;
      } else {
        e.visitChildren(look);
      }
    }

    scaffold.visitChildElements(look);
    return found;
  }

  // A new canvas (and key) for each page, as the page id key gave before.
  GlobalKey<PageCanvasState> _keyFor(String pageId) {
    if (_canvasKeyFor != pageId || _canvasKey == null) {
      _canvasKeyFor = pageId;
      _canvasKey = GlobalKey<PageCanvasState>(debugLabel: pageId);
    }
    return _canvasKey!;
  }

  // No drag and drop on a phone or tablet (0129).
  Widget _droppable(Widget canvas) => isMobilePlatform ? canvas : DropTarget(onDragDone: _dropped, child: canvas);

  // Files dropped on the canvas become boxes where they were dropped. The
  // target (page, store, point) is taken first; a document asks how to import.
  Future<void> _dropped(DropDoneDetails d) async {
    // Under another screen or a dialog, the page isn't what the user dropped on.
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) return;
    final canvas = _canvasKey?.currentState;
    // Only the viewport takes drops, not the toolbar, the header, the strip or Details.
    if (canvas == null || !canvas.viewportContains(d.globalPosition)) return;
    final target = canvas.captureImportTarget(canvas.pageAtGlobal(d.globalPosition));
    if (target == null) return;
    await runImport(context, canvas, target, [for (final f in d.files) ImportSource.fromFile(f)]);
  }

  // Import…: the target is taken first, then the open dialog.
  Future<void> _runImportCommand() async {
    final canvas = _canvasKey?.currentState;
    if (canvas != null && mounted) await runImportCommand(context, canvas);
  }

  // Clearing the search also clears the title highlight it put there.
  void _searchChanged() {
    if (!_search.hasQuery) _titleHighlight.value = null;
    if (_search.focusTick == _seenFocusTick) return;
    _seenFocusTick = _search.focusTick;
    // The sidebar is offstage in Focus view: the field is shown first.
    notebook.current?.leaveFocusView();
    // The search field lives in the drawer on a narrow window: open it, and
    // ask for the focus again once the field exists.
    _openDrawer(then: () {
      _search.requestFocus();
      _seenFocusTick = _search.focusTick;
    });
  }

  // Opens the drawer (narrow windows, when it is shut), then runs [then]
  // after the frame that builds its content.
  void _openDrawer({VoidCallback? then}) {
    final scaffold = _scaffold.currentState;
    if (scaffold == null || !isNarrowLayout(context) || scaffold.isDrawerOpen) return;
    scaffold.openDrawer();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) then?.call();
    });
  }

  void _closeDrawer() {
    final scaffold = _scaffold.currentState;
    if (scaffold != null && scaffold.isDrawerOpen) scaffold.closeDrawer();
  }

  // The pulls of this build (OneDrive, WebDAV), each asking its own question.
  List<CloudSync> _syncs = const [];
  final Map<CloudSync, _GuardState> _guards = {};
  final Map<CloudSync, VoidCallback> _guardListeners = {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // A drawer left open by an earlier narrow layout comes back open, and
    // onDrawerChanged says nothing then.
    final narrow = isNarrowLayout(context);
    if (narrow && !_narrow) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _drawerChanged(_scaffold.currentState?.isDrawerOpen ?? false);
      });
    }
    _narrow = narrow;
    final now = <CloudSync>[?OneDriveScope.maybeOf(context), ?WebDavScope.maybeOf(context)];
    if (listEquals(now, _syncs)) return;
    for (final s in _syncs) {
      if (!now.contains(s)) _unwatch(s);
    }
    final before = _syncs;
    _syncs = now;
    for (final s in now) {
      if (before.contains(s)) continue;
      _guards[s] = _GuardState();
      void listener() => _guardChanged(s);
      _guardListeners[s] = listener;
      s.addListener(listener);
      _guardChanged(s);
    }
  }

  void _unwatch(CloudSync s) {
    final listener = _guardListeners.remove(s);
    if (listener != null) s.removeListener(listener);
    _dropPrompt(s);
    _guards.remove(s);
  }

  // Takes the dialog away, if one is up, without answering it.
  void _dropPrompt(CloudSync s) {
    final g = _guards[s];
    if (g == null) return;
    g.prompt?.close();
    g.prompt = null;
    g.shown = null;
    g.source = null;
  }

  // The pulls ask once per question, whichever screen is up. One dialog at a
  // time for each pull: it goes when its question changes or goes, and a new
  // question gets a new dialog.
  void _guardChanged(CloudSync sync) {
    final g = _guards[sync];
    if (g == null) return;
    final q = sync.guardQuestion;
    final source = sync.guardSource;
    if (g.prompt != null && (q != g.shown || !identical(source, g.source))) _dropPrompt(sync);
    if (q == null) {
      g.shown = null;
      g.answered = null;
      return;
    }
    if (q == g.shown || q == g.answered || !mounted) return;
    g.shown = q;
    g.source = source;
    // After this frame: the listener can fire while the tree is building.
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_askGuard(sync, q, source)));
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _askGuard(CloudSync sync, GuardQuestion q, Object? source) async {
    final g = _guards[sync];
    if (g == null || !mounted || g.shown != q || !identical(g.source, source) || g.prompt != null) return;
    final prompt = showOneDriveGuardDialog(context, q, provider: sync.providerName);
    g.prompt = prompt;
    final remove = await prompt.answer;
    if (!identical(g.prompt, prompt)) return; // taken away: its question changed
    g.prompt = null;
    if (remove == null) {
      // Closed without an answer: ask again at the next change.
      g.shown = null;
      return;
    }
    // The answer goes to the pull that asked, and only counts once saved.
    final saved = await sync.answerGuard(q, remove: remove, source: source);
    // Not when a newer question already has its dialog: keep that one.
    if (g.prompt == null) g.shown = null;
    if (saved) {
      g.answered = q;
      // A different question that came up meanwhile is asked next.
      if (mounted) _guardChanged(sync);
    } else if (mounted) {
      // Not asked again at once: the next change of the pull asks.
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text("Your answer couldn't be saved. ${sync.providerName} will ask again.")),
      );
    }
  }


  @override
  void didUpdateWidget(Home old) {
    super.didUpdateWidget(old);
    if (old.window != widget.window) {
      if (old.window?.onNcPointerDown == _ncPointerDown) old.window?.onNcPointerDown = null;
      widget.window?.onNcPointerDown = _ncPointerDown;
    }
  }

  // The title bar is drawn over the top of the window: content starts below it.
  Widget _belowTitleBar(Widget child) => widget.window == null
      ? child
      : Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [const SizedBox(height: DesignMetrics.titleBarHeight), Expanded(child: child)],
        );

  @override
  void dispose() {
    for (final s in _syncs.toList()) {
      _unwatch(s);
    }
    if (widget.window?.onNcPointerDown == _ncPointerDown) widget.window?.onNcPointerDown = null;
    FocusManager.instance.removeListener(_keepFocus);
    _keys.dispose();
    _search.removeListener(_searchChanged);
    _titleHighlight.dispose();
    unawaited(_notices?.cancel());
    unawaited(_titles?.cancel());
    _noticeTimer?.cancel();
    unawaited(_kept?.cancel());
    unawaited(_keptCleared?.cancel());
    widget.update?.removeListener(_updateChanged);
    _searchCommands.dispose();
    _findRequests.dispose();
    notebook.removeListener(_dropStaleReveal);
    if (identical(notedLinkHost, _linkHost)) notedLinkHost = null;
    _reveals.dispose();
    _registry.dispose();
    _canvasContextOpen?.removeListener(_syncContextOpen);
    _contextOpen.dispose();
    _panelShown.dispose();
    _overlayShown.dispose();
    if (widget.search == null) _search.dispose();
    super.dispose();
  }

  /// A search result was chosen: opens its page, and the page's canvas brings
  /// the match into view and highlights it, with the search text in its find
  /// bar.
  Future<void> _openResult(SearchResultPage page, SearchResultBox? box) async {
    // A result on the page that is already open changes nothing to close on.
    _closeDrawer();
    try {
      await notebook.open(page.pageId);
    } on NotebookException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
      return;
    }
    if (!mounted) return;
    if (box == null) {
      // A title result: the title shows the match; the find bar stays shut.
      _titleHighlight.value = TitleHighlight(
        pageId: page.pageId,
        title: page.title,
        ranges: page.titleRanges,
      );
      return;
    }
    _titleHighlight.value = null;
    _findRequests.value = FindRequest(
      pageId: page.pageId,
      text: _search.text,
      boxId: box.boxId,
    );
  }

  // Hears the window's keys. It takes the focus itself only where there is no
  // canvas to take it (a binder cover).
  final FocusNode _keys = FocusNode(debugLabel: 'home', skipTraversal: true);
  bool _hadFocus = false;

  // A field that is done (Enter in a title, a click beside it) leaves the
  // focus to the route, above [_keys]: no shortcut works from there. It goes to
  // the canvas instead. A menu or a dialog has a scope of its own.
  void _keepFocus() {
    if (!mounted) return;
    final now = FocusManager.instance.primaryFocus;
    final lost = _hadFocus && now != null && now == _keys.enclosingScope;
    _hadFocus = _keys.hasFocus;
    if (!lost) return;
    final canvas = _canvasKey?.currentState;
    canvas != null ? canvas.focusCanvas() : _keys.requestFocus();
  }

  /// App-level shortcuts (Ctrl+N: new page, Ctrl+Shift+F: search). Keys bubble
  /// up from the canvas, a note editor or the title field to here; only the
  /// commands that work while editing answer, and the rest is left alone.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    // A menu has the focus: only its own keys act.
    if (_menu.currentState?.hasFocus ?? false) return KeyEventResult.ignored;
    // So does an open canvas context menu: Ctrl+N and Ctrl+Shift+F do nothing.
    if (_contextOpen.value) return KeyEventResult.ignored;
    final k = HardwareKeyboard.instance;
    if (!k.isControlPressed && !k.isMetaPressed) return KeyEventResult.ignored;
    final actions = _tree.currentState;
    if (actions == null) {
      // A narrow window with the drawer shut: the tree isn't there.
      final search = _searchCommands.resolve(event, editing: true);
      if (search != null) {
        search.run();
        return KeyEventResult.handled;
      }
      if ([newPageShortcut, ...newPageAlternateShortcuts].any((a) => a.accepts(event, k))) {
        unawaited(_newPage());
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    final command =
        pagesHeaderCommands(notebook, actions).resolve(event, editing: true) ??
        _searchCommands.resolve(event, editing: true);
    if (command == null) return KeyEventResult.ignored;
    command.run();
    return KeyEventResult.handled;
  }

  // Ctrl+N with no page tree on screen: the same as the tree's New page.
  Future<void> _newPage() async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await notebook.createPage(focusTitle: true);
    } on NotebookException catch (e) {
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(content: Text(e.message), persist: e.needsAction, showCloseIcon: e.needsAction),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _keys,
      includeSemantics: false,
      onKeyEvent: _onKey,
      child: Scaffold(
        key: _scaffold,
        // On a narrow window the sidebar is a drawer (0129).
        drawer: isNarrowLayout(context)
            ? Drawer(
                key: _drawer,
                width: NotedMetrics.of(context).sidebarWidth,
                shape: const RoundedRectangleBorder(),
                backgroundColor: NotedColors.of(context).bgSidebar,
                child: _belowTitleBar(_insetsOnDevice(_sidebar(NotedMetrics.of(context)))),
              )
            : null,
        onDrawerChanged: _drawerChanged,
        body: _insetsOnDevice(
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.window != null) const SizedBox(height: DesignMetrics.titleBarHeight),
              if (!isMobilePlatform) _menuBar(),
              Expanded(
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _body(),
                    FolderWaitNote(notebook: notebook),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // The drawer covers the window, but an open menu or tooltip would float above
  // it, cut off from its control in the accessibility tree: the Windows engine
  // refuses that and keeps a stale tree (see TooltipAnchor).
  void _drawerChanged(bool isOpen) {
    if (!isOpen) return;
    _menu.currentState?.closeForNativePress();
    Tooltip.dismissAllToolTips();
  }

  // A press on the title bar (a drag, a button, the window menu): the open
  // menus, the narrow drawer and the Details overlay close as on a click-away.
  void _ncPointerDown() {
    if (!mounted) return;
    _menu.currentState?.closeForNativePress();
    if (_scaffold.currentState?.isDrawerOpen ?? false) _scaffold.currentState?.closeDrawer();
    if (_overlayOpen) setState(() => _overlayOpen = false);
    // Open popup routes (a canvas context menu or pick list, a popup menu) close
    // as on a click on their barrier. Dialogs stay: they may hold typed text.
    Navigator.maybeOf(context)?.popUntil((r) => !(r is PopupRoute && r.barrierDismissible && r is! RawDialogRoute));
  }

  Widget _menuBar() => AppMenuBar(
    key: _menu,
    showBrand: widget.window == null,
    notebook: notebook,
    settings: widget.settings,
    search: _search,
    update: widget.update,
    microsoft: widget.microsoft,
    treeActions: () => _tree.currentState,
    openDrawer: (then) {
      if (_tree.currentState != null) {
        then();
      } else {
        _openDrawer(then: then);
      }
    },
    canvas: _registry,
    contextMenuOpen: _contextOpen,
    drawerShown: () => _drawer.currentContext != null,
    panelShown: _panelShown,
    overlayShown: _overlayShown,
    onTogglePanel: _togglePanel,
    focusCanvas: () => _canvasKey?.currentState?.focusCanvas(),
    openBox: (id) => _canvasKey?.currentState?.openBox(id),
  );

  bool _wideWindow(BuildContext context) => MediaQuery.sizeOf(context).width >= _panelInlineWidth;

  void _togglePanel() {
    if (!mounted) return;
    setState(() {
      if (_wideWindow(context)) {
        _panelChoice = !(_panelChoice ?? true);
      } else {
        _overlayOpen = !_overlayOpen;
        _overlayPage = notebook.currentId;
      }
    });
  }

  // The docked panel's × closes it and gives the focus back to where it was
  // (a note's editor, say), or to the canvas if that is gone.
  void _closeDockedPanel() {
    final origin = FocusManager.instance.primaryFocus;
    _togglePanel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (origin != null && origin.context?.mounted == true && origin.canRequestFocus) {
        origin.requestFocus();
      } else {
        _canvasKey?.currentState?.focusCanvas();
      }
    });
  }

  // The registry the canvas has now. A canvas that went away reports null in
  // the frame after, which can come after the next page's registry: the
  // canvas on screen decides then.
  void _canvasCommandsChanged(CommandRegistry? r) {
    if (!mounted) return;
    _registry.value = r ?? _canvasKey?.currentState?.commands;
    _followContextMenu();
  }

  // Keeps the menu's Details check in step with what is on screen.
  void _syncPanelShown(bool shown, {required bool overlay}) {
    if (_panelShown.value == shown && _overlayShown.value == overlay) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _overlayShown.value = overlay;
      _panelShown.value = shown;
    });
  }

  // On a phone or tablet the system bars (status bar, notch, home indicator)
  // are not ours: keep the controls out of them. Desktop has no such insets
  // and is left as it was.
  Widget _insetsOnDevice(Widget child) => isMobilePlatform ? SafeArea(child: child) : child;

  // The strip at the sidebar's right edge that is dragged to resize it between
  // [DesignMetrics.sidebarWidthMin] and [DesignMetrics.sidebarWidthMax].
  Widget _resizeGrip() {
    return Positioned(
      top: 0,
      bottom: 0,
      right: 0,
      width: 6,
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        child: GestureDetector(
          key: const ValueKey('sidebar-edge'),
          behavior: HitTestBehavior.translucent,
          onHorizontalDragUpdate: (d) =>
              setState(() => _sidebarWidth = clampSidebarWidth(_sidebarWidth + d.delta.dx)),
          onHorizontalDragEnd: (_) => widget.settings?.sidebarWidth = _sidebarWidth,
          onHorizontalDragCancel: () => widget.settings?.sidebarWidth = _sidebarWidth,
        ),
      ),
    );
  }

  // The page tree with search and settings; inline, or in the drawer on a
  // narrow window.
  Widget _sidebar(NotedMetrics m, {double? width}) {
    return SizedBox(
      width: width ?? m.sidebarWidth,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(
        color: NotedColors.of(context).bgSidebar,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SearchField(search: _search, onOpen: _openResult),
            Expanded(
              child: ListenableBuilder(
                listenable: _search,
                builder: (context, _) {
                  final searching = _search.hasQuery;
                  // The tree stays mounted (its expanded state and
                  // the page shortcuts) while results are shown.
                  return Stack(
                    children: [
                      Positioned.fill(
                        child: Offstage(
                          offstage: searching,
                          child: PageTreeView(
                            key: _tree,
                            notebook: notebook,
                            collapsed: _folded,
                            onPageChosen: _closeDrawer,
                          ),
                        ),
                      ),
                      if (searching)
                        Positioned.fill(
                          child: SearchResultsView(search: _search, onOpen: _openResult),
                        ),
                    ],
                  );
                },
              ),
            ),
            if (widget.settings != null)
              SettingsMenu(
                settings: widget.settings!,
                notebook: notebook,
                microsoft: widget.microsoft,
                update: widget.update,
              ),
          ],
        ),
      ),
          if (width != null) _resizeGrip(),
        ],
      ),
    );
  }

  // Closes the drawer once a page (or the cover) has been chosen in it.
  void _closeDrawerOnChoice() {
    final choice = notebook.cover != null ? 'cover-${notebook.binderKeyOf(notebook.coverPath!)}' : notebook.currentId;
    if (choice == _lastChoice) return;
    _lastChoice = choice;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final scaffold = _scaffold.currentState;
      if (mounted && scaffold != null && scaffold.isDrawerOpen) scaffold.closeDrawer();
    });
  }

  Widget _menuButton(NotedMetrics m) => IconButton(
    key: const ValueKey('sidebar-menu'),
    tooltip: 'Pages',
    icon: const Icon(Icons.menu_rounded),
    iconSize: m.icon,
    color: Theme.of(context).colorScheme.onSurfaceVariant,
    onPressed: () => _scaffold.currentState?.openDrawer(),
  );

  // The menu button over a view that has no title row.
  Widget _withMenu(bool narrow, NotedMetrics m, Widget child) => narrow
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(m.space2, m.space2, 0, 0),
              child: Align(alignment: Alignment.centerLeft, child: _menuButton(m)),
            ),
            Expanded(child: child),
          ],
        )
      : child;

  Widget _titleField(CanvasController current) => PageTitleField(
    key: ValueKey('title-${current.page.id}'),
    notebook: notebook,
    pageId: current.page.id,
    highlight: _titleHighlight,
    // Typing on starts a note (0318).
    onNamed: () => _canvasKey?.currentState?.typeToStart(),
  );

  // The save trouble and read-only bands of a page.
  List<Widget> _pageBands() => [
    if (notebook.trouble.isTrouble) SaveTroubleBar(notebook: notebook),
    if (notebook.readOnlyReason != null && notebook.trouble.kind != TroubleKind.preview)
      ReadOnlyBanner(key: const ValueKey('read-only-banner'), reason: notebook.readOnlyReason!),
    if (widget.settings case final settings?) GettingStartedOffer(notebook: notebook, settings: settings),
    if (widget.update case final update?) OldCopiesBand(notebook: notebook, update: update),
  ];

  // No page is on screen: one is being opened. When that takes long, its folder
  // doesn't answer, and an empty window would pass for an empty page.
  Widget _opening(NotedMetrics m) {
    final title = notebook.slowOpening;
    if (title == null) return const CircularProgressIndicator();
    return SingleChildScrollView(
      padding: EdgeInsets.all(m.space6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          SizedBox(height: m.space4),
          Text(
            '"$title" is still loading: its drive isn\'t responding. The page opens when the drive answers.',
            key: const ValueKey('page-still-loading'),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  // "Binder / Page", or "Pages / Page" for a standalone page.
  // Kept edits of a page that isn't listed name the place they belong to.
  String _breadcrumb(String pageId) {
    final folder = notebook.binderOfPage(pageId);
    final binder = folder == null ? null : notebook.binders.where((b) => b.path == folder).firstOrNull;
    return '${notebook.keptPlace ?? binder?.title ?? 'Pages'} / ${notebook.current?.page.meta.title ?? ''}';
  }

  // The desktop shell's band over the canvas: the breadcrumb and the title on
  // the canvas colour (ui-spec §1). The notices follow it as full-width bands
  // ([_pageBands]), which stay in Focus view.
  Widget _canvasHeader(CanvasController current, NotedMetrics m) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      key: const ValueKey('canvas-header'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ColoredBox(
          color: scheme.surfaceContainerLowest,
          child: Padding(
            padding: EdgeInsets.fromLTRB(m.space8, m.space4, m.space8, m.space2),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _breadcrumb(current.page.id),
                  key: const ValueKey('breadcrumb'),
                  style: NotedTypography.of(context).small.copyWith(color: scheme.onSurfaceVariant),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                SizedBox(height: m.space3),
                _titleField(current),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// The encrypted module's unlock for keeping one version of an encrypted
  /// conflict (0020); null when the module is off, which disables those buttons.
  ConflictUnlock? _unlockToKeep(String pageId) {
    for (final m in notebook.modules.enabled) {
      if (m is! EncryptedModule) continue;
      // A type the page or binder disallows is never read (0111, 0166). The dialog
      // refuses it first (disallowedTypes); this check is defence in depth for
      // any other caller of the gate.
      bool off(BoxRecord? b) => b != null && notebook.disallowedBoxTypesFor(pageId).contains(b.typeId);
      return ConflictUnlock(
        blocker: (kept) => off(kept) ? 'This box type is switched off on this page.' : m.keepBlocker(kept),
        unlock: (mine, theirs, {required keepTheirs}) async =>
            off(keepTheirs ? theirs : mine)
                ? ConflictUnlockResult.refused
                : m.unlockToKeep(mine, theirs, keepTheirs: keepTheirs),
      );
    }
    return null;
  }

  Widget _pageCanvas(
    CanvasController current, {
    required bool inline,
    required bool overlay,
    bool desktopShell = false,
  }) {
    // A page shown from a binder cover, where the window had the focus: the
    // canvas takes it, as its autofocus can't.
    if (_keys.hasPrimaryFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _keys.hasPrimaryFocus) _canvasKey?.currentState?.focusCanvas();
      });
    }
    final canvas = PageCanvas(
      key: _keyFor(current.page.id),
      attachments: notebook.attachments,
      disallowedTypes: notebook.disallowedBoxTypesFor(current.page.id),
      controller: current,
      tools: notebook.tools,
      readOnly: notebook.readOnlyReason != null,
      findRequests: _findRequests,
      revealRequests: _reveals,
      issueSilence: _issueSilence,
      boxTypeName: boxTypeSingularName,
      aiMerge: notebook.aiMerge,
      unlockToKeep: _unlockToKeep(current.page.id),
      extraCommands: () => [searchCommand(_search), importCommand(notebook, _runImportCommand)],
      boxCommands: (boxId) => [
        for (final m in notebook.modules.enabled)
          if (m is StewardBoxModule && !notebook.disallowedBoxTypesFor(current.page.id).contains(m.codec.typeId)) ...m.boxCommands(boxId),
      ],
      toolbar: (widget.settings?.toolbar ?? ToolbarStyle.tabs).layout,
      contextMenuStyle: widget.settings?.contextMenu ?? ContextMenuStyle.list,
      onCommandsChanged: isMobilePlatform ? null : _canvasCommandsChanged,
      // Export is in the File menu on desktop only; a device entry point waits.
      onExportBox: isMobilePlatform
          ? null
          : (canvas) => runExportCommand(
              canvas.context,
              canvas,
              roots: () => exportRefusedRoots(notebook, settings: widget.settings),
              commitTyped: notebook.commitTyped,
            ),
      header: desktopShell ? _canvasHeader(current, NotedMetrics.of(context)) : null,
      notices: desktopShell ? _pageBands() : const [],
      footer: desktopShell ? StatusStrip(notebook: notebook) : null,
      overlayPanel: overlay
          ? (context, registry) => ContextPanelOverlay(
              notebook: notebook,
              controller: _canvasKey?.currentState?.controller ?? current,
              registry: registry,
              onClose: _togglePanel,
              focusCanvas: () => _canvasKey?.currentState?.focusCanvas(),
            )
          : null,
      sidePanel: inline
          ? (context, registry) => ContextPanel(
              key: const ValueKey('context-panel-inline'),
              notebook: notebook,
              // The canvas's own controller: the one its registry is for.
              controller: _canvasKey?.currentState?.controller ?? current,
              registry: registry,
              onClose: _closeDockedPanel,
            )
          : null,
    );
    return _droppable(canvas);
  }

  Widget _body() {
    return ListenableBuilder(
      // The settings choose the toolbar; a change applies at once.
      listenable: Listenable.merge([notebook, ?widget.settings]),
      builder: (context, _) {
        final current = notebook.current;
        final m = NotedMetrics.of(context);
        final narrow = isNarrowLayout(context);
        final desktopShell = !isMobilePlatform && !narrow;
        // The page on screen: a cover has no Focus view.
        final page = notebook.cover == null ? current : null;
        final wide = _wideWindow(context) && !isMobilePlatform;
        final inline = wide && (_panelChoice ?? true);
        // A page switch, a binder cover or the inline width closes the overlay
        // for good.
        if (_overlayOpen && (wide || notebook.cover != null || _overlayPage != notebook.currentId)) {
          _overlayOpen = false;
        }
        final overlay = !wide && !isMobilePlatform && _overlayOpen;
        // A cover has no Details, so the toggle does not look open over it.
        _syncPanelShown(notebook.cover == null && (inline || overlay), overlay: notebook.cover == null && overlay);
        _closeDrawerOnChoice();
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!narrow) ...[
              _OffInFocusView(page: page, child: _sidebar(m, width: clampSidebarWidth(_sidebarWidth))),
              _OffInFocusView(page: page, child: const VerticalDivider(width: 1)),
            ],
            Expanded(
              child: notebook.cover != null
                  ? _withMenu(
                      narrow,
                      m,
                      BinderCover(
                        key: ValueKey('cover-${notebook.binderKeyOf(notebook.coverPath!)}'),
                        notebook: notebook,
                        path: notebook.coverPath!,
                      ))
                  : current == null
                  ? _withMenu(
                      narrow,
                      m,
                      notebook.loadError == null
                          ? Center(child: notebook.checkingICloud ? const Text(CloudFolderTexts.checking, key: ValueKey('checking-icloud')) : _opening(m))
                          : LoadErrorView(
                              error: notebook.loadError!,
                              stillLoading: notebook.loadRunning,
                              onRetry: () => unawaited(notebook.loadChecked()),
                            ),
                    )
                  : desktopShell
                  ? _pageCanvas(current, inline: inline, overlay: overlay, desktopShell: true)
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        _OffInFocusView(
                          page: page,
                          child: Padding(
                            padding: EdgeInsets.fromLTRB(m.space6, m.space4, m.space6, m.space2),
                            child: Row(
                              children: [
                                if (narrow) _menuButton(m),
                                Expanded(child: _titleField(current)),
                                IconButton(
                                  key: const ValueKey('page-settings'),
                                  tooltip: 'Page settings',
                                  icon: const Icon(Icons.tune_rounded),
                                  iconSize: m.icon,
                                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                                  onPressed: notebook.keptPlace != null ? null : () => showPageSettings(context, notebook, current.page.id),
                                ),
                              ],
                            ),
                          ),
                        ),
                        _OffInFocusView(page: page, child: const Divider(height: 1)),
                        ..._pageBands(),
                        // Keyed: a band that comes or goes never moves the canvas.
                        Expanded(key: const ValueKey('page-canvas-slot'), child: _pageCanvas(current, inline: inline, overlay: overlay)),
                      ],
                    ),
            ),
          ],
        );
      },
    );
  }
}

// [child], offstage with its state kept while [page] shows a box in Focus view.
class _OffInFocusView extends StatefulWidget {
  const _OffInFocusView({required this.page, required this.child});

  final CanvasController? page;
  final Widget child;

  @override
  State<_OffInFocusView> createState() => _OffInFocusViewState();
}

class _OffInFocusViewState extends State<_OffInFocusView> {
  late bool _off = _now;

  bool get _now => widget.page?.focusViewId != null;

  @override
  void initState() {
    super.initState();
    widget.page?.addListener(_changed);
  }

  @override
  void didUpdateWidget(_OffInFocusView old) {
    super.didUpdateWidget(old);
    if (!identical(old.page, widget.page)) {
      old.page?.removeListener(_changed);
      widget.page?.addListener(_changed);
    }
    _off = _now;
  }

  @override
  void dispose() {
    widget.page?.removeListener(_changed);
    super.dispose();
  }

  // The page's controller notifies for every change on the canvas: only Focus
  // view starting or ending rebuilds.
  void _changed() {
    if (_now != _off) setState(() => _off = _now);
  }

  @override
  Widget build(BuildContext context) =>
      Offstage(offstage: _off, child: ExcludeFocus(excluding: _off, child: widget.child));
}

// What the guard dialog of one pull has shown and been answered.
class _GuardState {
  GuardQuestion? shown;
  Object? source;
  GuardQuestion? answered;
  GuardPrompt? prompt;
}

// A notice of the notebook. [title]: see [Notebook.titleNotices].
class _Notice {
  const _Notice(this.message, {required this.title});
  final String message;
  final TitleNotice? title;
}

// The kept-edits snackbar on screen (or queued), and what became of it.
class _KeptBar {
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? controller;
  bool visible = false;
  bool landed = false;
}
