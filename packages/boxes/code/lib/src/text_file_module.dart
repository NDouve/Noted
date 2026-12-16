// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart'
    show ValueListenable, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'box_placement.dart';
import 'code_editor_box.dart';
import 'json_equal.dart';
import 'text_encoding.dart';
import 'text_file_codec.dart';

/// The text file module's command ids.
abstract final class TextFileCommands {
  /// Picks text files and opens each in a new box.
  static const String insert = 'noted.textfile.insert';

  /// Adds an empty `untitled.txt` box.
  static const String newFile = 'noted.textfile.new';

  /// Writes the focused text file's unsaved text to a file.
  static const String save = 'noted.textfile.save';
}

/// The size of a new text file box.
const Size newTextFileBoxSize = Size(520, 320);

/// Shown when the file can't be read as it was saved.
const String textFileUnreadableNotice =
    'This file can\'t be read: it changed outside Noted or is damaged.';

/// Shown for a file that is not valid UTF-8 text.
const String textFileNotTextNotice =
    'This file can\'t be shown as text: it is not valid UTF-8.';

/// Shown over a draft that another device left.
const String textFileOtherDeviceNotice = 'Unsaved text from another device';

/// The name of the file Insert → New text file makes.
const String newTextFileName = 'untitled.txt';

String _cantOpenInPlace(String name) =>
    '"$name" can\'t be opened in place. Use Insert → File.';

String _failureNotice(Object e) {
  final reason = e.toString().replaceFirst(
    RegExp(r'^\w*(Exception|Error): '),
    '',
  );
  return 'Not saved to the file yet: $reason. Your text is kept in the page.';
}

/// The text file module (`noted.textfile`): a text file edited in place. Every
/// change is committed to the page as a draft; a save writes a new content-hash
/// file and points the box at it.
final class TextFileModule extends BoxModule<TextFileData> {
  TextFileModule();

  // The boxes on screen that can be edited, by id, for the Save command.
  final Map<String, _TextFileBoxState> _live = {};

  @override
  BoxCodec<TextFileData> get codec => const TextFileCodec();

  @override
  List<Command> commands(CommandHost host) => [
    Command(
      id: TextFileCommands.insert,
      label: 'Insert text file',
      icon: Icons.text_snippet_rounded,
      text: () => 'Text file',
      enabled: () => host.attachments != null && !host.controller.readOnly,
      listenable: host.controller,
      invoke: () => _insertFromFiles(host),
    ),
    Command(
      id: TextFileCommands.newFile,
      label: 'New text file',
      icon: Icons.note_add_rounded,
      text: () => 'New text file',
      enabled: () => host.attachments != null && !host.controller.readOnly,
      listenable: host.controller,
      invoke: () => _insertNew(host),
    ),
    Command(
      id: TextFileCommands.save,
      label: 'Save text file',
      icon: Icons.save_rounded,
      shortcut: const SingleActivator(LogicalKeyboardKey.keyS, control: true),
      alternateShortcuts: const [
        SingleActivator(LogicalKeyboardKey.keyS, meta: true),
      ],
      whileEditing: true,
      enabled: () =>
          !host.controller.readOnly && _live[host.controller.editingId] != null,
      listenable: host.controller,
      invoke: () => _live[host.controller.editingId]?.save(force: true),
    ),
  ];

  Future<void> _insertFromFiles(CommandHost host) async {
    final store = host.attachments;
    if (store == null) return;
    // Read before the first await; the picker may outlive the page.
    final inv = host.invocation;
    final centre = host.viewCentre;
    final files = await store.pick(imagesOnly: false);
    if (inv != null && !inv.isCurrent) {
      store.notify(insertStoppedNotice);
      return;
    }
    var index = 0;
    for (final f in files) {
      if (host.controller.readOnly) return;
      final text = _acceptable(f);
      if (text == null) {
        store.notify(_cantOpenInPlace(f.name));
        continue;
      }
      final ref = await storeIncomingOrNotify(f, store);
      if (ref == null) continue;
      if (inv != null && !inv.isCurrent) {
        store.notify(insertStoppedNotice);
        return;
      }
      _insert(
        host.controller,
        TextFileData(file: ref, preview: textFilePreview(text)),
        inv?.anchor ?? centre,
        index++,
      );
    }
  }

  // The text of an acceptable file, or null.
  String? _acceptable(IncomingFile f) {
    if (!isTextFileName(f.name) ||
        textFileBand(f.bytes.length) == TextFileBand.refused) {
      return null;
    }
    return decodeTextFile(f.bytes)?.text;
  }

