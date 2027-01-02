// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart'
    show NotedMetrics, NotedTypography;
import 'package:url_launcher/url_launcher.dart';

import 'app_settings.dart';
import 'app_version.dart';
import 'device_storage.dart' show isMobilePlatform;
import 'export/export_flow.dart' show exportWriterFor;
import 'export/export_names.dart' show exportNameMaxBytes;
import 'export/export_roots.dart';
import 'export/export_targets.dart';
import 'export/export_write.dart';
import 'notebook.dart';
import 'problem_log.dart';
import 'problem_report.dart';

/// The file name a saved report is offered.
const String problemReportFileName = 'noted-problem-report.txt';

/// Where a report is attached. It takes no query: nothing of the report goes
/// in the address.
const String problemIssueUrl = 'https://github.com/NDouve/Noted/issues/new';

/// Asks where to save the report; null if cancelled. Tests replace it.
@visibleForTesting
Future<String?> Function(String suggestedName) problemReportSavePicker =
    (suggested) async => (await getSaveLocation(
      suggestedName: suggested,
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Text', extensions: ['txt']),
      ],
      confirmButtonText: 'Save',
    ))?.path;

/// An export writer's message, in the words of a saved report.
@visibleForTesting
String problemReportSaveMessage(String message) => message
    .replaceFirst(RegExp('^Exported '), 'Saved ')
    .replaceAll('Nothing was exported.', 'Nothing was saved.')
    .replaceAll('may have been exported', 'may have been saved')
    .replaceAll('before exporting again', 'before saving again');

/// Opens the issue page in the browser; false if it can't. Tests replace it.
@visibleForTesting
Future<bool> Function(Uri) problemReportOpener = (url) =>
    launchUrl(url, mode: LaunchMode.externalApplication);

/// Help, "Report a problem…": shows the report about this window, to copy or
/// save.
Future<void> showProblemReport(
  BuildContext context, {
  required Notebook notebook,
  required AppSettings? settings,
  required bool microsoftSignIn,
}) {
  final window = MediaQuery.of(context);
  final brightness = Theme.of(context).brightness;
  Future<String> report() async {
    final version = await loadAppVersion();
    final codecs = notebook.modules.codecs;
    final binders = notebook.binders;
    return buildProblemReport(
      ProblemReportFacts(
        version: version?.describe(),
        buildMode: kReleaseMode
            ? 'release'
            : (kProfileMode ? 'profile' : 'debug'),
        operatingSystem: Platform.operatingSystem,
        operatingSystemVersion: Platform.operatingSystemVersion,
        flutterVersion: FlutterVersion.version,
        displayScale: window.devicePixelRatio,
        windowWidth: window.size.width,
        windowHeight: window.size.height,
        brightness: brightness.name,
        settings: settings == null
            ? null
            : (
                theme: settings.theme.value,
                toolbar: settings.toolbar.value,
                contextMenu: settings.contextMenu.name,
                sidebarWidth: settings.sidebarWidth,
                autoLockSeconds: settings.encryptedAutoLock.inSeconds,
                clipboardSeconds: settings.secureClipboardClear.inSeconds,
                pageFolderChanged: settings.defaultPageFolder != null,
                binderFolderChanged: settings.defaultBinderFolder != null,
              ),
        microsoftSignIn: microsoftSignIn,
        // This build's modules only: never a type found in a page.
        modules: [
          for (final c in codecs.codecs)
            (
              typeId: c.typeId,
              dataVersion: c.dataVersion,
              enabled: codecs.isEnabled(c.typeId),
            ),
        ],
        binders: binders.length,
        bindersUnavailable: binders.where((b) => !b.available).length,
        problems: problemLog.problems,
      ),
    );
  }

  final text = report();
  return showDialog<void>(
    context: context,
    builder: (context) => ProblemReportDialog(
      report: text,
      roots: () => exportRefusedRoots(notebook, settings: settings),
    ),
  );
}

class ProblemReportDialog extends StatefulWidget {
  const ProblemReportDialog({
    super.key,
    required this.report,
    required this.roots,
  });

  /// The folders a saved report is never written into, as for an export.
  final List<String> Function() roots;

  /// Built once, so what is shown is what is copied and saved.
  final Future<String> report;

  @override
  State<ProblemReportDialog> createState() => _ProblemReportDialogState();
}

class _ProblemReportDialogState extends State<ProblemReportDialog> {
  final ScrollController _scroll = ScrollController();
  final GlobalKey _statusKey = GlobalKey();
  String? _report;

