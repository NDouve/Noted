// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'attachment_codecs.dart';
import 'attachment_io.dart';
import 'attachment_ref.dart';
import 'edited_copies.dart';
import 'files_on_page.dart';

/// Ids of the file module's commands.
abstract final class FileCommands {
  static const String insert = 'noted.file.insert';
}

/// The size of a new file box, in page units.
const Size newFileBoxSize = Size(280, 64);

/// The file box (`noted.file`): any file, shown as an icon with its name and
/// size; a double-click opens it with the system's default app.
final class FileModule extends BoxModule<FileData?> {
  const FileModule({this.missingLabel});

  /// Host only. Said of a file that isn't here in place of "Still syncing"; null
  /// (also from the function) keeps that.
  final String? Function()? missingLabel;

  @override
  BoxCodec<FileData?> get codec => const FileCodec();

  /// Takes any file, below every module made for a kind of file.
  @override
  int fileAffinity(IncomingFile file) => 1;

  @override
  Future<(FileData?, Size)?> createFromFile(
    IncomingFile file,
    AttachmentStore store,
  ) async {
    final ref = await storeIncomingOrNotify(file, store);
    if (ref == null) return null;
    return (FileData(ref: ref), newFileBoxSize);
  }

  @override
  Future<FileData?> convertAttachments(
    FileData? data,
    AttachmentStorage to,
    AttachmentStore store,
    List<String> overLimit,
  ) async {
    if (data == null) return null;
    final ref = await convertAttachment(data.ref, to, store, overLimit);
    return ref == null ? null : data.copyWith(ref: ref);
  }

  @override
  List<ExportFormat> exportFormats(FileData? data) =>
      data == null ? const [] : const [ExportFormat.original];

  /// The file as it was stored, under its own name.
  @override
  Future<ExportedFile?> export(FileData? data, ExportFormat format, ExportContext context) async {
    if (data == null || format.id != 'original') return null;
    final bytes = (await readAttachment(data.ref, context.attachments)).bytes;
    return bytes == null ? null : ExportedFile(data.ref.name, bytes);
  }

  @override
  List<Command> commands(CommandHost host) => [
    Command(
      id: FileCommands.insert,
      label: 'Insert file',
      icon: Icons.attach_file_rounded,
      text: () => 'File',
      enabled: () => host.attachments != null && !host.controller.readOnly,
      listenable: host.controller,
      invoke: () async {
        final store = host.attachments;
        if (store == null) return;
        // Read before the first await; the picker may outlive the page.
        final inv = host.invocation;
        final files = await store.pick(imagesOnly: false);
        if (inv != null && !inv.isCurrent) {
          store.notify(insertStoppedNotice);
          return;
        }
        await host.insertFiles(files, at: inv?.anchor);
      },
    ),
  ];

  @override
  Widget buildEditor(BuildContext context, BoxContext<FileData?> box) =>
      _FileBox(box: box, missingLabel: missingLabel);

  @override
  Widget buildView(BuildContext context, BoxContext<FileData?> box) =>
      _FileBox(box: box, missingLabel: missingLabel);
}

/// The icon for a file with [extension].
IconData fileIcon(String extension) => switch (extension) {
  'pdf' => Icons.picture_as_pdf_rounded,
  'doc' ||
  'docx' ||
  'odt' ||
  'rtf' ||
  'txt' ||
  'md' => Icons.description_rounded,
  'xls' || 'xlsx' || 'ods' || 'csv' => Icons.table_chart_rounded,
  'ppt' || 'pptx' || 'odp' => Icons.slideshow_rounded,
  'zip' || '7z' || 'rar' || 'gz' || 'tar' => Icons.folder_zip_rounded,
  'mp3' || 'wav' || 'flac' || 'm4a' || 'ogg' => Icons.audio_file_rounded,
  'mp4' || 'mov' || 'mkv' || 'avi' || 'webm' => Icons.video_file_rounded,
  'png' ||
  'jpg' ||
  'jpeg' ||
  'gif' ||
  'webp' ||
  'bmp' ||
  'svg' => Icons.image_rounded,
  _ => Icons.insert_drive_file_rounded,
};

class _FileBox extends StatefulWidget {
  const _FileBox({required this.box, this.missingLabel});

  final BoxContext<FileData?> box;
  final String? Function()? missingLabel;

