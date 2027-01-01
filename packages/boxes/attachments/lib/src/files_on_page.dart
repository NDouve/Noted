// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'attachment_codecs.dart';
import 'attachment_io.dart';
import 'attachment_ref.dart';
import 'edited_copies.dart' show copySourceOf;

// The attachment of one file box. [ref] is without its bytes: they matched
// their hash when the box was read ([embedded]).
typedef _BoxFile = ({RawJson? data, int version, AttachmentRef? ref, bool embedded});

// What a check of a folder file is about.
typedef _FileKey = ({String file, String hash, int size});

/// The attachments of the file boxes on one page, shared by those boxes: it
/// says whether an edited copy's bytes are on the page already. A box is read
/// again only when its data changed, never because it moved.
///
/// A folder file counts only after the store's own check found it whole, and
/// is checked again when the store's files or a box's data change, and when a
/// box looks at its copies. Notifies when an answer may have changed.
class FilesOnPage extends ChangeNotifier {
  FilesOnPage._(this._controller, this._store) {
    _controller.addListener(_onPage);
    _store.changes.addListener(_onStore);
  }

  /// The one for [controller]'s page. It lasts while a box watches it.
  static FilesOnPage of(CanvasController controller, AttachmentStore store) {
    final now = _of[controller];
    if (now != null && now.isFor(controller, store)) return now;
    return _of[controller] = FilesOnPage._(controller, store);
  }

  static final Expando<FilesOnPage> _of = Expando('FilesOnPage');

  final CanvasController _controller;
  final AttachmentStore _store;

  // The hashes each box asks about.
  final Map<Object, Set<String>> _wanted = {};

  NotedPage? _page;
  bool _live = false;
  Map<String, _BoxFile> _files = const {};
  Set<_FileKey> _whole = const {};
  final Set<String> _told = {};
  Future<void>? _running, _next;
  bool _checking = false;
  bool _disposed = false;

  bool isFor(CanvasController? controller, AttachmentStore? store) =>
      !_disposed && identical(controller, _controller) && identical(store, _store);

  /// [box] asks about the attachments [hashes] until [leave]. Answers after a
  /// new check of them.
  Future<void> watch(Object box, Set<String> hashes) {
    _wanted[box] = hashes;
    return _check();
  }

  void leave(Object box) {
    _wanted.remove(box);
    if (_wanted.isEmpty && !_disposed) dispose();
  }

  /// Whether a file box other than [except] has the bytes of [hash]: embedded,
  /// or in a file that was whole at the last check and is still there.
  bool holds(String? hash, {required String except}) {
    if (hash == null || _disposed) return false;
    if (_read()) unawaited(_check());
    for (final MapEntry(key: id, value: f) in _files.entries) {
      final ref = f.ref;
      if (id == except || ref == null || ref.hash != hash) continue;
      if (f.embedded || (_whole.contains(_keyOf(ref)) && !attachmentMissing(ref, _store))) return true;
    }
    return false;
  }

  /// The check still to end before [holds] is sure of [hash], or null when no
  /// box other than [except] has a folder file for it or none is waiting. Ask
  /// [holds] first: it starts the check of a box that has just arrived.
  Future<void>? pending(String hash, {required String except}) {
    final asked = _files.entries.any((e) => e.key != except && !e.value.embedded && e.value.ref?.hash == hash);
    if (_disposed || !asked) return null;
    return _next ?? (_checking ? _running : null);
  }

  static _FileKey _keyOf(AttachmentRef ref) => (file: ref.file!, hash: ref.hash, size: ref.size);

  // Reads the boxes whose data changed. Whether any attachment did.
  bool _read() {
    final page = _controller.page;
    final live =
        _controller.modules.moduleFor(FileCodec.id) != null && !_controller.disallowedTypes.contains(FileCodec.id);
    if (identical(page, _page) && live == _live) return false;
    _page = page;
    _live = live;
    final before = _files;
    _files = {
      if (live)
        for (final n in page.nodes)
          if (n is BoxRecord && n.typeId == FileCodec.id) n.id: _fileOf(n, before[n.id]),
    };
    return before.length != _files.length ||
        _files.entries.any((e) {
          final old = before[e.key];
          return old == null || old.embedded != e.value.embedded || old.ref != e.value.ref;
        });
  }

  _BoxFile _fileOf(BoxRecord box, _BoxFile? before) {
    final data = box.data;
    if (before != null && before.version == box.dataVersion && (identical(before.data, data) || before.data == data)) {
      return before;
    }
    final ref = switch (_controller.modules.codecs.resolve(box)) {
      LiveBox(data: FileData(:final ref)) when copySourceOf(ref, box.id) != null => ref,
      _ => null,
    };
    final embedded = ref?.isEmbedded ?? false;
    return (
      data: data,
      version: box.dataVersion,
      ref: embedded ? AttachmentRef(name: ref!.name, size: ref.size, hash: ref.hash) : ref,
      embedded: embedded,
    );
  }

  void _onPage() {
    if (!_read()) return;
    notifyListeners();
    unawaited(_check());
  }

  void _onStore() => unawaited(_check());

  // One check at a time; those asked for meanwhile share the one after it.
  Future<void> _check() => _next ??= _after(_running);

  Future<void> _after(Future<void>? before) async {
    await before;
    _next = null;
    if (_disposed) return;
    _checking = true;
    try {
      await (_running = _checkNow());
    } finally {
      _checking = false;
    }
  }

  Future<void> _checkNow() async {
    _read();
    final wanted = {for (final w in _wanted.values) ...w};
    final refs = {
      for (final f in _files.values)
        if (f.ref case final ref? when !f.embedded && wanted.contains(ref.hash)) _keyOf(ref): ref,
    };
    final whole = <_FileKey>{};
    for (final MapEntry(:key, value: ref) in refs.entries) {
      if (attachmentMissing(ref, _store)) continue;
      try {
        final state = await verifyAttachment(ref, _store, notify: _tell);
        if (state == AttachmentState.ok) whole.add(key);
      } on Exception catch (e) {
        // Not known to be whole: the edit stays shown.
        debugPrint('Checking an imported copy failed: ${e.runtimeType}');
      }
      if (_disposed) return;
    }
    if (setEquals(whole, _whole)) return;
    _whole = whole;
    notifyListeners();
  }

  // Each finding is told once, however often the file is checked.
  void _tell(String message) {
    if (!_disposed && _told.add(message)) _store.notify(message);
  }

  @override
  void dispose() {
    _disposed = true;
    _controller.removeListener(_onPage);
    _store.changes.removeListener(_onStore);
    if (identical(_of[_controller], this)) _of[_controller] = null;
    super.dispose();
  }
}
