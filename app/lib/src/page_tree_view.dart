// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart' show PointerDeviceKind, kTouchSlop, ImmediateMultiDragGestureRecognizer, DelayedMultiDragGestureRecognizer, GestureMultiDragStartCallback;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show HardwareKeyboard, KeyUpEvent, LogicalKeyboardKey;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'app_commands.dart';
import 'binder_colors.dart';
import 'binder_zip/binder_zip_flow.dart';
import 'icloud_folders.dart' show keepInICloudText;
import 'inbox_view.dart';
import 'kept_page_view.dart' show showKeptPages;
import 'notebook.dart';
import 'page_reason.dart';
import 'settings_panel.dart';
import 'sidebar_geometry.dart';
import 'sidebar_palette.dart';
import 'sidebar_row.dart';
import 'sidebar_tree_rows.dart';
import 'steward_badge.dart';
import 'template_dialogs.dart';

/// Where on a row a dragged page is dropped.
enum DropZone {
  /// The upper edge: place before the row, as its sibling.
  before,

  /// The middle: become the row's last subpage.
  into,

  /// The lower edge: place after the row, as its sibling.
  after,
}

/// The page tree in the sidebar (0025). A page with subpages is shown as a
/// divider and can be collapsed; it still opens like any other page.
///
/// Rows can be dragged to reorder or nest them, and every row has a menu
/// (the "⋯" button, or a right click) with the same actions.
class PageTreeView extends StatefulWidget {
  const PageTreeView({super.key, required this.notebook, this.collapsed, this.onPageChosen});

  final Notebook notebook;

  /// Where the folded rows are kept. A host that rebuilds the tree (the
  /// narrow-layout drawer) passes its own set so the folds outlast it.
  final Set<String>? collapsed;

  /// Called when a page row is tapped, whether or not it was already open.
  final VoidCallback? onPageChosen;

  @override
  State<PageTreeView> createState() => PageTreeViewState();
}

class PageTreeViewState extends State<PageTreeView> implements PageTreeActions {

  // Collapsed state lasts for the session only.
  late final Set<String> _collapsed = widget.collapsed ?? {};
  final Map<String, GlobalKey> _rowKeys = {};
  final ScrollController _scroll = ScrollController();

  // The drop being previewed: a row and zone, or the empty area at the end.
  String? _hoverRow;
  DropZone? _hoverZone;
  bool _hoverEnd = false;

  // A header being dropped on: a binder's path, or '' for "Pages".
  String? _hoverHeader;

  Notebook get _nb => widget.notebook;

  // The steward's Delete… runs this tree's delete: the same confirmation, naming
  // the page and its subpages from the tree, and the same Undo bar (0239).
  Future<void> _deleteForSteward(String id) async {
    final meta = _nb.treeOfPage(id)[id];
    if (meta != null && mounted) await _delete(context, meta);
  }

  @override
  void initState() {
    super.initState();
    _nb.uiDeletePage = _deleteForSteward;
    _focus.addListener(_onFocusChange);
    FocusManager.instance.addHighlightModeListener(_onHighlightMode);
  }

