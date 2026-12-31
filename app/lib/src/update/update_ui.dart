// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The update's words on screen: the button's label, Help's "Check for updates"
// and the Settings switch.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedMetrics;
import 'package:url_launcher/url_launcher.dart';

import 'app_update.dart';
import 'update_feed.dart';

/// What the menu bar's button reads; null for no button.
String? updateButtonLabel(AppUpdate update) => update.offered == null
    ? null
    : switch (update.state) {
        UpdateState.downloading => 'Downloading ${update.percent}%',
        UpdateState.restarting => 'Restarting',
        _ => 'Update',
      };

const String checkForUpdatesSentence = 'Asks GitHub for the newest version. Sends no notes, names or ids.';

/// Help's "Check for updates". [launch] replaces the browser in tests.
Future<void> showUpdateCheck(BuildContext context, AppUpdate update, {Future<bool> Function(Uri)? launch}) =>
    showDialog<void>(context: context, builder: (context) => _UpdateCheckDialog(update, launch ?? launchUrl));

class _UpdateCheckDialog extends StatefulWidget {
  const _UpdateCheckDialog(this.update, this.launch);

  final AppUpdate update;
  final Future<bool> Function(Uri) launch;

  @override
  State<_UpdateCheckDialog> createState() => _UpdateCheckDialogState();
}

class _UpdateCheckDialogState extends State<_UpdateCheckDialog> {
  late final Future<UpdateAnswer> _answer = widget.update.checkNow();

  String _text(UpdateAnswer? answer) => switch (answer) {
    null => 'Checking…',
    UpdateAnswer.cannot => "This copy of Noted can't update itself. Get the installer from the releases page.",
    UpdateAnswer.found =>
      'Version ${widget.update.offered?.name} (build ${widget.update.offered?.build}) is available. '
          'Use the Update button at the top of the window.',
    UpdateAnswer.none => 'You have version ${widget.update.installed}. No newer version was found on GitHub.',
    UpdateAnswer.failed => "Couldn't check for updates. Try again later.",
  };

  @override
  Widget build(BuildContext context) => FutureBuilder<UpdateAnswer>(
    future: _answer,
    builder: (context, snapshot) => AlertDialog(
      key: const ValueKey('update-check-dialog'),
      title: const Text('Check for updates'),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_text(snapshot.data), key: const ValueKey('update-check-answer')),
              if (snapshot.data == UpdateAnswer.cannot) const SelectableText(releasesPage),
            ],
          ),
        ),
      ),
      actions: [
        if (snapshot.data == UpdateAnswer.cannot)
          TextButton(
            key: const ValueKey('update-check-releases'),
            onPressed: () => unawaited(widget.launch(Uri.parse(releasesPage))),
            child: const Text('Releases page'),
          ),
        TextButton(
          key: const ValueKey('update-check-close'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    ),
  );
}

/// The Settings switch, as an entry of the settings menu.
PopupMenuEntry<String> checkForUpdatesEntry(BuildContext context, {required String value, required bool on}) {
  final theme = Theme.of(context);
  final m = NotedMetrics.of(context);
  return PopupMenuItem<String>(
    key: const ValueKey('settings-check-updates'),
    value: value,
    child: Semantics(
      toggled: on,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 280),
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: m.space1),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Check for updates'),
                    Text(
                      checkForUpdatesSentence,
                      style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              SizedBox(width: m.space2),
              // The row is the control; the switch only shows its state.
              ExcludeFocus(
                child: IgnorePointer(
                  child: ExcludeSemantics(
                    child: Switch(value: on, onChanged: (_) {}),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
