// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// What one file has that its Sheet box or collection doesn't, a line for each kind.
typedef SheetImportReport = ({String fileName, List<String> lines});

/// Shows what didn't come over from the imported files.
Future<void> showSheetReportDialog(BuildContext context, List<SheetImportReport> reports) => showDialog<void>(
  context: context,
  builder: (context) => SheetReportDialog(reports: reports),
);

class SheetReportDialog extends StatefulWidget {
  const SheetReportDialog({super.key, required this.reports});

  final List<SheetImportReport> reports;

  @override
  State<SheetReportDialog> createState() => _SheetReportDialogState();
}

class _SheetReportDialogState extends State<SheetReportDialog> {
  bool _copied = false;
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _copy() async {
    final text = [
      for (final (:fileName, :lines) in widget.reports) [fileName, ...lines].join('\n'),
    ].join('\n\n');
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) setState(() => _copied = true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).textTheme;
    return AlertDialog(
      key: const ValueKey('sheet-report'),
      title: const Text("Some things didn't import"),
      content: SizedBox(
        width: 440,
        // The thumb shows only when the list is longer than the dialog.
        child: Scrollbar(
          controller: _scroll,
          thumbVisibility: true,
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.only(right: 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final (i, (:fileName, :lines)) in widget.reports.indexed) ...[
                  if (i > 0) const SizedBox(height: 16),
                  Text(fileName, style: theme.titleSmall),
                  for (final line in lines)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(line, style: theme.bodyMedium),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('sheet-report-copy'),
          onPressed: () => unawaited(_copy()),
          child: Text(_copied ? 'Copied' : 'Copy list'),
        ),
        FilledButton(
          key: const ValueKey('sheet-report-close'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}
