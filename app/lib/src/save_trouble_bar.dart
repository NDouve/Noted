// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart'
    show NotedColors, NotedMetrics, NotedTypography;

import 'kept_page.dart' show removeKeptText;
import 'notebook.dart';
import 'save_trouble.dart';

/// The bar above the open page when its saves are in trouble (R-1 v5):
///
/// - the page couldn't be saved but its edits are kept in recovery (a bar that
///   says so, with Retry, Save a copy elsewhere… and Discard changes);
/// - the save and recovery both failed (a warning that doesn't fade or close,
///   with the checked cause; clicking it shows the advice);
/// - a read-only preview of kept changes that haven't landed yet.
class SaveTroubleBar extends StatefulWidget {
  const SaveTroubleBar({super.key, required this.notebook});

  final Notebook notebook;

  @override
  State<SaveTroubleBar> createState() => _SaveTroubleBarState();
}

class _SaveTroubleBarState extends State<SaveTroubleBar> {
  bool _expanded = false;
  // The page that Retry is trying to save.
  String? _trying;
  final ScrollController _scroll = ScrollController(), _actionScroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    _actionScroll.dispose();
    super.dispose();
  }

  Notebook get _nb => widget.notebook;

  Future<void> _run(Future<String?> Function() action) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    try {
      final done = await action();
      if (done != null && done.isNotEmpty) {
        messenger?.hideCurrentSnackBar();
        messenger?.showSnackBar(
          SnackBar(content: Text(done), showCloseIcon: true),
        );
      }
    } on NotebookException catch (e) {
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          content: Text(e.message),
          persist: e.needsAction,
          showCloseIcon: e.needsAction,
          duration: const Duration(seconds: 10),
        ),
      );
    }
  }

  // Asks first; nothing is discarded unless the same page is still open.
  Future<String?> _discardChanges() async {
    final page = _nb.current;
    final yes = await _nb.questioner?.call(UserQuestion.discardChanges, _nb.trouble.title) ?? false;
    if (yes && identical(_nb.current, page)) await _nb.discardChanges();
    return null;
  }

  // Retry says that it is trying, for as long as the drive takes, and what came
  // of it when the page is still not saved.
  Future<void> _retry(String? pageId) async {
    setState(() => _trying = pageId);
    try {
      await _run(() async {
        await _nb.retrySave();
        final t = _nb.trouble;
        return t.isTrouble && t.pageId == pageId ? 'Still not saved. Noted keeps trying.' : null;
      });
    } finally {
      if (mounted && _trying == pageId) setState(() => _trying = null);
    }
  }

  Widget _button(String key, String label, VoidCallback? onPressed) =>
      TextButton(key: ValueKey(key), onPressed: onPressed, child: Text(label));

  @override
  Widget build(BuildContext context) {
    final t = _nb.trouble;
    if (!t.isTrouble) return const SizedBox.shrink();
    final m = NotedMetrics.of(context);
    final colors = NotedColors.of(context);
    final scheme = Theme.of(context).colorScheme;
    final room = (MediaQuery.sizeOf(context).height - MediaQuery.viewInsetsOf(context).bottom) * 2 / 5;
    // State 4 is the danger role (the error container); state 2 and the preview
    // are the warm bar.
    final loud = t.kind == TroubleKind.recoveryFailing;
    final fg = loud ? scheme.onErrorContainer : scheme.onSurface;
    final small = NotedTypography.of(context).small.copyWith(color: fg);
    final bold = small.copyWith(fontWeight: FontWeight.w600);
    // One stop after the reason, whatever the reason itself ends with.
    final why = t.reason.replaceAll(RegExp(r'[.\s]+$'), '');
    final text = switch (t.kind) {
      TroubleKind.failing => "Couldn't save this page: $why."
            '${switch (t.kept) {
              true => ' Your changes are kept on this device, and Noted keeps trying to save them.',
              false => ' $latestOnlyHere',
              null => '',
            }}',
      TroubleKind.recoveryFailing =>
        "Noted can't save anything on this computer. Your changes to \"${t.title}\" exist only on screen.",
      TroubleKind.preview when t.apart =>
        "Changes kept in local recovery haven't been saved yet: $why.",
      TroubleKind.preview =>
        "Changes kept in local recovery haven't been saved to this page yet: $why.",
      TroubleKind.saved => '',
    };
    final trying = t.pageId != null && _trying == t.pageId;
    final actions = <Widget>[
      _button(
        'save-trouble-retry',
        trying ? 'Trying…' : 'Retry',
        trying ? null : () => unawaited(_retry(t.pageId)),
      ),
      if (t.canSaveCopy)
        _button(
          'save-trouble-copy',
          'Save a copy elsewhere…',
          () => unawaited(_run(_nb.saveCopyElsewhere)),
        ),
      if (t.kind != TroubleKind.failing)
        _button(
          'save-trouble-text',
          'Copy page text',
          () => unawaited(
            _run(() async {
              await _nb.copyPageText();
              return 'Copied the text of the page.';
            }),
          ),
        ),
      if (t.kind == TroubleKind.failing)
        _button(
          'save-trouble-discard',
          'Discard changes',
          () => unawaited(_run(_discardChanges)),
        ),
      if (t.kind == TroubleKind.preview && t.canDiscardKept)
        _button(
          'save-trouble-discard-kept',
          'Discard kept changes',
          () => unawaited(
            _run(() async {
              await _nb.discardKept();
              return null;
            }),
          ),
        ),
    ];
    return Semantics(
      container: true,
      liveRegion: true,
      child: DecoratedBox(
        key: const ValueKey('save-trouble-bar'),
        decoration: BoxDecoration(
          color: loud ? scheme.errorContainer : colors.conflictSoft,
        ),
        // At most two fifths of the window: large text on a phone leaves room for the page.
        // The buttons stay in sight below the text, which scrolls.
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: room),
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: m.space2),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(
                  child: _scrolled(_scroll, m, [
                    InkWell(
                      key: const ValueKey('save-trouble-expand'),
                      onTap: loud
                          ? () => setState(() => _expanded = !_expanded)
                          : null,
                      child: Row(
                        children: [
                          Icon(
                            loud ? Icons.error_outline_rounded : Icons.save_outlined,
                            size: m.icon,
                            color: loud ? scheme.onErrorContainer : scheme.onSurface,
                          ),
                          SizedBox(width: m.space2),
                          Flexible(child: Text(text, style: loud ? bold : small)),
                          if (loud) ...[
                            SizedBox(width: m.space2),
                            Icon(
                              _expanded
                                  ? Icons.expand_less_rounded
                                  : Icons.expand_more_rounded,
                              size: m.icon,
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (loud && t.reason.isNotEmpty)
                      Padding(
                        padding: EdgeInsets.only(
                          top: m.space1,
                          left: m.icon + m.space2,
                        ),
                        child: Text(
                          t.reason,
                          key: const ValueKey('save-trouble-cause'),
                          style: small,
                        ),
                      ),
                    if (loud && _expanded && t.advice.isNotEmpty)
                      Padding(
                        padding: EdgeInsets.only(
                          top: m.space1,
                          left: m.icon + m.space2,
                        ),
                        child: Text(
                          t.advice,
                          key: const ValueKey('save-trouble-advice'),
                          style: small,
                        ),
                      ),
                  ]),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: room * 2 / 3),
                  child: _scrolled(_actionScroll, m, [Wrap(spacing: m.space2, children: actions)]),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // [children] below each other, with a bar beside them when they don't fit.
  Widget _scrolled(ScrollController controller, NotedMetrics m, List<Widget> children) => Scrollbar(
    controller: controller,
    thumbVisibility: true,
    child: SingleChildScrollView(
      controller: controller,
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: m.space6),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
      ),
    ),
  );
}

/// Asks [q] in a dialog on the window of [navigator]. Cancel is the default
/// button and the filled one (0134); true means the user chose the other.
Future<bool> showTroubleQuestion(
  GlobalKey<NavigatorState> navigator,
  UserQuestion q,
  String title,
) async {
  final context = navigator.currentContext;
  if (context == null || !context.mounted) return false;
  final (heading, body, yes) = switch (q) {
    UserQuestion.leaveAndLose => (
      'Your changes will be lost',
      'Noted could not save "$title" or keep your changes in recovery. If you leave now they are lost. '
          'You can cancel and use Save a copy elsewhere or Copy page text first.',
      'Leave and lose the changes',
    ),
    UserQuestion.leaveAndLoseSettings => (
      'Your changes will be lost',
      'Noted could not save "$title" or keep your changes in recovery. If you leave now they are lost.',
      'Leave and lose the changes',
    ),
    UserQuestion.deleteKept => (
      'Delete this page?',
      'This page has changes that couldn\'t be saved. Delete them too?',
      'Delete them too',
    ),
    UserQuestion.deleteKeptAndHeldAiWrite => (
      'Delete this page?',
      'This page has changes that couldn\'t be saved and an AI write held back. Delete them too?',
      'Delete them too',
    ),
    UserQuestion.discardChanges => (
      'Discard changes?',
      'The changes to "$title" that couldn\'t be saved will be lost. Discarding them can\'t be undone.',
      'Discard changes',
    ),
    UserQuestion.discardKept => (
      'Discard kept changes?',
      'The changes kept for "$title" can\'t be saved to the page. Discarding them can\'t be undone.',
      'Discard kept changes',
    ),
    UserQuestion.discardUnsure => (
      'Discard changes?',
      'Noted couldn\'t check whether the last save of "$title" went through, so some of these changes may already be in '
          'the page\'s file. Discarding deletes the changes kept on this device, which can\'t be undone, and shows the '
          'page as its file is now. Changes that are already in the file stay there.',
      'Discard changes',
    ),
    UserQuestion.discardWaiting => (
      'Discard kept changes?',
      'The changes are for the page $title and wait to be saved there. Only these changes are deleted, which '
          'can\'t be undone. The copy of the page that Noted lists stays as it is.',
      'Discard kept changes',
    ),
    UserQuestion.discardCoverChanges => (
      'Discard changes that were not saved?',
      'The cover of $title has changes that were not written to the binder file. Discarding them can\'t be undone.',
      'Discard the changes',
    ),
    UserQuestion.leaveCoverUnsaved => (
      'Leave without saving the cover?',
      'The cover of $title couldn\'t be saved. Leaving loses these changes.',
      'Leave and lose the changes',
    ),
    UserQuestion.leaveListUnsaved => (
      'Leave without saving the sidebar?',
      "Noted can't save its list of binders and page folders. $title",
      'Leave',
    ),
    UserQuestion.leaveCoverUnsure => (
      'Leave without checking the cover?',
      'The cover of $title may have been saved, but the binder file changed meanwhile. Cancel to check the cover first.',
      'Leave',
    ),
    UserQuestion.deleteBinderCopy => (
      'Delete this copy?',
      '"$title" is a copy of the binder file. Deleting it can\'t be undone.',
      'Delete the copy',
    ),
    UserQuestion.deleteOnlyBinderCopy => (
      'Delete the only readable copy?',
      '"$title" is the only readable copy of the binder file, which is missing or damaged. Deleting it can\'t be undone.',
      'Delete the only readable copy',
    ),
    UserQuestion.removeWithKeptChanges => ('Remove this binder?', removeKeptText(int.parse(title)), 'Remove binder'),
    UserQuestion.removeWithOthersKept => ('Remove this binder?', title, 'Remove binder'),
    UserQuestion.removeWithHeldTitles => (
      'Remove and lose what you typed?',
      'What you typed as a page title is not in its page yet, because the page can\'t be saved now: $title. '
          'Removing this from the sidebar loses it. Cancel keeps it until the page can be saved.',
      'Remove and lose it',
    ),
    UserQuestion.leaveTitles => (
      'Page titles aren\'t saved',
      'What you typed as a page title is not in its page, because the page\'s folder is away, and Noted couldn\'t save it on this device: $title. '
          'Cancel, then bring the folder back or free up space on this device.',
      'Leave and lose it',
    ),
    UserQuestion.deleteHeldAiWrite => (
      'Delete this page?',
      'The AI write held back for "$title" will be deleted with it.',
      'Delete page',
    ),
    UserQuestion.discardHeldAiWrite => (
      'Delete this AI write?',
      'The AI write held back for "$title" will be deleted. This can\'t be undone.',
      'Delete the AI write',
    ),
    UserQuestion.openWithKeptEdits => (
      'Open this binder?',
      '$title When the binder opens, they are put back into it. '
          'Noted can\'t tell whether they were made in this binder.',
      'Open binder',
    ),
    UserQuestion.openWhereChangesWait => (
      'Open the binder from this folder?',
      '$title They are saved into this folder when you open it. '
          'If it is only a copy, choose Cancel and bring the binder\'s own folder back.',
      'Open binder',
    ),
    UserQuestion.discardFolderEdits => (
      'Discard the kept edits?',
      '$title will be deleted, and the binder is added without them. This can\'t be undone.',
      'Discard kept edits',
    ),
    UserQuestion.deleteUnfinishedSave => (
      'Delete this unfinished save?',
      'Noted stopped while it was saving $title. The save may hold changes that are nowhere else. '
          'Deleting it can\'t be undone.',
      'Delete the unfinished save',
    ),
  };
  final answer = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      key: ValueKey('trouble-question-${q.name}'),
      scrollable: true, // large text on a phone
      title: Text(heading),
      content: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 440), child: Text(body)),
      actions: [
        TextButton(
          key: const ValueKey('trouble-question-yes'),
          onPressed: () => Navigator.pop(context, true),
          child: Text(yes),
        ),
        FilledButton(
          key: const ValueKey('trouble-question-cancel'),
          autofocus: true,
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
      ],
    ),
  );
  return answer ?? false;
}

/// The notice shown for about 30 seconds after leaving a page whose edits went
/// to recovery. With [largeText] Show goes below the text. Text that takes more than
/// two fifths of the window scrolls.
SnackBar keptNoticeBar(KeptNotice n, VoidCallback show, {VoidCallback? onVisible, bool largeText = false}) => SnackBar(
  onVisible: onVisible,
  key: const ValueKey('kept-notice'),
  duration: const Duration(seconds: 30),
  showCloseIcon: true,
  actionOverflowThreshold: largeText ? 0 : null,
  content: Builder(
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 2 / 5),
      child: SingleChildScrollView(
        child: Text(
          "Couldn't save \"${n.title}\" (${n.reason}). "
          '${n.promise ?? 'Your changes are kept in local recovery and will be saved when it works again.'}',
        ),
      ),
    ),
  ),
  action: SnackBarAction(label: 'Show', onPressed: show),
);
