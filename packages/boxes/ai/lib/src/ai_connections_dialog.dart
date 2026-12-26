// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart'
    show NotedMetrics, ScrollCue, notedDestructiveButtonStyle;
import 'package:noted_core/noted_core.dart';

import 'ai_box_access.dart';
import 'ai_code_rows.dart';
import 'ai_focus_ring.dart';

/// Box header → connections: the box's codes (approved or not), the Writer
/// permission, the Ask before each write and closed-app write switches, and
/// the activity list.
Future<void> showAiConnectionsDialog(
  BuildContext context,
  AiBoxAccess access,
  String boxId,
) {
  return showDialog<void>(
    context: context,
    builder: (context) => AiConnectionsDialog(access: access, boxId: boxId),
  );
}

/// The most activity entries listed (newest first).
const int aiActivityShown = 100;

/// The name of a Writer permission choice and its one-line explanation.
(String, String) aiPermissionText(AiWriterPermission p) => switch (p) {
  AiWriterPermission.append => (
    'Append only',
    'The AI can add text at the end of this box.',
  ),
  AiWriterPermission.edit => (
    'Edit',
    'Append, and change text the AI wrote itself.',
  ),
  AiWriterPermission.full => (
    'Full',
    'Also replace the whole box and delete its text.',
  ),
};

class AiConnectionsDialog extends StatefulWidget {
  const AiConnectionsDialog({super.key, required this.access, required this.boxId, this.error});

  final AiBoxAccess access;
  final String boxId;

  /// Why a change made before could not be made, or isn't saved.
  final String? error;

  @override
  State<AiConnectionsDialog> createState() => _AiConnectionsDialogState();
}

class _AiConnectionsDialogState extends State<AiConnectionsDialog> {
  AiBoxAccess get access => widget.access;
  String get boxId => widget.boxId;

  // Why the last change could not be made, for the user.
  late String? _error = widget.error;

  /// Runs a change of the store; a failure shows in the panel (a generic
  /// message, never a path).
  Future<void> _run(Future<void> Function() change) async {
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    bool open() => mounted && (route?.isActive ?? true);
    try {
      await change();
      if (open() && _error != null) setState(() => _error = null);
    } catch (e) {
      final error = switch (e) {
        StateError(:final message) || AiBoxAccessException(:final message) => message,
        _ => 'Could not save the change.',
      };
      if (open()) {
        setState(() => _error = error);
      } else if (navigator.mounted) {
        // Closed meanwhile: it is told all the same.
        await showDialog<void>(
          context: navigator.context,
          builder: (context) => AiConnectionsDialog(access: access, boxId: boxId, error: error),
        );
      }
    }
  }