  Future<void> _insertNew(CommandHost host) async {
    final store = host.attachments;
    if (store == null) return;
    final inv = host.invocation;
    final centre = host.viewCentre;
    final ref = await storeIncomingOrNotify(
      IncomingFile(newTextFileName, Uint8List(0)),
      store,
    );
    if (ref == null || host.controller.readOnly) return;
    if (inv != null && !inv.isCurrent) {
      store.notify(insertStoppedNotice);
      return;
    }
    _insert(
      host.controller,
      TextFileData(file: ref),
      inv?.anchor ?? centre,
      0,
      autofocus: true,
    );
  }

  void _insert(
    CanvasController c,
    TextFileData data,
    Offset? centre,
    int index, {
    bool autofocus = false,
  }) {
    final at = newBoxBounds(c, centre, newTextFileBoxSize, index: index);
    final box = commitBox(
      createBox(codec, at, device: c.deviceName),
      codec,
      data,
      device: c.deviceName,
    );
    c.insertBox(box, autofocus: autofocus);
  }

  @override
  Future<TextFileData?> convertAttachments(
    TextFileData data,
    AttachmentStorage to,
    AttachmentStore store,
    List<String> overLimit,
  ) async {
    final ref = await convertAttachment(data.file, to, store, overLimit);
    return ref == null ? null : data.copyWith(file: ref);
  }

  @override
  List<ExportFormat> exportFormats(TextFileData data) => const [
    ExportFormat.original,
  ];

  /// The current file's bytes under its name. A pending draft is exported as
  /// the file it would be saved as (in the file's format when it reads, else
  /// the default one); nothing is written to the store.
  @override
  Future<ExportedFile?> export(
    TextFileData data,
    ExportFormat format,
    ExportContext context,
  ) async {
    if (format.id != 'original') return null;
    final draft = data.draft;
    final read = await readAttachment(data.file, context.attachments);
    final fileBytes = read.bytes;
    if (draft == null) {
      return fileBytes == null ? null : ExportedFile(data.file.name, fileBytes);
    }
    final decoded = fileBytes == null ? null : decodeTextFile(fileBytes);
    return ExportedFile(
      data.file.name,
      decoded == null
          ? encodeTextFile(draft, const TextFileFormat())
          : encodeEditedTextFile(decoded, draft),
    );
  }

  @override
  Widget buildEditor(BuildContext context, BoxContext<TextFileData> box) =>
      _TextFileBox(module: this, box: box, editable: true);

  @override
  Widget buildView(BuildContext context, BoxContext<TextFileData> box) =>
      _TextFileBox(module: this, box: box, editable: false);
}

enum _Status { loading, ok, syncing, damaged, notText }

// The box's data as the widget keeps it (fresher than the host's, which is
// rebuilt only when the canvas is).
final class _LiveBox implements BoxContext<TextFileData> {
  _LiveBox(this.inner, this.read);

  final BoxContext<TextFileData> inner;
  final TextFileData Function() read;

  @override
  TextFileData get data => read();
  @override
  String get boxId => inner.boxId;
  @override
  Rect get bounds => inner.bounds;
  @override
  bool get readOnly => inner.readOnly;
  @override
  bool get autoHeight => inner.autoHeight;
  @override
  bool get autofocus => inner.autofocus;
  @override
  void commit(TextFileData data) => inner.commit(data);
  @override
  ValueListenable<BoxFind?> get find => inner.find;
  @override
  void requestBounds(Rect bounds) => inner.requestBounds(bounds);
  @override
  AttachmentStore? get attachments => inner.attachments;
  @override
  void insertFilesBeside(List<IncomingFile> files) =>
      inner.insertFilesBeside(files);
  @override
  bool get offscreen => inner.offscreen;
}

class _TextFileBox extends StatefulWidget {
  const _TextFileBox({
    required this.module,
    required this.box,
    required this.editable,
  });

  final TextFileModule module;
  final BoxContext<TextFileData> box;
  final bool editable;

  @override
  State<_TextFileBox> createState() => _TextFileBoxState();
}

class _TextFileBoxState extends State<_TextFileBox> {
  static const _codec = TextFileCodec();

  final GlobalKey<CodeEditorBoxState<TextFileData>> _editorKey = GlobalKey();
  late final _LiveBox _live = _LiveBox(widget.box, () => _data);
  CanvasController? _canvas;

  late TextFileData _data;

