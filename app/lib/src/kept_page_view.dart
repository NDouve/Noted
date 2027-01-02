// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show unawaited;
import 'dart:io';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData, LogicalKeyboardKey;
import 'package:noted_box_ai/noted_box_ai.dart' show AiModule;
import 'package:noted_box_attachments/noted_box_attachments.dart' show FileModule, ImageModule;
import 'package:noted_box_encrypted/noted_box_encrypted.dart' show EncryptedModule, encryptedBoxTypeId;
import 'package:noted_box_flow/noted_box_flow.dart' show FlowModule;
import 'package:noted_box_note/noted_box_note.dart' show copySelectedNoteText;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'notebook.dart';
import 'page_attachments.dart';
import 'settings_panel.dart' show boxTypeSingularName;

// The text a device keeps in recovery for a page, read while the page's folder
// is away (0317). A picture of the page, not the page: it has its own
// controller, takes no part in the notebook's state and writes nothing.

/// The line over the kept page: only what is true of the place it waits for. [other]:
/// the title of the other binder it is kept for, if known.
String keptPageNote(KeptWhy why, {String? other}) => switch (why) {
  KeptWhy.otherBinder => 'This is what this device kept for ${otherBinderName(other)}.',
  KeptWhy.away => 'This is what this device kept. It is saved when the folder is back.',
  KeptWhy.held => 'This is what this device kept. It is saved when the binder can be used again.',
  KeptWhy.pullOnly => 'This is what this device kept.',
};

/// Said when a file of the kept page is opened: a copy for the other app would
/// be written.
const String keptFileNotice = 'Files can be opened when the page is back.';

/// The same in the view of another binder's page, which the folder being back doesn't bring.
const String keptFileNoticeOther = "Files can't be opened in this view.";

/// Said of an image or file that isn't with the kept page while the folder is away.
const String keptMissingLabel = 'Available when the folder is back';

/// Said when a link to a page or box is clicked in the kept page.
const String keptLinkNotice = 'Close this view to open links to pages.';

/// Stands before the text of another kept version of a box in the copied text.
const String keptVersionHeading = 'Another kept version:';

/// Said when [page] holds other versions of its boxes, which the canvas doesn't
/// show; null when it holds none.
String? keptVersionsNote(NotedPage page) {
  var boxes = 0;
  var count = 0;
  var copied = false;
  for (final b in page.nodes.whereType<BoxRecord>()) {
    final others = _otherVersions(b).length;
    if (others > 0) boxes++;
    count += others;
    copied = copied || _otherTexts(b).isNotEmpty;
  }
  return switch ((boxes, count, copied)) {
    (0, _, _) => null,
    (_, 1, true) => 'Another version of a box is also kept. Copy text includes it.',
    (_, 1, false) => 'Another version of a box is also kept.',
    (1, _, true) => 'Other versions of a box are also kept. Copy text includes their text.',
    (1, _, false) => 'Other versions of a box are also kept.',
    (_, _, true) => 'Other versions of boxes are also kept. Copy text includes their text.',
    (_, _, false) => 'Other versions of boxes are also kept.',
  };
}

// The other versions recorded on [box], also inside one another (0320), each
// once. Merging the kept entries can record the version that is shown too: that
// one isn't another. [hidden]: only found where the box, or a version it is
// recorded in, is encrypted or can't be read, and not encrypted itself.
List<({BoxRecord box, bool hidden})> _otherVersions(BoxRecord box) {
  final out = <({BoxRecord box, bool hidden})>[];
  void walk(List<BoxConflict> records, bool sealed, int level) {
    if (level > recordedVersionLevels) return;
    for (final c in records) {
      BoxRecord? other;
      var inner = const <BoxConflict>[];
      try {
        final node = c.node;
        if (node == null || !node.isObject) continue;
        other = BoxRecord.tryRead(RawObject.parse(node.text), node);
        inner = c.inner;
      } on FormatException {
        // What did read still counts.
      }
      if (other case final v? when !sameBoxVersion(box, v)) {
        final hidden = sealed && !isEncryptedBox(v);
        final at = out.indexWhere((o) => sameBoxVersion(o.box, v));
        if (at < 0) {
          out.add((box: v, hidden: hidden));
        } else if (!hidden) {
          out[at] = (box: out[at].box, hidden: false);
        }
      }
      walk(inner, sealed || other == null || isEncryptedBox(other), level + 1);
    }
  }

  walk(box.conflicts, isEncryptedBox(box), 1);
  return out;
}

