// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show unawaited;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:noted_box_ai/noted_box_ai.dart'
    show AiActivityRow, AiCodeDialog, confirmRemoveAlias;
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_steward/noted_box_steward.dart'
    show stewardRulesFromText, stewardRulesText;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'ai/ai_access_service.dart' show AiAccessException;
import 'inbox_view.dart';
import 'notebook.dart';

/// What the Steward section says while the binder's AI access is Guarded.
const String stewardGuardedText =
    "The steward can't see this binder while AI access is Guarded.";

/// The line under "Switch to Privileged".
const String stewardPrivilegedText =
    "Privileged: AIs with this binder's code can read and organize its pages; pages set to Guarded stay hidden.";

/// "3 pages are hidden from the steward".
String stewardHiddenText(int n) => n == 1
    ? '1 page is hidden from the steward'
    : '$n pages are hidden from the steward';

/// Binder settings' Steward section (curator stage 1): the connection, closed
/// writes, the default level, curation, the rules and the inbox.
class StewardSettingsSection extends StatefulWidget {
  const StewardSettingsSection({
    super.key,
    required this.notebook,
    required this.binderPath,
    required this.readOnly,
    required this.run,
  });

  final Notebook notebook;
  final String binderPath;
  final bool readOnly;
  final Future<void> Function(Future<void> Function()) run;

  @override
  State<StewardSettingsSection> createState() => _StewardSettingsSectionState();
}

class _StewardSettingsSectionState extends State<StewardSettingsSection> {
  Notebook get nb => widget.notebook;
  String get path => widget.binderPath;
  final TextEditingController _rules = TextEditingController();
  String? _rulesShown;
  String? _applied;

  @override
  void initState() {
    super.initState();
    nb.aiAccess?.addListener(_missedChanged);
  }