  @override
  void dispose() {
    if (_nb.uiDeletePage == _deleteForSteward) _nb.uiDeletePage = null;
    _focus.removeListener(_onFocusChange);
    FocusManager.instance.removeHighlightModeListener(_onHighlightMode);
    _focus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// A menu entry for command [id] of [registry]: its label, enabled as the
  /// command is. The menu's value is the command's id.
  PopupMenuEntry<String> _item(CommandRegistry registry, String id, {bool destructive = false}) =>
      NotedMenuItem.forCommand(registry[id]!, destructive: destructive);

  final FocusNode _focus = FocusNode(debugLabel: 'Page tree');

  // The tree's keyboard target (an entry id: a page id or a binder key), kept
  // apart from the open page. Null until the tree is first focused.
  String? _focusId;

  // The rows in order, as the keyboard walks them.
  List<_Entry> _entries = const [];

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, box) => _buildTree(context, box.maxWidth));

  /// The collapsed ancestor, the outermost one, that hides the open page (a
  /// binder's key or a page id); null when the open page is shown.
  String? _collapsedHost() {
    final id = _nb.coverPath == null ? _nb.currentId : null;
    if (id == null) return null;
    final tree = _treeFor(id);
    final chain = <String>[];
    for (var up = tree.parentIdOf(id); up != null; up = tree.parentIdOf(up)) {
      chain.add(up);
    }
    final binder = _nb.binderOfPage(id);
    if (binder != null && _nb.binders.any((b) => b.path == binder && b.available)) {
      if (_collapsed.contains(_binderKey(binder))) return _binderKey(binder);
    }
    for (final a in chain.reversed) {
      if (_collapsed.contains(a)) return a;
    }
    return null;
  }

  // The rows of folders that are away, by folder (null: the default one).
  Map<String?, PageTree> _away = const {};

  // The tree [id] is listed in: of a folder that is away, or the notebook's.
  PageTree _treeFor(String id) => _away.values.where((t) => t[id] != null).firstOrNull ?? _nb.treeOfPage(id);

  // The nearest of [id]'s ancestors that is on screen.
  String? _visibleAncestor(String id, Set<String> shown) {
    if (id.startsWith('binder:')) return null;
    final tree = _treeFor(id);
    for (var up = tree.parentIdOf(id); up != null; up = tree.parentIdOf(up)) {
      if (shown.contains(up)) return up;
    }
    final binder = _nb.binderOfPage(id);
    return binder != null && shown.contains(_binderKey(binder)) ? _binderKey(binder) : null;
  }

  // Lists the rows the tree shows, in order: the standalone pages, then each
  // binder's header and pages.
  (List<_Entry>, List<_Entry>, Map<String?, List<_Entry>>, Map<String, List<_Entry>>, Map<String, _Entry>) _collectEntries() {
    final all = <_Entry>[];
    final standalone = <_Entry>[];
    final pagesOf = <String, List<_Entry>>{};
    final headerOf = <String, _Entry>{};
    void walk(
      List<_Entry> into,
      PageTree tree,
      PageMeta p,
      int depth,
      String? parentId,
      BinderSection? binder,
      List<_Step> steps, [
      String? away,
    ]) {
      final kids = tree.childrenOf(p.id);
      final expanded = !_collapsed.contains(p.id);
      final e = _Entry(
        id: p.id,
        page: p,
        depth: depth,
        parentId: parentId,
        inBinder: binder,
        hasChildren: kids.isNotEmpty,
        expanded: expanded,
        steps: steps,
        away: away,
      );
      into.add(e);
      all.add(e);
      if (!expanded) return;
      for (var i = 0; i < kids.length; i++) {
        walk(into, tree, kids[i], depth + 1, p.id, binder, [...steps, _Step(depth, i == kids.length - 1)], away);
      }
    }

    for (final r in _nb.tree.roots) {
      walk(standalone, _nb.tree, r, 0, null, null, const []);
    }
    final awayOf = <String?, List<_Entry>>{};
    _away = {
      if (!_nb.defaultFolderAvailable) null: _nb.pagesAway(),
      for (final f in _nb.standaloneFolders)
        if (!f.available) f.path: _nb.pagesAway(f.path),
    };
    for (final MapEntry(key: folder, value: tree) in _away.entries) {
      final why = _nb.standaloneFolders.where((f) => f.path == folder).firstOrNull?.reason ?? _folderNotFound;
      final list = awayOf[folder] = <_Entry>[];
      for (final r in tree.roots) {
        walk(list, tree, r, 0, null, null, const [], why);
      }
    }
    for (final b in _nb.binders) {
      final collapsed = _collapsed.contains(_binderKey(b.path));
      if (b.available) {
        final h = _Entry(
          id: _binderKey(b.path),
          binder: b,
          depth: 0,
          inBinder: b,
          hasChildren: b.tree.roots.isNotEmpty,
          expanded: !collapsed,
        );
        headerOf[b.path] = h;
        all.add(h);
      }
      final list = pagesOf[b.path] = <_Entry>[];
      // A binder whose folder is away keeps its pages listed, greyed.
      if (!b.available && !b.readOnly && !b.missing) continue;
      if (collapsed) continue;
      for (final r in b.tree.roots) {
        walk(list, b.tree, r, 0, b.available ? _binderKey(b.path) : null, b.available ? b : null, const []);
      }
    }
    return (all, standalone, awayOf, pagesOf, headerOf);
  }

  Widget _buildTree(BuildContext context, double width) {
    final theme = Theme.of(context);
    final palette = SidebarPalette.of(theme.brightness);
    final header = pagesHeaderCommands(_nb, this);
    final (entries, standalone, awayOf, pagesOf, headerOf) = _collectEntries();
    _entries = entries;
    final shown = {for (final e in entries) e.id};
    if (_focusId != null && !shown.contains(_focusId)) {
      // The focused row went away (a collapsed ancestor, a deleted page): its
      // nearest ancestor on screen takes the focus, and the open page stays.
      _focusId = _visibleAncestor(_focusId!, shown);
    }
    final look = _TreeLook(
      width: width,
      palette: palette,
      // The ring is the keyboard's: not drawn while the pointer is in use.
      treeFocused: _focus.hasPrimaryFocus && !_pointerFocus && FocusManager.instance.highlightMode == FocusHighlightMode.traditional,
      hostId: _collapsedHost(),
      accentRoles: SidebarRoles.of(palette, theme.colorScheme.primary),
      binderRoles: {
        for (final b in _nb.binders)
          if (b.available)
            b.path: SidebarRoles.of(palette, binderSidebarColor(context, b.color)),
      },
    );
    final rows = <Widget>[];
    for (final e in standalone) {
      rows.add(_row(context, e, look));
    }
    if (!_nb.defaultFolderAvailable) {
      rows.add(
        _unavailableFolder(
          context,
          const ValueKey('folder-header-default'),
          'Default pages folder',
          _folderNotFound,
        ),
      );
      _addKeptOf(context, rows, _nb.defaultFolderPath);
      rows.addAll([for (final e in awayOf[null] ?? const <_Entry>[]) _row(context, e, look)]);
    }
    for (final f in _nb.standaloneFolders) {
      if (f.available) continue;
      rows.add(_folderHeader(context, f));
      _addKeptOf(context, rows, f.path);
      rows.addAll([for (final e in awayOf[f.path] ?? const <_Entry>[]) _row(context, e, look)]);
    }
    if (_nb.binders.isNotEmpty) {
      rows.add(SidebarGroupRule(palette: palette));
      rows.add(SidebarGroupLabel(title: 'Binders', palette: palette, height: 22));
    }
    final cantOpen = <UnreadablePage>[];
    // A file of a page that is listed from another place opens: it has its own list.
    final versions = <(UnreadablePage, ({String title, String text}))>[];
    void sort(UnreadablePage u) {
      final v = _nb.otherVersion(u);
      v == null ? cantOpen.add(u) : versions.add((u, v));
    }

    _nb.unreadable.where((u) => !_nb.hasLandedNotice(u.path)).forEach(sort);
    cantOpen.addAll([..._nb.recoveryDamaged, ..._nb.discoveryNotes]);
    final held = _nb.heldAiWrites;
    final keptHolds = _nb.keptEditsHolds;
    final unfinished = _nb.unfinishedSaves;
    final copies = <(BinderSection, BinderCopyRow)>[];
    var firstBinder = true;
    for (final b in _nb.binders) {
      // 8 px between binder groups.
      if (!firstBinder) rows.add(const SizedBox(height: 8));
      firstBinder = false;
      rows.add(_binderHeader(context, b, headerOf[b.path], look));
      if (b.other != null) rows.add(_otherBinderRow(context, b));
      if (b.available && !b.missing && b.other == null) rows.add(_inboxRow(context, b));
      // The unsaved edits of a folder that is held, gone or away are kept in
      // recovery: said under its reason (after a restart a folder that is away has
      // no hold).
      final kept = b.hold == null && !b.missing && b.available ? 0 : _nb.heldPagesFor(b.path);
      if (kept > 0) {
        rows.add(_keptRow(context, ValueKey('binder-kept-${b.path}'), b.path, kept, missing: b.missing, close: b.other != null));
      }
      copies.addAll([for (final r in _nb.binderCopyRows(b)) (b, r)]);
      // A binder whose folder is away keeps its pages listed, greyed.
      if (!b.available && !b.readOnly && !b.missing) continue;
      b.unreadable.where((u) => !_nb.hasLandedNotice(u.path)).forEach(sort);
      for (final e in pagesOf[b.path] ?? const <_Entry>[]) {
        rows.add(_row(context, e, look));
      }
    }
    return ColoredBox(
      color: NotedColors.of(context).bgSidebar,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DragTarget<String>(
            key: const ValueKey('pages-header'),
            // Dropping a page on the "Pages" header makes it a standalone page.
            onWillAcceptWithDetails: (d) =>
                _nb.treeOfPage(d.data)[d.data] != null && !_nb.isReadOnlyPage(d.data),
            onMove: (_) {
              if (_hoverHeader != '') setState(() => _hoverHeader = '');
            },
            onLeave: (_) {
              if (_hoverHeader == '') setState(() => _hoverHeader = null);
            },
            onAcceptWithDetails: (d) {
              setState(() => _hoverHeader = null);
              _guard(() => _nb.moveToLocation(d.data));
            },
            builder: (context, _, _) {
              final touch = NotedMetrics.of(context).touch;
              final size = touch ? NotedMetrics.of(context).touchTarget : sidebarSlot;
              Widget button(Key? key, String id) => IconButton(
                key: key,
                tooltip: header[id]!.label,
                icon: Icon(header[id]!.icon),
                iconSize: 14,
                color: palette.muted,
                padding: EdgeInsets.zero,
                visualDensity: VisualDensity.compact,
                constraints: BoxConstraints.tightFor(width: size, height: size),
                onPressed: () => header.invoke(id),
              );
              return SidebarGroupLabel(
                title: 'Pages',
                palette: palette,
                height: 24,
                fill: _hoverHeader == '' ? theme.colorScheme.primaryContainer : null,
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    button(null, AppCommands.newBinder),
                    // Open binder… is also in the menu; the button makes it findable.
                    if (_nb.pickFolder != null) button(const ValueKey('open-binder'), AppCommands.openBinder),
                    button(null, AppCommands.newPage),
                    SidebarEllipsisMenu<String>(
                      key: const ValueKey('pages-menu'),
                      tooltip: 'Pages options',
                      visible: true,
                      focusable: true,
                      color: palette.muted,
                      onSelected: (id) => header.invoke(id),
                      itemBuilder: (_) => [
                        _item(header, AppCommands.newPage),
                        _item(header, AppCommands.newPageFromTemplate),
                        const NotedMenuDivider(),
                        _item(header, AppCommands.newBinder),
                        if (_nb.pickFolder != null) ...[
                          _item(header, AppCommands.newBinderInFolder),
                          _item(header, AppCommands.newBinderFromTemplate),
                          _item(header, AppCommands.openBinder),
                        ],
                      ],
                    ),
                  ],
                ),
              );
            },
          ),
          Expanded(
            child: Focus(
              focusNode: _focus,
              onKeyEvent: _onKey,
              child: CustomScrollView(
                controller: _scroll,
                slivers: [
                  SliverList(delegate: SliverChildListDelegate(rows)),
                  if (versions.isNotEmpty)
                    SliverList(
                      delegate: SliverChildListDelegate([
                        SidebarGroupHeader(title: 'Other versions', disabled: true),
                        for (final (u, v) in versions) _versionRow(context, u, v),
                      ]),
                    ),
                  if (cantOpen.isNotEmpty)
                    SliverList(
                      delegate: SliverChildListDelegate([
                        SidebarGroupHeader(title: "Can't open", disabled: true),
                        for (final u in cantOpen) _cantOpenRow(context, u),
                      ]),
                    ),
                  if (copies.isNotEmpty || held.isNotEmpty || keptHolds.isNotEmpty || unfinished.isNotEmpty)
                    SliverList(
                      delegate: SliverChildListDelegate([
                        if (cantOpen.isEmpty) SidebarGroupHeader(title: "Can't open", disabled: true),
                        for (final h in keptHolds) _keptHoldRow(context, h),
                        for (final (b, r) in copies) _copyRow(context, b, r),
                        for (final h in held) _heldAiRow(context, h),
                        for (final u in unfinished) _unfinishedRow(context, u),
                      ]),
                    ),
                  // The empty area below the list: dropping here moves a page to
                  // the end of the top level of its own location.
                  SliverFillRemaining(hasScrollBody: false, child: _endTarget(theme)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _onHighlightMode(FocusHighlightMode _) {
    if (mounted) setState(() {});
  }

  void _onFocusChange() {
    if (!mounted) return;
    if (_focus.hasPrimaryFocus) {
      final shown = {for (final e in _entries) e.id};
      if (_focusId == null || !shown.contains(_focusId)) {
        final open = _nb.coverPath == null ? _nb.currentId : null;
        _focusId = open != null && shown.contains(open) ? open : _entries.firstOrNull?.id;
      }
    }
    setState(() {});
  }

  // A click put the focus on the tree: no keyboard ring until a key is pressed.
  bool _pointerFocus = false;

  // Makes [id] the keyboard target and puts the focus on the tree.
  void _focusRow(String id) {
    setState(() {
      _focusId = id;
      _pointerFocus = true;
    });
    _focus.requestFocus();
  }

  // Opens page [id], as a click on its row does.
  void _openPage(String id) {
    _guard(() async {
      // A page of a folder that is away can't be read; the open one is still shown.
      final away = _entries.where((e) => e.id == id).firstOrNull?.away;
      if (away != null && id != _nb.currentId) {
        widget.onPageChosen?.call(); // a drawer would hide the reason
        throw NotebookException(away);
      }
      await _nb.open(id);
      widget.onPageChosen?.call();
    });
  }

  void _toggle(String id) =>
      setState(() => _collapsed.contains(id) ? _collapsed.remove(id) : _collapsed.add(id));

  void _moveFocusTo(String id) {
    setState(() => _focusId = id);
    _revealAfterFrame(id, 0);
  }

  /// Test seam: replaces the estimate of where a row is (the offset of its
  /// top, from the measured extent, the row's index and the entry count).
  @visibleForTesting
  double Function(double total, int at, int count)? revealEstimate;

  // A row outside the lazy list's build cache has no context yet: scroll to
  // its estimated offset (its share of the measured extent) so it gets
  // built, then retry until it is. An estimate that does not move the offset
  // starts stepping: one viewport per try towards the row, down when the row
  // is past the last built one, up when it is before it or none is built (the
  // tree comes before the other lists), and the estimate is not used again.
  void _revealAfterFrame(String id, int tries, {bool stepping = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _focusId != id) return;
      final c = _rowKeys[id]?.currentContext;
      if (c != null && c.mounted) {
        // Scrolls only when the row is out of view, and only as far as needed.
        Scrollable.ensureVisible(c, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
        Scrollable.ensureVisible(c, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtStart);
        return;
      }
      final at = _entries.indexWhere((e) => e.id == id);
      if (at < 0 || tries >= 60 || !_scroll.hasClients) return;
      final p = _scroll.position;
      // Rows can be taller than the default (touch, a larger text scale), so
      // the estimate is the row's share of the extent measured so far.
      final total = p.maxScrollExtent + p.viewportDimension;
      final want = (revealEstimate ?? (t, i, n) => t * i / n)(total, at, _entries.length);
      final target = (want - p.viewportDimension / 2).clamp(p.minScrollExtent, p.maxScrollExtent).toDouble();
      var step = stepping;
      if (!step && (target - p.pixels).abs() < 1) step = true;
      if (step) {
        var lastBuilt = -1;
        for (var i = 0; i < _entries.length; i++) {
          final ctx = _rowKeys[_entries[i].id]?.currentContext;
          if (ctx != null && ctx.mounted) lastBuilt = i;
        }
        final dir = lastBuilt >= 0 && at > lastBuilt ? 1 : -1;
        _scroll.jumpTo((p.pixels + dir * p.viewportDimension).clamp(p.minScrollExtent, p.maxScrollExtent));
      } else {
        _scroll.jumpTo(target);
      }
      _revealAfterFrame(id, tries + 1, stepping: step);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  // The tree is one tab stop; inside it Up and Down walk the visible rows,
  // Home and End go to the first and last, Right opens or enters, Left closes
  // or goes to the parent, Enter toggles a binder or opens a page, and
  // Shift+F10 opens the row's menu. None of it changes the open page except
  // Enter.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !node.hasPrimaryFocus || _entries.isEmpty) {
      return KeyEventResult.ignored;
    }
    if (_pointerFocus) setState(() => _pointerFocus = false);
    final key = event.logicalKey;
    final keys = HardwareKeyboard.instance;
    final at = _entries.indexWhere((e) => e.id == _focusId);
    final e = at < 0 ? null : _entries[at];
    if (e != null &&
        ((key == LogicalKeyboardKey.f10 && keys.isShiftPressed) || key == LogicalKeyboardKey.contextMenu)) {
      _openMenuOf(e);
      return KeyEventResult.handled;
    }
    if (keys.isControlPressed || keys.isAltPressed || keys.isMetaPressed || keys.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveFocusTo(_entries[at < 0 ? 0 : (at + 1).clamp(0, _entries.length - 1)].id);
    } else if (key == LogicalKeyboardKey.arrowUp) {
      _moveFocusTo(_entries[at < 0 ? 0 : (at - 1).clamp(0, _entries.length - 1)].id);
    } else if (key == LogicalKeyboardKey.home) {
      _moveFocusTo(_entries.first.id);
    } else if (key == LogicalKeyboardKey.end) {
      _moveFocusTo(_entries.last.id);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (e == null || !e.hasChildren) return KeyEventResult.handled;
      if (!e.expanded) {
        _toggle(e.id);
      } else if (at + 1 < _entries.length) {
        _moveFocusTo(_entries[at + 1].id);
      }
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      if (e == null) return KeyEventResult.handled;
      if (e.hasChildren && e.expanded) {
        _toggle(e.id);
      } else if (e.parentId != null && _entries.any((x) => x.id == e.parentId)) {
        _moveFocusTo(e.parentId!);
      }
    } else if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      if (e == null) return KeyEventResult.handled;
      if (e.binder != null) {
        if (e.hasChildren) _toggle(e.id);
      } else {
        _openPage(e.id);
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  // The menu of the focused row, at its center.
  void _openMenuOf(_Entry e) {
    final box = _rowKeys[e.id]?.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return;
    final at = box.localToGlobal(box.size.center(Offset.zero));
    if (e.binder != null) {
      _binderContextMenu(context, e.binder!, at);
    } else if (e.away == null && !_nb.isReadOnlyPage(e.id)) {
      _contextMenu(context, e.page!, at);
    }
  }

  // The row of the binder in [path], also after its folder is renamed.
  String _binderKey(String path) => 'binder:${_nb.binderKeyOf(path)}';

  /// Runs [action], showing a [NotebookException] in a SnackBar.
  Future<void> _guard(Future<void> Function() action) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await action();
    } on NotebookException catch (e) {
      _report(messenger, e);
    }
  }

  /// Deletes the originals a copying move kept; what was done, or what was
  /// kept, is shown queued behind the message on screen.
  Future<void> _deleteOriginals(CopiedMove move) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final done = await _nb.deleteOriginals(move);
      messenger?.showSnackBar(SnackBar(content: Text(done), showCloseIcon: true));
    } on NotebookException catch (e) {
      _report(messenger, e, queued: true);
    }
  }

  /// Like [_guard], for an Undo: its outcome is shown queued, behind the
  /// message on screen, so it never hides a newer delete's Deleted bar (whose
  /// closing by hide would discard that delete).
  Future<void> _guardUndo(DeletedPages d) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      await _nb.undoDelete(d);
    } on NotebookException catch (e) {
      _report(messenger, e, queued: true);
    }
  }

  // Shows [e] in a SnackBar. [queued]: behind the message on screen, not in
  // place of it.
  void _report(ScaffoldMessengerState? messenger, NotebookException e, {bool queued = false}) {
    if (!queued) messenger?.hideCurrentSnackBar();
    // A message that asks the user to act stays until it is closed.
    final held = e is PagesNotRestoredException ? e.deleted : null;
    final kept = e is OriginalsKeptException ? e.move : null;
    messenger
        ?.showSnackBar(
          SnackBar(
            content: Text(e.message),
            persist: e.needsAction,
            showCloseIcon: e.needsAction,
            // Pages that only exist in memory: Undo writes them back. A move that
            // copied: the originals it kept can be deleted.
            action: held != null
                ? SnackBarAction(label: 'Undo', onPressed: () => _guardUndo(held))
                : kept != null
                ? SnackBarAction(label: 'Delete the original', onPressed: () => _deleteOriginals(kept))
                : null,
          ),
        )
        .closed
        .then((reason) {
          if (kept != null && kept.pending > 0 && reason != SnackBarClosedReason.action) {
            // Replaced by another message: the originals are still there, so the
            // way to delete them is shown again after it. Closing it with its X
            // leaves them (they stay listed as duplicates).
            if (reason != SnackBarClosedReason.dismiss && reason != SnackBarClosedReason.swipe && mounted) {
              _report(messenger, e, queued: true);
            }
            return;
          }
          if (held == null || !_nb.isPendingDelete(held)) return;
          if (reason == SnackBarClosedReason.dismiss || reason == SnackBarClosedReason.swipe) {
            // Closing the message with its X lets the pages go.
            _nb.discardDeleted(held);
          } else if (reason != SnackBarClosedReason.action && mounted) {
            // Replaced by another message: the pages are still only in memory,
            // so the way back is shown again after it.
            _report(messenger, e, queued: true);
          }
        });
  }

  // The page tree's actions, which the app's commands (app_commands.dart)
  // call. Menus and buttons invoke the commands, not these directly.

  // A new page: created at once in the default page folder, with the caret
  // going to its title.
  @override
  Future<void> newStandalonePage() => _guard(() => _nb.createPage(focusTitle: true));

  @override
  Future<void> newPageFromTemplate() => _guard(() async {
    final t = await _pickTemplate(TemplateKind.page, 'New page from template');
    if (t == null || !mounted) return;
    await _nb.createPageFromTemplate(t.template, focusTitle: true);
  });

  @override
  Future<void> newBinder() => _guard(_nb.createBinder);

  @override
  Future<void> newBinderInFolder() => _guard(_nb.newBinderInFolder);

  @override
  Future<void> openBinder() => _guard(_nb.openBinder);

  @override
  Future<void> moveToFolder(PageMeta p) => _guard(() async {
    final pick = _nb.pickFolder;
    if (pick == null) return;
    final path = await pick();
    if (path == null) return;
    await _nb.moveToFolder(p.id, path);
  });

  @override
  Future<void> newBinderFromTemplate() => _guard(_newBinderFromTemplate);

  Future<TemplateItem?> _pickTemplate(TemplateKind kind, String title, {String? binderPath}) async {
    final listing = await _nb.listTemplates(kind, binderPath: binderPath);
    if (!mounted) return null;
    return pickTemplate(context, _nb, listing, title: title);
  }

  Future<void> _newBinderFromTemplate() async {
    final t = await _pickTemplate(TemplateKind.binder, 'New binder from template');
    if (t == null) return;
    await _nb.createBinderFromTemplateInDefault(t.template);
  }

  Future<void> _saveAsTemplate(PageMeta p) async {
    final inBinder = _nb.binderOfPage(p.id) != null;
    final choice = await askSaveTemplate(
      context,
      title: 'Save as template',
      defaultName: p.title,
      offerBinder: inBinder,
    );
    if (choice == null || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final t = await _nb.savePageAsTemplate(p.id, name: choice.name, inBinder: choice.inBinder);
    if (!mounted) return;
    messenger?.showSnackBar(SnackBar(content: Text('Saved template "${t.name}"')));
  }

  Future<void> _saveBinderAsTemplate(BinderSection b) async {
    final choice = await askSaveTemplate(
      context,
      title: 'Save binder as template',
      defaultName: b.title,
      offerBinder: false,
    );
    if (choice == null || !mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final t = await _nb.saveBinderAsTemplate(_nb.binderNow(b).path, name: choice.name);
    if (!mounted) return;
    messenger?.showSnackBar(SnackBar(content: Text('Saved template "${t.name}"')));
  }

  // A remembered standalone folder that can't be used now (0027).
  Widget _folderHeader(BuildContext context, StandaloneFolder f) => _unavailableFolder(
    context,
    ValueKey('folder-header-${f.path}'),
    f.name,
    f.reason ?? '',
    remove: () => _guard(() => _nb.removeStandaloneFolder(f.path)),
    status: _nb.cloudStatusOf(f.path),
    menuKey: ValueKey('folder-menu-${f.path}'),
  );

  // A standalone folder that isn't there; [remove] is null for the default one.
  Widget _unavailableFolder(
    BuildContext context,
    Key key,
    String name,
    String reason, {
    VoidCallback? remove,
    Key? menuKey,
    String? status,
  }) {
    return Tooltip(
      message: reason,
      child: SidebarGroupHeader(
        key: key,
        title: name,
        disabled: true,
        status: status ?? 'On another device',
        trailing: remove == null
            ? null
            : SidebarMenuButton<String>(
                key: menuKey,
                tooltip: 'Folder options',
                onSelected: (_) => remove(),
                itemBuilder: (_) => const [
                  NotedMenuItem<String>(value: 'remove', label: 'Remove from list'),
                ],
              ),
      ),
    );
  }

  // The folder holds another binder than this device recorded: its pages are
  // listed read-only until the user chooses that binder.
  Widget _otherBinderRow(BuildContext context, BinderSection b) {
    final text = b.reason ?? 'This folder now holds another binder';
    final m = NotedMetrics.of(context);
    // The full text first, the button below it, so the title is never cut off.
    return Tooltip(
      message: text,
      child: Padding(
        key: ValueKey('binder-other-${b.path}'),
        padding: EdgeInsets.only(left: 36, right: m.space3, top: m.space1, bottom: m.space1),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              text,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: NotedColors.of(context).textDisabled),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                key: ValueKey('binder-use-other-${b.path}'),
                onPressed: () => _guard(() => _nb.useThisBinder(b.path)),
                child: const Text('Use this binder'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // The binder's Inbox row, apart from its page tree.
  Widget _inboxRow(BuildContext context, BinderSection b) {
    final m = NotedMetrics.of(context);
    final count = _nb.inboxCount(b.path);
    return InkWell(
      key: ValueKey('binder-inbox-${b.path}'),
      onTap: () => showInboxPage(context, _nb, b.path),
      child: Padding(
        padding: EdgeInsets.only(left: 36, right: m.space3, top: m.space1, bottom: m.space1),
        child: Row(
          children: [
            Icon(Icons.inbox_outlined, size: m.icon, color: Theme.of(context).colorScheme.onSurfaceVariant),
            SizedBox(width: m.space2),
            Text(inboxRowLabel(count), style: Theme.of(context).textTheme.bodyMedium),
          ],
        ),
      ),
    );
  }

  // How many pages of a folder that is held, gone or away have changes kept in
  // recovery. A click shows the kept text (0317).
  Widget _keptRow(BuildContext context, Key key, String path, int pages, {required bool missing, bool close = false, bool binder = true}) {
    final m = NotedMetrics.of(context);
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Padding(
      padding: EdgeInsets.only(left: 28, right: m.space1, top: close ? 0 : m.space1),
      child: TextButton(
        key: key,
        style: TextButton.styleFrom(
          alignment: Alignment.centerLeft,
          foregroundColor: color,
          padding: EdgeInsets.symmetric(horizontal: m.space2, vertical: m.space1),
          minimumSize: Size(0, m.touch ? m.touchTarget : 0),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: m.borderMd),
        ),
        onPressed: () => showKeptPages(context, _nb, path),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'Changes to $pages ${pages == 1 ? 'page' : 'pages'} kept'
                '${missing && !_nb.isPullOnlyLocation(path) ? '. They are saved when its folder is back where it was, as "${path.split(RegExp(r'[\\/]')).last}"${binder ? ', or when you open the folder where it is now with Open binder…' : ''}.' : ''}',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: color),
              ),
            ),
            Icon(Icons.chevron_right_rounded, size: m.icon, color: color),
          ],
        ),
      ),
    );
  }

  // The same line under a standalone folder that is away, when it has kept changes.
  void _addKeptOf(BuildContext context, List<Widget> rows, String path) {
    final kept = _nb.heldPagesFor(path);
    if (kept > 0) rows.add(_keptRow(context, ValueKey('folder-kept-$path'), path, kept, missing: true, binder: false));
  }

  // A gap below a row whose text takes several lines, so it ends where the next begins.
  Widget _apart(BuildContext context, Widget row) =>
      Padding(padding: EdgeInsets.only(bottom: NotedMetrics.of(context).space2), child: row);

  // A row of the "Other versions" list: a file of a page that is listed from
  // another place. Selecting it shows that one instead, and says so.
  Widget _versionRow(BuildContext context, UnreadablePage u, ({String title, String text}) v) => _apart(
    context,
    SidebarRow(
      key: ValueKey('other-version-${u.path}'),
      title: v.title,
      titleLines: 2,
      status: v.text,
      wholeStatus: true,
      onTap: () => _guard(() async {
        final messenger = ScaffoldMessenger.maybeOf(context);
        final said = await _nb.openOtherVersion(u);
        messenger?.showSnackBar(SnackBar(content: Text(said), showCloseIcon: true));
      }),
      leading: Icon(
        Icons.file_copy_outlined,
        size: NotedMetrics.of(context).icon,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );

  // A row of the "Can't open" list. An iCloud version row (R5.8) says its own
  // words; an attachment's other version has one action, "Keep it in iCloud".
  // Edits kept for a page that is not listed open as a preview; their row says
  // the page and what they wait for.
  Widget _cantOpenRow(BuildContext context, UnreadablePage u) {
    final issue = _nb.cloudVersionIssues.where((i) => i.path == u.path && i.text == u.reason).firstOrNull;
    final keptTitle = issue == null ? _nb.keptTitle(u.path) : null;
    final kept = keptTitle != null;
    final row = Tooltip(
      message: plainPageReason(u.reason),
      excludeFromSemantics: kept, // the row says it
      child: SidebarRow(
        key: issue == null ? null : ValueKey('cloud-version-${u.path}'),
        title: keptTitle ?? issue?.text ?? u.path.split(RegExp(r'[\\/]')).last,
        titleLines: issue == null && !kept ? null : 2,
        status: kept ? u.reason : null,
        wholeStatus: true,
        disabled: !kept,
        onTap: kept ? () => _guard(() => _nb.openKept(u.path)) : null,
        leading: Icon(
          Icons.block_rounded,
          size: NotedMetrics.of(context).icon,
          color: NotedColors.of(context).textDisabled,
        ),
      ),
    );
    if (kept) return _apart(context, row);
    if (issue == null || !issue.keepable) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row,
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            key: ValueKey('cloud-version-keep-${u.path}'),
            onPressed: () => _nb.keepCloudVersion(u.path),
            child: const Text(keepInICloudText),
          ),
        ),
      ],
    );
  }

  // A file beside the binder file that holds a copy of it or part of it (P). A
  // complete copy can be put back while the binder file is missing; any copy can
  // be deleted, after asking.
  Widget _copyRow(BuildContext context, BinderSection b, BinderCopyRow r) {
    return Tooltip(
      message: '${r.label}. ${r.name}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SidebarRow(
            key: ValueKey('binder-copy-${r.path}'),
            titleLines: 2,
            title: r.forOtherBinder
                ? "Copy of another binder's file: ${r.label}"
                : 'Copy of the binder file: ${r.label}',
            status: r.forOtherBinder ? null : b.title,
            disabled: true,
            leading: Icon(
              Icons.block_rounded,
              size: NotedMetrics.of(context).icon,
              color: NotedColors.of(context).textDisabled,
            ),
          ),
          // What the copy holds for the steward (rule 2), if anything.
          if (_nb.stewardCopyNoteOf(b, r) case final note?)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: NotedMetrics.of(context).space2),
              child: Text(
                note,
                key: ValueKey('binder-copy-steward-${r.path}'),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.error),
              ),
            ),
          // The actions sit below the text, so two of them fit a narrow sidebar.
          if (r.canPutBack || r.canDelete)
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(
                children: [
                  if (r.canPutBack)
                    TextButton(
                      key: ValueKey('binder-copy-put-back-${r.path}'),
                      onPressed: () => _guard(() => _nb.putBackBinderCopy(b.path, r.path)),
                      child: const Text('Put back'),
                    ),
                  if (r.canDelete)
                    TextButton(
                      key: ValueKey('binder-copy-delete-${r.path}'),
                      onPressed: () => _guard(() async {
                        await _nb.deleteBinderCopy(b.path, r.path);
                      }),
                      child: const Text('Delete'),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  // An AI write kept in recovery that is held back (0229, amended): it is added
  // to the page by the user, or deleted after asking.
  Widget _heldAiRow(BuildContext context, HeldAiWrite h) {
    return Tooltip(
      message: h.tooltip,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SidebarRow(
            key: ValueKey('held-ai-write-${h.gen}'),
            titleLines: 2,
            title: 'AI write held: "${h.title}"',
            disabled: true,
            leading: Icon(
              Icons.block_rounded,
              size: NotedMetrics.of(context).icon,
              color: NotedColors.of(context).textDisabled,
            ),
          ),
          // The actions sit below the text, so two of them fit a narrow sidebar.
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              children: [
                if (h.canAdd)
                  TextButton(
                    key: ValueKey('held-ai-write-add-${h.gen}'),
                    onPressed: () => _guard(() => _nb.addHeldAiWrite(h.gen)),
                    child: const Text('Add to the page'),
                  ),
                TextButton(
                  key: ValueKey('held-ai-write-delete-${h.gen}'),
                  onPressed: () => _guard(() async {
                    await _nb.deleteHeldAiWrite(h.gen);
                  }),
                  child: const Text('Delete'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // A binder found in a folder recovery keeps edits for: said here, with the two ways out.
  Widget _keptHoldRow(BuildContext context, KeptEditsHold h) {
    final m = NotedMetrics.of(context);
    final pad = EdgeInsets.symmetric(horizontal: m.space2);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SidebarRow(
          key: ValueKey('kept-hold-${h.path}'),
          titleLines: 2,
          title: 'Binder not added: "${h.title}"',
          disabled: true,
          leading: Icon(Icons.block_rounded, size: m.icon, color: NotedColors.of(context).textDisabled),
        ),
        Tooltip(
          message: h.path,
          child: Padding(
            padding: pad,
            child: Text(
              h.reason,
              key: ValueKey('kept-hold-reason-${h.path}'),
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),
        ),
        // The actions sit below the text, so two of them fit a narrow sidebar.
        FocusTraversalGroup(
          child: Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              alignment: WrapAlignment.end,
              children: [
                TextButton(
                  key: ValueKey('kept-hold-open-${h.path}'),
                  onPressed: () => _guard(() => _nb.openHeldBinder(h.path)),
                  child: Text('Open it…', semanticsLabel: 'Open it: "${h.title}"…'),
                ),
                if (h.pages > 0)
                  TextButton(
                    key: ValueKey('kept-hold-discard-${h.path}'),
                    onPressed: () => _guard(() => _nb.discardFolderEdits(h.path)),
                    child: Text('Discard kept edits…', semanticsLabel: 'Discard kept edits: "${h.title}"…'),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // A page save that was never finished: what it holds is added to the page by
  // the user, or deleted after asking.
  Widget _unfinishedRow(BuildContext context, UnfinishedSave u) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Above the text, or over it where there is no room: the buttons are under it.
        Tooltip(
          message: u.tooltip,
          positionDelegate: (at) => positionDependentBox(
            size: Size(at.overlaySize.width, at.target.dy + at.targetSize.height / 2),
            childSize: at.tooltipSize,
            target: at.target,
            verticalOffset: at.targetSize.height / 2,
            preferBelow: false,
          ),
          child: SidebarRow(
            key: ValueKey('unfinished-save-${u.path}'),
            title: 'Unfinished save of',
            titleLines: 2,
            subtitle: '"${u.title}"',
            status: u.when,
            muted: u.canAct,
            disabled: !u.canAct,
            leading: Icon(
              Icons.block_rounded,
              size: NotedMetrics.of(context).icon,
              color: u.canAct
                  ? Theme.of(context).colorScheme.onSurfaceVariant
                  : NotedColors.of(context).textDisabled,
            ),
          ),
        ),
        if (u.canAct)
          Align(
            alignment: Alignment.centerRight,
            child: Wrap(
              children: [
                TextButton(
                  key: ValueKey('unfinished-save-keep-${u.path}'),
                  onPressed: () => _guard(() => _nb.keepUnfinishedSave(u.path)),
                  child: const Text('Keep both'),
                ),
                TextButton(
                  key: ValueKey('unfinished-save-delete-${u.path}'),
                  onPressed: () => _guard(() async {
                    await _nb.deleteUnfinishedSave(u.path);
                  }),
                  child: const Text('Delete'),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _binderHeader(BuildContext context, BinderSection b, _Entry? e, _TreeLook look) {
    if (!b.available) {
      final unreadable = b.status == BinderStatus.unreadable;
      return Tooltip(
        message: [
          b.reason ?? '',
          if (_nb.binderMovedTo(b.path).isNotEmpty) 'This binder is now in ${_nb.binderMovedTo(b.path).join(', ')}',
        ].where((s) => s.isNotEmpty).join('\n'),
        child: SidebarGroupHeader(
          key: ValueKey('binder-header-${b.path}'),
          chipKey: ValueKey('binder-stripe-${b.path}'),
          title: b.title,
          disabled: true,
          status: b.other != null
              ? 'Another binder in this folder'
              : unreadable
              ? "Binder file can't be read"
              : (_nb.binderMovedTo(b.path).isNotEmpty
                    ? 'Moved to another folder'
                    : b.fileMissing && !b.missing
                    ? 'Binder file is missing'
                    : (_nb.cloudStatusOf(b.path) ?? 'On another device')),
          trailing: SidebarMenuButton<String>(
            key: ValueKey('binder-menu-${b.path}'),
            tooltip: 'Binder options',
            onSelected: (v) => binderCommands(_nb, b, this).invoke(v),
            itemBuilder: (_) => _binderItems(b),
          ),
        ),
      );
    }

    final hover = _hoverHeader == b.path;
    return DragTarget<String>(
      key: ValueKey('binder-header-${b.path}'),
      // Dropping a page on a binder header moves it (and its subpages) in.
      onWillAcceptWithDetails: (d) =>
          _nb.treeOfPage(d.data)[d.data] != null &&
          !_nb.isReadOnlyPage(d.data) &&
          !_nb.isPullOnlyLocation(b.path),
      onMove: (_) {
        if (_hoverHeader != b.path) setState(() => _hoverHeader = b.path);
      },
      onLeave: (_) {
        if (_hoverHeader == b.path) setState(() => _hoverHeader = null);
      },
      onAcceptWithDetails: (d) {
        setState(() {
          _hoverHeader = null;
          _collapsed.remove(_binderKey(b.path));
        });
        _guard(() => _nb.moveToLocation(d.data, binderPath: b.path));
      },
      builder: (context, _, _) => _binderMenuOn(
        context,
        b,
        _binderGroupHeader(context, b, e!, look, hover),
      ),
    );
  }

  Widget _binderGroupHeader(
    BuildContext context,
    BinderSection b,
    _Entry e,
    _TreeLook look,
    bool filled,
  ) {
    final roles = look.rolesFor(e);
    final key = _rowKeys.putIfAbsent(e.id, () => GlobalKey());
    return KeyedSubtree(
      key: key,
      child: SidebarBinderHeader(
        iconKey: ValueKey('binder-stripe-${b.path}'),
        title: b.title,
        // The steward inbox badge (curator stage 1); opens Binder settings.
        badge: StewardInboxBadge(
          key: ValueKey('steward-badge-${b.path}'),
          count: _nb.stewardBadgeOf(b.path).count,
          warn: _nb.stewardBadgeOf(b.path).warn,
          missed: _nb.missedApprovalsOf(b.path).length,
          proposals: _nb.trackerPendingCount(b.path),
          onTap: () => binderSettings(b),
        ),
        palette: look.palette,
        roles: roles,
        focused: look.treeFocused && _focusId == e.id,
        shown: _nb.coverPath == b.path,
        highlight: filled,
        hasChildren: e.hasChildren,
        collapsed: !e.expanded,
        containsCurrent: look.hostId == e.id,
        markKey: ValueKey('binder-contains-current-${b.path}'),
        onTap: () {
          _focusRow(e.id);
          _nb.showCover(b.path);
        },
        onToggle: () => _toggle(e.id),
        menu: (visible) => SidebarEllipsisMenu<String>(
          key: ValueKey('binder-menu-${b.path}'),
          tooltip: 'Binder options',
          visible: visible,
          color: look.palette.muted,
          onSelected: (v) => binderCommands(_nb, b, this).invoke(v),
          itemBuilder: (_) => _binderItems(b),
        ),
      ),
    );
  }

  List<PopupMenuEntry<String>> _binderItems(BinderSection b) {
    final r = binderCommands(_nb, b, this);
    return [
      if (r[AppCommands.binderNewPage] != null) ...[
        _item(r, AppCommands.binderNewPage),
        _item(r, AppCommands.binderNewPageFromTemplate),
        _item(r, AppCommands.binderCover),
        _item(r, AppCommands.binderSettings),
        if (r[AppCommands.binderAssignToSteward] != null) _item(r, AppCommands.binderAssignToSteward),
        const NotedMenuDivider(),
        _item(r, AppCommands.binderSaveAsTemplate),
        if (r[AppCommands.binderSaveZip] != null) _item(r, AppCommands.binderSaveZip),
        const NotedMenuDivider(),
      ],
      _item(r, AppCommands.binderRemove),
    ];
  }

  @override
  Future<void> binderSettings(BinderSection b) => _guard(() => showBinderSettings(context, _nb, _nb.binderNow(b).path));

  @override
  Future<void> pageSettings(PageMeta p) => showPageSettings(context, _nb, p.id);

  @override
  Future<void> assignOrphansOnPage(PageMeta p) => _assignOrphans(_nb.binderOfPage(p.id), pageId: p.id);

  @override
  Future<void> assignOrphansInBinder(BinderSection b) => _assignOrphans(b.path);

  Future<void> _assignOrphans(String? binderPath, {String? pageId}) async {
    if (binderPath == null) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final text = await _nb.assignStewardOrphansIn(binderPath, pageId: pageId);
      messenger
        ?..clearSnackBars()
        ..showSnackBar(SnackBar(content: Text(text)));
    } on NotebookException catch (e) {
      _report(messenger, e);
    }
  }

  @override
  Future<void> binderNewPage(BinderSection b) async {
    setState(() => _collapsed.remove(_binderKey(b.path)));
    await _guard(() => _nb.createPage(binderPath: _nb.binderNow(b).path, focusTitle: true));
  }

  @override
  Future<void> binderNewPageFromTemplate(BinderSection b) => _guard(() async {
    final t = await _pickTemplate(TemplateKind.page, 'New page from template', binderPath: _nb.binderNow(b).path);
    if (t == null) return;
    setState(() => _collapsed.remove(_binderKey(b.path)));
    await _nb.createPageFromTemplate(t.template, binderPath: _nb.binderNow(b).path, focusTitle: true);
  });

  @override
  Future<void> binderSaveAsTemplate(BinderSection b) => _guard(() => _saveBinderAsTemplate(b));

  @override
  Future<void> binderSaveZip(BinderSection b) => _guard(() => runSaveBinderZip(context, _nb, _nb.binderNow(b)));

  @override
  Future<void> openBinderZip() => runOpenBinderZip(context, _nb);

  @override
  Future<void> binderRemove(BinderSection b) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove binder from sidebar?'),
        content: Text(
          '"${b.title}" will no longer be listed. Its folder and files are not deleted.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok ?? false) await _guard(() => _nb.removeBinder(_nb.binderNow(b).path));
  }

  Widget _endTarget(ThemeData theme) {
    return DragTarget<String>(
      key: const ValueKey('page-tree-end'),
      onWillAcceptWithDetails: (d) =>
          _nb.treeOfPage(d.data)[d.data] != null && !_nb.isReadOnlyPage(d.data),
      onMove: (_) {
        if (!_hoverEnd) {
          setState(() {
            _hoverEnd = true;
            _hoverRow = null;
            _hoverZone = null;
          });
        }
      },
      onLeave: (_) {
        if (_hoverEnd) setState(() => _hoverEnd = false);
      },
      onAcceptWithDetails: (d) {
        setState(() => _hoverEnd = false);
        _guard(() => _nb.move(d.data, parentId: null));
      },
      builder: (context, _, _) => Container(
        constraints: const BoxConstraints(minHeight: 48),
        alignment: Alignment.topCenter,
        child: _hoverEnd
            ? Container(
                height: 2,
                margin: EdgeInsets.symmetric(horizontal: NotedMetrics.of(context).space2),
                color: theme.colorScheme.primary,
              )
            : null,
      ),
    );
  }

  DropZone _zoneFor(String rowId, Offset global) {
    final box = _rowKeys[rowId]?.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached) return DropZone.into;
    final y = box.globalToLocal(global).dy / box.size.height;
    if (y < 0.25) return DropZone.before;
    if (y > 0.75) return DropZone.after;
    return DropZone.into;
  }

  Future<void> _drop(String dragged, PageMeta target, DropZone zone) async {
    switch (zone) {
      case DropZone.into:
        if (await _nb.move(dragged, parentId: target.id)) {
          setState(() => _collapsed.remove(target.id));
        }
      case DropZone.before:
        await _nb.moveRelative(dragged, target.id, after: false);
      case DropZone.after:
        await _nb.moveRelative(dragged, target.id, after: true);
    }
  }

  Widget _row(BuildContext context, _Entry e, _TreeLook look) {
    final p = e.page!;
    final theme = Theme.of(context);
    final collapsed = !e.expanded;
    final selected = _nb.currentId == p.id && _nb.coverPath == null;
    final title = p.title.isEmpty ? 'Untitled page' : p.title;
    final key = _rowKeys.putIfAbsent(p.id, () => GlobalKey());
    final hover = _hoverRow == p.id ? _hoverZone : null;
    final visual = sidebarVisualDepth(e.depth, look.width);
    // Pages of a binder whose file can't be read: greyed, to view only. A
    // pull-only page (OneDrive) is just as unchangeable but is not greyed: it
    // is there to be read, so it has no drag or edit menu and no more.
    final locked = e.away != null || _nb.isReadOnlyPage(p.id);
    final roles = look.rolesFor(e);
    final tree = _treeFor(p.id);
    String? path;
    if (visual < e.depth) {
      final names = <String>[];
      for (var up = tree.parentIdOf(p.id); up != null; up = tree.parentIdOf(up)) {
        final t = tree[up]?.title ?? '';
        names.insert(0, t.isEmpty ? 'Untitled page' : t);
      }
      path = [...names, title].join(' › ');
    }

    final content = SidebarPageRow(
      title: title,
      palette: look.palette,
      roles: roles,
      actualDepth: e.depth,
      visualDepth: visual,
      level: e.depth + 1 + (e.inBinder == null ? 0 : 1),
      path: path,
      selected: selected,
      focused: look.treeFocused && _focusId == e.id,
      highlight: hover == DropZone.into,
      disabled: locked && !_nb.isPullOnlyPage(p.id),
      unavailable: e.away,
      conflict: _nb.hasConflict(p.id),
      conflictKey: ValueKey('page-conflict-${p.id}'),
      hasChildren: e.hasChildren,
      collapsed: collapsed,
      containsCurrent: look.hostId == p.id,
      markKey: ValueKey('page-contains-current-${p.id}'),
      guides: e.guides(look.width),
      spine: e.inBinder == null ? null : roles.spine,
      onToggle: () => _toggle(e.id),
      menuBuilder: locked
          ? null
          : (visible) => SidebarEllipsisMenu<String>(
              tooltip: 'Page options',
              visible: visible,
              color: look.palette.muted,
              onSelected: (v) => pageCommands(_nb, p, this).invoke(v),
              itemBuilder: (_) => _menuItems(p),
            ),
      onTap: () {
        _focusRow(e.id);
        _openPage(p.id);
      },
      onDoubleTap: locked ? null : () => _guard(() => _rename(context, p)),
    );

    // Listed only: nothing can be dragged from it or dropped on it.
    if (e.away != null) {
      return KeyedSubtree(key: ValueKey('page-row-${p.id}'), child: KeyedSubtree(key: key, child: content));
    }

    final line = Container(
      height: 2,
      margin: EdgeInsets.only(left: sidebarLabelX(visual), right: NotedMetrics.of(context).space1),
      color: theme.colorScheme.primary,
    );

    final draggable = _draggable(p, title, locked, content);

    return DragTarget<String>(
      key: ValueKey('page-row-${p.id}'),
      // A page can't go onto itself or into its own subtree.
      // Pages in other locations are moved across (their subpages with them).
      onWillAcceptWithDetails: (d) =>
          d.data != p.id &&
          !locked &&
          !_nb.isReadOnlyPage(d.data) &&
          _nb.treeOfPage(d.data)[d.data] != null &&
          !(_nb.binderOfPage(d.data) == _nb.binderOfPage(p.id) &&
              _nb.treeOfPage(p.id).wouldCycle(d.data, p.id)),
      onMove: (d) {
        final zone = _zoneFor(p.id, d.offset);
        if (_hoverRow != p.id || _hoverZone != zone || _hoverEnd) {
          setState(() {
            _hoverRow = p.id;
            _hoverZone = zone;
            _hoverEnd = false;
          });
        }
      },
      onLeave: (_) {
        if (_hoverRow == p.id) {
          setState(() {
            _hoverRow = null;
            _hoverZone = null;
          });
        }
      },
      onAcceptWithDetails: (d) {
        final zone = _zoneFor(p.id, d.offset);
        setState(() {
          _hoverRow = null;
          _hoverZone = null;
        });
        _guard(() => _drop(d.data, p, zone));
      },
      builder: (context, _, _) => GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapDown: locked ? null : (d) => _contextMenu(context, p, d.globalPosition),
        child: Stack(
          key: key,
          children: [
            draggable,
            if (hover == DropZone.before) Positioned(top: 0, left: 0, right: 0, child: line),
            if (hover == DropZone.after) Positioned(bottom: 0, left: 0, right: 0, child: line),
          ],
        ),
      ),
    );
  }

  static const _fingerKinds = {
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };

  /// Opens a binder header's menu on a touch or pen long press, at the press
  /// point, and on a right click: the same menu as its options button. A slow
  /// mouse click is still a tap.
  Widget _binderMenuOn(BuildContext context, BinderSection b, Widget child) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onSecondaryTapDown: (d) => _binderContextMenu(context, b, d.globalPosition),
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        supportedDevices: _fingerKinds,
        onLongPressStart: (d) => _binderContextMenu(context, b, d.globalPosition),
        child: child,
      ),
    );
  }

  // The finger or pen press on each row (by page id): where it went down and
  // whether it moved or was cancelled. Kept per row and per pointer, so a
  // second finger elsewhere can't change it.
  final Map<String, _Press> _presses = {};

  /// Wraps a row so it can be dragged. A mouse drags at once (a sidebar list
  /// doesn't scroll on mouse drag, so nothing competes with it). A finger or
  /// pen uses one long-press recogniser: a quick swipe scrolls the list;
  /// holding and then moving drags the page; holding and letting go without
  /// moving opens the page menu at the press point.
  Widget _draggable(PageMeta p, String title, bool locked, Widget child) {
    if (locked) return child; // read-only pages can't be dragged
    final feedback = Material(
      elevation: 4,
      borderRadius: NotedMetrics.of(context).borderSm,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 220),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: NotedMetrics.of(context).space3, vertical: NotedMetrics.of(context).space2),
          child: Text(title, overflow: TextOverflow.ellipsis),
        ),
      ),
    );
    final ghost = Opacity(opacity: 0.4, child: child);
    final mouse = _MouseDraggable<String>(
      data: p.id,
      maxSimultaneousDrags: 1,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: feedback,
      childWhenDragging: ghost,
      child: child,
    );
    return Listener(
      onPointerDown: (e) {
        if (!_fingerKinds.contains(e.kind)) return;
        final old = _presses[p.id];
        if (old != null && !old.ended) return; // a second finger on this row
        _presses[p.id] = _Press(e.pointer, e.position);
      },
      onPointerMove: (e) {
        final press = _presses[p.id];
        if (press == null || press.pointer != e.pointer) return;
        if ((e.position - press.at).distance > kTouchSlop) press.moved = true;
      },
      onPointerUp: (e) {
        final press = _presses[p.id];
        if (press != null && press.pointer == e.pointer) press.ended = true;
      },
      onPointerCancel: (e) {
        final press = _presses[p.id];
        if (press != null && press.pointer == e.pointer) {
          press.ended = true;
          press.cancelled = true;
        }
      },
      child: _FingerDraggable<String>(
        data: p.id,
        maxSimultaneousDrags: 1,
        dragAnchorStrategy: pointerDragAnchorStrategy,
        feedback: feedback,
        childWhenDragging: ghost,
        onDragEnd: (d) {
          final press = _presses.remove(p.id);
          if (press == null || press.moved || press.cancelled || d.wasAccepted || !mounted) {
            return;
          }
          _contextMenu(context, p, press.at);
        },
        child: mouse,
      ),
    );
  }

  List<PopupMenuEntry<String>> _menuItems(PageMeta p) {
    final r = pageCommands(_nb, p, this);
    return [
      _item(r, AppCommands.newSubpage),
      _item(r, AppCommands.newSubpageFromTemplate),
      _item(r, AppCommands.saveAsTemplate),
      _item(r, AppCommands.rename),
      _item(r, AppCommands.moveToFolder),
      _item(r, AppCommands.pageSettings),
      if (r[AppCommands.pageAssignToSteward] != null) _item(r, AppCommands.pageAssignToSteward),
      const NotedMenuDivider(),
      _item(r, AppCommands.moveUp),
      _item(r, AppCommands.moveDown),
      _item(r, AppCommands.indent),
      _item(r, AppCommands.outdent),
      const NotedMenuDivider(),
      _item(r, AppCommands.delete, destructive: true),
    ];
  }

  // The page's actions, which its commands call.

  @override
  Future<void> newSubpage(PageMeta p) async {
    setState(() => _collapsed.remove(p.id));
    await _guard(() => _nb.createPage(parentId: p.id, focusTitle: true));
  }

  @override
  Future<void> newSubpageFromTemplate(PageMeta p) => _guard(() async {
    final t = await _pickTemplate(
      TemplateKind.page,
      'New subpage from template',
      binderPath: _nb.binderOfPage(p.id),
    );
    if (t == null) return;
    setState(() => _collapsed.remove(p.id));
    await _nb.createPageFromTemplate(t.template, parentId: p.id, focusTitle: true);
  });

  @override
  Future<void> saveAsTemplate(PageMeta p) => _guard(() => _saveAsTemplate(p));

  @override
  Future<void> rename(PageMeta p) => _guard(() => _rename(context, p));

  @override
  Future<void> indent(PageMeta p) => _guard(() async {
    final above = _aboveSibling(p.id);
    if (await _nb.indent(p.id) && above != null) {
      setState(() => _collapsed.remove(above));
    }
  });

  @override
  Future<bool> guardMove(Future<bool> Function() move) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      return await move();
    } on NotebookException catch (e) {
      _report(messenger, e);
      return false;
    }
  }

  @override
  Future<void> delete(PageMeta p) => _delete(context, p);

  Future<void> _contextMenu(BuildContext context, PageMeta p, Offset at) async {
    final v = await _menuAt(context, at, _menuItems(p));
    if (v != null && context.mounted) await pageCommands(_nb, p, this).invoke(v);
  }

  Future<String?> _menuAt(BuildContext context, Offset at, List<PopupMenuEntry<String>> items) {
    final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
    return showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(at & Size.zero, Offset.zero & overlay.size),
      items: items,
    );
  }

  Future<void> _binderContextMenu(BuildContext context, BinderSection b, Offset at) async {
    final v = await _menuAt(context, at, _binderItems(b));
    if (v != null && context.mounted) await binderCommands(_nb, b, this).invoke(v);
  }

  String? _aboveSibling(String id) {
    final siblings = _nb.treeOfPage(id).siblingsOf(id);
    final i = siblings.indexWhere((s) => s.id == id);
    return i > 0 ? siblings[i - 1].id : null;
  }

  Future<void> _rename(BuildContext context, PageMeta p) async {
    final title = await showDialog<String>(
      context: context,
      builder: (context) => _RenameDialog(initial: p.title),
    );
    if (title != null && title.trim().isNotEmpty) await _nb.rename(p.id, title.trim());
  }

  Future<void> _delete(BuildContext context, PageMeta p) async {
    final subpages = _nb.treeOfPage(p.id).descendantsOf(p.id).length;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete page?'),
        content: Text(
          subpages == 0
              ? '"${p.title}" will be deleted.'
              : '"${p.title}" and its $subpages subpage${subpages == 1 ? '' : 's'} will be deleted.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          OutlinedButton(
            style: notedDestructiveButtonStyle(context),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (!(ok ?? false)) return;
    final DeletedPages deleted;
    try {
      deleted = await _nb.delete(p.id);
    } on NotebookException catch (e) {
      // A refused or failed delete: say so (a partly failed one may offer Undo).
      // Declining the question about kept changes needs no message.
      if (e is! LeaveCancelled) _report(messenger, e);
      return;
    }
    if (messenger == null) return;
    final title = p.title.isEmpty ? 'Untitled page' : p.title;
    final keptNote = deleted.keptNote;
    messenger.clearSnackBars();
    if (deleted.pages.isEmpty) {
      // Everything was kept (a newer version landed): nothing to undo.
      messenger.showSnackBar(
        SnackBar(
          duration: const Duration(seconds: 10),
          content: Text(keptNote ?? 'Nothing was deleted.'),
        ),
      );
      _nb.discardDeleted(deleted);
      return;
    }
    // The deleted pages stay in memory only as long as the snackbar (or until
    // the next delete); once it goes away without Undo they are dropped.
    _showDeletedBar(messenger, deleted, title);
  }

  void _showDeletedBar(ScaffoldMessengerState messenger, DeletedPages deleted, String title, {bool again = false}) {
    final keptNote = deleted.keptNote;
    var undoPressed = false; // this bar's Undo ran: whatever it left is for the next bar
    messenger
        .showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 10),
            // A bar with an action stays until acted on unless told
            // otherwise (persist defaults to true then); this one must time
            // out, or the deleted pages stay in memory.
            persist: false,
            showCloseIcon: true,
            content: Text(
              again
                  ? "Some pages weren't restored"
                  : keptNote == null
                  ? 'Deleted "$title"'
                  : 'Deleted some of "$title". $keptNote',
            ),
            action: SnackBarAction(
              label: 'Undo',
              onPressed: () async {
                undoPressed = true;
                await _guardUndo(deleted);
                // A failed Undo holds the delete with its own bar; only a delete
                // that is still pending and not held gets this bar again.
                if (mounted && _nb.isPendingDelete(deleted) && !_nb.isHeldDelete(deleted)) {
                  _showDeletedBar(messenger, deleted, title, again: true);
                }
              },
            ),
          ),
        )
        .closed
        .then((reason) {
          // Only the delete Undo can still reach is dropped; a newer delete
          // has already dropped this one.
          // A held entry is never dropped by the expiry; only its own bar's X does.
          if (!undoPressed &&
              reason != SnackBarClosedReason.action &&
              _nb.isPendingDelete(deleted) &&
              !_nb.isHeldDelete(deleted)) {
            _nb.discardDeleted(deleted);
          }
        });
  }
}

/// The Rename page dialog. It owns its text controller, so the controller
/// lives as long as the dialog's exit transition (a controller disposed by
/// the caller as soon as the dialog closes is still used while it fades out).
class _RenameDialog extends StatefulWidget {
  const _RenameDialog({required this.initial});

  final String initial;

  @override
  State<_RenameDialog> createState() => _RenameDialogState();
}

class _RenameDialogState extends State<_RenameDialog> {
  late final TextEditingController _text = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Rename page'),
      content: TextField(
        controller: _text,
        autofocus: true,
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => Navigator.pop(context, _text.text),
          child: const Text('Rename'),
        ),
      ],
    );
  }
}

