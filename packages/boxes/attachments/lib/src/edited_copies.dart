// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'attachment_codecs.dart';
import 'attachment_io.dart';
import 'attachment_ref.dart';
import 'file_module.dart' show newFileBoxSize;
import 'files_on_page.dart';

/// The label of the button that lists [count] copies edited in another app.
String editedCopiesLabel(int count) =>
    count == 1 ? '1 edited copy, not imported' : '$count edited copies, not imported';

/// [editedCopiesLabel] where there is no room for it.
String editedCopiesShortLabel(int count) => '$count not imported';

/// Shown when another file box got the edit's bytes before it was imported.
const String importCopyOnPageNotice = 'This edit is already on the page.';

/// Shown when the page or the file box changed while a copy was imported.
const String importCopyStoppedNotice =
    'The import stopped: the page or the box changed. The edited copy was kept.';

/// Shown when an edited copy could not be read as it was listed.
const String importCopyChangedNotice =
    'The edited copy changed or could not be read, so it was not imported. It was kept; try again in a moment.';

/// Shown when the page could not store an edited copy.
const String importCopyFailedNotice =
    'The edited copy could not be stored on this page. It was kept.';

/// What a working copy is made from, and opened, for [ref] in box [boxId]; null
/// for a file that can't be opened (its data is damaged, or a name or hash is
/// not one or not the box's).
CopySource? copySourceOf(AttachmentRef ref, String boxId) {
  final file = ref.file;
  if (ref.isDamaged || !isContentHash(ref.hash)) return null;
  if (!ref.isEmbedded && (file == null || !isAttachmentFileName(file) || namedByOtherHash(ref))) return null;
  return CopySource(
    boxId: boxId,
    name: ref.name,
    hash: ref.hash,
    size: ref.size,
    fileName: ref.isEmbedded ? null : file,
    bytes: ref.bytes,
  );
}

/// What the working copies of [ref] in box [boxId] are found by: also of a file
/// that can't be opened (any more), so its edits aren't lost with it. Nothing
/// is opened from it: it names no file and has no bytes. Null without a hash.
CopySource? editsSourceOf(AttachmentRef ref, String boxId) =>
    isContentHash(ref.hash) ? CopySource(boxId: boxId, name: ref.name, hash: ref.hash, size: ref.size) : null;

/// A small text button for the line under a file's name, as high as the text
/// it stands in for. Where [label] doesn't fit, [short] is shown; [label] then
/// stays the tooltip and what a screen reader says.
class FileLineButton extends StatelessWidget {
  const FileLineButton({super.key, required this.label, this.short, required this.onPressed});

  final String label;
  final String? short;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final side = NotedMetrics.of(context).space2;
    final style = NotedTypography.of(context).small;
    Widget button(String shown) => TextButton(
      style: TextButton.styleFrom(
        padding: EdgeInsets.symmetric(horizontal: side),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        foregroundColor: Theme.of(context).colorScheme.primary,
        textStyle: style,
      ),
      onPressed: onPressed,
      child: Text(shown, semanticsLabel: label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
    final short = this.short;
    if (short == null) return button(label);
    return NotedTooltip(
      message: label,
      excludeFromSemantics: true,
      child: LayoutBuilder(
        builder: (context, box) =>
            button(_fits(context, label, style, box.maxWidth - 2 * side) ? label : short),
      ),
    );
  }
}

// Whether [text] in [style] fits on one line of [width].
bool _fits(BuildContext context, String text, TextStyle style, double width) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: DefaultTextStyle.of(context).style.merge(style)),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final fits = painter.width <= width;
  painter.dispose();
  return fits;
}

// A file name on one line, with all of it as the tooltip when it is cut off.
class _FileName extends StatelessWidget {
  const _FileName(this.name, {required this.style});

  final String name;
  final TextStyle style;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final text = Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
      return _fits(context, name, style, box.maxWidth) ? text : NotedTooltip(message: name, child: text);
    },
  );
}

// When each copy was saved, to the second where two show the same minute.
List<String> _savedAt(BuildContext context, List<CopyEdit> edits) {
  final l = MaterialLocalizations.of(context);
  final day = MediaQuery.alwaysUse24HourFormatOf(context);
  String at(DateTime t, {bool seconds = false}) {
    var time = l.formatTimeOfDay(TimeOfDay.fromDateTime(t), alwaysUse24HourFormat: day);
    // After the minutes, before any AM or PM.
    if (seconds) {
      final s = t.second.toString().padLeft(2, '0');
      time = time.replaceFirstMapped(RegExp(r'\d(?=\D*$)'), (m) => '${m[0]}:$s');
    }
    return '${l.formatShortDate(t)}, $time';
  }

  final times = [for (final e in edits) e.modified?.toLocal()];
  final minutes = [for (final t in times) t == null ? '' : at(t)];
  return [
    for (final (i, t) in times.indexed)
      t == null ? '' : at(t, seconds: minutes.where((m) => m == minutes[i]).length > 1),
  ];
}

