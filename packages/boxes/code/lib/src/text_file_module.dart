// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart'
    show ValueListenable, listEquals, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'box_placement.dart';
import 'code_editor_box.dart';
import 'json_equal.dart';
import 'live_record_guard.dart';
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

/// Shown over a draft this install didn't write: another device's, or one
/// from a version that named its owner differently. Only Save writes it.
const String textFileOtherDeviceNotice =
    'Unsaved text from another device or an earlier version';

/// The name of the file Insert → New text file makes.
const String newTextFileName = 'untitled.txt';

String _cantOpenInPlace(String name) =>
    '"$name" can\'t be opened in place. Use Insert → File.';

/// Shown when a saved file can't be read back as it was written.
const String textFileReadBackNotice =
    'Not saved to the file yet: the saved file can\'t be read back. Your text is kept in the page.';

/// [s] with CRLF and CR breaks as LF.
String _asLf(String s) => s.contains('\r')
    ? s.replaceAll('\r\n', '\n').replaceAll('\r', '\n')
    : s;

/// Shown when Save keeps a draft that starts with U+FEFF in a file with no byte
/// order mark: those bytes would read back as a mark, not as text.
const String textFileBomNotice =
    'Can\'t save: remove the invisible character (U+FEFF) at the start of the text.';

/// The reason Export refuses the same draft.
const String textFileBomExportNotice =
    'Can\'t export: remove the invisible character (U+FEFF) at the start of the text.';

/// Whether [lf] starts with U+FEFF in a file with no byte order mark: it can't
/// be saved or exported as it is, and no text is dropped to make it fit (0285).
bool _cantKeepLeadingFeff(String lf, bool fileHasBom) =>
    !fileHasBom && lf.isNotEmpty && lf.codeUnitAt(0) == 0xFEFF;