  @override
  State<_FileBox> createState() => _FileBoxState();
}

class _FileBoxState extends State<_FileBox> {
  BoxContext<FileData?> get box => widget.box;

  // What the working copies held at the last look; null before the first one.
  List<CopyEdit>? _copies;

  // The attachment [_copies] is about.
  String? _copiesOf;

  // The files on the page, while there are edited copies: one that is there
  // already was imported.
  FilesOnPage? _page;

  // Ends the wait for [_page]'s check of new copies.
  Timer? _wait;

  // One look runs at a time; one asked for meanwhile runs after it.
  bool _looking = false, _lookAgain = false;

  // The other app may have saved while this one was in the background.
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(onResume: _look);

  PageCanvasState? get _canvas => context.findAncestorStateOfType<PageCanvasState>();

  // The store and source this box's working copies are found by, or null when
  // it has none (a store without them, no hash, a box drawn for an export).
  // Whether the file itself can be opened is another question ([copySourceOf]).
  (WorkingCopyStore, CopySource)? get _source {
    final store = box.attachments;
    final ref = box.data?.ref;
    if (store is! WorkingCopyStore || ref == null || box.offscreen) return null;
    final source = editsSourceOf(ref, box.boxId);
    return source == null ? null : (store, source);
  }

  // Not the name: a rename keeps the copies.
  String? get _sourceKey => _source?.$2.hash;

  @override
  void initState() {
    super.initState();
    _lifecycle;
    _look();
  }

  @override
  void didUpdateWidget(_FileBox old) {
    super.didUpdateWidget(old);
    final page = _page;
    if (_sourceKey != _copiesOf ||
        !identical(old.box.attachments, box.attachments) ||
        (page != null && !page.isFor(_canvas?.controller, box.attachments))) {
      _look();
    }
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _wait?.cancel();
    _page?.leave(this);
    super.dispose();
  }

  // Asks the page's files about the edited copies in [found], and gives them a
  // moment to answer so an imported copy doesn't show in passing. An answer
  // that takes longer leaves the copy shown.
  Future<void> _askPage(AttachmentStore store, List<CopyEdit> found) async {
    final hashes = {
      for (final e in found)
        if (e.state == CopyState.edited) ?e.hash,
    };
    final c = hashes.isEmpty ? null : _canvas?.controller;
    final files = c == null ? null : FilesOnPage.of(c, store);
    if (!identical(files, _page)) {
      _page?.leave(this);
      _page = files;
    }
    if (files == null) return;
    final done = Completer<void>();
    void end() {
      if (!done.isCompleted) done.complete();
    }

    _wait = Timer(const Duration(seconds: 1), end);
    unawaited(files.watch(this, hashes).whenComplete(end));
    await done.future;
    _wait?.cancel();
  }

  // Looks at the working copies and shows what they hold.
  Future<void> _look() async {
    if (_looking) {
      _lookAgain = true;
      return;
    }
    _looking = true;
    try {
      do {
        _lookAgain = false;
        final key = _sourceKey;
        if (key != _copiesOf) {
          _copies = null;
          _copiesOf = key;
        }
        final s = _source;
        if (s == null) {
          _page?.leave(this);
          _page = null;
          return;
        }
        List<CopyEdit> found;
        try {
          found = await s.$1.copies(s.$2);
        } on FileSystemException {
          found = const [CopyEdit(id: '', state: CopyState.busy)];
        }
        if (!mounted) return;
        await _askPage(s.$1, found);
        if (!mounted) return;
        // An answer about an attachment the box no longer has is dropped.
        if (_sourceKey == key && !_lookAgain) setState(() => _copies = found);
      } while (_lookAgain || _sourceKey != _copiesOf);
    } finally {
      _looking = false;
    }
  }

  // The edited copies that are not a file on this page yet.
  List<CopyEdit> _edits() {
    final edits = [
      for (final e in _copies ?? const <CopyEdit>[])
        if (e.state == CopyState.edited) e,
    ];
    final page = _page;
    if (page == null) return edits;
    return [
      for (final e in edits)
        if (!page.holds(e.hash, except: box.boxId)) e,
    ];
  }