// The texts of [_otherVersions] that differ from the one shown: their saved
// snapshots, nothing is decoded. A version from before the box was encrypted is
// left out (invariant 3).
Set<String> _otherTexts(BoxRecord box) => {
  for (final (box: v, :hidden) in _otherVersions(box))
    if (!hidden && v.snapshotText.isNotEmpty && v.snapshotText != box.snapshotText) v.snapshotText,
};

/// Shows what is kept for the pages of [folder]: the page when there is one,
/// else a list to choose from. [of]: those kept there for that other binder alone.
Future<void> showKeptPages(BuildContext context, Notebook notebook, String folder, {String? of}) async {
  final navigator = Navigator.of(context);
  final pages = notebook.keptPagesIn(folder, of: of);
  if (pages.isEmpty) return;
  final id = pages.length == 1
      ? pages.single.id
      : await showDialog<String>(
          context: context,
          builder: (_) => _KeptPageList(notebook: notebook, folder: folder, of: of),
        );
  if (id == null || !navigator.mounted) return;
  await navigator.push<void>(
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (_) => KeptPageView(notebook: notebook, folder: folder, pageId: id, of: of),
    ),
  );
}

// Takes the route of [context] away, also from under a menu over it. False when it
// was on its way out already (the user closed it).
bool _leave(BuildContext context) {
  final route = ModalRoute.of(context);
  if (route == null || !route.isActive) return false;
  Navigator.of(context).removeRoute(route);
  return true;
}

// A title in at most two lines, with the whole of it as a tooltip where it is cut. It is
// the one tooltip of a node that is there: a list row, or the header.
class _KeptTitle extends StatelessWidget {
  const _KeptTitle(this.title, {this.textKey, this.style});

  final String title;
  final Key? textKey;
  final TextStyle? style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final painter = TextPainter(
        text: TextSpan(text: title, style: DefaultTextStyle.of(context).style.merge(style)),
        maxLines: 2,
        ellipsis: '\u2026',
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: box.maxWidth);
      final cut = painter.didExceedMaxLines;
      painter.dispose();
      final text = Text(title, key: textKey, style: style, maxLines: 2, overflow: TextOverflow.ellipsis);
      return cut ? NotedTooltip(message: title, ownNode: false, child: text) : text;
    },
  );
}

// The titles of the pages kept for a folder. Chooses a page's id.
class _KeptPageList extends StatefulWidget {
  const _KeptPageList({required this.notebook, required this.folder, this.of});

  final Notebook notebook;
  final String folder;
  final String? of;

  @override
  State<_KeptPageList> createState() => _KeptPageListState();
}

class _KeptPageListState extends State<_KeptPageList> {
  static _KeptPageListState? _shown;

  @override
  void initState() {
    super.initState();
    _shown = this;
  }

  @override
  void dispose() {
    if (identical(_shown, this)) _shown = null;
    super.dispose();
  }

  late final String _place = widget.notebook.keptPlaceKey(widget.folder);

  // Nothing is kept there any more, or the binder left the sidebar.
  List<KeptPage> get _pages {
    final folder = widget.notebook.keptFolderNow(_place, widget.folder);
    return folder == null ? const [] : widget.notebook.keptPagesIn(folder, of: widget.of);
  }

  bool _leaving = false;

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final (nb, of) = (widget.notebook, widget.of);
    return ListenableBuilder(
      listenable: widget.notebook,
      builder: (context, _) {
        final pages = _pages;
        if (pages.isEmpty && !_leaving) {
          _leaving = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (context.mounted) _leave(context);
          });
        }
        return AlertDialog(
          key: const ValueKey('kept-page-list'),
          title: Text(of == null ? 'Changes kept' : 'Changes kept for ${otherBinderName(nb.keptBinderTitle(nb.keptFolderNow(_place, widget.folder) ?? widget.folder, of))}'),
          contentPadding: EdgeInsets.symmetric(horizontal: m.space2, vertical: m.space3),
          content: SizedBox(
            width: 380,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final p in pages)
                  ListTile(
                    key: ValueKey('kept-page-${p.id}'),
                    title: _KeptTitle(p.title),
                    onTap: () => Navigator.of(context).pop(p.id),
                  ),
              ],
            ),
          ),
          actions: [TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel'))],
        );
      },
    );
  }
}

/// What is kept in recovery for page [pageId] of [folder], over the whole
/// window. It closes by itself when nothing is kept any more or the folder's
/// binder leaves the sidebar, and gives way to the page when the folder is back.
class KeptPageView extends StatefulWidget {
  const KeptPageView({super.key, required this.notebook, required this.folder, required this.pageId, this.of});

  final Notebook notebook;
  final String folder;
  final String pageId;