/// [read], a file with a final break, as an editor that still holds its empty
/// last line has it: that line's break is the final one and there is no other.
DecodedTextFile _asTyped(DecodedTextFile read) => DecodedTextFile(
  '${read.text}\n',
  TextFileFormat(bom: read.format.bom, defaultBreak: read.format.defaultBreak),
  breaks: [...read.lineBreaks, ''],
  anyCrlf: read.hasCrlf,
);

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
  /// [draftOwner] gives this install's id (null while it isn't known): the
  /// value a draft's `draftBy` must hold for the draft to be this install's,
  /// saved without a click. With no owner, no draft is.
  TextFileModule({String? Function()? draftOwner}) : _draftOwner = draftOwner ?? _noOwner;

  static String? _noOwner() => null;
  final String? Function() _draftOwner;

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
    final lf = _asLf(draft);
    // Refused, never exported with text dropped.
    if (_cantKeepLeadingFeff(lf, decoded?.format.bom ?? false)) {
      throw const ExportRefused(textFileBomExportNotice);
    }
    return ExportedFile(
      data.file.name,
      decoded == null
          ? encodeTextFile(lf, const TextFileFormat())
          : encodeEditedTextFile(decoded, lf),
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

  GlobalKey<CodeEditorBoxState<TextFileData>> _editorKey = GlobalKey();
  late final _LiveBox _live = _LiveBox(widget.box, () => _data);
  CanvasController? _canvas;

  late TextFileData _data;

  // What the file the box points at read as: [_loadedRef] is the ref it is for
  // and [_loadedStatus] the status that read (or save) gave. [_status] is
  // [_Status.loading] while a read for another ref runs. [_requestedRef] is the
  // ref the latest read is for and [_readPending] whether it hasn't finished.
  // Only [_load] starts a read and only [_setLoaded] ends one.
  AttachmentRef? _loadedRef;
  AttachmentRef? _requestedRef;
  bool _readPending = false;
  _Status _status = _Status.loading;
  _Status _loadedStatus = _Status.loading;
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

  // A save left the focused editor with a last empty line the file reads
  // without: shown as read when its session ends.
  bool _normalise = false;

  /// The data as this widget keeps it (a test reads it after the host has
  /// replaced the widget).
  @visibleForTesting
  TextFileData get debugData => _data;

  AttachmentStore? get _store => widget.box.attachments;
  String? get _owner => widget.module._draftOwner();
  bool get _mine => _isMine(_data);
  bool _isMine(TextFileData d) => d.draftBy != null && d.draftBy == _owner;
  bool get _holdsMyDraft => _data.draft != null && _mine;

  /// A forced save (the Save button) of a draft that is still the box's: the
  /// same file, owner and text, not another record that has the same text.
  bool _holdsForced(TextFileData d, bool force) =>
      force &&
      _data.draft != null &&
      _data.draft == d.draft &&
      _data.file == d.file &&
      _data.draftBy == d.draftBy;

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
    final wasSaving = _saving;
    _outsideChange(widget.box.data);
    if (widget.editable && !oldWidget.editable) {
      // Writable again (the State survived a read-only spell): a draft of this
      // install's left meanwhile is saved, as on a first load. A save the
      // outside change above already started is not asked for twice; one that
      // was running before it ends on the older text, so it runs once more.
      widget.module._live[widget.box.boxId] = this;
      if (_saving) {
        if (wasSaving && _holdsMyDraft) _again = true;
        return;
      }
      if (_holdsMyDraft) _wantLoadSave = true;
      _afterLoad();
    }
  }

  // An outside change: undo, redo, reload, a merge, a conflict choice. From the
  // host's rebuild and, through the editor, from the live-record guard.
  void _outsideChange(TextFileData fresh) {
    if (identical(fresh, _data) ||
        jsonDeepEquals(_codec.encode(fresh), _codec.encode(_data))) {
      return;
    }
    final old = _data;
    _data = fresh;
    // A forced Save waiting on the file was for the text it was asked on.
    _waitForce = false;
    if (_againForce) {
      _again = false;
      _againForce = false;
    }
    if (widget.editable && fresh.draft != null) _wantLoadSave = true;
    if (_failure != null &&
        (fresh.draft == null ||
            fresh.draft != old.draft ||
            fresh.draftBy != old.draftBy ||
            fresh.file != old.file)) {
      // A failed save's notice is for the file, owner and draft it was about,
      // which this box no longer holds.
      if (mounted) {
        setState(() => _failure = null);
      } else {
        _failure = null;
      }
    }
    if (fresh.file == _loadedRef) {
      if (_requestedRef != _loadedRef) {
        // Back at the file that was read: a read for another one is dropped.
        // (A re-read of this very file runs on.)
        _loadSeq++;
        _requestedRef = _loadedRef;
        _readPending = false;
        if (_status != _loadedStatus) {
          if (mounted) {
            setState(() => _status = _loadedStatus);
          } else {
            _status = _loadedStatus;
          }
        }
      }
      _afterLoad();
    } else if (fresh.file != _requestedRef || !_readPending) {
      unawaited(_load());
    }
    // Else a read for this very file is on its way.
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
    _requestedRef = ref;
    _readPending = true;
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
      // An editor still on screen when another file's read finished before a
      // frame showed Loading holds the old file's text: it starts over.
      if (ref != _loadedRef && _data.draft == null) _editorKey = GlobalKey();
      _setLoaded(
        ref,
        decoded,
        switch (read.state) {
          AttachmentState.ok => decoded == null ? _Status.notText : _Status.ok,
          AttachmentState.syncing => _Status.syncing,
          AttachmentState.damaged => _Status.damaged,
        },
      );
    });
    _afterLoad();
  }

  // The one place the loaded state is set (a finished read, a finished save):
  // the ref, what it read as and its status go together, and none is pending.
  // The `_loadSeq` bump drops any read still in flight (one an undo or redo
  // started during a save): the box now points at `ref`.
  void _setLoaded(AttachmentRef ref, DecodedTextFile? decoded, _Status status) {
    _loadedRef = ref;
    _requestedRef = ref;
    _loadSeq++;
    _readPending = false;
    _loaded = decoded;
    _status = status;
    _loadedStatus = status;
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

  // Whether [d] is still what the box holds: the live-record guard passes (a
  // record that changed under the widget is no write target) and [d] is what
  // this widget last wrote or loaded. The mounted editor keeps the record it
  // wrote; with no editor the widget has none (a decode on each save).
  bool _isCurrent(TextFileData d) {
    final canvas = _canvas;
    if (canvas == null) {
      return identical(d, _data) ||
          jsonDeepEquals(_codec.encode(d), _codec.encode(_data));
    }
    final editor = _editorKey.currentState;
    if (editor != null) return editor.isCurrent(d);
    final own = _codec.encode(_data);
    final live = liveRecordMatches<TextFileData>(
      canvas,
      widget.box.boxId,
      _codec,
      ownRaw: null,
      ownJson: own,
    );
    return live is LiveMatch<TextFileData> &&
        jsonDeepEquals(_codec.encode(d), own);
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
    final raw = d.draft;
    if (raw == null) return;
    // The editor holds LF only; a draft with CRLF or CR breaks (another
    // build's, or an edited page file) saves as the LF text it reads as.
    final lfDraft = _asLf(raw);
    if (!force && !_mine) return;
    // A focused editor left with the empty last line a save added holds the
    // file as it was typed: its next save diffs against that, not against the
    // file's final break, so the line is not written twice.
    final read = _loaded;
    final loaded = read != null && _normalise ? _asTyped(read) : read;
    if (_status != _Status.ok || _loadedRef != d.file || loaded == null) {
      // Wait until the current file reads fine: its BOM and line breaks are
      // written back.
      _waitingSave = true;
      _waitForce = _waitForce || force;
      if (mounted) setState(() {});
      return;
    }
    // A save that is stale or can't commit writes no file: the record was
    // replaced, sealed or taken over since, or the page is read-only. The draft
    // stays and is saved on the next writable load.
    if (!widget.editable || _canvas?.readOnly == true) return;
    final draft = lfDraft;
    if (_cantKeepLeadingFeff(draft, loaded.format.bom)) {
      // The draft stays; nothing is put.
      if (mounted && (_holdsMyDraft || _holdsForced(d, force))) {
        setState(() => _failure = textFileBomNotice);
      }
      return;
    }
    // A check with no side effects: [_isCurrent] on the mounted editor loads
    // what the page holds now when it differs, which a stale save must not do.
    final canvas = _canvas;
    if (canvas == null) {
      if (!_isCurrent(d)) return;
    } else if (liveRecordMatches<TextFileData>(
          canvas,
          widget.box.boxId,
          _codec,
          ownRaw: null,
          ownJson: _codec.encode(d),
        )
        is! LiveMatch<TextFileData>) {
      return;
    }
    final store = _store;
    final AttachmentRef ref;
    // Each line keeps its own break; the next save diffs against the bytes
    // read back.
    final written = encodeEditedTextFile(loaded, draft);
    if (written.length > textFileEditMaxBytes) {
      // A break the encoder had to repair, or one the cap did not count: the
      // file would pass the limit and open read-only. The draft stays.
      if (mounted && (_holdsMyDraft || _holdsForced(d, force))) {
        setState(() => _failure = textFileCapNotice);
      }
      return;
    }
    try {
      if (store == null) {
        throw StateError('This page has no place to keep files');
      }
      ref = await storeIncoming(IncomingFile(d.file.name, written), store);
    } on Object catch (e) {
      // A failure is dropped once the box holds no draft of this install's
      // (the save was abandoned); a newer draft of its own still warns. A
      // forced Save of another install's draft warns while the box still
      // holds that draft.
      if (mounted && (_holdsMyDraft || _holdsForced(d, force))) {
        setState(() => _failure = _failureNotice(e));
      }
      return;
    }
    // The writer's answer is not trusted: the new ref is read back, and only
    // the bytes that were written let the box point at it and the draft go.
    AttachmentRead back;
    try {
      back = await readAttachment(ref, store);
    } on Object {
      back = (state: AttachmentState.syncing, bytes: null);
    }
    // A widget that is gone never commits: the draft stays in the page and is
    // saved when the box next loads.
    if (!mounted) return;
    final backBytes = back.bytes;
    final readBack = back.state == AttachmentState.ok &&
            backBytes != null &&
            listEquals(backBytes, written)
        ? decodeTextFile(backBytes)
        : null;
    // The bytes must also read as the text being saved: no break sequence of
    // the file may have merged lines. (A file without a final break, saved
    // with an empty last line, reads back with that line's break as the final
    // one.)
    if (readBack == null ||
        (readBack.text != draft &&
            !(readBack.format.finalBreak &&
                !loaded.format.finalBreak &&
                '${readBack.text}\n' == draft))) {
      if (_holdsMyDraft || _holdsForced(d, force)) {
        setState(() => _failure = textFileReadBackNotice);
      }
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
    // The editor shows the file as it reads: a text that differs only by the
    // last empty line (the file gained a final break) is shown without it, so
    // the editor, a pending draft, a reload and an export all agree.
    // A focused editor (Ctrl+S) is left as typed, so the caret and the new
    // line stay; it is shown as read when the session ends.
    _normalise = false;
    if (readBack.text != draft) {
      final editor = _editorKey.currentState;
      if (editor != null && editor.hasFocus) {
        _normalise = true;
      } else {
        editor?.replaceTextQuietly(readBack.text);
      }
    }
    setState(() {
      _setLoaded(ref, readBack, _Status.ok);
      _failure = null;
    });
  }

  // False: the page refused the change.
  bool _commit(TextFileData next) {
    final editor = _editorKey.currentState;
    if (editor != null) {
      if (!editor.commitOwn(next)) return false;
    } else if (_canvas != null) {
      // [_isCurrent] has just run the live-record guard, with nothing awaited
      // since.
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
    withText: (d, text) => TextFileData(
      file: d.file,
      preview: d.preview,
      draft: text,
      // The owner, or none: another writer's value is never kept.
      draftBy: _owner,
      extra: d.extra,
      fileExtra: d.fileExtra,
    ),
    undoFor: TextFileEdit.new,
    // The file's text is in the editor only when this widget read this file
    // (or the draft holds the text): else an adopted record's editor still
    // shows another file's text.
    textReady: (d) => d.draft != null || (d.file == _loadedRef && _status == _Status.ok),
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
    // After the page's own switch (it commits open editors, then turns
    // read-only): a save then finds the page read-only and writes nothing.
    onSessionEnded: () => scheduleMicrotask(() {
      if (!mounted) return;
      // The session a Ctrl+S left running has ended: the editor is shown as
      // the file reads, if the box holds no newer draft.
      // (A newer draft is saved first, as typed; that save ends it.)
      if (_normalise && _data.draft == null) {
        _editorKey.currentState?.replaceTextQuietly(_loaded?.text ?? '');
        _normalise = false;
      }
      unawaited(save());
    }),
    onOutside: _outsideChange,
    onData: (d) {
      // The header shows whose draft this is and whether there is one.
      final changed =
          (d.draft == null) != (_data.draft == null) ||
          _isMine(d) != _mine;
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
