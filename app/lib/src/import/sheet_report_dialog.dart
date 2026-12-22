// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// What one file has that its Sheet box doesn't, a line for each kind.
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
      title: const Text('Not imported as it was'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final (:fileName, :lines) in widget.reports) ...[
                Text(fileName, style: theme.titleSmall),
                const SizedBox(height: 4),
                for (final line in lines)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(line, style: theme.bodyMedium),
                  ),
                const SizedBox(height: 12),
              ],
            ],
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
