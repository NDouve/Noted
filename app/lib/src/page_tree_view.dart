// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/gestures.dart' show PointerDeviceKind, kTouchSlop, ImmediateMultiDragGestureRecognizer, DelayedMultiDragGestureRecognizer, GestureMultiDragStartCallback;
import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'app_commands.dart';
import 'binder_colors.dart';
import 'binder_zip/binder_zip_flow.dart';
import 'icloud_folders.dart' show keepInICloudText;
import 'notebook.dart';
import 'settings_panel.dart';
import 'sidebar_row.dart';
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
  }

  @override
  void dispose() {
    if (_nb.uiDeletePage == _deleteForSteward) _nb.uiDeletePage = null;
    super.dispose();
  }

  /// A menu entry for command [id] of [registry]: its label, enabled as the
  /// command is. The menu's value is the command's id.
  PopupMenuEntry<String> _item(CommandRegistry registry, String id, {bool destructive = false}) =>
      NotedMenuItem.forCommand(registry[id]!, destructive: destructive);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final header = pagesHeaderCommands(_nb, this);
    final rows = <Widget>[];
    void addTree(PageTree tree, Color? stripe) {
      void add(PageMeta p, int depth) {
        rows.add(_row(context, p, depth, stripe));
        if (_collapsed.contains(p.id)) return;
        for (final c in tree.childrenOf(p.id)) {
          add(c, depth + 1);
        }
      }

      for (final r in tree.roots) {
        add(r, 0);
      }
    }

    addTree(_nb.tree, null);
    if (!_nb.defaultFolderAvailable) {
      rows.add(
        _unavailableFolder(
          context,
          const ValueKey('folder-header-default'),
          'Default pages folder',
          'Folder not found. It may be on another device.',
        ),
      );
    }
    for (final f in _nb.standaloneFolders) {
      if (!f.available) rows.add(_folderHeader(context, f));
    }
    final cantOpen = <UnreadablePage>[
      ..._nb.unreadable.where((u) => !_nb.hasLandedNotice(u.path)),
      ..._nb.recoveryDamaged,
      ..._nb.discoveryNotes,
    ];
    final held = _nb.heldAiWrites;
    final copies = <(BinderSection, BinderCopyRow)>[];
    for (final b in _nb.binders) {
      rows.add(_binderHeader(context, b));
      if (b.other != null) rows.add(_otherBinderRow(context, b));
      // A held folder's unsaved edits are kept in recovery: said under its reason.
      final kept = b.hold == null ? 0 : _nb.heldPagesFor(b.path);
      if (kept > 0) rows.add(_keptRow(context, b, kept));
      copies.addAll([for (final r in _nb.binderCopyRows(b)) (b, r)]);
      // A binder whose folder is away keeps its pages listed, greyed.
      if (!b.available && !b.readOnly && !b.missing) continue;
      cantOpen.addAll(b.unreadable.where((u) => !_nb.hasLandedNotice(u.path)));
      if (!_collapsed.contains(_binderKey(b))) {
        addTree(b.tree, b.available ? binderSidebarColor(context, b.color) : null);
      }
    }

    return Column(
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
          builder: (context, _, _) => SidebarGroupHeader(
            title: 'Pages',
            fill: _hoverHeader == '' ? theme.colorScheme.primaryContainer : null,
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: header[AppCommands.newBinder]!.label,
                  icon: Icon(header[AppCommands.newBinder]!.icon),
                  onPressed: () => header.invoke(AppCommands.newBinder),
                ),
                // Open binder… is also in the menu; the button makes it findable.
                if (_nb.pickFolder != null)
                  IconButton(
                    key: const ValueKey('open-binder'),
                    tooltip: header[AppCommands.openBinder]!.label,
                    icon: Icon(header[AppCommands.openBinder]!.icon),
                    onPressed: () => header.invoke(AppCommands.openBinder),
                  ),
                IconButton(
                  tooltip: header[AppCommands.newPage]!.label,
                  icon: Icon(header[AppCommands.newPage]!.icon),
                  onPressed: () => header.invoke(AppCommands.newPage),
                ),
                SidebarMenuButton<String>(
                  key: const ValueKey('pages-menu'),
                  tooltip: 'Pages options',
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
          ),
        ),
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverList(delegate: SliverChildListDelegate(rows)),
              if (cantOpen.isNotEmpty)
                SliverList(
                  delegate: SliverChildListDelegate([
                    SidebarGroupHeader(title: "Can't open", disabled: true),
                    for (final u in cantOpen) _cantOpenRow(context, u),
                  ]),
                ),
              if (copies.isNotEmpty || held.isNotEmpty)
                SliverList(
                  delegate: SliverChildListDelegate([
                    if (cantOpen.isEmpty) SidebarGroupHeader(title: "Can't open", disabled: true),
                    for (final (b, r) in copies) _copyRow(context, b, r),
                    for (final h in held) _heldAiRow(context, h),
                  ]),
                ),
              // The empty area below the list: dropping here moves a page to
              // the end of the top level of its own location.
              SliverFillRemaining(hasScrollBody: false, child: _endTarget(theme)),
            ],
          ),
        ),
      ],
    );
  }

  String _binderKey(BinderSection b) => 'binder:${b.path}';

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
    final t = await _nb.saveBinderAsTemplate(b.path, name: choice.name);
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

  // How many pages of a held binder folder have changes kept in recovery.
  Widget _keptRow(BuildContext context, BinderSection b, int pages) {
    final m = NotedMetrics.of(context);
    return Padding(
      key: ValueKey('binder-kept-${b.path}'),
      padding: EdgeInsets.only(left: 36, right: m.space3, top: b.other == null ? m.space2 : m.space1, bottom: m.space1),
      child: Text(
        'Changes to $pages ${pages == 1 ? 'page' : 'pages'} kept',
        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    );
  }

  // A row of the "Can't open" list. An iCloud version row (R5.8) says its own
  // words; an attachment's other version has one action, "Keep it in iCloud".
  Widget _cantOpenRow(BuildContext context, UnreadablePage u) {
    final issue = _nb.cloudVersionIssues.where((i) => i.path == u.path && i.text == u.reason).firstOrNull;
    final row = Tooltip(
      message: u.reason,
      child: SidebarRow(
        key: issue == null ? null : ValueKey('cloud-version-${u.path}'),
        title: issue == null ? u.path.split(RegExp(r'[\\/]')).last : issue.text,
        titleLines: issue == null ? null : 2,
        disabled: true,
        leading: Icon(
          Icons.block_rounded,
          size: NotedMetrics.of(context).icon,
          color: NotedColors.of(context).textDisabled,
        ),
      ),
    );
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

  Widget _binderHeader(BuildContext context, BinderSection b) {
    final color = binderSidebarColor(context, b.color);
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

    final collapsed = _collapsed.contains(_binderKey(b));
    final hover = _hoverHeader == b.path;
    final shown = _nb.coverPath == b.path;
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
          _collapsed.remove(_binderKey(b));
        });
        _guard(() => _nb.moveToLocation(d.data, binderPath: b.path));
      },
      builder: (context, _, _) => _binderMenuOn(
        context,
        b,
        _binderGroupHeader(context, b, color, collapsed, hover || shown),
      ),
    );
  }

  Widget _binderGroupHeader(
    BuildContext context,
    BinderSection b,
    Color color,
    bool collapsed,
    bool filled,
  ) {
    final theme = Theme.of(context);
    return SidebarGroupHeader(
        chipKey: ValueKey('binder-stripe-${b.path}'),
        title: b.title,
        chipColor: color,
        fill: filled ? theme.colorScheme.primaryContainer : null,
        onTap: () => _nb.showCover(b.path),
        chevron: SidebarChevron(
          collapsed: collapsed,
          onPressed: () => setState(
            () => collapsed ? _collapsed.remove(_binderKey(b)) : _collapsed.add(_binderKey(b)),
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // The steward inbox badge (curator stage 1); opens Binder settings.
            StewardInboxBadge(
              key: ValueKey('steward-badge-${b.path}'),
              count: _nb.stewardBadgeOf(b.path).count,
              warn: _nb.stewardBadgeOf(b.path).warn,
              onTap: () => binderSettings(b),
            ),
            SidebarMenuButton<String>(
              key: ValueKey('binder-menu-${b.path}'),
              tooltip: 'Binder options',
              onSelected: (v) => binderCommands(_nb, b, this).invoke(v),
              itemBuilder: (_) => _binderItems(b),
            ),
          ],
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
  Future<void> binderSettings(BinderSection b) => showBinderSettings(context, _nb, b.path);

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
    setState(() => _collapsed.remove(_binderKey(b)));
    await _guard(() => _nb.createPage(binderPath: b.path, focusTitle: true));
  }

  @override
  Future<void> binderNewPageFromTemplate(BinderSection b) => _guard(() async {
    final t = await _pickTemplate(TemplateKind.page, 'New page from template', binderPath: b.path);
    if (t == null) return;
    setState(() => _collapsed.remove(_binderKey(b)));
    await _nb.createPageFromTemplate(t.template, binderPath: b.path, focusTitle: true);
  });

  @override
  Future<void> binderSaveAsTemplate(BinderSection b) => _guard(() => _saveBinderAsTemplate(b));

  @override
  Future<void> binderSaveZip(BinderSection b) => runSaveBinderZip(context, _nb, b);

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
    if (ok ?? false) await _guard(() => _nb.removeBinder(b.path));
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

  Widget _row(BuildContext context, PageMeta p, int depth, Color? stripe) {
    final theme = Theme.of(context);
    final divider = _nb.treeOfPage(p.id).isDivider(p.id);
    final collapsed = _collapsed.contains(p.id);
    final selected = _nb.currentId == p.id && _nb.coverPath == null;
    final title = p.title.isEmpty ? 'Untitled page' : p.title;
    final key = _rowKeys.putIfAbsent(p.id, () => GlobalKey());
    final hover = _hoverRow == p.id ? _hoverZone : null;
    final indent = NotedMetrics.of(context).space2 + depth * sidebarIndent;
    // Pages of a binder whose file can't be read: greyed, to view only. A
    // pull-only page (OneDrive) is just as unchangeable but is not greyed: it
    // is there to be read, so it has no drag or edit menu and no more.
    final locked = _nb.isReadOnlyPage(p.id);

    final content = SidebarRow(
      title: title,
      depth: depth,
      selected: selected,
      highlight: hover == DropZone.into,
      disabled: locked && !_nb.isPullOnlyPage(p.id),
      conflict: _nb.hasConflict(p.id),
      conflictKey: ValueKey('page-conflict-${p.id}'),
      chevron: divider
          ? SidebarChevron(
              collapsed: collapsed,
              onPressed: () => setState(
                () => collapsed ? _collapsed.remove(p.id) : _collapsed.add(p.id),
              ),
            )
          : null,
      trailing: locked
          ? null
          : SidebarMenuButton<String>(
              tooltip: 'Page options',
              onSelected: (v) => pageCommands(_nb, p, this).invoke(v),
              itemBuilder: (_) => _menuItems(p),
            ),
      onTap: () {
        _guard(() async {
          await _nb.open(p.id);
          widget.onPageChosen?.call();
        });
      },
      onDoubleTap: locked ? null : () => _guard(() => _rename(context, p)),
    );

    final line = Container(
      height: 2,
      margin: EdgeInsets.only(left: indent, right: NotedMetrics.of(context).space1),
      color: theme.colorScheme.primary,
    );

    final draggable = _draggable(
      p,
      title,
      locked,
      stripe == null
          ? content
          : DecoratedBox(
              key: ValueKey('page-stripe-${p.id}'),
              decoration: BoxDecoration(
                border: Border(left: BorderSide(color: stripe, width: 2)),
              ),
              child: content,
            ),
    );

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