/// A finger or pen press on a row.
class _Press {
  _Press(this.pointer, this.at);

  final int pointer;
  final Offset at;
  bool moved = false;
  bool ended = false;
  bool cancelled = false;
}

/// A [Draggable] that only a mouse or trackpad starts, at once.
class _MouseDraggable<T extends Object> extends Draggable<T> {
  const _MouseDraggable({
    super.key,
    required super.child,
    required super.feedback,
    super.data,
    super.childWhenDragging,
    super.dragAnchorStrategy,
    super.maxSimultaneousDrags,
  });

  @override
  ImmediateMultiDragGestureRecognizer createRecognizer(GestureMultiDragStartCallback onStart) {
    return ImmediateMultiDragGestureRecognizer(
      supportedDevices: const {PointerDeviceKind.mouse, PointerDeviceKind.trackpad},
      allowedButtonsFilter: allowedButtonsFilter,
    )..onStart = onStart;
  }
}

/// A [Draggable] that a finger or pen starts after a long press, so a quick
/// swipe still scrolls.
class _FingerDraggable<T extends Object> extends Draggable<T> {
  const _FingerDraggable({
    super.key,
    required super.child,
    required super.feedback,
    super.data,
    super.childWhenDragging,
    super.dragAnchorStrategy,
    super.maxSimultaneousDrags,
    super.onDragUpdate,
    super.onDragEnd,
  });