  // What the file the box points at read as: [_loadedRef] is the ref it is for.
  AttachmentRef? _loadedRef;
  _Status _status = _Status.loading;
  DecodedTextFile? _loaded;
  int _loadSeq = 0;

  // Saving. One put at a time; a trigger during one runs another after it.
  bool _saving = false;
  bool _again = false;
  bool _againForce = false;
  bool _waitingSave = false;
  bool _waitForce = false;
  bool _wantLoadSave = false;
  String? _failure;

  /// The data as this widget keeps it (a test reads it after the host has
  /// replaced the widget).
  @visibleForTesting
  TextFileData get debugData => _data;

  AttachmentStore? get _store => widget.box.attachments;
  String? get _device => _canvas?.deviceName;
  bool get _mine => _data.draftBy == _device;

  @override
  void initState() {
    super.initState();
    _data = widget.box.data;
    _wantLoadSave = widget.editable;
    if (widget.editable) widget.module._live[widget.box.boxId] = this;
    _store?.changes.addListener(_storeChanged);
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _canvas = context.findAncestorStateOfType<PageCanvasState>()?.controller;
  }

  @override
  void didUpdateWidget(_TextFileBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    final fresh = widget.box.data;
    if (identical(fresh, _data) ||
        jsonDeepEquals(_codec.encode(fresh), _codec.encode(_data))) {
      return;
    }
    // An outside change: undo, redo, reload, a merge, a conflict choice.
    _data = fresh;
    // A forced Save waiting on the file was for the text it was asked on.
    _waitForce = false;
    if (_againForce) {
      _again = false;
      _againForce = false;
    }
    if (widget.editable && fresh.draft != null) _wantLoadSave = true;
    if (fresh.file != _loadedRef) {
      unawaited(_load());
    } else {
      _afterLoad();
    }
  }

  @override
  void dispose() {
    _loadSeq++;
    _store?.changes.removeListener(_storeChanged);
    if (widget.module._live[widget.box.boxId] == this) {
      widget.module._live.remove(widget.box.boxId);
    }
    super.dispose();
  }

