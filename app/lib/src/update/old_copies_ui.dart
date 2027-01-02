// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Old copies on screen: the band, the dialog and Help's command.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show Command, NotedMetrics, NotedTypography, isNarrowLayout;

import '../app_commands.dart';
import '../device_storage.dart' show isMobilePlatform;
import '../notebook.dart';
import 'app_update.dart';
import 'old_copies.dart';
import 'update_run.dart' show parentOf;

const String oldCopiesOffer = 'There is another copy of Noted on this PC.';
const String oldOpensOffer = 'Something on this PC opens another copy of Noted.';

/// What the button does, by whether a copy is listed: a shortcut's target
/// alone (a build folder, say) is never removed.
String oldCopiesPromise({required bool copies}) => copies
    ? 'Shortcuts and page files will open this Noted. '
          'The copies under "Other copies" are removed; your own files in them stay.'
    : 'Shortcuts and page files will open this Noted. No copy is removed.';

/// Why something is left, in the dialog's words.
String oldCopyWhy(String why) => switch (why) {
  'open' => 'Left because it is open. Close it and try again.',
  'link' => 'Left because it has a link in it.',
  'files' => 'The old copy is removed. Your files in this folder stay.',
  'readonly' => 'Read-only files in it stay.',
  'opened' => 'Left because something still opens it.',
  _ => "Noted couldn't change it.",
};

String? _noteText(OldCopiesNote note, {required bool listed}) => switch (note) {
  OldCopiesNote.none => null,
  OldCopiesNote.changed when !listed => "The list had changed, so nothing was done, and Noted couldn't look again.",
  OldCopiesNote.changed => 'The list had changed, so nothing was done. This is the list as it is now.',
  OldCopiesNote.busy => 'A Noted setup or uninstall is running, so nothing was changed. Try again later.',
  OldCopiesNote.failed => "Noted couldn't do this. Nothing was changed.",
  OldCopiesNote.unfinished =>
    "Noted didn't hear whether this finished. Open this again from the Help menu in a few minutes.",
};

String _openName(OldOpen open) => switch (open.where) {
  'desktop' => 'Shortcut "${open.name}" on the desktop',
  'startmenu' => 'Shortcut "${open.name}" in the Start menu',
  'startup' => 'Shortcut "${open.name}" in the Startup folder',
  'taskbar' => 'Shortcut "${open.name}" on the taskbar',
  _ => 'In File Explorer: ${open.name}',
};

/// Help's "Old copies of Noted…".
Command oldCopiesCommand(BuildContext context, OldCopies copies) => Command(
  id: AppCommands.helpOldCopies,
  label: 'Old copies of Noted…',
  icon: Icons.folder_copy_outlined,
  invoke: () => showOldCopies(context, copies, look: true),
);

/// The dialog; closing it answers the band. [look] lists again, unless a move
/// or its result is still to be shown.
Future<void> showOldCopies(BuildContext context, OldCopies copies, {bool look = false}) async {
  if (look && !copies.kept) unawaited(copies.look());
  await showDialog<void>(context: context, builder: (context) => _OldCopiesDialog(copies));
  copies.answered();
}

/// The band over the page. Not with the first-start offer, a failed load or an
/// update under way, and it takes no focus.
class OldCopiesBand extends StatelessWidget {
  const OldCopiesBand({super.key, required this.notebook, required this.update});

