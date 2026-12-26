// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedMetrics;
import 'package:noted_core/noted_core.dart';

String _two(int n) => n.toString().padLeft(2, '0');

String _date(DateTime t) {
  final d = t.toLocal();
  return '${d.year}-${_two(d.month)}-${_two(d.day)}';
}

String _dateTime(DateTime t) {
  final d = t.toLocal();
  return '${_date(t)} ${_two(d.hour)}:${_two(d.minute)}';
}

String _sentence(String s) {
  final t = s.replaceAll('_', ' ');
  return t.isEmpty ? t : '${t[0].toUpperCase()}${t.substring(1)}';
}

/// The wording of a code's approval.
String aiApprovalLabel(AiCode c) =>
    c.approved == null ? 'Not approved yet' : 'Approved ${_date(c.approved!)}';

/// The wording of a revoked code. [boxCode] is whether it is an AI box's code.
String aiRevokedLabel(AiCode c, {bool boxCode = true}) =>
    // A code in the box's settings records no time with its tombstone.
    c.revoked == null || (boxCode && isDocumentCode(c)) ? 'Revoked' : 'Revoked ${_date(c.revoked!)}';

/// The wording of a code's role.
String aiRoleLabel(AiCode c) => switch (c.role) {
  AiCodeRole.writer => 'Writer',
  AiCodeRole.reader => 'Reader',
  AiCodeRole.organize => 'Steward',
  null => 'Unknown role',
};

/// One code in a list of connections: label, role, dates, state and Revoke.
/// The caller adds the spacing around the row.
///
/// The widget keys are `[keyPrefix]-code-<id>`, `-expired-`, `-revoke-`,
/// `-facts-`, `-revoked-`, `-copied-` and `-approval-` with the code's id.
class AiCodeRow extends StatelessWidget {
  const AiCodeRow({
    super.key,
    required this.code,
    required this.now,
    required this.keyPrefix,
    required this.onRevoke,
    this.approvalWhenExpired = false,
    this.boxCode = false,
    this.waits = false,
    this.aliases = const [],
    this.onRemoveAlias,
  });

  final AiCode code;
  final DateTime now;
  final String keyPrefix;
  final VoidCallback onRevoke;

  /// Whether an expired code still shows its approval.
  final bool approvalWhenExpired;

  /// Whether this is an AI box's code (the AI box's connections list), as
  /// against a page or binder code. Only a box code can be a copy that grants
  /// nothing (0239) or live in the box's settings.
  final bool boxCode;

  /// Whether the code isn't saved yet, so nothing can use it.
  final bool waits;

  /// The names this code is saved under on this computer (0272), each with
  /// Remove ([onRemoveAlias]). Null [onRemoveAlias]: shown without Remove.
  final List<String> aliases;
  final void Function(String name)? onRemoveAlias;

