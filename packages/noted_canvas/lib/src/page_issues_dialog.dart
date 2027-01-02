// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_core/noted_core.dart';

import 'canvas_controller.dart';
import 'noted_colors.dart';
import 'noted_theme.dart';
import 'noted_tooltip.dart';
import 'page_ai_merge.dart';
import 'typed_text_notice.dart';

/// Formats [ms] (since the epoch) as local `YYYY-MM-DD HH:MM`.
String formatConflictTime(int ms) {
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
}

/// Which pages the user silenced the issue sequence on, for one app run. The
/// issues themselves stay in the page file; this only says the sequence isn't
/// shown again when the page is opened again during this run.
class IssueSilence {
  final Set<String> _pages = {};

  bool isSilenced(String pageId) => _pages.contains(pageId);

  void silence(String pageId) => _pages.add(pageId);

  void clear(String pageId) => _pages.remove(pageId);
}

/// How the issue dialog ended.
enum IssueDialogEnd {
  /// Nothing is left to settle, or the box's own choice closed it.
  finished,

  /// "Place it": the landed box should be shown selected for moving.
  placed,

  /// Closed with Silence or Esc.
  silenced,
}

/// What [ConflictUnlock.unlock] found about the version about to be kept.
enum ConflictUnlockResult {
  /// A key that opens it is held, and its content is whole.
  unlocked,

  /// Cancelled or failed.
  refused,

  /// Its key opens, but its content is damaged: keeping it could drop the only
  /// readable version.
  damaged,
}

/// The host's unlock for an encrypted box, asked before one of its versions is
/// kept (0020). Host-only: not part of the Box API.
final class ConflictUnlock {
  const ConflictUnlock({required this.blocker, required this.unlock});

  /// Why [kept] (the version about to be kept; null when it isn't a Noted box)
  /// can't be unlocked here, in a few words, or null when it can be tried.
  final String? Function(BoxRecord? kept) blocker;

  /// Asks for the kept side's passphrase: [keepTheirs] is the other version,
  /// else this device's. Only [ConflictUnlockResult.unlocked] settles a conflict
  /// that drops a version.
  final Future<ConflictUnlockResult> Function(BoxRecord mine, BoxRecord? theirs, {required bool keepTheirs}) unlock;
}

/// Shows the page's issues one after another (Next / Previous, "n of m"), or,
/// with [onlyBox], just that box's (run 2026-11-01-04). Each issue has its
/// explanation and its choices; each choice is one undo step.
///
/// [onPlace] is told which landed box the user chose to place, after the
/// dialog closed.
Future<IssueDialogEnd> showPageIssues(
  BuildContext context,
  CanvasController controller, {
  Set<String> disallowedTypes = const {},
  PageAiMerge? aiMerge,
  String? onlyBox,
  void Function(String boxId)? onPlace,
  ValueListenable<bool>? closeSignal,
  ConflictUnlock? unlockToKeep,
}) async {
  final end = await showDialog<IssueDialogEnd>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PageIssuesDialog(
      controller: controller,
      disallowedTypes: disallowedTypes,
      aiMerge: aiMerge,
      onlyBox: onlyBox,
      onPlace: onPlace,
      closeSignal: closeSignal,
      unlockToKeep: unlockToKeep,
    ),
  );
  return end ?? IssueDialogEnd.silenced;
}

enum _AiPhase { idle, waiting, proposal, failed }

/// The issue dialog's content. Public so tests can place it directly.
class PageIssuesDialog extends StatefulWidget {
  const PageIssuesDialog({
    super.key,
    required this.controller,
    this.disallowedTypes = const {},
    this.aiMerge,
    this.onlyBox,
    this.onPlace,
    this.closeSignal,
    this.unlockToKeep,
  });

  /// Asks for the passphrase before an encrypted box's "Keep this version" or
  /// "Keep the other version" settles. Null refuses both for an encrypted box
  /// (they are disabled); Place both stays.
  final ConflictUnlock? unlockToKeep;