  Future<void> _revoke(BuildContext context, AiCode c) async {
    final label = c.label.isEmpty ? 'this connection' : c.label;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Revoke $label?'),
        content: const Text('This chat can no longer read or write this box.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          OutlinedButton(
            key: const ValueKey('ai-revoke-confirm'),
            style: notedDestructiveButtonStyle(context),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Revoke'),
          ),
        ],
      ),
    );
    if (ok ?? false) await _run(() => access.revoke(c.id));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Connections'),
      content: SizedBox(
        width: 520,
        child: ListenableBuilder(
          listenable: access,
          builder: (context, _) => ScrollCue(cueKey: const ValueKey('ai-scroll-cue'), child: _body(context)),
        ),
      ),
      actions: [
        FilledButton(
          key: const ValueKey('ai-connections-close'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }

  Widget _body(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final now = DateTime.now();
    final codes = access.connections(boxId);
    final activity = access.activity(boxId).reversed.take(aiActivityShown).toList();
    final problem = access.problem;
    // While a change that lets more in waits for its save, the others are off.
    final waiting = access.waiting(boxId);
    final closed = access.closedWrites(boxId);
    final ask = access.askBeforeWrite(boxId);
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (problem != null) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.error_outline_rounded, size: m.icon, color: scheme.onSurfaceVariant),
              SizedBox(width: m.space2),
              Expanded(
                child: Text(
                  problem,
                  key: const ValueKey('ai-problem'),
                  style: text.bodySmall?.copyWith(color: scheme.error),
                ),
              ),
            ],
          ),
          SizedBox(height: m.space3),
        ],
        if (_error != null) ...[
          Text(
            _error!,
            key: const ValueKey('ai-change-error'),
            style: text.bodySmall?.copyWith(color: scheme.error),
          ),
          SizedBox(height: m.space3),
        ],
        if (waiting != null) ...[
          Text(waiting, key: const ValueKey('ai-waiting'), style: text.bodySmall),
          SizedBox(height: m.space3),
        ],
        if (codes.isEmpty)
          Text(
            'No chats are connected to this box yet. '
            'Use Connect a chat in the box header.',
            key: const ValueKey('ai-no-codes'),
            style: muted,
          )
        else
          for (final c in codes)
            Padding(
              padding: EdgeInsets.only(bottom: m.space3),
              child: AiCodeRow(
                code: c,
                now: now,
                keyPrefix: 'ai',
                boxCode: true,
                onRevoke: () => _revoke(context, c),
                aliases: access.aliasNames(c.id),
                onRemoveAlias: (name) => _run(() async {
                  final why = await access.removeAlias(name, c.id);
                  if (why != null) throw StateError(why);
                }),
              ),
            ),
        SizedBox(height: m.space2),
        _permission(context, waits: waiting != null),
        SizedBox(height: m.space2),
        FocusVisibleRing(
          child: SwitchListTile(
            key: const ValueKey('ai-ask-switch'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Ask before each write'),
            subtitle: Text(
              'Noted asks you to allow every write to this box.',
              style: muted,
            ),
            value: ask,
            onChanged: ask && waiting != null ? null : (v) => _run(() async {
              // Turning Ask on also turns closed-app writes off, so turning
              // Ask off later doesn't silently bring them back.
              // Both at once: a save that hangs holds up neither, and Ask says
              // whether the page was saved.
              if (v) access.setClosedWrites(boxId, false).ignore();
              await access.setAskBeforeWrite(boxId, v);
            }),
          ),
        ),
        FocusVisibleRing(
          child: SwitchListTile(
            key: const ValueKey('ai-closed-switch'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Allow writes while Noted is closed (no approval)'),
            subtitle: Text(
              ask
                  ? 'Not available while Ask before each write is on.'
                  : 'While Noted is closed, the AI writes without asking you, '
                        'within the Writer permission above.',
              key: const ValueKey('ai-closed-note'),
              style: ask ? muted : muted?.copyWith(color: scheme.error),
            ),
            value: closed,
            onChanged: ask || (waiting != null && !closed) ? null : (v) => _run(() => access.setClosedWrites(boxId, v)),
          ),
        ),
        SizedBox(height: m.space2),
        Text('Activity', style: text.titleSmall),
        SizedBox(height: m.space1),
        if (activity.isEmpty)
          Text('Nothing yet.', key: const ValueKey('ai-no-activity'), style: muted)
        else
          for (var i = 0; i < activity.length; i++)
            AiActivityRow(index: i, entry: activity[i], keyPrefix: 'ai'),
      ],
    );
  }

  Widget _permission(BuildContext context, {required bool waits}) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final current = access.writerPermission(boxId);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Writer permission', style: text.titleSmall),
        for (final p in AiWriterPermission.values)
          MergeSemantics(
            child: Semantics(
              inMutuallyExclusiveGroup: true,
              checked: p == current,
              child: FocusVisibleRing(
                child: ListTile(
                  key: ValueKey('ai-permission-${p.wire}'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    p == current
                        ? Icons.radio_button_checked_rounded
                        : Icons.radio_button_unchecked_rounded,
                    size: m.icon,
                    color: scheme.onSurfaceVariant,
                  ),
                  title: Text(aiPermissionText(p).$1),
                  subtitle: Text(aiPermissionText(p).$2, style: muted),
                  enabled: !waits || p.index <= current.index,
                  onTap: () => _run(() => access.setWriterPermission(boxId, p)),
                ),
              ),
            ),
          ),
        if (current == AiWriterPermission.edit)
          Padding(
            padding: EdgeInsets.only(top: m.space1),
            child: Text(
              "Text the AI wrote stays the AI's even if you bold or tick it, "
              'so the AI may replace it. Once you change a block\'s words or '
              'type, it is yours and the AI can\'t replace it.',
              key: const ValueKey('ai-permission-edit-note'),
              style: muted,
            ),
          ),
      ],
    );
  }
}
