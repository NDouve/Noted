// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'attachment_codecs.dart';
import 'attachment_io.dart';
import 'attachment_ref.dart';
import 'edited_copies.dart';

/// Ids of the file module's commands.
abstract final class FileCommands {
  static const String insert = 'noted.file.insert';
}

/// The size of a new file box, in page units.
const Size newFileBoxSize = Size(280, 64);

/// The file box (`noted.file`): any file, shown as an icon with its name and
/// size; a double-click opens it with the system's default app.
final class FileModule extends BoxModule<FileData?> {
  const FileModule();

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
      _FileBox(box: box);

  @override
  Widget buildView(BuildContext context, BoxContext<FileData?> box) =>
      _FileBox(box: box);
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
  const _FileBox({required this.box});

  final BoxContext<FileData?> box;

  @override
  State<_FileBox> createState() => _FileBoxState();
}

class _FileBoxState extends State<_FileBox> {
  BoxContext<FileData?> get box => widget.box;

  // What the working copies held at the last look; null before the first one.
  List<CopyEdit>? _copies;

  // The attachment [_copies] is about.
  (String, String)? _copiesOf;

  // One look runs at a time; one asked for meanwhile runs after it.
  bool _looking = false, _lookAgain = false;

  // The other app may have saved while this one was in the background.
  late final AppLifecycleListener _lifecycle = AppLifecycleListener(onResume: _look);

  PageCanvasState? get _canvas => context.findAncestorStateOfType<PageCanvasState>();

  // The store and source of this box's working copies, or null when it has
  // none (a store without them, an unusable file, a box drawn for an export).
  (WorkingCopyStore, CopySource)? get _source {
    final store = box.attachments;
    final ref = box.data?.ref;
    if (store is! WorkingCopyStore || ref == null || box.offscreen) return null;
    final source = copySourceOf(ref, box.boxId);
    return source == null ? null : (store, source);
  }

  (String, String)? get _sourceKey => switch (_source) {
    (_, final s) => (s.hash, s.name),
    null => null,
  };

  @override
  void initState() {
    super.initState();
    _lifecycle;
    _look();
  }

  @override
  void didUpdateWidget(_FileBox old) {
    super.didUpdateWidget(old);
    if (_sourceKey != _copiesOf || !identical(old.box.attachments, box.attachments)) _look();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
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
        if (s == null) return;
        List<CopyEdit> found;
        try {
          found = await s.$1.copies(s.$2);
        } on FileSystemException {
          found = const [CopyEdit(id: '', state: CopyState.busy)];
        }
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
    final c = edits.isEmpty ? null : _canvas?.controller;
    if (c == null) return edits;
    final onPage = fileBoxHashes(c);
    return [
      for (final e in edits)
        if (!onPage.contains(e.hash)) e,
    ];
  }

  Future<void> _showEdits() async {
    final s = _source;
    final canvas = _canvas;
    final edits = _edits();
    if (s == null || edits.isEmpty) return;
    final edit = await showEditedCopies(
      context,
      name: s.$2.name,
      edits: edits,
      canImport: canvas?.captureImportTarget(null) != null,
    );
    if (edit == null || canvas == null || !canvas.mounted) return;
    await importEditedCopy(canvas, s.$2.boxId, s.$1, s.$2, edit);
    if (mounted) await _look();
  }

  @override
  Widget build(BuildContext context) {
    final changes = box.attachments?.changes;
    // The page says which copies were imported.
    final page = _copies?.any((e) => e.state == CopyState.edited) ?? false ? _canvas?.controller : null;
    return changes == null && page == null
        ? _content(context)
        : ListenableBuilder(
            listenable: Listenable.merge([changes, page]),
            builder: (c, _) => _content(c),
          );
  }

  // The line under the name: the size, or what is known of the working copies.
  Widget _line(BuildContext context, AttachmentRef ref, {required bool missing, required AttachmentDownload download}) {
    final store = box.attachments;
    final here = !missing && download == AttachmentDownload.onDevice;
    final edits = _edits();
    final copies = _copies ?? const <CopyEdit>[];
    bool any(CopyState s) => copies.any((e) => e.state == s);
    final checking = here && edits.isEmpty && any(CopyState.busy);
    final gone = here && edits.isEmpty && !checking && any(CopyState.missing) && !any(CopyState.unchanged);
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
            child: FileLineButton(
              key: const ValueKey('edited-copies'),
              label: editedCopiesLabel(edits.length),
              onPressed: _showEdits,
            ),
          ),
      ],
    );
  }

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
      downloadLabel(download) ?? (missing ? 'Still syncing' : formatByteSize(size)),
      key: ValueKey(switch (download) {
        AttachmentDownload.downloading => 'still-downloading',
        AttachmentDownload.failed => 'download-failed',
        AttachmentDownload.onDevice => missing ? 'still-syncing' : 'file-box-size',
      }),
      overflow: TextOverflow.ellipsis,
      style: type.small.copyWith(color: scheme.onSurfaceVariant),
    );
    if (download == AttachmentDownload.failed && error != null && error.isNotEmpty) {
      return Tooltip(message: error, child: text);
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
    // offer nothing to open.
    if (attachmentNameInvalid(ref)) {
      return Center(
        child: Text(
          'File not found: $label',
          key: const ValueKey('file-box-not-found'),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: type.small,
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
      final copySource = _source;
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
      if (copySource != null) {
        // On a page that can't be written a verified kept copy may be all there
        // is; the store opens it, or says why not. Elsewhere the check put it
        // back, or told the user the file is damaged.
        if (state == AttachmentState.damaged && !box.readOnly) return;
        await copySource.$1.openCopy(copySource.$2);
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

    return Tooltip(
      message: download == AttachmentDownload.failed
          ? "$label: can't download"
          : download == AttachmentDownload.downloading
          ? '$label: downloading'
          : missing
          ? '$label: still syncing'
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
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        key: const ValueKey('file-box-name'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: type.bodyStrong,
                      ),
                      _line(context, ref, missing: missing, download: download),
                    ],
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