  Future<void> _showEdits() async {
    final s = _source;
    final canvas = _canvas;
    final edits = _edits();
    final ref = box.data?.ref;
    if (s == null || ref == null || edits.isEmpty) return;
    // Before the list opens: the box may be another one when it closes.
    final from = canvas == null ? null : EditImport.capture(canvas, s.$1, s.$2, ref);
    final edit = await showEditedCopies(
      context,
      name: s.$2.name,
      edits: edits,
      canImport: from != null,
    );
    if (edit == null || from == null) return;
    await importEditedCopy(from, edit);
    if (mounted) await _look();
  }

  @override
  Widget build(BuildContext context) {
    final changes = box.attachments?.changes;
    final page = _page;
    return changes == null && page == null
        ? _content(context)
        : ListenableBuilder(
            listenable: Listenable.merge([changes, page]),
            builder: (c, _) => _content(c),
          );
  }

  bool _anyCopy(CopyState state) => (_copies ?? const <CopyEdit>[]).any((e) => e.state == state);

  bool get _copyGone => _anyCopy(CopyState.missing) && !_anyCopy(CopyState.unchanged);

  // Whether the line under the name is only the size: nothing to know or do.
  bool _onlySize({required bool missing, required AttachmentDownload download}) =>
      !missing &&
      download == AttachmentDownload.onDevice &&
      _edits().isEmpty &&
      !_anyCopy(CopyState.busy) &&
      !_copyGone;

  // The line under the name: the size, or what is known of the working copies.
  Widget _line(BuildContext context, AttachmentRef ref, {required bool missing, required AttachmentDownload download}) {
    final store = box.attachments;
    final here = !missing && download == AttachmentDownload.onDevice;
    final edits = _edits();
    final checking = here && edits.isEmpty && _anyCopy(CopyState.busy);
    final gone = here && edits.isEmpty && !checking && _copyGone;
    final quiet = NotedTypography.of(context).small.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Row(
      children: [
        if (checking || gone)
          Flexible(
            child: Text(
              checking ? 'Checking copy…' : 'Copy missing',
              key: ValueKey(checking ? 'checking-copy' : 'copy-missing'),
              overflow: TextOverflow.ellipsis,
              style: quiet,
            ),
          )
        else if (!here || edits.isEmpty)
          Flexible(
            child: _sizeLine(
              context,
              missing: missing,
              download: download,
              size: ref.size,
              error: store is DownloadingAttachmentStore && ref.file != null ? store.downloadError(ref.file!) : null,
            ),
          ),
        if (checking || gone)
          FileLineButton(key: const ValueKey('copy-retry'), label: 'Retry', onPressed: _look),
        if (download != AttachmentDownload.onDevice && store is DownloadingAttachmentStore && ref.file != null)
          DownloadRetry(store: store, fileName: ref.file!),
        if (edits.isNotEmpty)
          // Keyed: a press that rebuilds the line (a file found missing) still counts.
          Flexible(
            key: const ValueKey('edited-copies-place'),
            // Its text, not its edge, lines up with the name.
            child: Transform.translate(
              offset: Offset(-NotedMetrics.of(context).space2, 0),
              child: _editsButton(edits.length),
            ),
          ),
      ],
    );
  }

  Widget _editsButton(int count) => FileLineButton(
    key: const ValueKey('edited-copies'),
    label: editedCopiesLabel(count),
    short: editedCopiesShortLabel(count),
    onPressed: _showEdits,
  );

  // The height of a line of [style] at the user's text size.
  double _lineHeight(BuildContext context, TextStyle style) =>
      MediaQuery.textScalerOf(context).scale(style.fontSize!) * style.height!;