  @override
  Widget build(BuildContext context) {
    final c = code;
    final p = keyPrefix;
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final revoked = c.isRevoked;
    // The box's record is a copy of the one the code was issued in: the code
    // grants nothing here (0239).
    final copied = boxCode && c.extra[aiCodeCopiedKey] == true;
    final expired = !revoked && c.isExpired(now);
    final muted = text.bodySmall?.copyWith(color: scheme.onSurfaceVariant);
    final facts = [
      aiRoleLabel(c),
      'Created ${_date(c.created)}',
      c.lastUsed == null ? 'Never used' : 'Last used ${_dateTime(c.lastUsed!)}',
      if (c.expires != null && !expired && !revoked) 'Expires ${_date(c.expires!)}',
    ].join(' · ');
    return Column(
      key: ValueKey('$p-code-${c.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.key_rounded, size: m.icon, color: scheme.onSurfaceVariant),
            SizedBox(width: m.space2),
            Expanded(
              child: Text(
                c.label.isEmpty ? 'Unnamed connection' : c.label,
                overflow: TextOverflow.ellipsis,
                style: text.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
              ),
            ),
            if (expired)
              Padding(
                padding: EdgeInsets.only(right: m.space2),
                child: Text('Expired', key: ValueKey('$p-expired-${c.id}'), style: muted),
              ),
            if (!revoked)
              IconButton(
                key: ValueKey('$p-revoke-${c.id}'),
                tooltip: 'Revoke',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.block_rounded, size: m.icon, color: scheme.onSurfaceVariant),
                onPressed: onRevoke,
              ),
          ],
        ),
        Padding(
          padding: EdgeInsets.only(left: m.icon + m.space2),
          child: Text(facts, key: ValueKey('$p-facts-${c.id}'), style: muted),
        ),
        if (revoked)
          Padding(
            padding: EdgeInsets.only(left: m.icon + m.space2),
            child: Text(
              aiRevokedLabel(c, boxCode: boxCode),
              key: ValueKey('$p-revoked-${c.id}'),
              style: muted,
            ),
          )
        else if (copied)
          Padding(
            padding: EdgeInsets.only(left: m.icon + m.space2),
            child: Text('Copied, not active', key: ValueKey('$p-copied-${c.id}'), style: muted),
          )
        else if (waits)
          Padding(
            padding: EdgeInsets.only(left: m.icon + m.space2),
            child: Text("Not saved yet, so it can't be used.", key: ValueKey('$p-waits-${c.id}'), style: muted),
          )
        else if (!expired || approvalWhenExpired)
          Padding(
            padding: EdgeInsets.only(left: m.icon + m.space2),
            child: Text(aiApprovalLabel(c), key: ValueKey('$p-approval-${c.id}'), style: muted),
          ),
        for (final name in aliases)
          Padding(
            padding: EdgeInsets.only(left: m.icon + m.space2),
            child: Row(
              children: [
                Expanded(
                  child: Text('Saved here as "$name"', key: ValueKey('$p-alias-${c.id}-$name'), style: muted),
                ),
                if (onRemoveAlias != null)
                  TextButton(
                    key: ValueKey('$p-alias-remove-${c.id}-$name'),
                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                    onPressed: () async {
                      if (await confirmRemoveAlias(context, name, keyPrefix: p)) onRemoveAlias!(name);
                    },
                    child: const Text('Remove'),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

/// One entry of an activity list: when, what and the result.
///
/// The widget key is `[keyPrefix]-activity-<index>`.
class AiActivityRow extends StatelessWidget {
  const AiActivityRow({
    super.key,
    required this.index,
    required this.entry,
    required this.keyPrefix,
  });

  final int index;
  final AiActivityEntry entry;
  final String keyPrefix;

  @override
  Widget build(BuildContext context) {
    final e = entry;
    final scheme = Theme.of(context).colorScheme;
    final style = Theme.of(context).textTheme.bodySmall;
    final what = [
      e.op == AiActivityOp.approvalMissed ? 'Missed: no answer in time' : _sentence(e.op),
      if (e.app.isNotEmpty) e.app,
      if (e.label.isNotEmpty) e.label,
      if (e.op == AiActivityOp.approvalMissed && e.extra['asked'] is String) e.extra['asked']! as String,
      if (e.extra['closed'] == true) 'while Noted was closed',
      if (e.extra['revoked'] == true) 'code revoked',
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        key: ValueKey('$keyPrefix-activity-$index'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_dateTime(e.time), style: style?.copyWith(color: scheme.onSurfaceVariant)),
          const SizedBox(width: 8),
          Expanded(child: Text(what, style: style)),
          const SizedBox(width: 8),
          Text(
            e.ok ? 'OK' : _sentence(e.result),
            style: style?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// Asks before a saved name of a code is removed (0272). Cancel is the default.
/// The dialog's keys are `[keyPrefix]-alias-remove-cancel` and `-confirm`.
Future<bool> confirmRemoveAlias(BuildContext context, String name, {required String keyPrefix}) async {
  final yes = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('Remove the name?'),
      content: Text('Remove the name "$name"? The AI can no longer use it; the code still works.'),
      actions: [
        TextButton(
          key: ValueKey('$keyPrefix-alias-remove-cancel'),
          autofocus: true,
          onPressed: () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: ValueKey('$keyPrefix-alias-remove-confirm'),
          onPressed: () => Navigator.pop(context, true),
          child: const Text('Remove'),
        ),
      ],
    ),
  );
  return yes == true;
}