/// Lists the edited copies [edits] of the file [name]. Answers the one to
/// import, or null; only listed when [canImport] is false (a read-only page).
Future<CopyEdit?> showEditedCopies(
  BuildContext context, {
  required String name,
  required List<CopyEdit> edits,
  required bool canImport,
}) => showDialog<CopyEdit>(
  context: context,
  useRootNavigator: true,
  builder: (context) {
    final m = NotedMetrics.of(context);
    final type = NotedTypography.of(context);
    final saved = _savedAt(context, edits);
    // All of it: a name is cut off only where it doesn't fit.
    String full(String name) => cleanNameForDisplay(name, maxLength: 1 << 20);
    final shown = cleanNameForDisplay(name);
    final intro = Text(
      '"$shown" was saved in another app. The file on this page has not changed.',
      style: type.body,
    );
    return AlertDialog(
      key: const ValueKey('edited-copies-dialog'),
      title: const Text('Edited copies'),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (shown == full(name)) intro else NotedTooltip(message: full(name), child: intro),
            SizedBox(height: m.space2),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final (i, e) in edits.indexed)
                    Padding(
                      key: ValueKey('edited-copy-${e.id}'),
                      padding: EdgeInsets.symmetric(vertical: m.space1),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _FileName(full(e.name ?? name), style: type.body),
                                Text(
                                  [if (saved[i].isNotEmpty) saved[i], formatByteSize(e.length ?? 0)].join(' · '),
                                  overflow: TextOverflow.ellipsis,
                                  style: type.body,
                                ),
                              ],
                            ),
                          ),
                          if (canImport)
                            // Large text wraps here: half the width stays the name's.
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 240),
                              child: TextButton(
                                key: ValueKey('import-copy-${e.id}'),
                                onPressed: () => Navigator.pop(context, e),
                                child: const Text('Import as new version', textAlign: TextAlign.center),
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('edited-copies-close'),
          autofocus: true,
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  },
);

/// The page and the file box an edited copy is imported from, as they were
/// when the user was shown its copies. Whatever is imported later goes beside
/// that box only while it is still the same.
final class EditImport {
  EditImport._(this._canvas, this._target, this._store, this._source, this._from, this._asShown);

  /// Takes box [source] is from on [canvas]'s page, where it shows [ref]. Null
  /// on a page that can't be changed.
  static EditImport? capture(
    PageCanvasState canvas,
    WorkingCopyStore store,
    CopySource source,
    AttachmentRef ref,
  ) {
    final target = canvas.captureImportTarget(null);
    if (target == null) return null;
    final c = canvas.controller;
    final n = c.page.node(source.boxId);
    final from = n is BoxRecord && !c.disallowedTypes.contains(n.typeId) ? n : null;
    // The page may be a frame ahead of what the box shows. A box of a newer
    // version, or of another type, resolves to no file.
    final asShown =
        from != null &&
        switch (c.modules.codecs.resolve(from)) {
          LiveBox(data: FileData(ref: final now)) => now == ref,
          _ => false,
        };
    return EditImport._(canvas, target, store, source, from, asShown);
  }

  final PageCanvasState _canvas;
  final ImportTarget _target;
  final WorkingCopyStore _store;
  final CopySource _source;
  final BoxRecord? _from;
  final bool _asShown;

  // The box as it is now, while the page, the box's type, version, content and
  // revision are the ones the user saw and file boxes may be added; else null.
  BoxRecord? get _box {
    final from = _from;
    if (from == null || !_asShown || !_target.holds || !identical(_target.store, _store)) return null;
    final c = _canvas.controller;
    if (c.disallowedTypes.contains(FileCodec.id) || c.modules.moduleFor(FileCodec.id) == null) return null;
    final now = c.page.node(_source.boxId);
    return now is BoxRecord &&
            now.typeId == from.typeId &&
            now.dataVersion == from.dataVersion &&
            now.rev == from.rev &&
            now.data == from.data
        ? now
        : null;
  }
}

