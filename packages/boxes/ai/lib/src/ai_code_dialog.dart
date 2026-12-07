// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedMetrics;

/// The dialog that shows a new code once, with Copy and Done. The caller keeps
/// the dialog open until [onDone] (see its `PopScope`) and drops the code
/// there.
///
/// The widget keys are [keyPrefix] `-title`, `-note` and `-done`, [keyPrefix]
/// itself for the code, and [copyKey] for Copy.
class AiCodeDialog extends StatefulWidget {
  const AiCodeDialog({
    super.key,
    required this.label,
    required this.code,
    required this.keyPrefix,
    required this.copyKey,
    required this.onDone,
  });

  final String label;
  final String code;
  final String keyPrefix;
  final String copyKey;
  final VoidCallback onDone;

  @override
  State<AiCodeDialog> createState() => _AiCodeDialogState();
}

class _AiCodeDialogState extends State<AiCodeDialog> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (mounted) setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final p = widget.keyPrefix;
    return AlertDialog(
      title: Text('Code for ${widget.label}', key: ValueKey('$p-title')),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: EdgeInsets.all(m.space3),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                border: Border.all(color: scheme.outlineVariant),
                borderRadius: BorderRadius.circular(m.radiusMd),
              ),
              child: SelectableText(
                widget.code,
                key: ValueKey(p),
                style: text.bodyMedium?.copyWith(fontFamily: 'monospace'),
              ),
            ),
            SizedBox(height: m.space2),
            Text(
              'Copy it now: Noted shows it only once. It works only on this computer.',
              key: ValueKey('$p-note'),
              style: text.bodySmall,
            ),
          ],
        ),
      ),
      actions: [
        TextButton.icon(
          key: ValueKey(widget.copyKey),
          onPressed: _copy,
          icon: Icon(
            _copied ? Icons.check_rounded : Icons.copy_rounded,
            size: m.icon,
            color: scheme.onSurfaceVariant,
          ),
          label: Text(_copied ? 'Copied' : 'Copy'),
        ),
        FilledButton(
          key: ValueKey('$p-done'),
          onPressed: widget.onDone,
          child: const Text('Done'),
        ),
      ],
    );
  }
}
