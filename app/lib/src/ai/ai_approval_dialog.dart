// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedMetrics;

import 'ai_link_authority.dart';

/// Shows the question (app, read or write, label; then Allow or Deny) in the app window and
/// returns the answer. Nothing is allowed without a window, so it answers
/// false if there is none. The dialog closes itself when the request stops
/// waiting ([AiApprovalRequest.expired]).
Future<bool> showAiApprovalDialog(GlobalKey<NavigatorState> navigator, AiApprovalRequest request) async {
  final context = navigator.currentContext;
  if (context == null || !context.mounted) return false;
  final answer = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => AiApprovalDialog(request: request),
  );
  return answer ?? false;
}

class AiApprovalDialog extends StatefulWidget {
  const AiApprovalDialog({super.key, required this.request});

  final AiApprovalRequest request;

  @override
  State<AiApprovalDialog> createState() => _AiApprovalDialogState();
}

class _AiApprovalDialogState extends State<AiApprovalDialog> {
  @override
  void initState() {
    super.initState();
    unawaited(
      widget.request.expired.then((_) {
        // Only this dialog's own route, never whatever is on top of it.
        if (!mounted) return;
        final route = ModalRoute.of(context);
        if (route != null) Navigator.of(context).removeRoute(route, false);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.request;
    final space = NotedMetrics.of(context).space3;
    return AlertDialog(
      key: const ValueKey('ai-approval-dialog'),
      title: Text(
        r.writerCodes != null
            ? 'Issue Writer codes to the steward?'
            : r.replaceOthers
            ? 'Allow replacing text you wrote?'
            : r.perWrite
            ? 'Allow this write?'
            : 'Allow this AI connection?',
      ),
      // Capped so the first sentence wraps and the field rows have a width of their own.
      content: Align(
        alignment: Alignment.topLeft,
        heightFactor: 1,
        child: SizedBox(
          width: r.writerCodes != null ? 480 : null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            // Large text or many boxes: the question scrolls, the answers stay.
            // The route's primary scroll view, so Page Up and Page Down reach it
            // from the focused answer.
            child: Scrollbar(
              thumbVisibility: true,
              child: ScrollConfiguration(
                behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
                child: SingleChildScrollView(
                  primary: true,
                  padding: EdgeInsets.only(right: space),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(r.message, key: const ValueKey('ai-approval-message')),
                      if (r.writerCodes != null) ...[
                        SizedBox(height: space),
                        _CodeRows(rows: r.writerCodes!),
                      ],
                      if (r.reachName != null && r.reachName!.isNotEmpty) ...[
                        SizedBox(height: space / 2),
                        // The name on its own line, apart from the sentence, so a
                        // long or odd one can't read as part of it.
                        // Labelled and quoted: the name may be text an AI wrote,
                        // so it must not read as the dialog's own words.
                        Text(
                          'Shown in Noted as: "${r.reachName!}"',
                          key: const ValueKey('ai-approval-reach'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (r.preview != null) ...[
                        SizedBox(height: space),
                        Text(
                          r.preview!,
                          key: const ValueKey('ai-approval-preview'),
                          maxLines: 6,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
      actions: [
        // Both are secondary buttons: Allow is not the heavier choice.
        _FocusOutline(
          key: const ValueKey('ai-approval-deny-focus'),
          child: OutlinedButton(
            key: const ValueKey('ai-approval-deny'),
            // A stray Enter must not allow a request nobody expected.
            autofocus: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Deny'),
          ),
        ),
        OutlinedButton(
          key: const ValueKey('ai-approval-allow'),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Allow'),
        ),
      ],
    );
  }
}

/// The boxes of a request for Writer codes; they scroll with the question.
class _CodeRows extends StatelessWidget {
  const _CodeRows({required this.rows});

  final List<AiWriterCodeRow> rows;

  @override
  Widget build(BuildContext context) {
    final gap = NotedMetrics.of(context).space3 / 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, row) in rows.indexed) ...[
          if (i > 0) SizedBox(height: gap),
          _CodeRow(key: ValueKey('ai-approval-code-row-$i'), row: row),
        ],
      ],
    );
  }
}

/// One box of a request for Writer codes: fixed fields, each on its own line,
/// so text the steward chose (the label) or a page holds (the box's first line,
/// the page's title) can't read as part of Noted's own words.
class _CodeRow extends StatelessWidget {
  const _CodeRow({super.key, required this.row});

  final AiWriterCodeRow row;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall;
    Widget field(String name, String value, {Key? key, bool wrap = false}) => Text.rich(
      key: key,
      TextSpan(
        children: [
          TextSpan(text: '$name: ', style: small?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          TextSpan(text: value, style: small),
        ],
      ),
      maxLines: wrap ? null : 1,
      overflow: wrap ? TextOverflow.visible : TextOverflow.ellipsis,
    );
    return Container(
      padding: EdgeInsets.all(NotedMetrics.of(context).space3 / 2),
      decoration: BoxDecoration(
        border: Border.all(color: theme.colorScheme.outlineVariant),
        borderRadius: NotedMetrics.of(context).borderSm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          field('Box', row.box),
          field('Page', row.page),
          field('Label', row.label),
          field('Saved on this computer as', '"${row.alias}"', key: const ValueKey('writer-code-alias'), wrap: true),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Permission: ', style: small?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
              Chip(
                label: Text(row.permissionText),
                visualDensity: VisualDensity.compact,
                labelStyle: small,
              ),
            ],
          ),
          field('While Noted is closed', row.closedWrites ? 'Writes allowed' : 'No'),
          if (row.replacesWriter) Text('Replaces its current Writer code', style: small),
        ],
      ),
    );
  }
}

/// A 2px accent outline around [child] while it (or a descendant) has focus,
/// shown whatever drove the focus. The default Material focus fill is too
/// faint on a light surface to tell which answer a stray Enter gives, and the
/// dialog puts focus on Deny itself, so the outline is not left to the
/// keyboard-only focus highlight.
class _FocusOutline extends StatefulWidget {
  const _FocusOutline({super.key, required this.child});

  final Widget child;

  @override
  State<_FocusOutline> createState() => _FocusOutlineState();
}

class _FocusOutlineState extends State<_FocusOutline> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (f) => setState(() => _focused = f),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: NotedMetrics.of(context).borderMd,
          border: _focused ? Border.all(color: Theme.of(context).colorScheme.primary, width: 2) : null,
        ),
        child: widget.child,
      ),
    );
  }
}