  void _storeChanged() {
    if (_status == _Status.syncing ||
        _status == _Status.damaged ||
        _status == _Status.loading) {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    final ref = _data.file;
    final seq = ++_loadSeq;
    if (ref != _loadedRef && _status != _Status.loading) {
      setState(() => _status = _Status.loading);
    }
    AttachmentRead read;
    try {
      read = await readAttachment(ref, _store);
    } on Object {
      read = (state: AttachmentState.syncing, bytes: null);
    }
    if (!mounted || seq != _loadSeq) return;
    final bytes = read.bytes;
    final decoded = bytes == null ? null : decodeTextFile(bytes);
    setState(() {
      _loadedRef = ref;
      _loaded = decoded;
      _status = switch (read.state) {
        AttachmentState.ok => decoded == null ? _Status.notText : _Status.ok,
        AttachmentState.syncing => _Status.syncing,
        AttachmentState.damaged => _Status.damaged,
      };
    });
    _afterLoad();
  }

  // The file read as OK (or the data changed): saves the box waited to save,
  // and the draft this device left when the box was loaded.
  void _afterLoad() {
    if (!widget.editable || _status != _Status.ok || _loadedRef != _data.file) {
      return;
    }
    if (_waitingSave) {
      final force = _waitForce;
      _waitingSave = false;
      _waitForce = false;
      unawaited(save(force: force));
    } else if (_wantLoadSave && _data.draft != null) {
      _wantLoadSave = false;
      if (_mine) unawaited(save());
    }
  }

  // Whether [d] is still what the box holds: in the canvas's page when there
  // is one (an outside change may not have reached the widget yet).
  bool _isCurrent(TextFileData d) {
    final canvas = _canvas;
    if (canvas == null) {
      return identical(d, _data) ||
          jsonDeepEquals(_codec.encode(d), _codec.encode(_data));
    }
    final node = canvas.page.node(widget.box.boxId);
    final raw = node is BoxRecord ? node.data : null;
    if (node is! BoxRecord || raw == null) return false;
    // As the codec reads it: the page may hold a form it would not write.
    try {
      final stored = _codec.decode(raw.decode(), node.dataVersion);
      return jsonDeepEquals(_codec.encode(d), _codec.encode(stored));
    } on Object {
      return false;
    }
  }

  /// Writes the unsaved text to a new file and points the box at it. Only this
  /// device's draft is saved unless [force] (the Save button, Ctrl+S).
  Future<void> save({bool force = false}) async {
    if (!widget.editable) return;
    if (_saving) {
      _again = true;
      _againForce = _againForce || force;
      return;
    }
    _saving = true;
    try {
      var f = force;
      while (true) {
        _again = false;
        await _saveOnce(f);
        if (!_again || !mounted) break;
        f = _againForce;
        _againForce = false;
      }
    } finally {
      _saving = false;
    }
  }

  Future<void> _saveOnce(bool force) async {
    final d = _data;
    final draft = d.draft;
    if (draft == null) return;
    if (!force && !_mine) return;
    final loaded = _loaded;
    if (_status != _Status.ok || _loadedRef != d.file || loaded == null) {
      // Wait until the current file reads fine: its BOM and line breaks are
      // written back.
      _waitingSave = true;
      _waitForce = _waitForce || force;
      if (mounted) setState(() {});
      return;
    }
    final store = _store;
    final AttachmentRef ref;
    final bytes = encodeEditedTextFile(loaded, draft);
    try {
      if (store == null) {
        throw StateError('This page has no place to keep files');
      }
      ref = await storeIncoming(IncomingFile(d.file.name, bytes), store);
    } on Object catch (e) {
      if (mounted) setState(() => _failure = _failureNotice(e));
      return;
    }
    // More typing, or an outside change, since the save began: the file is a
    // leftover and the next trigger saves the newer text.
    if (!_isCurrent(d)) return;
    final next = d.copyWith(
      file: ref,
      preview: textFilePreview(draft),
      clearDraft: true,
    );
    if (!_commit(next)) {
      // The page refused (read-only now): the draft stays.
      if (mounted) {
        setState(
          () => _failure = _failureNotice(
            StateError('This page can\'t be changed'),
          ),
        );
      }
      return;
    }
    _loadedRef = ref;
    // The bytes just written, so the next save diffs against this file.
    _loaded = decodeTextFile(bytes) ?? DecodedTextFile(draft, loaded.format);
    _status = _Status.ok;
    _failure = null;
    if (mounted) setState(() {});
  }

  // False: the page refused the change.
  bool _commit(TextFileData next) {
    final editor = _editorKey.currentState;
    if (editor != null) {
      if (!editor.commitOwn(next)) return false;
    } else if (_canvas != null) {
      if (_canvas!.commit(widget.box.boxId, next) == null) return false;
    } else {
      widget.box.commit(next);
    }
    _data = next;
    return true;
  }

  Future<void> _openCopy() async {
    final store = _store;
    final ref = _data.file;
    if (store == null) return;
    final read = await readAttachment(ref, store);
    final bytes = read.bytes;
    if (bytes == null || !mounted) return;
    // A file the system would run is opened only after the user says so.
    if (needsOpenConfirmation(displayName: ref.name, storedName: ref.file)) {
      if (!await confirmOpenRunnable(context, ref.name, storedName: ref.file)) {
        return;
      }
    }
    // A temporary copy, never the folder file: changes made there stay there.
    await store.open(ref.name, bytes: bytes);
  }

  String? get _waitReason {
    if (_data.draft == null) return null;
    return switch (_status) {
      _Status.syncing ||
      _Status.loading => 'Waiting for the file to finish syncing',
      _Status.damaged ||
      _Status.notText => 'Can\'t save: the file can\'t be read',
      _Status.ok => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    final matches = _loadedRef == d.file;
    final Widget body;
    var isEditor = false;
    if (!widget.editable || _store == null) {
      // A read-only box, or a conflict preview: the draft, else the text.
      final text =
          d.draft ?? (matches && _loaded != null ? _loaded!.text : d.preview);
      body = ReadOnlyCodeText(text: text);
    } else if (d.draft != null) {
      body = _editor();
      isEditor = true;
    } else if (!matches || _status == _Status.loading) {
      body = Center(
        child: Text(
          'Loading…',
          style: NotedTypography.of(context).small
              .copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
      );
    } else {
      switch (_status) {
        case _Status.syncing:
          body = StillSyncing(
            name: d.file.name,
            store: _store,
            fileName: d.file.file,
          );
        case _Status.damaged:
          body = _unreadable(textFileUnreadableNotice, d.preview, error: true);
        case _Status.notText:
          body = _unreadable(textFileNotTextNotice, d.preview, error: true);
        case _Status.ok || _Status.loading:
          if (textFileBand(d.file.size) == TextFileBand.editable) {
            body = _editor();
            isEditor = true;
          } else {
            body = _unreadable(
              textFileTooLargeNotice,
              _loaded?.text ?? d.preview,
            );
          }
      }
    }
    // The editor draws its own header; the other bodies get this one.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!isEditor) _header(context, null),
        Expanded(child: body),
      ],
    );
  }

  Widget _unreadable(String message, String text, {bool error = false}) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: m.space2,
            vertical: m.space1,
          ),
          child: Text(
            message,
            style: NotedTypography.of(context).small.copyWith(
              color: error ? scheme.error : scheme.onSurfaceVariant,
            ),
          ),
        ),
        Expanded(child: ReadOnlyCodeText(text: text)),
      ],
    );
  }

  Widget _editor() => CodeEditorBox<TextFileData>(
    key: _editorKey,
    box: _live,
    codec: _codec,
    textOf: (d) => d.draft ?? _loaded?.text ?? '',
    withText: (d, text) => d.copyWith(draft: text, draftBy: _device),
    undoFor: TextFileEdit.new,
    maxBytes: textFileEditMaxBytes,
    capNotice: textFileCapNotice,
    extraBytes: (lines) {
      final l = _loaded;
      final f = l?.format ?? const TextFileFormat();
      // Two bytes per break in a file with any CRLF: a new line may take one.
      final crlf = l?.hasCrlf ?? false;
      return (f.bom ? 3 : 0) +
          (crlf ? lines - 1 : 0) +
          (f.finalBreak ? (crlf ? 2 : 1) : 0);
    },
    headerBuilder: (context, editor) => _header(context, editor),
    onSessionEnded: () => unawaited(save()),
    onData: (d) {
      // The header shows whose draft this is and whether there is one.
      final changed =
          (d.draft == null) != (_data.draft == null) ||
          (d.draftBy == _device) != _mine;
      _data = d;
      if (changed && mounted) setState(() {});
    },
  );

  Widget _header(
    BuildContext context,
    CodeEditorBoxState<TextFileData>? editor,
  ) {
    final m = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final small = NotedTypography.of(context).small;
    final muted = small.copyWith(color: scheme.onSurfaceVariant);
    final d = _data;
    final otherDevice = d.draft != null && !_mine;
    final wait = _waitReason;
    final failure = _failure;
    final button = TextButton.styleFrom(
      textStyle: small,
      minimumSize: Size(0, m.control),
      visualDensity: VisualDensity.standard,
      padding: EdgeInsets.symmetric(horizontal: m.space2),
    );
    // Notices go under the header so the name and buttons keep their room.
    Widget line(String text, TextStyle style) => Padding(
      padding: EdgeInsets.symmetric(horizontal: m.space2, vertical: m.space1),
      child: Text(text, style: style),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: m.control,
          child: Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    SizedBox(width: m.space2),
                    Flexible(
                      child: Text(
                        cleanNameForDisplay(d.file.name),
                        overflow: TextOverflow.ellipsis,
                        maxLines: 1,
                        style: muted,
                      ),
                    ),
                    if (failure != null)
                      Padding(
                        padding: EdgeInsets.only(left: m.space2),
                        child: Text(
                          'Unsaved',
                          style: small.copyWith(color: scheme.error),
                        ),
                      ),
                  ],
                ),
              ),
              if (widget.editable && d.draft != null)
                TextButton(
                  style: button,
                  onPressed: () => unawaited(save(force: true)),
                  child: const Text('Save'),
                ),
              TextButton.icon(
                style: button,
                onPressed: () => unawaited(
                  Clipboard.setData(
                    ClipboardData(
                      text:
                          editor?.text ?? d.draft ?? _loaded?.text ?? d.preview,
                    ),
                  ),
                ),
                icon: Icon(Icons.copy_rounded, size: m.icon),
                label: const Text('Copy'),
              ),
              if (widget.editable)
                PopupMenuButton<String>(
                  key: const ValueKey('textfile-more'),
                  tooltip: 'More',
                  padding: EdgeInsets.zero,
                  child: SizedBox(
                    width: m.control,
                    height: m.control,
                    child: Center(
                      child: Icon(
                        Icons.more_vert_rounded,
                        size: m.icon,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  onSelected: (_) => unawaited(_openCopy()),
                  itemBuilder: (_) => const [
                    PopupMenuItem<String>(
                      value: 'copy',
                      child: Text('Open a copy in another app'),
                    ),
                  ],
                ),
            ],
          ),
        ),
        if (wait != null) line(wait, muted),
        if (otherDevice) line(textFileOtherDeviceNotice, muted),
        if (failure != null) line(failure, small.copyWith(color: scheme.error)),
      ],
    );
  }
}
