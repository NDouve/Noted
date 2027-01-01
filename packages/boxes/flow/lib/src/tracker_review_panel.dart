// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show TooltipAnchor;
import 'package:noted_core/noted_core.dart';

import 'timeline_painter.dart';
import 'tracker_support.dart';
import 'tracker_words.dart';

/// How many lines a Review list shows before it says "and N more".
const int flowReviewListLimit = 20;

/// How many lines of a proposal's reason the panel shows (the whole reason is
/// in the approval question).
const int flowProposalReasonLines = 4;

/// The least height the approval's list of changes keeps, whatever the reason
/// and the exit lines above and below it hold.
const double flowApprovalListMinHeight = 96;

/// Below this window height, divided by the text scale, the whole question
/// scrolls as one instead of in parts.
const double flowApprovalCompactHeight = 620;

/// The same for the window's width (the question is 460 px wide in itself).
const double flowApprovalCompactWidth = 560;

/// What the Review panel asks of the box.
class TrackerReviewActions {
  const TrackerReviewActions({
    required this.onClose,
    required this.onMove,
    required this.onBrief,
    required this.onApprove,
    required this.onReject,
  });

  final VoidCallback onClose;

  /// Move item to phase (a suggested promotion).
  final void Function(String itemId, String phaseId) onMove;

  /// A brief's decision: `now`, `later` (with the chosen Later phase) or `cut`.
  final void Function(String briefId, String decision, String? laterPhase) onBrief;
  final void Function(TrackerProposalView view) onApprove;
  final void Function(TrackerProposalView view) onReject;
}

/// The Review panel: what closed since the last review, what is blocked or
/// stalled, whether the Active phase's exit line is met, suggested
/// promotions, open briefs, proposals (when the app supplies them) and the
// The out-of-date reason of a proposal for a box's data, worded once for that
// data: a rebuild of the panel asks again, the data is the same, and it is not
// worded again.
final Expando<(FlowData, String)> _whyCache = Expando('out-of-date reasons');

String _whyOutOfDate(TrackerProposal p, FlowData data) {
  final have = _whyCache[p];
  if (have != null && identical(have.$1, data)) return have.$2;
  final why = trackerOutOfDateReason(p, data);
  _whyCache[p] = (data, why);
  return why;
}

/// last written review. Everything that came from a steward is plain text.
class TrackerReviewPanel extends StatelessWidget {
  const TrackerReviewPanel({
    super.key,
    required this.data,
    required this.review,
    required this.palette,
    required this.actions,
    required this.offReason,
    this.proposals,
    this.checking = false,
    this.approveBlocked,
    this.ordinary = false,
  });

  final FlowData data;
  final TrackerReviewData review;
  final FlowPalette palette;
  final TrackerReviewActions actions;

  /// Why the buttons that change the box are off, or null.
  final String? offReason;

  /// Why no proposal can be approved now ([FlowProposals.approveBlocked]), or null.
  final String? approveBlocked;

  /// An ordinary flow box that has a proposal making it a tracker: only the
  /// Proposals section is shown.
  final bool ordinary;

  /// The proposals with their states, or null when the app supplies none (the
  /// section is then left out).
  final List<TrackerProposalView>? proposals;

  /// The states in [proposals] are being worked out again: an empty list is
  /// not yet "none waiting".
  final bool checking;