  /// The id of the other binder that the page is kept for, which had the folder before;
  /// null: the folder's own. The page with its id there is then not this one: the view
  /// doesn't give way to it, and no file is looked for in the folder.
  final String? of;

  static _KeptPageViewState? _shown;

  /// Whether a kept page is on screen, which then says why a link to a page
  /// doesn't open: the page would open under it.
  static bool refusesLinks() => say(keptLinkNotice);

  /// Shows [message] over the kept page. False when none is on screen.
  static bool say(String message) {
    final s = _shown;
    if (s == null || !s.mounted) return false;
    s._say(message);
    return true;
  }

  // The opens from outside that run now: until they end a kept page doesn't give
  // way to its own page, which would take the place of the one asked for.
  static int _outside = 0;

  /// Runs [open], which opens what the user asked for outside this window (a page
  /// file from another program). When it is open, the kept page or the list of
  /// titles over it closes, so that it is seen.
  static Future<void> openFromOutside(Future<void> Function() open) async {
    _outside++;
    try {
      await open();
      if (_KeptPageListState._shown case final s? when s.mounted) _leave(s.context);
      if (_shown case final s? when s.mounted) {
        s._done = true;
        _leave(s.context);
      }
    } finally {
      _outside--;
      // What changed meanwhile.
      _shown?._changed();
    }
  }

  @override
  State<KeptPageView> createState() => _KeptPageViewState();
}

class _KeptPageViewState extends State<KeptPageView> {
  Notebook get _nb => widget.notebook;