  /// When it turns true the dialog closes (the canvas was disposed).
  final ValueListenable<bool>? closeSignal;

  final CanvasController controller;

  /// Types the page disallows: their boxes are settled from snapshots, as for
  /// a module the device can't run (0035).
  final Set<String> disallowedTypes;

  /// The page AI's help, or null for none.
  final PageAiMerge? aiMerge;

  /// Show only this box's issues.
  final String? onlyBox;

  final void Function(String boxId)? onPlace;

  @override
  State<PageIssuesDialog> createState() => _PageIssuesDialogState();
}

const _changedText = 'This box changed on another device. Choose a version instead.';

class _PageIssuesDialogState extends State<PageIssuesDialog> {
  int _index = 0;

  _AiPhase _ai = _AiPhase.idle;
  // The issue (box, kind and the recorded version) the AI state belongs to.
  PageIssue? _aiFor;
  AiMergeProposal? _proposal;
  String? _aiError;

  CanvasController get _c => widget.controller;
  bool get _single => widget.onlyBox != null;

  List<PageIssue> _issues() => [
    for (final i in _c.issues(disallowedTypes: widget.disallowedTypes))
      if (widget.onlyBox == null || i.boxId == widget.onlyBox) i,
  ];


  @override
  void initState() {
    super.initState();
    _c.addListener(_changed);
    widget.closeSignal?.addListener(_closeSignal);
    if (_c.readOnly) _closeFromOutside();
  }

  @override
  void dispose() {
    widget.closeSignal?.removeListener(_closeSignal);
    _c.removeListener(_changed);
    _cancelAi();
    super.dispose();
  }