  @override
  DelayedMultiDragGestureRecognizer createRecognizer(GestureMultiDragStartCallback onStart) {
    return DelayedMultiDragGestureRecognizer(
      supportedDevices: const {
        PointerDeviceKind.touch,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
      },
      allowedButtonsFilter: allowedButtonsFilter,
    )..onStart = onStart;
  }
}

/// One ancestor of a row, for its branch guide: the ancestor's true depth and
/// whether the child on the path to the row is the ancestor's last.
class _Step {
  const _Step(this.depth, this.childIsLast);

  final int depth;
  final bool childIsLast;
}

// Why the rows under an unavailable folder can't be opened.
const String _folderNotFound = 'Folder not found. It may be on another device.';

/// A row the keyboard can reach: a binder's header or a page.
class _Entry {
  const _Entry({
    this.away,
    required this.id,
    this.page,
    this.binder,
    required this.depth,
    this.parentId,
    this.inBinder,
    required this.hasChildren,
    required this.expanded,
    this.steps = const [],
  });

  /// For a page of a standalone folder that is away: why; the row is only listed.
  final String? away;

  /// The page id, or the binder's key.
  final String id;
  final PageMeta? page;
  final BinderSection? binder;

  /// The true depth in the tree: 0 for a top-level page and a binder.
  final int depth;