/// Adds the edited copy [edit] to the page of [from] as a new file box beside
/// the one it came from, in one undo step. That box, its file and the working
/// copy all stay. Whatever stops it is told to the user, and nothing is added:
/// also when another file box has the edit's bytes by now.
Future<void> importEditedCopy(EditImport from, CopyEdit edit) async {
  final store = from._store;
  final hash = edit.hash;
  if (from._box == null || hash == null) {
    store.notify(hash == null ? importCopyChangedNotice : importCopyStoppedNotice);
    return;
  }
  // Only now: the canvas is known to be there still.
  final page = FilesOnPage.of(from._canvas.controller, store);
  final asking = Object();
  unawaited(page.watch(asking, {hash}));
  try {
    await _import(from, edit, hash, page);
  } finally {
    page.leave(asking);
  }
}

// How long an import waits for the check of another box's file. A file that
// takes longer is not known to be whole, so it doesn't stop the import.
const Duration _checkLimit = Duration(seconds: 5);

// Runs [then] with the box of [from] when that is unchanged and no other file
// box has the bytes of [hash], or tells the user why not. Nothing can change
// between that check and [then]: there is no wait between them.
Future<bool> _ifNew(EditImport from, FilesOnPage page, String hash, [void Function(BoxRecord box)? then]) async {
  final limit = Completer<void>();
  final timer = Timer(_checkLimit, limit.complete);
  try {
    while (true) {
      final box = from._box;
      final held = page.holds(hash, except: from._source.boxId);
      final check = page.pending(hash, except: from._source.boxId);
      if (box != null && check != null && !limit.isCompleted) {
        await Future.any([check, limit.future]);
        continue;
      }
      if (box == null || held) {
        from._store.notify(box == null ? importCopyStoppedNotice : importCopyOnPageNotice);
        return false;
      }
      then?.call(box);
      return true;
    }
  } finally {
    timer.cancel();
  }
}

Future<void> _import(EditImport from, CopyEdit edit, String hash, FilesOnPage page) async {
  final store = from._store;
  if (!await _ifNew(from, page, hash)) return;
  final IncomingFile file;
  try {
    file = await store.snapshot(from._source, edit);
  } on FileSystemException {
    store.notify(importCopyChangedNotice);
    return;
  }
  if (contentHash(file.bytes) != hash) {
    store.notify(importCopyChangedNotice);
    return;
  }
  if (!await _ifNew(from, page, hash)) return;
  final AttachmentRef ref;
  try {
    ref = await storeIncoming(file, store);
    if (!await _stored(ref, hash, store)) {
      store.notify(importCopyFailedNotice);
      return;
    }
  } on StorageBusy catch (e) {
    store.notify(e.reason == StorageBusyReason.dataless ? downloadingPasteNotice : importCopyFailedNotice);
    return;
  } on FileSystemException {
    store.notify(importCopyFailedNotice);
    return;
  }
  await _ifNew(from, page, hash, (box) => _insert(from, ref, box));
}

// Adds a file box with [ref] beside [beside], and selects it.
void _insert(EditImport from, AttachmentRef ref, BoxRecord beside) {
  final c = from._canvas.controller;
  const codec = FileCodec();
  final box = commitBox(
    createBox(codec, _beside(c, beside.bounds), device: c.deviceName),
    codec,
    FileData(ref: ref),
    device: c.deviceName,
  ).withFixedHeight(true);
  c.insertBox(box);
  // A refused box is not on the page, and nothing says so but this.
  if (c.page.node(box.id) == null) {
    from._store.notify(importCopyStoppedNotice);
    return;
  }
  c.select(box.id);
}

// Whether [ref] is the attachment [hash], and the store has it.
Future<bool> _stored(AttachmentRef ref, String hash, AttachmentStore store) async {
  if (ref.hash != hash) return false;
  final bytes = ref.bytes;
  if (bytes != null) return contentHash(bytes) == hash;
  if (ref.file != attachmentFileName(hash, ref.extension)) return false;
  return store is! VerifyingAttachmentStore ||
      (await store.verify(ref.file!, size: ref.size)).state == AttachmentState.ok;
}

// Beside [at], or below that place when it is taken.
Bounds _beside(CanvasController c, Bounds at) {
  const gap = 24.0;
  final size = newFileBoxSize;
  final x = at.right + gap;
  var y = at.y;
  bool taken() => c.page.nodes.any((n) {
    final b = n.bounds;
    return b != null &&
        Rect.fromLTWH(b.x, b.y, b.width, b.height).overlaps(Rect.fromLTWH(x, y, size.width, size.height));
  });
  for (var i = 0; i < 50 && taken(); i++) {
    y += size.height + gap;
  }
  return Bounds(x, y, size.width, size.height);
}
