// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart'
    show NotedMetrics, notedDestructiveButtonStyle;
import 'package:noted_core/noted_core.dart';

import 'ai_box_access.dart';
import 'ai_code_rows.dart';
import 'ai_dialog_body.dart';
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
  const AiConnectionsDialog({super.key, required this.access, required this.boxId, this.error, this.about});

  final AiBoxAccess access;
  final String boxId;

  /// Why a change made before could not be made, or isn't saved.
  final String? error;

  /// The change [error] is about.
  final String? about;

  @override
  State<AiConnectionsDialog> createState() => _AiConnectionsDialogState();
}

class _AiConnectionsDialogState extends State<AiConnectionsDialog> {
  AiBoxAccess get access => widget.access;
  String get boxId => widget.boxId;

  // Why the last change could not be made, for the user, and the change; before
  // it, those of changes begun before it that ended after it.
  late List<({String? about, String text})> _errors = [
    if (widget.error case final e?) (about: widget.about, text: e),
  ];

  // The changes begun.
  int _runs = 0;

  /// Runs a change of the store; a failure shows in the panel (a generic
  /// message, never a path), under what the change was [about].
  Future<void> _run(String about, Future<void> Function() change) async {
    final navigator = Navigator.of(context);
    final route = ModalRoute.of(context);
    bool open() => mounted && (route?.isActive ?? true);
    final run = ++_runs;
    try {
      await change();
      // What was said of a later change stays.
      if (open() && run == _runs && _errors.isNotEmpty) setState(() => _errors = const []);
    } catch (e) {
      final error = switch (e) {
        StateError(:final message) || AiBoxAccessException(:final message) => message,
        _ => 'Could not save the change.',
      };
      if (open()) {
        setState(() => _errors = [(about: about, text: error), if (run != _runs) ..._errors]);
      } else if (navigator.mounted) {
        // Closed meanwhile: it is told all the same.
        await showDialog<void>(
          context: navigator.context,
          builder: (context) => AiConnectionsDialog(access: access, boxId: boxId, error: error, about: about),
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
    if (ok ?? false) await _run('Revoke $label', () => access.revoke(c.id));
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Connections'),
      content: SizedBox(
        width: 520,
        child: ListenableBuilder(
          listenable: access,
          builder: (context, _) => AiDialogBody(
            cueKey: const ValueKey('ai-scroll-cue'),
            messages: [
              if (access.problem case final p?) (key: 'ai-problem', about: null, text: p, isError: true),
              for (final (i, e) in _errors.indexed)
                (key: i == _errors.length - 1 ? 'ai-change-error' : 'ai-change-error-$i', about: e.about, text: e.text, isError: true),
              if (access.waiting(boxId) case final w?) (key: 'ai-waiting', about: null, text: w, isError: false),
            ],
            child: _body(context),
          ),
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
    final unsaved = access.unsaved(boxId);
    // While a change that lets more in waits for its save, the others are off.
    final waiting = access.waiting(boxId);
    final closed = access.closedWrites(boxId);
    final ask = access.askBeforeWrite(boxId);
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
                waits: unsaved.codes.contains(c.id),
                onRevoke: () => _revoke(context, c),
                aliases: access.aliasNames(c.id),
                onRemoveAlias: (name) => _run('Remove "$name"', () async {
                  final why = await access.removeAlias(name, c.id);
                  if (why != null) throw StateError(why);
                }),
              ),
            ),
        SizedBox(height: m.space2),
        _permission(context, waits: waiting != null, unsaved: unsaved.permission),
        SizedBox(height: m.space2),
        FocusVisibleRing(
          child: SwitchListTile(
            key: const ValueKey('ai-ask-switch'),
            contentPadding: EdgeInsets.zero,
            title: _title('Ask before each write', unsaved.ask),
            subtitle: _note(
              Text(
                'Noted asks you to allow every write to this box.',
                style: muted,
              ),
              'ask',
              _standing(unsaved.ask) ?? (ask && waiting != null ? 'It can be turned off once the last change is saved.' : null),
            ),
            value: ask,
            onChanged: ask && waiting != null ? null : (v) => _run('Ask before each write', () async {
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
            title: _title('Allow writes while Noted is closed (no approval)', unsaved.closed),
            subtitle: _note(
              Text(
                ask
                    ? 'Not available while Ask before each write is on.'
                    : 'While Noted is closed, the AI writes without asking you, '
                          'within the Writer permission above.',
                key: const ValueKey('ai-closed-note'),
                style: ask ? muted : muted?.copyWith(color: scheme.error),
              ),
              'closed',
              _standing(unsaved.closed) ?? (!ask && !closed && waiting != null ? 'It can be turned on once the last change is saved.' : null),
            ),
            value: closed,
            onChanged: ask || (waiting != null && !closed) ? null : (v) => _run('Allow writes while Noted is closed', () => access.setClosedWrites(boxId, v)),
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

  // A control's title, which says it while its choice is being saved.
  Widget _title(String title, AiUnsaved? unsaved) => unsaved != AiUnsaved.saving
      ? Text(title)
      : Text.rich(
          TextSpan(
            text: '$title  ',
            children: [
              TextSpan(
                text: AiUnsaved.saving.text,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        );

  // How a choice stands, for the note under its control.
  String? _standing(AiUnsaved? unsaved) => unsaved == AiUnsaved.saving ? null : unsaved?.text;

  // What a setting says of itself, with [note] on how it stands now under it.
  Widget _note(Widget text, String setting, String? note) => note == null
      ? text
      : Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            text,
            Text(note, key: ValueKey('ai-note-$setting'), style: Theme.of(context).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600)),
          ],
        );

  Widget _permission(BuildContext context, {required bool waits, AiUnsaved? unsaved}) {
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
                  title: _title(aiPermissionText(p).$1, p == current ? unsaved : null),
                  subtitle: _note(
                    Text(aiPermissionText(p).$2, style: muted),
                    p.wire,
                    p == current
                        ? _standing(unsaved)
                        : waits && p.index > current.index
                        ? 'It can be chosen once the last change is saved.'
                        : null,
                  ),
                  enabled: !waits || p.index <= current.index,
                  onTap: () => _run('Writer permission: ${aiPermissionText(p).$1}', () => access.setWriterPermission(boxId, p)),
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