  /// Closes the dialog from outside (the canvas went away or turned
  /// read-only); a pending AI request is withdrawn.
  void _closeFromOutside() {
    if (_closing) return;
    _closing = true;
    // Not in the middle of a build, an unmount or a focus change, and only
    // while this dialog is still the route on top (a resolution may already
    // have closed it).
    scheduleMicrotask(() {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route == null || !route.isCurrent) return;
      Navigator.of(context).pop(IssueDialogEnd.finished);
    });
  }

  bool _closing = false;

  void _closeSignal() {
    if (widget.closeSignal?.value ?? false) _closeFromOutside();
  }

  void _changed() {
    if (!mounted || _closing) return;
    if (_c.readOnly) {
      _closeFromOutside();
      return;
    }
    final issues = _issues();
    if (issues.isEmpty) {
      // Notifications can arrive mid focus change (the navigator is locked
      // then): close the same safe way as from outside.
      _cancelAi();
      _closeFromOutside();
      return;
    }
    setState(() => _index = _index.clamp(0, issues.length - 1));
  }

  void _cancelAi() {
    final key = _aiFor;
    if (_ai == _AiPhase.waiting && key != null) {
      widget.aiMerge?.cancel(_c.page.id, key.boxId);
    }
    _ai = _AiPhase.idle;
    _aiFor = null;
    _proposal = null;
    _aiError = null;
  }

  void _go(int to, List<PageIssue> issues) {
    if (to < 0 || to >= issues.length || to == _index) return;
    setState(() {
      _cancelAi();
      _note = null;
      _damaged = null;
      _index = to;
    });
  }

  /// Runs a resolution chosen on [issue] while its box was [identity]:
  /// whatever the AI was doing is cancelled first. If the box or its shown
  /// issue changed since (another copy merged, a replacement under the same
  /// revision), nothing happens and the dialog says so (storage R-2).
  void _resolve(PageIssue issue, BoxIdentity identity, void Function() action) {
    setState(() {
      _cancelAi();
      _note = null;
      _damaged = null;
    });
    if (!_stillShown(issue, identity)) {
      setState(() => _note = _changedNote);
      return;
    }
    action();
    // The controller notified: the dialog moved on or closed in _changed.
  }

  static const _changedNote = 'The box changed. Choose again.';

  static const _settleBlocked =
      'A recorded version here can’t be read on this device, so it can’t be settled here. '
      'Open it on a device with a newer Noted.';

  /// Whether [issue] is still one the dialog shows and its box is still
  /// [identity] (type, data version, revision, data and snapshot; a move or
  /// resize doesn't count).
  bool _stillShown(PageIssue issue, BoxIdentity identity) {
    final now = _c.page.node(issue.boxId);
    return now is BoxRecord && identity.matches(now) && _issues().contains(issue);
  }

  bool _unlocking = false;

  /// Shown under the buttons after an unlock whose box changed meanwhile.
  String? _note;

  /// The choice refused because the version to keep is damaged, shown while the
  /// box and the issue are the ones it was found on.
  ({PageIssue issue, BoxIdentity identity, bool keepTheirs})? _damaged;

  String? _damagedNote(BoxRecord box, PageIssue issue) {
    final d = _damaged;
    if (d == null || d.issue != issue || !d.identity.matches(box)) return null;
    return '${d.keepTheirs ? 'The other version' : 'This version'} is damaged. Both versions are kept. '
        '${issue.otherPlaceable ? 'Place both to settle this.' : 'If you need neither, delete the box from the page.'}';
  }

  void _keepOne({
    required bool gated,
    required bool keepTheirs,
    required PageIssue issue,
    required BoxRecord box,
    required CanvasNode? other,
    required void Function() action,
  }) {
    if (gated) {
      unawaited(_keepEncrypted(issue, box, other, keepTheirs, action));
    } else {
      _resolve(issue, BoxIdentity.of(box), action);
    }
  }

  /// Why keeping the [keepTheirs] side of an encrypted conflict can't be
  /// tried, or null when it can (or needs no unlock: [gated] false).
  String? _blockedReason(bool gated, bool keepTheirs, BoxRecord box, CanvasNode? other) {
    if (!gated) return null;
    final gate = widget.unlockToKeep;
    if (gate == null) return 'Keeping a version of an encrypted box needs the encrypted box module.';
    final kept = keepTheirs ? (other is BoxRecord ? other : null) : box;
    // A type this page doesn't allow behaves like a switched-off module: its
    // record is never read (invariant 2, 0111, 0166).
    if (kept != null && _disallows(kept)) return _typeOffReason;
    return gate.blocker(kept);
  }

  static const _typeOffReason = 'This box type is switched off on this page.';

  bool _disallows(BoxRecord b) => widget.disallowedTypes.contains(b.typeId) || _c.disallowedTypes.contains(b.typeId);

  /// Settles an encrypted box by keeping one version, only after the kept
  /// side unlocks. A cancelled or failed unlock, a damaged version kept over
  /// another, or a box that changed meanwhile, changes nothing.
  Future<void> _keepEncrypted(
    PageIssue issue,
    BoxRecord box,
    CanvasNode? other,
    bool keepTheirs,
    void Function() action,
  ) async {
    final gate = widget.unlockToKeep;
    if (gate == null || _unlocking) return;
    final identity = BoxIdentity.of(box);
    final kept = keepTheirs ? (other is BoxRecord ? other : null) : box;
    if (kept != null && _disallows(kept)) return;
    setState(() {
      _unlocking = true;
      _note = null;
      _damaged = null;
      _cancelAi();
    });
    var result = ConflictUnlockResult.refused;
    try {
      result = await gate.unlock(box, other is BoxRecord ? other : null, keepTheirs: keepTheirs);
    } catch (_) {
      result = ConflictUnlockResult.refused;
    } finally {
      if (mounted) setState(() => _unlocking = false);
    }
    if (result == ConflictUnlockResult.refused || !mounted || _closing || _c.readOnly) return;
    // Keeping the box against a deletion drops no version.
    final drops = !(issue.conflict?.deleted ?? false);
    if (result == ConflictUnlockResult.damaged && drops && _stillShown(issue, identity)) {
      setState(() => _damaged = (issue: issue, identity: identity, keepTheirs: keepTheirs));
      return;
    }
    // Only the box and issue that were unlocked for are settled (_resolve).
    _resolve(issue, identity, action);
  }
  void _ask(PageIssue issue) {
    final merge = widget.aiMerge;
    if (merge == null) return;
    final key = issue;
    setState(() {
      _ai = _AiPhase.waiting;
      _aiFor = key;
      _proposal = null;
      _aiError = null;
    });
    merge.ask(_c.page.id, issue.boxId).then(
      (p) {
        if (!mounted || _aiFor != key || _ai != _AiPhase.waiting) return;
        setState(() {
          _ai = _AiPhase.proposal;
          _proposal = p;
        });
      },
      onError: (Object e) {
        if (!mounted || _aiFor != key || _ai != _AiPhase.waiting) return;
        setState(() {
          _ai = _AiPhase.failed;
          _aiError = 'The page AI did not send a merge. Choose a version instead.';
        });
      },
    );
  }

  void _useProposal(PageIssue issue) {
    final p = _proposal;
    if (p == null) return;
    // The proposal is for this recorded version only: whatever happens, it is
    // gone afterwards, so it can't be used for the box's next conflict.
    setState(_cancelAi);
    final ok = _c.resolveWithData(
      issue.boxId,
      p.data,
      source: p.source,
      conflict: issue.conflict,
    );
    if (!ok) {
      // The box or the record changed (a version, revision or content), as
      // against this device no longer running the box (module off, type
      // disallowed): that keeps the generic message.
      final changed = !_c.sourceUnchanged(issue.boxId, source: p.source, conflict: issue.conflict);
      setState(() {
        _ai = _AiPhase.failed;
        _proposal = null;
        _aiError = changed
            ? _changedText
            : "The AI's merge could not be used. Choose a version instead.";
      });
    }
  }

  void _silence() => Navigator.of(context).pop(IssueDialogEnd.silenced);

  @override
  Widget build(BuildContext context) {
    final issues = _issues();
    if (issues.isEmpty) return const SizedBox.shrink();
    final index = _index.clamp(0, issues.length - 1);
    final issue = issues[index];
    final box = _c.page.node(issue.boxId);
    if (box is! BoxRecord) return const SizedBox.shrink();
    // A proposal whose two versions are no longer exactly the ones it was made
    // from (whatever the rebuild is for) is not offered.
    final shown = _proposal;
    final stale =
        shown != null &&
        _ai == _AiPhase.proposal &&
        !_c.sourceUnchanged(issue.boxId, source: shown.source, conflict: _aiFor?.conflict);
    // A change of issue (after a resolution) drops a request made for another.
    if ((_aiFor != null && _aiFor != issue) || stale) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        // A proposal on show for this same box whose issue changed under it
        // (another device wrote it): say so, rather than just dropping it.
        final p = _proposal;
        final changed =
            p != null &&
            _ai == _AiPhase.proposal &&
            _aiFor?.boxId == issue.boxId &&
            !_c.sourceUnchanged(issue.boxId, source: p.source, conflict: _aiFor?.conflict);
        setState(() {
          _cancelAi();
          if (changed) {
            _ai = _AiPhase.failed;
            _aiError = _changedText;
          }
        });
      });
    }
    final metrics = NotedMetrics.of(context);
    final title = switch (issue.kind) {
      PageIssueKind.landed => 'A box landed on another box',
      PageIssueKind.conflict => 'Conflicting changes',
      PageIssueKind.deleteConflict => 'Deleted on the other side',
      PageIssueKind.unreadableConflict => 'Conflicting changes in a box this device can’t open',
    };
    final showProposal = _ai == _AiPhase.proposal && _proposal != null && !stale;
    final width = MediaQuery.sizeOf(context).width - 120;

    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.escape): _silence},
      child: Focus(
        autofocus: true,
        child: AlertDialog(
          key: const ValueKey('issues-dialog'),
          clipBehavior: Clip.antiAlias,
          titlePadding: EdgeInsets.zero,
          title: ConflictHeader(
            title: title,
            trailing: Semantics(
              label: 'Issue ${index + 1} of ${issues.length}',
              excludeSemantics: true,
              child: Text(
                '${index + 1} of ${issues.length}',
                key: const ValueKey('issues-count'),
              ),
            ),
          ),
          content: SizedBox(
            width: (showProposal ? 900.0 : 640.0).clamp(280.0, width < 280 ? 280.0 : width),
            // What a choice couldn't do is said above the buttons, never scrolled away.
            child: DialogBodyWithNotice(
              notice: _note ?? _damagedNote(box, issue),
              noticeKey: const ValueKey('conflict-keep-note'),
              child: _body(context, box, issue, showProposal),
            ),
          ),
          actions: [
            TextButton(
              key: const ValueKey('issues-silence'),
              onPressed: _silence,
              // Inside the button: its node is the tooltip's.
              child: NotedTooltip(
                message: 'Take notes now. The issues stay until you settle them.',
                ownNode: false,
                child: Text(_single ? 'Close' : 'Silence'),
              ),
            ),
            SizedBox(width: metrics.space3),
            if (issues.length > 1) ...[
              TextButton(
                key: const ValueKey('issues-previous'),
                onPressed: index > 0 && !_unlocking ? () => _go(index - 1, issues) : null,
                child: const Text('Previous'),
              ),
              TextButton(
                key: const ValueKey('issues-next'),
                onPressed: index < issues.length - 1 && !_unlocking ? () => _go(index + 1, issues) : null,
                child: const Text('Next'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _body(BuildContext context, BoxRecord box, PageIssue issue, bool showProposal) {
    final metrics = NotedMetrics.of(context);
    final theme = Theme.of(context);
    final id = box.id;
    final c = issue.conflict;
    // What every choice below was made on (_resolve checks it still holds).
    final identity = BoxIdentity.of(box);

    Widget gap() => SizedBox(height: metrics.space3);

    if (issue.kind == PageIssueKind.landed) {
      final l = issue.landed!;
      final who = l.device == null ? 'another device' : l.device!;
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'This box arrived from $who while you were away and landed on top '
            'of another box.',
            key: const ValueKey('issue-explanation'),
          ),
          gap(),
          _Side(
            key: const ValueKey('issue-landed-box'),
            label: '$who${l.at > 0 ? ' · ${formatConflictTime(l.at)}' : ''}',
            text: box.snapshotText,
          ),
          gap(),
          Wrap(
            spacing: metrics.space2,
            runSpacing: metrics.space2,
            children: [
              OutlinedButton(
                key: const ValueKey('issue-leave'),
                onPressed: () => _resolve(issue, identity, () => _c.leaveLanded(id)),
                child: const Text('Leave it here'),
              ),
              FilledButton(
                key: const ValueKey('issue-place'),
                onPressed: () {
                  setState(_cancelAi);
                  Navigator.of(context).pop(IssueDialogEnd.placed);
                  widget.onPlace?.call(id);
                },
                child: const Text('Place it'),
              ),
            ],
          ),
        ],
      );
    }

    final deleted = issue.kind == PageIssueKind.deleteConflict;
    // Delete it only once the deletion is the last record and every recorded
    // entry is readable: it would drop anything else (0120, storage R-2).
    final canDelete = deleted && deleteBoxAllowed(box, conflict: c);
    // A recorded entry this build can't read: settling rewrites the record
    // list and would drop it, so no choice settles here (invariant 2).
    final settleable = conflictsAllReadable(box);
    final unreadable = issue.kind == PageIssueKind.unreadableConflict;
    final otherNode = c?.node == null ? null : readNode(c!.node!, fallbackId: id);
    final otherText = switch (otherNode) {
      BoxRecord() => otherNode.snapshotText,
      ForeignNode() => otherNode.text ?? '',
      null => '',
    };
    // Recorded versions count by identity: a repeated entry is one version
    // (resolving the first settles every copy of it).
    final extra = box.conflicts.toSet().length - 1;
    final placeable = issue.otherPlaceable;
    // Both versions are ciphertext: nothing here can show or merge them.
    final encrypted =
        !deleted && (isEncryptedBox(box) || (otherNode is BoxRecord && isEncryptedBox(otherNode)));
    // A sealed box keeps its record: Keep the other version only for the
    // certified sealed record, and no AI merge.
    final keepOtherWhy = deleted ? null : keepOtherRefusal(box, c);
    // Keeping a version of an encrypted box needs its passphrase first.
    // "Delete it" needs no plaintext, so it stays ungated.
    final gateMine = isEncryptedBox(box);
    // Only the kept side is gated: discarding an encrypted version needs no
    // plaintext, like "Delete it". A plain kept side needs no unlock either.
    final gateTheirs = otherNode is BoxRecord ? isEncryptedBox(otherNode) : encrypted;
    final blockMine = settleable ? _blockedReason(gateMine, false, box, otherNode) : _settleBlocked;
    final blockTheirs = !placeable
        ? null
        : settleable
        ? _blockedReason(gateTheirs, true, box, otherNode)
        : _settleBlocked;
    // A sealed refusal of Keep the other version has its own note; unlocking
    // wouldn't enable it. An unreadable entry has its own note too.
    final blockedReason = settleable ? (keepOtherWhy == null ? blockTheirs : null) ?? blockMine : null;
    final canAsk =
        settleable &&
        issue.kind == PageIssueKind.conflict &&
        placeable &&
        !encrypted &&
        !box.isSealed &&
        widget.aiMerge?.available(_c.page.id, id) == true;
    final waiting = _ai == _AiPhase.waiting;
    final otherName = c?.device ?? (otherNode is BoxRecord ? otherNode.device : null);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          key: const ValueKey('issue-explanation'),
          // Only the choices shown are offered; a blocked one has its note.
          !settleable
              ? deleted
                    ? '${otherName ?? 'The other side'} deleted this box while it was edited here.'
                    : 'This box was changed on both sides.'
              : deleted
              ? '${otherName ?? 'The other side'} deleted this box while it was '
                    'edited here. ${canDelete ? 'Keep it, or delete it too.' : 'Keep it to settle this record.'}'
              : !placeable
              ? 'This box was changed on both sides. The other version isn’t a Noted box, '
                    'so it can’t be shown, merged or placed here.'
              : encrypted
              ? 'Both versions are encrypted, so they can’t be shown or merged here. '
                    'Place both to compare them unlocked, then delete the one you don’t want.'
              : unreadable
              ? 'This box was changed on both sides. '
                    'The versions below are the saved previews. '
                    'Choose one, or keep both.'
              : 'This box was changed on both sides. Choose a version, or keep both.',
        ),
        gap(),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: _Side(
                key: const ValueKey('conflict-mine'),
                label: _mineLabel(box),
                text: box.snapshotText,
              ),
            ),
            SizedBox(width: metrics.space3),
            Expanded(
              child: _Side(
                key: const ValueKey('conflict-theirs'),
                label: _theirsLabel(c, otherNode, deleted),
                text: deleted ? '(deleted)' : otherText,
              ),
            ),
            if (showProposal) ...[
              SizedBox(width: metrics.space3),
              Expanded(
                child: _Side(
                  key: const ValueKey('conflict-ai-proposal'),
                  label: _proposal!.by == null
                      ? 'The page AI’s merge (not applied yet)'
                      : 'Proposed by ${_proposal!.by} (not applied yet)',
                  text: _proposal!.markdown,
                ),
              ),
            ],
          ],
        ),
        if (extra > 0)
          Padding(
            padding: EdgeInsets.only(top: metrics.space3),
            child: Text(
              '$extra more version${extra == 1 ? '' : 's'} recorded; '
              '${extra == 1 ? 'it shows' : 'they show'} next.',
            ),
          ),
        if (waiting)
          Padding(
            padding: EdgeInsets.only(top: metrics.space3),
            child: Row(
              key: const ValueKey('conflict-ai-waiting'),
              children: [
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: metrics.space2),
                const Expanded(
                  child: Text('Waiting for the page AI… Choosing something else cancels the request.'),
                ),
              ],
            ),
          ),
        if (_ai == _AiPhase.failed && _aiError != null)
          Padding(
            padding: EdgeInsets.only(top: metrics.space3),
            child: Text(
              _aiError!,
              key: const ValueKey('conflict-ai-error'),
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        gap(),
        Wrap(
          spacing: metrics.space2,
          runSpacing: metrics.space2,
          children: [
            if (deleted) ...[
              if (canDelete)
                OutlinedButton(
                  key: const ValueKey('conflict-delete'),
                  style: notedDestructiveButtonStyle(context),
                  onPressed: () => _resolve(issue, identity, () {
                    _c.resolveDelete(id, conflict: c);
                    // Refused (the box's records changed): it stays.
                    if (mounted && _c.page.node(id) != null) setState(() => _note = _changedNote);
                  }),
                  child: const Text('Delete it'),
                ),
              FilledButton(
                key: const ValueKey('conflict-keep-mine'),
                onPressed: _unlocking || blockMine != null
                    ? null
                    : () => _keepOne(
                        gated: gateMine,
                        keepTheirs: false,
                        issue: issue,
                        box: box,
                        other: null,
                        action: () => _c.resolveKeepMine(id, conflict: c),
                      ),
                child: const Text('Keep the box'),
              ),
            ] else ...[
              if (canAsk && !showProposal && !waiting)
                OutlinedButton(
                  key: const ValueKey('conflict-ask-ai'),
                  onPressed: () => _ask(issue),
                  child: const Text('Ask the page AI to merge'),
                ),
              if (showProposal)
                FilledButton(
                  key: const ValueKey('conflict-use-ai'),
                  onPressed: settleable ? () => _useProposal(issue) : null,
                  child: const Text('Use the AI’s merge'),
                ),
              if (showProposal)
                TextButton(
                  key: const ValueKey('conflict-discard-ai'),
                  onPressed: () => setState(_cancelAi),
                  child: const Text('Discard the AI’s merge'),
                ),
              // The other version isn't a Noted box: only keeping this one.
              // For an encrypted box, placing both is the way to compare.
              if (placeable && encrypted)
                FilledButton(
                  key: const ValueKey('conflict-place-both'),
                  onPressed: _unlocking || !settleable
                      ? null
                      : () => _resolve(issue, identity, () => _c.resolveKeepBoth(id, conflict: c)),
                  child: const Text('Place both'),
                )
              else if (placeable)
                OutlinedButton(
                  key: const ValueKey('conflict-place-both'),
                  onPressed: _unlocking || !settleable
                      ? null
                      : () => _resolve(issue, identity, () => _c.resolveKeepBoth(id, conflict: c)),
                  child: const Text('Place both'),
                ),
              if (placeable)
                OutlinedButton(
                  key: const ValueKey('conflict-keep-theirs'),
                  onPressed: keepOtherWhy != null || _unlocking || blockTheirs != null
                      ? null
                      : () => _keepOne(
                          gated: gateTheirs,
                          keepTheirs: true,
                          issue: issue,
                          box: box,
                          other: otherNode,
                          action: () => _c.resolveKeepTheirs(id, conflict: c),
                        ),
                  child: const Text('Keep the other version'),
                ),
              if (showProposal || (placeable && encrypted))
                OutlinedButton(
                  key: const ValueKey('conflict-keep-mine'),
                  onPressed: _unlocking || blockMine != null
                      ? null
                      : () => _keepOne(
                          gated: gateMine,
                          keepTheirs: false,
                          issue: issue,
                          box: box,
                          other: otherNode,
                          action: () => _c.resolveKeepMine(id, conflict: c),
                        ),
                  child: const Text('Keep this version'),
                )
              else
                FilledButton(
                  key: const ValueKey('conflict-keep-mine'),
                  onPressed: _unlocking || blockMine != null
                      ? null
                      : () => _keepOne(
                          gated: gateMine,
                          keepTheirs: false,
                          issue: issue,
                          box: box,
                          other: otherNode,
                          action: () => _c.resolveKeepMine(id, conflict: c),
                        ),
                  child: const Text('Keep this version'),
                ),
            ],
          ],
        ),
        if (placeable && keepOtherWhy != null && settleable)
          Padding(
            padding: EdgeInsets.only(top: metrics.space2),
            child: Text(keepOtherWhy, key: const ValueKey('conflict-keep-theirs-sealed')),
          ),
        if (!settleable)
          Padding(
            padding: EdgeInsets.only(top: metrics.space2),
            child: Text(
              _settleBlocked,
              key: const ValueKey('conflict-settle-blocked'),
              style: theme.textTheme.bodySmall,
            ),
          ),
        if (blockedReason != null)
          Padding(
            padding: EdgeInsets.only(top: metrics.space2),
            child: Text(
              blockedReason,
              key: const ValueKey('conflict-keep-blocked'),
              style: theme.textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  String _mineLabel(BoxRecord box) {
    final name = _c.deviceName;
    final at = box.editedAt;
    return 'This device${name == null ? '' : ' ($name)'}'
        '${at == null ? '' : ' · edited ${formatConflictTime(at)}'}';
  }

  String _theirsLabel(BoxConflict? other, CanvasNode? node, bool deleted) {
    final at = other == null
        ? null
        : other.at > 0
        ? other.at
        : (node is BoxRecord ? node.editedAt : null);
    final name = other?.device ?? (node is BoxRecord ? node.device : null) ?? 'Other device';
    final verb = deleted ? 'deleted' : 'saved';
    return '$name${at == null ? '' : ' · $verb ${formatConflictTime(at)}'}';
  }
}

class _Side extends StatelessWidget {
  const _Side({super.key, required this.label, required this.text});

  final String label;
  final String text;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: theme.textTheme.labelLarge),
        SizedBox(height: metrics.space1),
        Container(
          constraints: const BoxConstraints(minHeight: 80, maxHeight: 320),
          width: double.infinity,
          padding: EdgeInsets.all(metrics.space2),
          decoration: BoxDecoration(
            border: Border.all(color: theme.colorScheme.outlineVariant),
            borderRadius: metrics.borderSm,
          ),
          child: SingleChildScrollView(child: SelectableText(text)),
        ),
      ],
    );
  }
}

/// The issue view's header: the title on a `conflict-soft` band across the
/// top of the dialog, with [trailing] (the "n of m") at its right.
class ConflictHeader extends StatelessWidget {
  const ConflictHeader({super.key, required this.title, this.trailing});

  final String title;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    return ColoredBox(
      key: const ValueKey('conflict-header'),
      color: NotedColors.of(context).conflictSoft,
      child: Padding(
        padding: EdgeInsets.fromLTRB(m.space6, m.space4, m.space6, m.space4),
        child: SizedBox(
          width: double.infinity,
          child: Row(
            children: [
              Expanded(child: Text(title)),
              ?trailing,
            ],
          ),
        ),
      ),
    );
  }
}