  late final String _place = _nb.keptPlaceKey(widget.folder);
  late String _folder = widget.folder;
  late final ModuleRegistry _modules = _readingModules(_nb.modules, _missingLabel);
  KeptPage? _page;
  String? _versionsNote;
  CanvasController? _controller;
  _KeptFiles? _files;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    KeptPageView._shown = this;
    _follow();
    _nb.addListener(_changed);
  }

  @override
  void dispose() {
    if (identical(KeptPageView._shown, this)) KeptPageView._shown = null;
    _nb.removeListener(_changed);
    _controller?.dispose();
    _files?.dispose();
    super.dispose();
  }

  // After the frame: the notebook tells of a change from inside its own jobs,
  // where no page may be opened.
  bool _queued = false;
  void _changed() {
    if (_queued || _done) return;
    _queued = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        _queued = false;
        if (mounted && !_done && KeptPageView._outside == 0) setState(_follow);
      })
      ..scheduleFrame();
  }

  // Looks at what is kept now: shows it, or closes the view.
  void _follow() {
    final folder = _nb.keptFolderNow(_place, _folder);
    if (folder == null) return _close();
    _folder = folder;
    final of = widget.of;
    if (of == null && _nb.keptPageIsBack(folder, widget.pageId)) return _close(open: true);
    final kept = _nb.keptPagesIn(folder, of: of).where((p) => p.id == widget.pageId).firstOrNull;
    if (kept == null) return _close();
    if (setEquals(kept.gens, _page?.gens)) return;
    final text = _nb.keptPageText(folder, widget.pageId, of: of);
    if (text == null) return _close();
    final (oldController, oldFiles) = (_controller, _files);
    _page = kept;
    _versionsNote = keptVersionsNote(text);
    _controller = CanvasController(text, _modules, readOnly: true, onChanged: (_) {})
      ..disallowedTypes = {
        for (final t in _nb.keptOffTypes(folder, text, of: of))
          if (_modules.isSwitchable(t)) t,
      };
    _files = _KeptFiles(
      folder: Directory(folder),
      pageId: widget.pageId,
      recovery: _nb.keptFilesFolder,
      away: () => of != null || _nb.keptFolderAway(folder),
      say: _say,
      openNotice: of == null ? keptFileNotice : keptFileNoticeOther,
    );
    if (oldController != null) {
      // The canvas lets go of them in this frame.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        oldController.dispose();
        oldFiles?.dispose();
      });
    }
  }

  // While the folder is there, what is missing may still arrive; another binder's never does.
  String? _missingLabel() => widget.of != null ? 'Not kept with these changes' : (_nb.keptFolderAway(_folder) ? keptMissingLabel : null);

  void _close({bool open = false}) {
    if (_done) return;
    _done = true;
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (!mounted) return;
        if (KeptPageView._outside > 0) {
          _done = false;
          return;
        }
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (_leave(context) && open) unawaited(_openPage(_nb, widget.pageId, messenger));
      })
      ..scheduleFrame();
  }

  static Future<void> _openPage(Notebook nb, String id, ScaffoldMessengerState? messenger) async {
    try {
      await nb.open(id);
    } on NotebookException catch (e) {
      messenger?.showSnackBar(SnackBar(content: Text(e.message)));
    }
  }

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  // The selected text of a note, else all the text of the page, with that of the
  // other versions of a box after the one shown.
  void _copy() {
    final c = _controller;
    if (c == null) return;
    if (copySelectedNoteText(c) case final copied?) {
      unawaited(copied.then((on) => _say(on ? 'Copied the selected text.' : "The selected text couldn't be copied.")));
      return;
    }
    final text = Notebook.pageTextOf(
      c.page,
      after: (box) => [for (final t in _otherTexts(box)) ...[keptVersionHeading, t]],
    );
    unawaited(Clipboard.setData(ClipboardData(text: text)));
    _say("Copied the page's text.");
  }

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    final controller = _controller;
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.of(context).maybePop()},
      child: Scaffold(
        key: const ValueKey('kept-page-view'),
        backgroundColor: scheme.surface,
        body: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(m.space6, m.space2, m.space2, m.space2),
                child: Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        container: true,
                        header: true,
                        child: _KeptTitle(_page?.title ?? '', textKey: const ValueKey('kept-page-title'), style: type.boxTitle),
                      ),
                    ),
                    SizedBox(width: m.space2),
                    IconButton(
                      key: const ValueKey('kept-page-copy'),
                      tooltip: 'Copy text',
                      icon: const Icon(Icons.content_copy_rounded),
                      iconSize: m.icon,
                      color: scheme.onSurface,
                      onPressed: _copy,
                    ),
                    IconButton(
                      key: const ValueKey('kept-page-close'),
                      tooltip: 'Close (Esc)',
                      icon: const Icon(Icons.close_rounded),
                      iconSize: m.icon,
                      color: scheme.onSurface,
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                  ],
                ),
              ),
              ColoredBox(
                color: NotedColors.of(context).conflictSoft,
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: m.space6, vertical: m.space2),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        keptPageNote(
                          _nb.keptWhy(_folder, of: widget.of),
                          other: widget.of == null ? null : _nb.keptBinderTitle(_folder, widget.of!),
                        ),
                        key: const ValueKey('kept-page-note'),
                        style: type.small.copyWith(color: scheme.onSurface),
                      ),
                      if (_versionsNote case final note?)
                        Text(
                          note,
                          key: const ValueKey('kept-page-versions'),
                          style: type.small.copyWith(color: scheme.onSurface),
                        ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: controller == null
                    ? const SizedBox.shrink()
                    : PageCanvas(
                        key: ObjectKey(controller),
                        controller: controller,
                        readOnly: true,
                        toolbar: null,
                        attachments: _files,
                        disallowedTypes: controller.disallowedTypes,
                        boxTypeName: boxTypeSingularName,
                        snapshotLabel: (type) => type == encryptedBoxTypeId ? 'Encrypted' : null,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// The switched-on modules without what acts beyond the page: no AI connections,
// no proposals. The encrypted module isn't there at all, so its
// boxes show their saved snapshot and nothing can unlock one (invariant 3). An
// image or file that is missing says [missing].
ModuleRegistry _readingModules(ModuleRegistry from, String? Function() missing) {
  final to = ModuleRegistry();
  final first = from.defaultModule.codec.typeId;
  for (final m in from.enabled) {
    final id = m.codec.typeId;
    if (m is EncryptedModule) continue;
    to.register(
      switch (m) {
        AiModule() => AiModule(),
        FlowModule() => FlowModule(),
        ImageModule() => ImageModule(missingLabel: missing),
        FileModule() => FileModule(missingLabel: missing),
        _ => m,
      },
      alwaysOn: !from.isSwitchable(id),
      isDefault: id == first,
    );
  }
  return to;
}

// The images and files kept with an entry, only read: nothing is copied, put
// back, set aside or downloaded. While the page's folder is away, only the
// recovery folder is looked in.
class _KeptFiles extends PageAttachments {
  _KeptFiles({
    required Directory folder,
    required super.pageId,
    required Directory? recovery,
    required bool Function() away,
    required void Function(String message) say,
    required this.openNotice,
  }) : super(
        pageFolder: folder,
        storage: () => AttachmentStorage.folder,
        recoveryDirectory: recovery,
        folderAway: away,
        // An image keeps its smaller copy in the cache folder; under a file there
        // can be none.
        cacheDirectory: Directory(Platform.resolvedExecutable),
        onNotice: say,
        watch: false,
        readOnly: true,
      );

  /// Said in place of opening a file.
  final String openNotice;

  @override
  Future<void> openCopy(CopySource source) async => notify(openNotice);
}