  final Notebook notebook;
  final AppUpdate update;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([update, update.oldCopies, update.settings, notebook]),
    builder: (context, _) {
      final copies = update.oldCopies;
      if (isMobilePlatform ||
          !copies.offer ||
          update.settings.gettingStartedOfferPending ||
          notebook.loadError != null ||
          update.working) {
        return const SizedBox.shrink();
      }
      final m = NotedMetrics.of(context);
      final scheme = Theme.of(context).colorScheme;
      final side = isNarrowLayout(context) ? m.space3 : m.space8;
      return ColoredBox(
        color: scheme.surfaceContainerLowest,
        child: Padding(
          padding: EdgeInsets.fromLTRB(side, m.space2, side, m.space2),
          child: DecoratedBox(
            key: const ValueKey('old-copies-band'),
            decoration: BoxDecoration(
              color: scheme.surface,
              border: Border.all(color: scheme.outline),
              borderRadius: m.borderLg,
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: m.space3, vertical: m.space2),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: m.space3,
                runSpacing: m.space2,
                children: [
                  Text(
                    copies.found!.copies.isEmpty ? oldOpensOffer : oldCopiesOffer,
                    style: NotedTypography.of(context).body.copyWith(color: scheme.onSurface),
                  ),
                  Wrap(
                    spacing: m.space2,
                    runSpacing: m.space2,
                    children: [
                      OutlinedButton(
                        key: const ValueKey('old-copies-show'),
                        onPressed: () => unawaited(showOldCopies(context, copies)),
                        child: const Text('Show'),
                      ),
                      TextButton(
                        key: const ValueKey('old-copies-not-now'),
                        onPressed: copies.answered,
                        child: const Text('Not now'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _OldCopiesDialog extends StatelessWidget {
  const _OldCopiesDialog(this.copies);

  final OldCopies copies;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: copies,
    builder: (context, _) {
      final m = NotedMetrics.of(context);
      final type = NotedTypography.of(context);
      final muted = Theme.of(context).colorScheme.onSurfaceVariant;
      final found = copies.found;
      final outcome = copies.outcome;
      final canMove = !copies.looking && outcome == null && found != null && !found.isEmpty;
      Widget heading(String text) => Padding(
        padding: EdgeInsets.only(top: m.space4, bottom: m.space1),
        child: Text(text, style: type.small.copyWith(color: muted)),
      );
      // A thing, and what is true of it under it.
      Widget entry(String first, String second) => Padding(
        padding: EdgeInsets.only(bottom: m.space2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(first),
            Text(second, style: type.small.copyWith(color: muted)),
          ],
        ),
      );
      final List<Widget> body;
      if (copies.looking) {
        body = [const Text('Looking…')];
      } else if (outcome != null) {
        body = [
          if (outcome.moved.isNotEmpty) ...[
            heading('Now opens this Noted'),
            for (final o in outcome.moved) entry(_openName(o), 'Opened ${parentOf(o.target)} before'),
          ],
          if (outcome.removed.isNotEmpty) ...[heading('Removed'), for (final path in outcome.removed) Text(path)],
          if (outcome.left.isNotEmpty) ...[
            heading('Left'),
            for (final left in outcome.left) entry(left.path, oldCopyWhy(left.why)),
          ],
          if (outcome.moved.isEmpty && outcome.removed.isEmpty && outcome.left.isEmpty)
            const Text('Nothing needed changing.'),
        ];
      } else if (found == null) {
        body = [if (copies.note == OldCopiesNote.none) const Text("Noted couldn't look for other copies.")];
      } else if (found.isEmpty) {
        body = [const Text('No other copy was found.')];
      } else {
        body = [
          if (found.copies.isNotEmpty) ...[
            heading('Other copies'),
            for (final path in found.copies)
              Padding(
                padding: EdgeInsets.only(bottom: m.space2),
                child: Text(path),
              ),
          ],
          if (found.opens.isNotEmpty) ...[
            heading('Opening another copy'),
            for (final o in found.opens) entry(_openName(o), parentOf(o.target)),
          ],
          SizedBox(height: m.space2),
          Text(oldCopiesPromise(copies: found.copies.isNotEmpty)),
        ];
      }
      final note = _noteText(copies.note, listed: found != null);
      return AlertDialog(
        key: const ValueKey('old-copies-dialog'),
        scrollable: true,
        actionsOverflowButtonSpacing: m.space2,
        title: const Text('Old copies of Noted'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (note != null) Text(note, key: const ValueKey('old-copies-note')),
              ...body,
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('old-copies-close'),
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
          if (canMove)
            FilledButton(
              key: const ValueKey('old-copies-move'),
              // Busy, it can't be clicked but is still to be read.
              style: FilledButton.styleFrom(disabledForegroundColor: muted),
              onPressed: copies.moving ? null : () => unawaited(copies.move()),
              child: Text(copies.moving ? 'Working…' : 'Use only this one'),
            ),
        ],
      );
    },
  );
}
