// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The update's words on screen: the button's label, Help's "Check for updates"
// the bar's room for them, the failure's snack bar and the Settings rows.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart'
    show MenuCheckMark, NotedMenuHeading, NotedMenuItem, NotedMetrics, NotedTooltip, NotedTypography;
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

/// The Settings section for updates, as an entry of the settings menu.
PopupMenuEntry<String> checkForUpdatesEntry({required String value, required bool on}) => _UpdatesEntry(value, on);

// The menu's own heading and checked row, and the caption under the row.
class _UpdatesEntry extends PopupMenuEntry<String> {
  const _UpdatesEntry(this.value, this.on);

  final String value;
  final bool on;

  @override
  double get height => 120;

  @override
  bool represents(String? value) => value == this.value;

  @override
  State<_UpdatesEntry> createState() => _UpdatesEntryState();
}

class _UpdatesEntryState extends State<_UpdatesEntry> {
  @override
  Widget build(BuildContext context) {
    final m = NotedMetrics.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const NotedMenuHeading('Updates'),
        Semantics(
          toggled: widget.on,
          child: NotedMenuItem<String>(
            key: const ValueKey('settings-check-updates'),
            value: widget.value,
            label: 'Check automatically',
            leading: MenuCheckMark(checked: widget.on),
          ),
        ),
        // Under the row's label: its padding, the check column and the gap.
        Padding(
          padding: EdgeInsets.fromLTRB(10 + m.icon + m.space3, 0, 10, m.space1),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: Text(
              checkForUpdatesSentence,
              style: NotedTypography.of(context).small.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),
        ),
      ],
    );
  }
}

/// How the menu bar's end takes its room: the button's padding and the gap
/// after it, the margin after Details, and whether the button's words give
/// way to the percent (or, restarting, an icon).
class UpdateBarFit {
  const UpdateBarFit({required this.pad, required this.gap, required this.end, this.short = false});

  final double pad;
  final double gap;
  final double end;
  final bool short;
}

/// The fit for [width], which the button shares with the Details toggle when
/// [details] shows: first the bar's slack is given up, then the words.
UpdateBarFit updateBarFit(BuildContext context, AppUpdate update, double width, {required bool details}) {
  final m = NotedMetrics.of(context);
  final style = NotedTypography.of(context).body;
  final scaler = MediaQuery.textScalerOf(context);
  double wide(String text) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      textScaler: scaler,
    )..layout();
    final width = painter.width.ceilToDouble();
    painter.dispose();
    return width;
  }

  final roomy = UpdateBarFit(pad: m.space2, gap: m.space2, end: m.space4);
  final label = updateButtonLabel(update);
  if (label == null) return roomy;
  // Measured at its widest, so that the words don't come and go as it counts.
  final words = update.state == UpdateState.downloading ? 'Downloading 100%' : label;
  final toggle = details ? wide('Details') + 2 * m.space2 : 0.0;
  bool fits(UpdateBarFit fit) => wide(words) + 2 * fit.pad + fit.gap + toggle + (details ? fit.end : 0) <= width;
  final tight = UpdateBarFit(pad: m.space1, gap: m.space1, end: m.space1);
  if (fits(roomy)) return roomy;
  if (fits(tight) || !update.working) return tight;
  return UpdateBarFit(pad: m.space1, gap: m.space1, end: m.space1, short: true);
}

/// What is on the button. In short, the full words stay as tooltip and label.
Widget updateButtonContent(BuildContext context, AppUpdate update, UpdateBarFit fit) {
  final label = updateButtonLabel(update)!;
  if (!fit.short) return Text(label, maxLines: 1, softWrap: false);
  return NotedTooltip(
    message: label,
    excludeFromSemantics: true,
    child: update.state == UpdateState.downloading
        ? Text('${update.percent}%', semanticsLabel: label, maxLines: 1, softWrap: false)
        : Icon(Icons.restart_alt_rounded, size: NotedMetrics.of(context).icon, semanticLabel: label),
  );
}

/// The sentence of an update that didn't happen, as a snack bar that stays
/// until it is closed or the button is clicked again.
class UpdateNoticeBar {
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _bar;

  void changed(ScaffoldMessengerState? messenger, AppUpdate update) {
    // The AI server's one sentence, after an update.
    final refresh = messenger == null ? null : update.oldCopies.takeNotice();
    if (refresh != null) {
      messenger!.showSnackBar(SnackBar(content: Text(refresh), persist: true, showCloseIcon: true));
    }
    // A new click empties the message.
    if (update.message.isEmpty) {
      _bar?.close();
      _bar = null;
    }
    final message = update.takeNotice();
    if (message == null || messenger == null) return;
    messenger.hideCurrentSnackBar();
    final bar = messenger.showSnackBar(SnackBar(content: Text(message), persist: true, showCloseIcon: true));
    _bar = bar;
    bar.closed.whenComplete(() {
      if (identical(_bar, bar)) _bar = null;
    });
  }
}