  // The line under the name: the size, or why there is none yet.
  Widget _sizeLine(
    BuildContext context, {
    required bool missing,
    required AttachmentDownload download,
    required int size,
    String? error,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    final text = Text(
      downloadLabel(download) ?? (missing ? widget.missingLabel?.call() ?? 'Still syncing' : formatByteSize(size)),
      key: ValueKey(switch (download) {
        AttachmentDownload.downloading => 'still-downloading',
        AttachmentDownload.failed => 'download-failed',
        AttachmentDownload.onDevice => missing ? 'still-syncing' : 'file-box-size',
      }),
      overflow: TextOverflow.ellipsis,
      style: type.small.copyWith(color: scheme.onSurfaceVariant),
    );
    if (download == AttachmentDownload.failed && error != null && error.isNotEmpty) {
      return NotedTooltip(message: error, child: text);
    }
    return text;
  }

  Widget _content(BuildContext context) {
    final data = box.data;
    final store = box.attachments;
    final scheme = Theme.of(context).colorScheme;
    final m = NotedMetrics.of(context);
    final type = NotedTypography.of(context);
    if (data == null) {
      return Center(
        child: Text('This file can\'t be shown', style: type.small),
      );
    }
    final ref = data.ref;
    // The name as shown: no characters that reorder text.
    final label = cleanNameForDisplay(ref.name, maxLength: 1 << 20);
    // A name that is not an attachment name never finds a file: say so, and
    // offer nothing to open. Its edits are still there to import.
    if (attachmentNameInvalid(ref)) {
      final edits = _edits();
      final notFound = Text(
        'File not found: $label',
        key: const ValueKey('file-box-not-found'),
        maxLines: edits.isEmpty ? 2 : 1,
        overflow: TextOverflow.ellipsis,
        style: type.small,
      );
      return NotedTooltip(
        message: 'File not found: $label',
        excludeFromSemantics: true,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: m.space3),
          child: Center(
            child: edits.isEmpty
                ? notFound
                : Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [Flexible(child: notFound), _editsButton(edits.length)],
                  ),
          ),
        ),
      );
    }
    final missing = attachmentMissing(ref, store);
    final download = downloadOf(ref, store);
    Future<void> open() async {
      if (store == null) return;
      if (download != AttachmentDownload.onDevice) {
        // Asked for, and it opens once it is here.
        store.notify(downloadingOpenNotice);
        return;
      }
      final copySource = _source == null ? null : copySourceOf(ref, box.boxId);
      // A working-copy store also finds a kept copy, so it is asked.
      if (missing && copySource == null) return;
      // A file the system would run is opened only after the user says so;
      // asked first, so nothing can change between the check and the open.
      if (needsOpenConfirmation(displayName: ref.name, storedName: ref.file)) {
        if (!context.mounted) return;
        if (!await confirmOpenRunnable(context, ref.name, storedName: ref.file)) return;
      }
      // Verified next: a damaged file is not handed to another program.
      final state = await verifyAttachment(ref, store);
      if (copySource != null && store is WorkingCopyStore) {
        // Whatever the check found, or set aside: a verified kept copy may be
        // all there is. The store opens it, or says why not.
        await store.openCopy(copySource);
        if (mounted) await _look();
        return;
      }
      if (state != AttachmentState.ok) return;
      await store.open(
        ref.name,
        fileName: ref.isEmbedded ? null : ref.file,
        bytes: ref.bytes,
      );
    }

    return NotedTooltip(
      message: download == AttachmentDownload.failed
          ? "$label: can't download"
          : download == AttachmentDownload.downloading
          ? '$label: downloading'
          : missing
          ? '$label: ${widget.missingLabel?.call() ?? 'still syncing'}'
          : 'Double-click to open $label',
      // A click selects the box (the canvas does that); two open the file.
      child: Focus(
        canRequestFocus: false,
        child: GestureDetector(
          key: const ValueKey('file-box'),
          behavior: HitTestBehavior.opaque,
          onDoubleTap: open,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: m.space3,
              vertical: m.space2,
            ),
            child: Row(
              children: [
                Icon(
                  fileIcon(ref.extension),
                  size: m.icon * 1.6,
                  color: scheme.primary,
                ),
                SizedBox(width: m.space3),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final name = type.bodyStrong;
                      // Retry of a download is a button in the theme's text.
                      final second = download == AttachmentDownload.onDevice ? type.small : type.bodyStrong;
                      final room = constraints.maxHeight;
                      final both = _lineHeight(context, name) + _lineHeight(context, second);
                      // Where large text leaves room for one line, the size
                      // gives way to the name. What the user has to know or do
                      // stays, and the text is as large as fits.
                      final line = both <= room || !_onlySize(missing: missing, download: download);
                      final column = Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            key: const ValueKey('file-box-name'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: name,
                          ),
                          if (line) Builder(builder: (c) => _line(c, ref, missing: missing, download: download)),
                        ],
                      );
                      if ((line ? both : _lineHeight(context, name)) <= room) return column;
                      final unscaled = name.fontSize! * name.height! + (line ? second.fontSize! * second.height! : 0);
                      return MediaQuery.withClampedTextScaling(
                        maxScaleFactor: math.max(0.1, room / unscaled),
                        child: column,
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