  // What the last button did, shown under the report.
  String? _status;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    unawaited(
      widget.report.then((r) {
        if (mounted) setState(() => _report = r);
      }),
    );
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _say(String status, {bool failed = false}) {
    if (!mounted) return;
    setState(() {
      _status = status;
      _failed = failed;
    });
    // On a small window the line is below what the dialog shows.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final line = _statusKey.currentContext;
      if (line != null) {
        unawaited(Scrollable.ensureVisible(line, alignment: 1));
      }
    });
  }

  Future<void> _copy(String report) async {
    try {
      await Clipboard.setData(ClipboardData(text: report));
      _say('Copied.');
    } on PlatformException {
      _say("Couldn't copy the report.", failed: true);
    }
  }

  Future<void> _save(String report) async {
    try {
      final path = await problemReportSavePicker(problemReportFileName);
      if (path == null || !mounted) return;
      final name = exportBaseName(path);
      if (utf8.encode(name).length > exportNameMaxBytes) {
        _say('Choose a shorter name.', failed: true);
        return;
      }
      // As an export: never into Noted's folders, never over a file unasked.
      final check = ExportTargetCheck(
        roots: widget.roots,
        sandboxed: Platform.isMacOS,
      );
      if (check.refuses(path)) {
        _say(exportTargetRefusedMessage, failed: true);
        return;
      }
      // Never a page file's name, wherever it is. Windows drops trailing dots
      // and spaces.
      if (name.replaceFirst(RegExp(r'[. ]+$'), '').toLowerCase().endsWith('.canvas')) {
        _say("Choose a name that doesn't end in .canvas.", failed: true);
        return;
      }
      final result = await exportWriterFor(context)
          .write(path, () async => utf8.encode(report));
      final message = result.message;
      if (message == null) return;
      _say(problemReportSaveMessage(message), failed: !result.exported);
    } on Object catch (e) {
      debugPrint('Saving the problem report failed: $e');
      _say("Couldn't save the file.", failed: true);
    }
  }

  Future<void> _openIssuePage() async {
    var opened = false;
    try {
      opened = await problemReportOpener(Uri.parse(problemIssueUrl));
    } on Object catch (e) {
      debugPrint('Opening the issue page failed: $e');
    }
    if (!opened) {
      _say(
        "Couldn't open the browser. The page is $problemIssueUrl",
        failed: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final m = NotedMetrics.of(context);
    final report = _report;
    final height = (MediaQuery.sizeOf(context).height * 0.45).clamp(
      120.0,
      360.0,
    );
    return AlertDialog(
      key: const ValueKey('problem-report-dialog'),
      scrollable: true,
      title: const Text('Report a problem'),
      // Between the buttons when they stack.
      actionsOverflowButtonSpacing: m.space2,
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              // Saving isn't offered on a phone or tablet.
              'Noted never sends this by itself. Read it, then ${isMobilePlatform ? 'copy it' : 'copy or save it'} and add it to your report.',
              style: theme.textTheme.bodyMedium,
            ),
            SizedBox(height: m.space3),
            Container(
              height: height,
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerLowest,
                border: Border.all(color: theme.colorScheme.outline),
                borderRadius: m.borderMd,
              ),
              child: Scrollbar(
                controller: _scroll,
                thumbVisibility: true,
                child: SingleChildScrollView(
                  controller: _scroll,
                  padding: EdgeInsets.all(m.space3),
                  child: SelectableText(
                    report ?? '',
                    key: const ValueKey('problem-report-text'),
                    style: NotedTypography.of(context).small,
                  ),
                ),
              ),
            ),
            if (_status != null)
              Padding(
                key: _statusKey,
                padding: EdgeInsets.only(top: m.space2),
                // Selectable: it can hold the issue page's address.
                child: SelectableText(
                  _status!,
                  key: const ValueKey('problem-report-status'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: _failed
                        ? theme.colorScheme.error
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('problem-report-close'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
        TextButton(
          key: const ValueKey('problem-report-issue'),
          onPressed: _openIssuePage,
          child: const Text('Open the issue page'),
        ),
        if (!isMobilePlatform)
          TextButton(
            key: const ValueKey('problem-report-save'),
            onPressed: report == null ? null : () => unawaited(_save(report)),
            child: const Text('Save…'),
          ),
        FilledButton(
          key: const ValueKey('problem-report-copy'),
          onPressed: report == null ? null : () => unawaited(_copy(report)),
          child: const Text('Copy'),
        ),
      ],
    );
  }
}