  // A question was missed or dismissed (task 6).
  void _missedChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    nb.aiAccess?.removeListener(_missedChanged);
    _rules.dispose();
    super.dispose();
  }

  bool get _guarded =>
      !stewardReaches(nb.binderAiAccess(path) ?? defaultAiAccess);

  Future<void> _connect(BuildContext context, {String? replacing}) async {
    await showDialog<void>(
      context: context,
      builder: (context) => _StewardConnectDialog(
        notebook: nb,
        binderPath: path,
        guarded: _guarded,
        replacing: replacing,
      ),
    );
    if (mounted) setState(() {});
  }

  /// Text of the warning for revoking the steward's last live code.
  static String revokeWarningText(({int count, bool atLeast}) w) {
    final n = w.atLeast ? 'at least ${w.count}' : '${w.count}';
    final boxes = !w.atLeast && w.count == 1 ? 'box' : 'boxes';
    return 'This code owns $n $boxes. Revoking leaves them with no steward.';
  }

  Future<void> _revoke(BuildContext context, StewardCode c) async {
    ({int count, bool atLeast})? warning;
    try {
      warning = await nb.stewardRevokeWarning(path, c.id);
    } on Object {
      warning = null;
    }
    if (!context.mounted) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Revoke ${c.label}?'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('This steward can no longer organize this binder.'),
            if (warning != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  revokeWarningText(warning),
                  key: const ValueKey('steward-revoke-warning'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          if (warning != null)
            FilledButton(
              key: const ValueKey('steward-revoke-replace'),
              autofocus: true,
              onPressed: () => Navigator.pop(context, 'replace'),
              child: const Text('Replace instead'),
            ),
          OutlinedButton(
            key: const ValueKey('steward-revoke-confirm'),
            style: notedDestructiveButtonStyle(context),
            onPressed: () => Navigator.pop(context, 'revoke'),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
    if (choice == 'replace' && context.mounted) {
      await _connect(context, replacing: c.id);
    } else if (choice == 'revoke') {
      await widget.run(() => nb.revokeBinderSteward(path, c.id));
    }
  }

  // One missed approval: who asked, what, when, and Dismiss.
  Widget _missedRow(AiActivityEntry e, TextStyle? muted, TextTheme text) {
    final id = e.extra['id'] as String? ?? '';
    final d = e.time.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final when = '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
    final count = e.extra['count'];
    final who = [if (e.app.isNotEmpty) e.app, if (e.label.isNotEmpty) e.label].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        key: ValueKey('steward-missed-$id'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(who.isEmpty ? 'An app' : who, style: text.bodyMedium),
                Text(
                  '${e.extra['asked'] ?? ''}${count is int && count > 1 ? ' ($count times)' : ''} · $when',
                  key: ValueKey('steward-missed-$id-text'),
                  style: muted,
                ),
              ],
            ),
          ),
          TextButton(
            key: ValueKey('steward-missed-dismiss-$id'),
            onPressed: () => nb.aiAccess?.dismissMissed(id),
            child: const Text('Dismiss'),
          ),
        ],
      ),
    );
  }

  // The states a proposal is listed in (the others are decided).
  static const _proposalListed = {
    TrackerProposalStatus.pending,
    TrackerProposalStatus.outOfDate,
    TrackerProposalStatus.gone,
    TrackerProposalStatus.waiting,
  };
  static const _proposalRows = 20;

  // Text a steward wrote, for a label: one line, no control characters, cut.
  static String _label(String? text, int max, String ifEmpty) {
    final one = (text ?? '').replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f  ]+'), ' ').replaceAll(RegExp('[\u202a-\u202e\u2066-\u2069]'), '\ufffd').trim();
    if (one.isEmpty) return ifEmpty;
    final runes = one.runes.toList();
    return runes.length <= max ? one : '${String.fromCharCodes(runes.take(max - 1))}…';
  }

  // One proposal: its reason on one line; who, when and its state under it;
  // Open (the box's Review panel) while it waits for a decision, and Reject when
  // its box or page is not there.
  Widget _proposalRow(({String page, String box, TrackerProposalView view, String words}) x, TextStyle? muted, TextTheme text, bool ro) {
    final p = x.view.proposal;
    final status = x.view.state.status;
    final d = DateTime.fromMillisecondsSinceEpoch(p.at ?? 0).toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final when = '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
    // The words of the Review panel for the state, one function for both.
    final state = _label(x.words, 160, status.word);
    final canOpen = status == TrackerProposalStatus.pending || status == TrackerProposalStatus.outOfDate;
    final canReject = status == TrackerProposalStatus.gone || status == TrackerProposalStatus.waiting;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        key: ValueKey('steward-proposal-${p.id}'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _label(p.reason, 120, 'A proposal'),
                  key: ValueKey('steward-proposal-reason-${p.id}'),
                  style: text.bodyMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '${_label(p.by?.label, 40, 'Steward')} · $when · $state',
                  key: ValueKey('steward-proposal-text-${p.id}'),
                  style: muted,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (canOpen)
            TextButton(
              key: ValueKey('steward-proposal-open-${p.id}'),
              onPressed: () {
                Navigator.of(context).pop();
                unawaited(nb.openTrackerProposal(x.page, x.box));
              },
              child: const Text('Open'),
            ),
          if (canReject)
            TextButton(
              key: ValueKey('steward-proposal-reject-${p.id}'),
              onPressed: ro ? null : () => widget.run(() => nb.rejectTrackerProposal(path, p.id)),
              child: const Text('Reject'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final warn = text.bodySmall?.copyWith(color: scheme.error);
    final sub = text.labelMedium?.copyWith(color: scheme.onSurfaceVariant);
    final view = nb.stewardViewOf(path);
    final ro = widget.readOnly;
    final children = <Widget>[
      Text(
        'Steward',
        key: const ValueKey('steward-section'),
        style: text.titleSmall,
      ),
      SizedBox(height: m.space1),
      Text(
        'An AI with an Organize code can create, move and edit pages and boxes here.',
        style: muted,
      ),
      SizedBox(height: m.space2),
    ];
    if (_guarded) {
      children.addAll([
        Text(
          stewardGuardedText,
          key: const ValueKey('steward-guarded'),
          style: warn,
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const ValueKey('steward-switch-privileged'),
            onPressed: ro
                ? null
                : () => widget.run(
                    () => nb.setBinderAiAccess(path, AiAccess.privileged),
                  ),
            child: const Text('Switch to Privileged'),
          ),
        ),
        Text(stewardPrivilegedText, style: muted),
        SizedBox(height: m.space2),
      ]);
    } else if ((view?.guardedPages ?? 0) > 0) {
      children.addAll([
        Text(
          stewardHiddenText(view!.guardedPages),
          key: const ValueKey('steward-hidden'),
          style: muted,
        ),
        SizedBox(height: m.space2),
      ]);
    }
    if (view == null) {
      children.add(
        Text('Reading…', key: const ValueKey('steward-reading'), style: muted),
      );
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      );
    }
    final e = view.effective;
    final inBinder = view.inBinder;
    final st = view.settings;
    void notice(String key, String message, [Widget? action]) {
      children.add(Text(message, key: ValueKey(key), style: warn));
      if (action != null) {
        children.add(Align(alignment: Alignment.centerLeft, child: action));
      }
      children.add(SizedBox(height: m.space2));
    }

    if (view.skipped != null) notice('steward-skipped', view.skipped!);
    if (e is StewardBlocked) notice('steward-blocked', e.reason);
    if (e is StewardSwitchedOff) {
      notice(
        'steward-off',
        'Steward boxes are not allowed in this binder, so the steward is off.',
      );
    }
    if (inBinder != null && inBinder.deletedByOlder) {
      notice(
        'steward-deleted-older',
        'The steward box was deleted by an older version of Noted.',
        TextButton(
          key: const ValueKey('steward-reconnect'),
          onPressed: ro
              ? null
              : () => widget.run(() => nb.reconnectSteward(path)),
          child: const Text('Reconnect'),
        ),
      );
    }
    if (inBinder != null && inBinder.rulesChanged) {
      notice(
        'steward-rules-changed',
        'The steward box was changed by an older version of Noted.',
        TextButton(
          key: const ValueKey('steward-use-rules'),
          onPressed: ro
              ? null
              : () => widget.run(() => nb.useOlderStewardRules(path)),
          child: const Text('Use its rules'),
        ),
      );
    }
    if (inBinder != null && inBinder.mirrorPending) {
      notice(
        'steward-mirror-pending',
        'Older versions of Noted still accept this code.',
      );
    }

    // Connection.
    final codes = st?.data.codes ?? const <StewardCode>[];
    final binderId = view.binderId;
    final revoking = nb.stewardRevoking(binderId);
    final store = nb.aiAccess?.store;
    children.add(
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('Codes', style: sub),
          TextButton.icon(
            key: const ValueKey('steward-connect'),
            icon: Icon(
              Icons.add_link_rounded,
              size: m.icon,
              color: scheme.onSurfaceVariant,
            ),
            label: const Text('Connect a steward'),
            onPressed:
                ro ||
                    view.skipped != null ||
                    e is StewardBlocked ||
                    e is StewardSwitchedOff ||
                    (inBinder?.deletedByOlder ?? false)
                ? null
                : () => _connect(context),
          ),
        ],
      ),
    );
    if (codes.isEmpty) {
      children.add(
        Text(
          'No steward is connected.',
          key: const ValueKey('steward-no-codes'),
          style: muted,
        ),
      );
    }
    final now = DateTime.now();
    for (final c in codes) {
      // The effective record: copies' and the migrated box's revocations count.
      final revoked =
          (inBinder?.data.revoked ?? st!.data.revoked).contains(c.id) ||
          (inBinder?.deletedByOlder ?? false);
      StewardApproval? approval;
      try {
        approval = store?.read().stewardApproval(c.id);
      } on Object {
        approval = null;
      }
      final pending = revoking.contains(c.id);
      final why = nb.stewardNotRevoked(c.id);
      final expired = c.toAiCode().isExpired(now);
      final status = pending
          ? 'Revoking…'
          : revoked
          ? 'Revoked'
          : why != null
          ? 'Not revoked: $why'
          : expired
          ? 'Expired'
          : (approval?.isApproved ?? false)
          ? 'Approved on this computer'
          : 'Not approved on this computer yet';
      children.add(
        Padding(
          padding: EdgeInsets.only(top: m.space2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                key: ValueKey('steward-code-${c.id}'),
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(c.label.isEmpty ? 'Steward' : c.label),
                        Text(
                          status,
                          key: ValueKey('steward-code-${c.id}-status'),
                          style: why != null && !pending ? warn : muted,
                        ),
                      ],
                    ),
                  ),
                  if (!revoked && !pending)
                    TextButton(
                      key: ValueKey('steward-replace-${c.id}'),
                      onPressed: ro ? null : () => _connect(context, replacing: c.id),
                      child: const Text('Replace'),
                    ),
                  if (!revoked && !pending)
                    TextButton(
                      key: ValueKey('steward-revoke-${c.id}'),
                      onPressed: ro ? null : () => _revoke(context, c),
                      child: const Text('Revoke'),
                    ),
                ],
              ),
              // A saved name has its own line, with Remove at the right edge as in
              // the connections list, so nothing wraps under the text.
              for (final alias in nb.aiAccess?.aliasNames(c.id) ?? const <String>[])
                Row(
                  children: [
                    Expanded(
                      child: Text('Saved here as "$alias"', key: ValueKey('steward-alias-${c.id}-$alias'), style: muted),
                    ),
                    if (!revoked && !pending)
                      TextButton(
                        key: ValueKey('steward-alias-remove-${c.id}-$alias'),
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: ro
                            ? null
                            : () async {
                                if (await confirmRemoveAlias(context, alias, keyPrefix: 'steward')) {
                                  await widget.run(() async {
                                    final why = await nb.aiAccess?.removeAlias(alias, c.id);
                                    if (why != null) throw AiAccessException(why);
                                  });
                                }
                              },
                        child: const Text('Remove'),
                      ),
                  ],
                ),
            ],
          ),
        ),
      );
    }
    final service = nb.aiAccess;
    if (service != null && codes.isNotEmpty) {
      final known = [
        for (final c in codes)
          c.toAiCode(revoked: st!.data.revoked.contains(c.id)),
      ];
      final ids = {for (final c in codes) c.id};
      final activity = [
        for (final a in service.activityFor(
          AiCodeTargetKind.binder,
          binderId,
          codes: known,
        ))
          if (ids.contains(a.code)) a,
      ].reversed.take(30).toList();
      children.addAll([
        SizedBox(height: m.space2),
        Text('Activity', style: sub),
        SizedBox(height: m.space1),
        if (activity.isEmpty)
          Text(
            'Nothing yet.',
            key: const ValueKey('steward-no-activity'),
            style: muted,
          )
        else
          for (var i = 0; i < activity.length; i++)
            AiActivityRow(index: i, entry: activity[i], keyPrefix: 'steward'),
      ]);
    }

    if (st != null) {
      // Closed writes.
      final closingOff = nb.stewardClosingOff(binderId);
      children.addAll([
        SizedBox(height: m.space3),
        SwitchListTile(
          key: const ValueKey('steward-closed-writes'),
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Allow writes while Noted is closed'),
          value: st.data.closedWrites && !closingOff,
          onChanged: ro
              ? null
              : (v) =>
                    widget.run(() => nb.setBinderStewardClosedWrites(path, v)),
        ),
        // Default level.
        SizedBox(height: m.space2),
        Text('Default level for your boxes', style: sub),
        SizedBox(height: m.space1),
        Wrap(
          spacing: m.space2,
          runSpacing: m.space1,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final l in const [StewardLevel.read, StewardLevel.write])
              ChoiceChip(
                key: ValueKey('steward-level-${l.wire}'),
                label: Text(l.label),
                selected: st.defaultLevel == l,
                onSelected: ro
                    ? null
                    : (_) =>
                          widget.run(() => nb.setStewardDefaultLevel(path, l)),
              ),
            TextButton(
              key: const ValueKey('steward-apply-level'),
              onPressed: ro || st.defaultLevel == StewardLevel.read
                  ? null
                  : () => _apply(context),
              child: const Text('Apply to existing boxes'),
            ),
          ],
        ),
        if (_applied != null)
          Text(_applied!, key: const ValueKey('steward-applied'), style: muted),
        // Curation.
        SizedBox(height: m.space3),
        Text('Curation', style: sub),
        SizedBox(height: m.space1),
        Text(
          'Active stage: ${st.curation.stage ?? 'None'}',
          key: const ValueKey('steward-stage'),
          style: muted,
        ),
        _choices(
          'stageClose',
          'Who closes a stage',
          st.curation.stageClose,
          const {'user': 'You', 'steward': 'The steward'},
        ),
        _choices('rollover', 'Rollover', st.curation.rollover, const {
          'steward': 'The steward',
          'size': 'By size',
          'off': 'Off',
        }),
        // Rules.
        SizedBox(height: m.space3),
        Text('Rules', style: sub),
        SizedBox(height: m.space1),
        _rulesField(st, ro),
      ]);
    }

    if (st != null) {
      children.add(
        _StewardOrphans(
          notebook: nb,
          binderPath: path,
          readOnly: ro,
          stamp: '${st.data.codes.map((c) => c.id).join(',')}|${st.data.revoked.join(',')}|${view.inBinder?.id}|${nb.stewardPagesStamp(path)}',
        ),
      );
    }

    // The binder's tracker proposals that need the user: waiting for a decision,
    // out of date, or whose box or page isn't there (they would stay for ever).
    final proposals = [
      for (final x in nb.trackerProposalsOfBinder(path))
        if (_proposalListed.contains(x.view.state.status)) x,
    ];
    if (proposals.isNotEmpty) {
      children.addAll([
        SizedBox(height: m.space3),
        Text('Proposals', key: const ValueKey('steward-proposals'), style: sub),
        SizedBox(height: m.space1),
        for (final x in proposals.take(_proposalRows)) _proposalRow(x, muted, text, ro),
        if (proposals.length > _proposalRows)
          Text('and ${proposals.length - _proposalRows} more', key: const ValueKey('steward-proposals-more'), style: muted),
      ]);
    }

    // Missed approvals: device-local, apart from the inbox (task 6).
    final missed = nb.missedApprovalsOf(path);
    if (missed.isNotEmpty) {
      children.addAll([
        SizedBox(height: m.space3),
        Text('Missed approvals', key: const ValueKey('steward-missed'), style: sub),
        SizedBox(height: m.space1),
        for (final e in missed.reversed) _missedRow(e, muted, text),
      ]);
    }

    // The inbox.
    children.addAll([
      SizedBox(height: m.space3),
      Text('Inbox', key: const ValueKey('steward-inbox'), style: sub),
      SizedBox(height: m.space1),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          key: const ValueKey('open-inbox'),
          onPressed: () => showInboxPage(context, nb, path),
          child: Text('Open the Inbox (${nb.inboxCount(path)})'),
        ),
      ),
    ]);
    if (view.inboxes.length > 1) {
      children.add(
        Text(
          'This binder has two inboxes. Keep one; its entries are carried over.',
          style: warn,
        ),
      );
      for (final (p, b) in view.inboxes) {
        children.add(
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: ValueKey('steward-keep-$b'),
              onPressed: ro
                  ? null
                  : () => widget.run(() => nb.keepStewardInbox(path, p, b)),
              child: Text(
                'Keep this one (${nb.pageTitleOf(p) ?? 'Untitled page'})',
              ),
            ),
          ),
        );
      }
    } else if (view.inboxes.isEmpty) {
      children.add(
        Text(
          'No steward inbox.',
          key: const ValueKey('steward-no-inbox'),
          style: muted,
        ),
      );
      children.add(
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const ValueKey('steward-create-inbox'),
            onPressed: ro
                ? null
                : () => widget.run(() => nb.createStewardInbox(path)),
            child: const Text('Create the steward inbox'),
          ),
        ),
      );
    } else if (view.inbox == null) {
      children.add(Text("The inbox can't be read now.", style: warn));
    } else {
      final open = [
        for (final x in view.inbox!.data.entries)
          if (x.status == 'open') x,
      ];
      if (open.isEmpty) {
        children.add(
          Text(
            'Nothing waiting.',
            key: const ValueKey('steward-inbox-empty'),
            style: muted,
          ),
        );
      }
      for (final x in open) {
        children.add(
          StewardEntryCard(
            key: ValueKey('steward-entry-${x.id}'),
            entry: x,
            notebook: nb,
            binderPath: path,
            readOnly: ro,
            run: widget.run,
          ),
        );
      }
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );
  }

  Widget _choices(
    String key,
    String label,
    String value,
    Map<String, String> options,
  ) {
    final m = NotedMetrics.of(context);
    return Padding(
      padding: EdgeInsets.only(top: m.space1),
      child: Wrap(
        spacing: m.space2,
        runSpacing: m.space1,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(width: 130, child: Text(label)),
          for (final o in options.entries)
            ChoiceChip(
              key: ValueKey('steward-$key-${o.key}'),
              label: Text(o.value),
              selected: value == o.key,
              onSelected: widget.readOnly
                  ? null
                  : (_) => widget.run(
                      () => nb.setStewardCuration(path, key, o.key),
                    ),
            ),
        ],
      ),
    );
  }

  Widget _rulesField(StewardSettings st, bool ro) {
    final saved = stewardRulesText(st.data);
    // Taken in when the saved rules change and the field holds no edit.
    if (_rulesShown != saved &&
        (_rulesShown == null || _rules.text.trimRight() == _rulesShown)) {
      _rules.text = saved;
      _rulesShown = saved;
    }
    final dirty = _rules.text.trimRight() != saved;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          key: const ValueKey('steward-rules'),
          controller: _rules,
          readOnly: ro,
          minLines: 3,
          maxLines: 10,
          decoration: const InputDecoration(
            hintText: 'What the steward should do, in your words',
          ),
          onChanged: (_) => setState(() {}),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            key: const ValueKey('steward-rules-save'),
            onPressed: ro || !dirty
                ? null
                : () => widget.run(() async {
                    await nb.setStewardRules(
                      path,
                      stewardRulesFromText(_rules.text),
                    );
                    _rulesShown = null;
                  }),
            child: const Text('Save rules'),
          ),
        ),
      ],
    );
  }

  Future<void> _apply(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Apply to existing boxes?'),
        content: const Text(
          'Note and flow boxes with no level for a steward code get Write. AI, drawing, image and file boxes are left as they are.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const ValueKey('steward-apply-confirm'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Apply'),
          ),
        ],
      ),
    );
    if (!(ok ?? false)) return;
    await widget.run(() async {
      final n = await nb.applyStewardDefaultLevel(path);
      if (mounted) {
        setState(
          () => _applied = n == 1 ? '1 box changed.' : '$n boxes changed.',
        );
      }
    });
  }
}