  /// The entry a Left key goes to (the parent page, or the binder's header).
  final String? parentId;

  /// The available binder the row belongs to (null for a standalone page).
  final BinderSection? inBinder;
  final bool hasChildren;
  final bool expanded;
  final List<_Step> steps;

  /// The branch guides through this row at a sidebar [width] wide. Each
  /// ancestor with children draws a guide under its disclosure that runs to
  /// the center of its last child; none is drawn where a child and its parent
  /// share the capped lane.
  List<SidebarGuide> guides(double width) {
    final out = <SidebarGuide>[];
    for (var j = 0; j < steps.length; j++) {
      final s = steps[j];
      final parent = sidebarVisualDepth(s.depth, width);
      final child = sidebarVisualDepth(s.depth + 1, width);
      if (child <= parent) continue;
      final own = j == steps.length - 1;
      if (!s.childIsLast) {
        out.add(SidebarGuide(sidebarDisclosureX(parent)));
      } else if (own) {
        out.add(SidebarGuide(sidebarDisclosureX(parent), toCenter: true));
      }
    }
    return out;
  }
}

/// What the rows of one build share.
class _TreeLook {
  const _TreeLook({
    required this.width,
    required this.palette,
    required this.treeFocused,
    required this.hostId,
    required this.accentRoles,
    required this.binderRoles,
  });

  final double width;
  final SidebarPalette palette;
  final bool treeFocused;

  /// The collapsed ancestor that holds the open page.
  final String? hostId;

  /// The roles of a standalone page (from the accent).
  final SidebarRoles accentRoles;

  /// The roles of each available binder, by path.
  final Map<String, SidebarRoles> binderRoles;

  SidebarRoles rolesFor(_Entry e) =>
      e.inBinder == null ? accentRoles : binderRoles[e.inBinder!.path] ?? accentRoles;
}