  static String _date(int ms) {
    final d = DateTime.fromMillisecondsSinceEpoch(ms);
    String two(int n) => n.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)}';
  }

  @override
  Widget build(BuildContext context) {
    final text = TextStyle(fontSize: 12, color: palette.text);
    final muted = TextStyle(fontSize: 12, color: palette.mutedText);
    final head = text.copyWith(fontWeight: FontWeight.w600);
    final on = offReason == null;
    final children = <Widget>[];

    void heading(String t, {Key? key}) => children.add(Padding(padding: const EdgeInsets.only(top: 12, bottom: 2), child: Text(t, key: key, style: head)));
    void line(String t, {Key? key}) => children.add(Text(t, key: key, style: muted));

    // What has nothing to say shares one muted line at the end, so the sections
    // with something to decide are on screen first.
    final nothing = <String>[];
    final empties = <String>[];

    void listOf(List<FlowItem> items, {String Function(FlowItem)? extra}) {
      for (final i in items.take(flowReviewListLimit)) {
        children.add(Text('${flowOneLine(i.title.isEmpty ? 'Untitled' : i.title)}${extra == null ? '' : extra(i)}', style: text));
      }
      if (items.length > flowReviewListLimit) line('and ${items.length - flowReviewListLimit} more');
    }

    void closedBlockedStalled() {
      if (review.closed.isEmpty) {
        nothing.add('closed');
      } else {
        heading(review.last == null ? 'Closed (no review written yet)' : 'Closed since the last review', key: const ValueKey('flow-review-closed'));
        listOf(review.closed, extra: (i) => i.end == null ? '' : ' (${i.end})');
      }
      if (review.blocked.isEmpty) {
        nothing.add('blocked');
      } else {
        heading('Blocked', key: const ValueKey('flow-review-blocked'));
        listOf(review.blocked);
      }
      if (review.stalled.isEmpty) {
        nothing.add('stalled');
      } else {
        heading('Stalled (In progress for more than $flowStalledDays days)', key: const ValueKey('flow-review-stalled'));
        listOf(review.stalled, extra: (i) => ' (since ${i.start})');
      }
    }

    void activePhase() {
      heading('Active phase', key: const ValueKey('flow-review-exit'));
      final a = review.active;
      if (a == null) {
        line('No phase is Active.');
      } else {
        line('${flowOneLine(a.title)}: exit line ${review.exitMet ? 'met' : 'not met'}'
            '${a.exit.isEmpty ? ' (no exit line)' : a.exitConfirmed ? '' : ' (not confirmed)'}', key: const ValueKey('flow-review-exit-state'));
        if (a.exit.isNotEmpty) line(a.exit);
      }
    }

    void promotions() {
      if (review.promotions.isEmpty) {
        empties.add('No suggested promotions.');
        return;
      }
      heading('Suggested promotions', key: const ValueKey('flow-review-promotions'));
      for (final (item, phase) in review.promotions.take(flowReviewListLimit)) {
        children.add(
          Row(
            children: [
              Expanded(child: Text('${flowOneLine(item.title)} → ${flowOneLine(phase.title)}', style: text)),
              TextButton(
                key: ValueKey('flow-move-${item.id}'),
                onPressed: on ? () => actions.onMove(item.id, phase.id) : null,
                child: const Text('Move'),
              ),
            ],
          ),
        );
      }
      if (review.promotions.length > flowReviewListLimit) line('and ${review.promotions.length - flowReviewListLimit} more');
    }

    void briefs() {
      if (review.briefs.isEmpty) {
        empties.add('No open briefs.');
        return;
      }
      heading('Open briefs', key: const ValueKey('flow-review-briefs'));
      for (final b in review.briefs.take(flowReviewListLimit)) {
        final later = flowLaterPhases(data);
        children.add(Text(flowOneLine(b.title), style: text));
        final goal = b.brief?['goal'];
        if (goal is String && goal.isNotEmpty) children.add(Text(goal, style: muted, maxLines: 3, overflow: TextOverflow.ellipsis));
        children.add(
          Wrap(
            spacing: 4,
            children: [
              TextButton(key: ValueKey('flow-brief-now-${b.id}'), onPressed: on ? () => actions.onBrief(b.id, 'now', null) : null, child: const Text('Now')),
              if (later.length > 1)
                TooltipAnchor(
                  child: PopupMenuButton<String>(
                    key: ValueKey('flow-brief-later-${b.id}'),
                    tooltip: 'Later: pick a phase',
                    enabled: on,
                    onSelected: (p) => actions.onBrief(b.id, 'later', p),
                    itemBuilder: (_) => [for (final p in later) PopupMenuItem<String>(value: p.id, child: Text(flowOneLine(p.title)))],
                    child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10), child: Text('Later', style: TextStyle(color: on ? palette.accent : palette.mutedText))),
                  ),
                )
              else
                TextButton(key: ValueKey('flow-brief-later-${b.id}'), onPressed: on ? () => actions.onBrief(b.id, 'later', null) : null, child: const Text('Later')),
              TextButton(key: ValueKey('flow-brief-cut-${b.id}'), onPressed: on ? () => actions.onBrief(b.id, 'cut', null) : null, child: const Text('Cut')),
            ],
          ),
        );
      }
    }

    final ps = proposals;
    final waiting = ps != null &&
        ps.any((v) => v.state.status == TrackerProposalStatus.pending || v.state.status == TrackerProposalStatus.outOfDate);

    void proposalsSection() {
      if (ps == null) return;
      final shown = [
        for (final v in ps)
          if (v.state.status != TrackerProposalStatus.applied && v.state.status != TrackerProposalStatus.rejected) v,
      ];
      if (shown.isEmpty && !ordinary) {
        // Nothing to decide: kept in its place, as a muted line at the end.
        empties.add(checking ? 'Checking the proposals…' : 'No proposals waiting.');
        return;
      }
      heading('Proposals', key: const ValueKey('flow-review-proposals'));
      if (shown.isEmpty) line(checking ? 'Checking the proposals…' : 'None waiting.');
      if (shown.isNotEmpty && approveBlocked != null) line(approveBlocked!);
      for (final v in shown) {
        children.add(_proposal(context, v, text, muted, on));
      }
    }

    // An ordinary flow box with a proposal that makes it a tracker has only the
    // Proposals section: the others are about a tracker's items.
    if (ordinary) {
      proposalsSection();
    } else {
      if (waiting) proposalsSection();
      closedBlockedStalled();
      activePhase();
      promotions();
      briefs();
      if (!waiting) proposalsSection();
      final last = review.last;
      heading('Last review', key: const ValueKey('flow-review-last'));
      if (last == null) {
        line('None written yet.');
      } else {
        line('${_date(last.at)}${last.by.isEmpty ? '' : ' by ${flowOneLine(last.by)}'}');
        children.add(Text(last.text, key: const ValueKey('flow-review-text'), style: text));
      }
      final parts = [
        if (nothing.isNotEmpty) 'Nothing ${nothing.length == 1 ? nothing.single : '${nothing.sublist(0, nothing.length - 1).join(', ')} or ${nothing.last}'}.',
        ...empties,
      ];
      if (parts.isNotEmpty) {
        children.add(Padding(padding: const EdgeInsets.only(top: 12), child: Text(parts.join(' '), key: const ValueKey('flow-review-nothing'), style: muted)));
      }
    }

    return Material(
      key: const ValueKey('flow-review-panel'),
      color: palette.background,
      elevation: 3,
      child: DecoratedBox(
        decoration: BoxDecoration(border: Border(left: BorderSide(color: palette.grid))),
        child: Column(
          children: [
            SizedBox(
              height: 32,
              child: Row(
                children: [
                  const SizedBox(width: 10),
                  Expanded(child: Text('Review', style: head)),
                  IconButton(
                    key: const ValueKey('flow-review-close'),
                    tooltip: 'Close the Review panel',
                    iconSize: 16,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(width: 32, height: 32),
                    onPressed: actions.onClose,
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            ),
            if (offReason != null)
              Padding(padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2), child: Text(offReason!, style: text.copyWith(color: palette.warning))),
            Expanded(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: children),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _proposal(BuildContext context, TrackerProposalView v, TextStyle text, TextStyle muted, bool on) {
    final p = v.proposal;
    final s = v.state;
    final changes = (p.ops ?? const []).length;
    final String status = trackerStateWords(s, outOfDate: s.status == TrackerProposalStatus.outOfDate ? _whyOutOfDate(p, data) : null);
    return Padding(
      key: ValueKey('flow-proposal-${p.id}'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(p.reason ?? '', key: ValueKey('flow-proposal-reason-${p.id}'), style: text, maxLines: flowProposalReasonLines, overflow: TextOverflow.ellipsis),
          Text('${flowOneLine(p.by?.label ?? '')} · $changes ${changes == 1 ? 'change' : 'changes'}', style: muted, maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(status, key: ValueKey('flow-proposal-status-${p.id}'), style: muted.copyWith(color: s.status == TrackerProposalStatus.pending ? palette.accent : palette.warning)),
          Wrap(
            spacing: 4,
            children: [
              if (s.status == TrackerProposalStatus.pending)
                FilledButton(key: ValueKey('flow-proposal-approve-${p.id}'), onPressed: on && approveBlocked == null ? () => actions.onApprove(v) : null, child: const Text('Approve…')),
              OutlinedButton(key: ValueKey('flow-proposal-reject-${p.id}'), onPressed: () => actions.onReject(v), child: const Text('Reject')),
            ],
          ),
        ],
      ),
    );
  }
}

/// The approval question: the reason, the full list of changes (scrollable,
/// every line shown), and for each phase the ops mark Done its exit line in
/// full with an unticked "Exit line met". Approve stays off until each is
/// ticked. Returns the phases ticked (phase id to the hash of the exit line
/// shown), or null when the user cancelled.
Future<Map<String, String>?> showTrackerApprovalDialog(BuildContext context, {required TrackerProposalView view, required FlowData data, List<String>? lines}) =>
    showDialog<Map<String, String>>(context: context, builder: (_) => TrackerApprovalDialog(view: view, data: data, lines: lines));

class TrackerApprovalDialog extends StatefulWidget {
  const TrackerApprovalDialog({super.key, required this.view, required this.data, this.lines});

  final TrackerProposalView view;
  final FlowData data;

  /// The changes in words for [data] when the caller has them already
  /// ([trackerApprovalLines]): worded once, not again here.
  final List<String>? lines;

  @override
  State<TrackerApprovalDialog> createState() => _TrackerApprovalDialogState();
}

class _TrackerApprovalDialogState extends State<TrackerApprovalDialog> {
  // Worded once when the question opens: a tick rebuilds the dialog, the
  // proposal and the box's data stay the same.
  List<String>? _lines;
  List<FlowItem>? _done;
  List<int>? _typed;
  bool _groupOpen = false;
  final Set<String> _ticked = {};
  final ScrollController _scroll = ScrollController();
  final ScrollController _reasonScroll = ScrollController();
  final ScrollController _exitScroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    _reasonScroll.dispose();
    _exitScroll.dispose();
    super.dispose();
  }

  // A labelled area that scrolls when its text is taller than [maxHeight], so
  // a long text can't push the list of changes out of the dialog.
  Widget _area(BuildContext context, {required String label, required double maxHeight, required ScrollController controller, required Widget child, Key? key}) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(label, style: theme.textTheme.labelMedium),
        const SizedBox(height: 2),
        // A Material, so a tile inside paints its ink on it.
        Material(
          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
          shape: RoundedRectangleBorder(side: BorderSide(color: theme.dividerColor), borderRadius: BorderRadius.circular(4)),
          child: ConstrainedBox(
            key: key,
            constraints: BoxConstraints(maxHeight: maxHeight),
            child: Scrollbar(
              controller: controller,
              thumbVisibility: true,
              child: SingleChildScrollView(controller: controller, padding: const EdgeInsets.all(6), child: SizedBox(width: double.infinity, child: child)),
            ),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.view.proposal;
    final lines = _lines ??= widget.lines ?? trackerApprovalLines(p.ops ?? const [], widget.data);
    final done = _done ??= trackerPhasesBecomingDone(widget.data, p);
    final ready = done.every((x) => _ticked.contains(x.id));
    final Size(:width, :height) = MediaQuery.sizeOf(context);
    // In a short or narrow window, or with large text, the parts don't fit one above the
    // other: the changes, the exit lines and the reason scroll as one, in full.
    final scale = MediaQuery.textScalerOf(context).scale(100) / 100;
    // The question is as wide as the window allows up to 560 px, so the changes
    // wrap less.
    final dialogWidth = width >= 720 ? 560.0 : 460.0;
    // The changes keep room for at least their first five lines, as they wrap:
    // the reason and the exit lines share what is left of the window's height
    // after the dialog's own title, buttons and margins.
    // The Type and Priority changes are one row with their count, opened on a
    // tap, in the place of the first of them; the rest are lines as before.
    final typed = _typed ??= () {
      final all = trackerTypePriorityOps(p.ops ?? const []);
      return all.length >= flowApprovalGroupMin && all.every((n) => n < lines.length) ? all : const <int>[];
    }();
    final entries = [
      for (var n = 0; n < lines.length; n++)
        if (!typed.contains(n)) n else if (n == typed.first) -1,
    ];
    final bodyStyle = Theme.of(context).textTheme.bodyMedium;
    var listMin = 0.0;
    for (final e in entries.take(5)) {
      if (e < 0) {
        listMin += 34; // the group's row
        continue;
      }
      final tp = TextPainter(
        text: TextSpan(text: '${e + 1}. ${lines[e]}', style: bodyStyle),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout(maxWidth: dialogWidth);
      listMin += tp.height + 4;
    }
    // With the group the list is what its rows need (no blank band under a closed
    // group); else it keeps its least height.
    if (typed.isEmpty && listMin < flowApprovalListMinHeight) listMin = flowApprovalListMinHeight;
    final room = height - (80 + (64 + 76 + 36) * scale) - listMin - 50;
    final compact = height / scale < flowApprovalCompactHeight || width / scale < flowApprovalCompactWidth || room < 128 / 0.95;
    final reasonMax = (room * 0.4).clamp(56.0, 120.0);
    final exitMax = (room * 0.55).clamp(72.0, 170.0);
    Widget area({required String label, required double maxHeight, required ScrollController controller, required Key key, required Widget child}) => compact
        ? Column(
            key: key,
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [Text(label, style: Theme.of(context).textTheme.labelMedium), const SizedBox(height: 2), child],
          )
        : _area(context, label: label, maxHeight: maxHeight, controller: controller, key: key, child: child);
    Widget line(int n) => Padding(padding: const EdgeInsets.symmetric(vertical: 2), child: Text('${n + 1}. ${lines[n]}'));
    Widget group() => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          key: const ValueKey('flow-approval-group'),
          onTap: () => setState(() => _groupOpen = !_groupOpen),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [Icon(_groupOpen ? Icons.expand_less : Icons.expand_more, size: 18), const SizedBox(width: 4), Flexible(child: Text('${typed.length} Type and Priority changes'))],
            ),
          ),
        ),
        if (_groupOpen)
          for (final n in typed) Padding(padding: const EdgeInsets.only(left: 22), child: line(n)),
      ],
    );
    Widget entry(int e) => e < 0 ? group() : line(e);
    final reason = area(
      label: 'The steward\'s reason',
      maxHeight: reasonMax,
      controller: _reasonScroll,
      key: const ValueKey('flow-approval-reason-area'),
      child: Text(p.reason ?? '', key: const ValueKey('flow-approval-reason')),
    );
    final count = Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 4),
      child: Text(_typed != null && _typed!.isNotEmpty ? '${lines.length} changes, ${_typed!.length} of them Type and Priority:' : '${lines.length} ${lines.length == 1 ? 'change' : 'changes'}, all shown:', key: const ValueKey('flow-approval-count')),
    );
    final exits = done.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.only(top: 8),
            child: area(
              label: done.length == 1 ? 'Becomes Done' : 'Become Done',
              maxHeight: exitMax,
              controller: _exitScroll,
              key: const ValueKey('flow-approval-exit-area'),
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final ph in done) ...[
                      Text('${flowOneLine(ph.title)} becomes Done. Its exit line:'),
                      Text(ph.exit.isEmpty ? '(no exit line)' : ph.exit, key: ValueKey('flow-approval-exit-${ph.id}')),
                      CheckboxListTile(
                        key: ValueKey('flow-approval-met-${ph.id}'),
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        title: const Text('Exit line met'),
                        value: _ticked.contains(ph.id),
                        onChanged: ph.exit.isEmpty ? null : (v) => setState(() => v == true ? _ticked.add(ph.id) : _ticked.remove(ph.id)),
                      ),
                    ],
                  ],
                ),
            ),
          );
    return AlertDialog(
      key: const ValueKey('flow-approval-dialog'),
      title: const Text('Approve this proposal?'),
      content: SizedBox(
        width: dialogWidth,
        child: compact
            ? Scrollbar(
                controller: _scroll,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  key: const ValueKey('flow-approval-all'),
                  controller: _scroll,
                  padding: const EdgeInsets.only(right: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      count,
                      Column(
                        key: const ValueKey('flow-approval-lines'),
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [for (final e in entries) entry(e)],
                      ),
                      ?exits,
                      const SizedBox(height: 8),
                      reason,
                    ],
                  ),
                ),
              )
            : Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            reason,
            count,
            Flexible(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: listMin),
                child: Scrollbar(
                  controller: _scroll,
                  thumbVisibility: true,
                  child: ListView.builder(
                    key: const ValueKey('flow-approval-lines'),
                    controller: _scroll,
                    shrinkWrap: true,
                    itemCount: entries.length,
                    itemBuilder: (_, n) => entry(entries[n]),
                  ),
                ),
              ),
            ),
            ?exits,
          ],
        ),
      ),
      actions: [
        TextButton(key: const ValueKey('flow-approval-cancel'), onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(
          key: const ValueKey('flow-approval-approve'),
          onPressed: ready
              ? () => Navigator.of(context).pop({
                  for (final ph in done)
                    if (_ticked.contains(ph.id)) ph.id: flowExitHash(ph.exit),
                })
              : null,
          child: const Text('Approve'),
        ),
      ],
    );
  }
}