/// One open inbox entry: tags, title, the body as a read-only note, source,
/// who and when, and File, Route, Defer, Mark handled.
class StewardEntryCard extends StatelessWidget {
  const StewardEntryCard({
    super.key,
    required this.entry,
    required this.notebook,
    required this.binderPath,
    required this.readOnly,
    required this.run,
  });

  final StewardEntry entry;
  final Notebook notebook;
  final String binderPath;
  final bool readOnly;
  final Future<void> Function(Future<void> Function()) run;

  Future<({String page, String box})?> _pickBox(
    BuildContext context,
    String title,
  ) async {
    final targets = await notebook.stewardFileTargets(binderPath);
    if (!context.mounted) return null;
    return showDialog<({String page, String box})>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(title),
        children: [
          if (targets.isEmpty)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('No note box here can take it.'),
            ),
          for (final t in targets)
            SimpleDialogOption(
              key: ValueKey('steward-target-${t.box}'),
              onPressed: () =>
                  Navigator.pop(context, (page: t.page, box: t.box)),
              child: Text(t.name, maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
        ],
      ),
    );
  }

  Future<void> _file(BuildContext context) async {
    if (entry.filing != null) {
      await run(() => notebook.fileStewardEntry(binderPath, entry.id));
      return;
    }
    final t = await _pickBox(context, 'File into');
    if (t == null) return;
    await run(
      () => notebook.fileStewardEntry(
        binderPath,
        entry.id,
        page: t.page,
        box: t.box,
      ),
    );
  }

  Future<void> _route(BuildContext context) async {
    final t = await _pickBox(context, 'Route to');
    if (t == null) return;
    await run(
      () =>
          notebook.routeStewardEntry(binderPath, entry.id, t.page, box: t.box),
    );
  }

  // The box a delete request names, confirmed before it is deleted.
  Future<bool> _confirmBoxDelete(BuildContext context, String what) async {
    if (!context.mounted) return false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete box?'),
        content: Text('The steward asks to delete $what.'),
        actions: [
          TextButton(
            key: const ValueKey('steward-delete-cancel'),
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            key: const ValueKey('steward-delete-confirm'),
            style: notedDestructiveButtonStyle(context),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _defer(BuildContext context) async {
    final days = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Defer for'),
        children: [
          for (final d in const [1, 7, 30])
            SimpleDialogOption(
              key: ValueKey('steward-defer-$d'),
              onPressed: () => Navigator.pop(context, d),
              child: Text(d == 1 ? '1 day' : '$d days'),
            ),
        ],
      ),
    );
    if (days == null) return;
    await run(
      () => notebook.deferStewardEntry(
        binderPath,
        entry.id,
        DateTime.now().add(Duration(days: days)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final by = entry.json['by'] is Map
        ? '${(entry.json['by']! as Map)['label'] ?? ''}'
        : '';
    final created = DateTime.tryParse('${entry.json['created'] ?? ''}')
        ?.toLocal();
    final source = '${entry.json['source'] ?? ''}';
    final commitment = '${entry.json['commitment'] ?? ''}';
    final deferred = !entry.isOpenAt(DateTime.now());
    final route = entry.route;
    final isDelete = entry.type == 'delete_request';
    return Padding(
      padding: EdgeInsets.only(top: m.space2),
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border.all(color: scheme.outlineVariant),
          borderRadius: BorderRadius.circular(m.radiusSm),
        ),
        child: Padding(
          padding: EdgeInsets.all(m.space2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: m.space1,
                children: [
                  if (entry.type.isNotEmpty)
                    Chip(
                      label: Text(entry.type),
                      visualDensity: VisualDensity.compact,
                    ),
                  if (commitment.isNotEmpty)
                    Chip(
                      label: Text(commitment),
                      visualDensity: VisualDensity.compact,
                    ),
                  if (deferred)
                    Chip(
                      label: const Text('Deferred'),
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
              if (entry.title.isNotEmpty)
                Text(
                  entry.title,
                  key: ValueKey('steward-entry-${entry.id}-title'),
                  style: text.titleSmall,
                ),
              SizedBox(height: m.space1),
              StewardEntryBody(
                key: ValueKey('steward-entry-${entry.id}-body'),
                entry: entry,
              ),
              SizedBox(height: m.space1),
              Text(
                [
                  if (source.isNotEmpty) source,
                  if (by.isNotEmpty) by,
                  if (created != null) formatDateTime(created),
                  if (route != null)
                    'Routed to ${notebook.pageTitleOf(route.page) ?? 'a page'}',
                  if (entry.filing != null) 'Being filed',
                ].join(' · '),
                style: muted,
              ),
              Wrap(
                spacing: m.space1,
                children: [
                  if (isDelete)
                    TextButton(
                      key: ValueKey('steward-entry-${entry.id}-delete'),
                      onPressed: readOnly
                          ? null
                          : () => run(
                              () => notebook.deleteRequestedFromSettings(
                                binderPath,
                                entry.id,
                                confirmBox: (what) => _confirmBoxDelete(context, what),
                              ),
                            ),
                      child: const Text('Delete…'),
                    )
                  else
                    TextButton(
                      key: ValueKey('steward-entry-${entry.id}-file'),
                      onPressed: readOnly ? null : () => _file(context),
                      child: Text(
                        entry.filing != null ? 'Finish filing' : 'File',
                      ),
                    ),
                  TextButton(
                    key: ValueKey('steward-entry-${entry.id}-route'),
                    onPressed: readOnly ? null : () => _route(context),
                    child: const Text('Route'),
                  ),
                  TextButton(
                    key: ValueKey('steward-entry-${entry.id}-defer'),
                    onPressed: readOnly ? null : () => _defer(context),
                    child: const Text('Defer'),
                  ),
                  TextButton(
                    key: ValueKey('steward-entry-${entry.id}-handled'),
                    onPressed: readOnly
                        ? null
                        : () => run(
                            () => notebook.markStewardEntryHandled(
                              binderPath,
                              entry.id,
                            ),
                          ),
                    child: const Text('Mark handled'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// An inbox entry's body: its markdown through [markdownToNoteBlocks], shown
/// by the note box's read-only view (never as raw markdown).
class StewardEntryBody extends StatefulWidget {
  const StewardEntryBody({super.key, this.entry, this.text, this.bodyId}) : assert(entry != null || (text != null && bodyId != null));

  final StewardEntry? entry;

  /// A markdown text and its id, for an entry that is not a box entry (Inbox.md).
  final String? text;
  final String? bodyId;

  @override
  State<StewardEntryBody> createState() => _StewardEntryBodyState();
}

class _StewardEntryBodyState extends State<StewardEntryBody> {
  double _height = 48;

  @override
  Widget build(BuildContext context) {
    final blocks = markdownToNoteBlocks(widget.text ?? widget.entry!.text);
    final data = NoteData({
      'document': {'type': 'page', 'children': blocks},
    });
    return LayoutBuilder(
      builder: (context, c) {
        final width = c.maxWidth.isFinite ? c.maxWidth : 480.0;
        return SizedBox(
          height: _height,
          child: NoteEditorView(
            editable: false,
            box: _ReadOnlyNote(
              boxId: 'steward-entry-${widget.bodyId ?? widget.entry!.id}',
              data: data,
              bounds: Rect.fromLTWH(0, 0, width, _height),
              onBounds: (r) {
                final h = r.height.clamp(24.0, 320.0);
                if (mounted && (h - _height).abs() > 0.5) {
                  setState(() => _height = h);
                }
              },
            ),
          ),
        );
      },
    );
  }
}

// A read-only note for the inbox: nothing is committed.
final class _ReadOnlyNote implements BoxContext<NoteData> {
  _ReadOnlyNote({
    required this.boxId,
    required this.data,
    required this.bounds,
    required this.onBounds,
  });

  @override
  final String boxId;
  @override
  final NoteData data;
  @override
  final Rect bounds;
  final void Function(Rect) onBounds;

  static final ValueNotifier<BoxFind?> _noFind = ValueNotifier(null);

  @override
  bool get readOnly => true;
  @override
  bool get autoHeight => true;
  @override
  bool get autofocus => false;
  @override
  bool get offscreen => false;
  @override
  AttachmentStore? get attachments => null;
  @override
  ValueListenable<BoxFind?> get find => _noFind;
  @override
  void commit(NoteData data) {}
  @override
  void insertFilesBeside(List<IncomingFile> files) {}
  @override
  void requestBounds(Rect bounds) => onBounds(bounds);
}

/// Connect a steward: a label and an optional expiry, then the Organize code,
/// shown once.
class _StewardConnectDialog extends StatefulWidget {
  const _StewardConnectDialog({
    required this.notebook,
    required this.binderPath,
    required this.guarded,
    this.replacing,
  });

  final Notebook notebook;
  final String binderPath;
  final bool guarded;

  /// The code this one replaces (same steward, boxes and levels), or null.
  final String? replacing;

  @override
  State<_StewardConnectDialog> createState() => _StewardConnectDialogState();
}

class _StewardConnectDialogState extends State<_StewardConnectDialog> {
  final TextEditingController _label = TextEditingController();
  int _days = 0;
  bool _busy = false;
  String? _error;
  String? _code;
  String _codeLabel = '';
  String? _prefill;
  List<String> _alsoRemoved = const [];

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    final label = _label.text.trim();
    if (label.isEmpty || _busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final expires = _days == 0
          ? null
          : DateTime.now().add(Duration(days: _days));
      final from = widget.replacing;
      // The names of the code being replaced, read before it is retired.
      final names = from == null ? const <String>[] : widget.notebook.aiAccess?.aliasNames(from) ?? const <String>[];
      final prefill = names.firstOrNull;
      final code = from == null
          ? await widget.notebook.connectBinderSteward(
              widget.binderPath,
              label,
              expires: expires,
            )
          : await widget.notebook.replaceBinderSteward(
              widget.binderPath,
              from,
              label,
              expires: expires,
            );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _code = code;
        _codeLabel = label;
        _prefill = prefill;
        _alsoRemoved = names.skip(1).toList();
      });
    } on NotebookException catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e.message;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final code = _code;
    return PopScope(
      canPop: code == null && !_busy,
      child: code != null
          ? AiCodeDialog(
              label: _codeLabel,
              code: code,
              keyPrefix: 'steward-code',
              offer: widget.notebook.aiAccess?.aliasOffer(code),
              prefill: _prefill,
              alsoRemoved: _alsoRemoved,
              copyKey: 'steward-code-copy',
              onDone: () {
                _code = null;
                Navigator.pop(context);
              },
            )
          : AlertDialog(
              title: Text(widget.replacing == null ? 'Connect a steward' : 'Replace the code'),
              content: SizedBox(
                width: 440,
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'An Organize code lets an AI create, move and edit pages and boxes in this binder.',
                        style: text.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (widget.guarded) ...[
                        SizedBox(height: m.space2),
                        Text(
                          stewardGuardedText,
                          key: const ValueKey('steward-connect-guarded'),
                          style: text.bodySmall?.copyWith(color: scheme.error),
                        ),
                      ],
                      SizedBox(height: m.space3),
                      TextField(
                        key: const ValueKey('steward-code-label'),
                        controller: _label,
                        autofocus: true,
                        decoration: const InputDecoration(labelText: 'Label'),
                        onChanged: (_) => setState(() {}),
                        onSubmitted: (_) => _create(),
                      ),
                      SizedBox(height: m.space3),
                      Wrap(
                        spacing: m.space2,
                        children: [
                          for (final d in const [0, 1, 7, 30])
                            ChoiceChip(
                              key: ValueKey('steward-code-expiry-$d'),
                              label: Text(
                                d == 0
                                    ? 'No expiry'
                                    : d == 1
                                    ? '1 day'
                                    : '$d days',
                              ),
                              selected: _days == d,
                              onSelected: (_) => setState(() => _days = d),
                            ),
                        ],
                      ),
                      if (_error != null) ...[
                        SizedBox(height: m.space2),
                        Text(
                          _error!,
                          key: const ValueKey('steward-code-error'),
                          style: TextStyle(color: scheme.error),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: _busy ? null : () => Navigator.pop(context),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  key: const ValueKey('steward-code-create'),
                  onPressed: _label.text.trim().isEmpty || _busy
                      ? null
                      : _create,
                  child: const Text('Create code'),
                ),
              ],
            ),
    );
  }
}

/// Boxes and pages the steward made that no longer resolve to it (its code was
/// revoked and not replaced): each can be assigned to the steward again, one
/// box, one page or the whole binder (0249).
class _StewardOrphans extends StatefulWidget {
  const _StewardOrphans({
    required this.notebook,
    required this.binderPath,
    required this.readOnly,
    required this.stamp,
  });

  final Notebook notebook;
  final String binderPath;
  final bool readOnly;

  /// What the scan depends on in the settings: a change scans again.
  final String stamp;

  @override
  State<_StewardOrphans> createState() => _StewardOrphansState();
}

class _StewardOrphansState extends State<_StewardOrphans> {
  // Null until the user asks: the scan reads every page of the binder.
  Future<({List<StewardOrphan> orphans, int unchecked, String? refusal})>? _scan;
  String? _message;
  bool _busy = false;

  @override
  void didUpdateWidget(_StewardOrphans old) {
    super.didUpdateWidget(old);
    if (old.stamp != widget.stamp && _scan != null) {
      _scan = widget.notebook.stewardOrphans(widget.binderPath);
    }
  }

  Future<void> _assign({String? page, String? box}) async {
    if (_busy) return;
    setState(() => _busy = true);
    String message;
    try {
      final r = await widget.notebook.reassignStewardOrphans(
        widget.binderPath,
        page: page,
        box: box,
      );
      message = r.skipped.isEmpty
          ? 'Assigned ${r.assigned}.'
          : 'Assigned ${r.assigned}. Skipped: ${[for (final k in r.skipped) '${widget.notebook.pageTitleOf(k.page) ?? k.page}: ${k.reason}'].join('; ')}';
    } on NotebookException catch (e) {
      message = e.message;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _message = message;
      _scan = widget.notebook.stewardOrphans(widget.binderPath);
    });
  }

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final scan = _scan;
    if (scan == null) {
      return Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          key: const ValueKey('steward-orphans-check'),
          onPressed: () => setState(() {
            _scan = widget.notebook.stewardOrphans(widget.binderPath);
          }),
          child: const Text('Check for boxes with no steward'),
        ),
      );
    }
    return FutureBuilder<({List<StewardOrphan> orphans, int unchecked, String? refusal})>(
      future: scan,
      builder: (context, snap) {
        final o = snap.data;
        final check = Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            key: const ValueKey('steward-orphans-again'),
            onPressed: _busy || snap.connectionState != ConnectionState.done
                ? null
                : () => setState(() {
                    _message = null;
                    _scan = widget.notebook.stewardOrphans(widget.binderPath);
                  }),
            child: const Text('Check again'),
          ),
        );
        if (o == null) {
          return Column(
            key: const ValueKey('steward-orphans'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: m.space3),
              Text(
                snap.hasError ? "Couldn't check: ${snap.error is NotebookException ? (snap.error as NotebookException).message : 'the binder couldn\'t be read now.'}" : 'Checking…',
                key: const ValueKey('steward-orphans-state'),
                style: muted,
              ),
              if (_message != null)
                Text(
                  _message!,
                  key: const ValueKey('steward-assign-result'),
                  style: muted,
                ),
              if (snap.hasError) check,
            ],
          );
        }
        final byPage = <String, List<StewardOrphan>>{};
        for (final x in o.orphans) {
          byPage.putIfAbsent(x.page, () => []).add(x);
        }
        return Column(
          key: const ValueKey('steward-orphans'),
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: m.space3),
            Text(
              'Boxes with no steward',
              style: text.labelMedium?.copyWith(color: scheme.onSurfaceVariant),
            ),
            SizedBox(height: m.space1),
            if (o.orphans.isNotEmpty) ...[
              Text(
                'The code that made these was revoked. Assign them to the steward to use them again.',
                style: muted,
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  key: const ValueKey('steward-assign-all'),
                  onPressed: widget.readOnly || _busy ? null : () => _assign(),
                  child: const Text('Assign all to the steward'),
                ),
              ),
              for (final e in byPage.entries) ...[
                Row(
                  children: [
                    Expanded(
                      child: Text(e.value.first.pageTitle, style: text.bodyMedium),
                    ),
                    TextButton(
                      key: ValueKey('steward-assign-page-${e.key}'),
                      onPressed: widget.readOnly || _busy
                          ? null
                          : () => _assign(page: e.key),
                      child: const Text('Assign to the steward'),
                    ),
                  ],
                ),
                for (final b in e.value)
                  Row(
                    children: [
                      Expanded(child: Text('  ${b.name}', style: muted)),
                      TextButton(
                        key: ValueKey('steward-assign-box-${b.box}'),
                        onPressed: widget.readOnly || _busy
                            ? null
                            : () => _assign(page: b.page, box: b.box),
                        child: const Text('Assign to the steward'),
                      ),
                    ],
                  ),
              ],
            ],
            if (o.orphans.isEmpty)
              Text(
                o.refusal ??
                    (o.unchecked > 0
                        ? "No boxes without a steward found; ${o.unchecked} page(s) couldn't be fully checked."
                        : 'No boxes without a steward'),
                key: const ValueKey('steward-orphans-state'),
                style: muted,
              ),
            if (_message != null)
              Text(
                _message!,
                key: const ValueKey('steward-assign-result'),
                style: muted,
              ),
            check,
          ],
        );
      },
    );
  }
}
