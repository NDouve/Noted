// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../model_model.dart';
import 'model_words_ui.dart';

/// An edit of a model's data, with the picture of what it shows when it has one.
typedef ModelChange = ModelOutcome Function(ModelCommands commands, ModelPicture? picture);

/// Makes the picture of a model that holds [after]; null when it can't.
typedef ModelPictureMaker = Future<ModelPicture?> Function(ModelData after);

final class _Waiting {
  _Waiting(this.change, this.picture, this.done, this.file);

  final ModelChange change;

  /// Null for an edit that changes nothing the picture shows.
  final ModelPictureMaker? picture;

  /// The content hash of the file the picture's edit was asked for: its keys
  /// mean nothing on another.
  final String? file;

  /// Told once, when it leaves the queue; with whether it was written.
  final void Function(bool written)? done;
}

/// The edits of one box, asked in order (design section 9). An edit that
/// changes the look waits for its picture; while something waits an editor
/// commit is registered, so undo, a save, a page switch, leaving Focus view and
/// closing put all of it in at once, without pictures.
final class ModelEdits extends ChangeNotifier {
  ModelEdits({
    required this.canvas,
    required this.boxId,
    required this.codec,
    required this.say,
    required this.notify,
    required this.isReadOnly,
  });

  /// Whether the box as it is shown takes no edit.
  final bool Function() isReadOnly;

  final CanvasController canvas;
  final String boxId;
  final BoxCodec<ModelData> codec;

  /// Says why something wasn't done.
  final void Function(String words) say;

  /// Says it where the box may be gone.
  final void Function(String words) notify;

  final List<_Waiting> _queue = [];
  bool _isWorking = false;
  bool _isDisposed = false;
  int _flushes = 0;

  bool get isWaiting => _queue.isNotEmpty;

  // The last data decoded, by the very object the page holds: the box's data
  // can be megabytes, and is asked for at every change of the view.
  (RawJson, int)? _read;
  ModelData? _decoded;

  /// The page's data for the box, or null when the box takes no edit: gone,
  /// sealed, switched off, disallowed, of a newer version or unreadable.
  ModelData? get current {
    final node = canvas.page.node(boxId);
    if (canvas.readOnly ||
        isReadOnly() ||
        node is! BoxRecord ||
        node.isSealed ||
        node.typeId != codec.typeId ||
        !canvas.modules.codecs.isEnabled(node.typeId) ||
        canvas.disallowedTypes.contains(node.typeId) ||
        node.dataVersion > codec.dataVersion ||
        node.data == null) {
      return null;
    }
    final data = node.data!, version = node.dataVersion;
    if (_read case (final read, final at) when identical(read, data) && at == version) return _decoded;
    _read = (data, version);
    try {
      return _decoded = codec.decode(data.decode(), version);
    } on Object {
      return _decoded = null;
    }
  }

  /// Asks for [change]. With [picture] it shows in the box's picture.
  /// An edit with a [file], by its content hash, is for that file, and one with
  /// only a [picture] for a box that has none: it is dropped if the box has
  /// another by then.
  void add(ModelChange change, {ModelPictureMaker? picture, String? file, void Function(bool written)? done}) {
    if (_isDisposed) return done?.call(false);
    _queue.add(_Waiting(change, picture, done, file));
    if (_queue.length == 1) {
      // Without a picture to wait for it goes in at once.
      _takeReady();
      if (_queue.isEmpty) return;
      canvas.addEditorCommit(flush, boxId: boxId);
      notifyListeners();
      unawaited(_work());
    }
  }

  void _takeReady() {
    while (_queue.isNotEmpty && _queue.first.picture == null) {
      _commitFirst(null);
    }
  }

  /// Writes the first that waits, as the data is now.
  void _commitFirst(ModelPicture? picture) {
    final next = _queue.removeAt(0);
    var written = false;
    final data = current;
    if (data == null) {
      notify(ModelText.dropped);
    } else if ((next.picture != null || next.file != null) && data.fileHash != next.file) {
      notify(ModelText.replaced);
    } else {
      switch (next.change(ModelCommands(data), picture)) {
        case ModelChanged(data: final changed, :final undo, :final note):
          written = canvas.editBox(boxId, changed, undo: undo) != null;
          if (!written) say(ModelText.blocked);
          if (note != null) say(note);
        case ModelRefused(:final message):
          say(message);
        case ModelUnchanged():
          break;
      }
    }
    next.done?.call(written);
  }

  /// Puts in all that waits, in order, without pictures.
  void flush() {
    _flushes++;
    while (_queue.isNotEmpty) {
      _commitFirst(null);
    }
    _ended();
  }

  void _ended() {
    if (_queue.isNotEmpty) return;
    canvas.removeEditorCommit(flush);
    if (!_isDisposed) notifyListeners();
  }

  Future<void> _work() async {
    if (_isWorking) return;
    _isWorking = true;
    while (!_isDisposed && _queue.isNotEmpty) {
      _takeReady();
      if (_queue.isEmpty) break;
      await _picture(_queue.first);
    }
    _isWorking = false;
    _ended();
  }

  // What a picture is to be made of; null when there is nothing to draw, as the
  // box refuses the edit or has it. One it has without a picture, as after an
  // edit that didn't wait for it, is drawn.
  ModelData? _drawnAfter(_Waiting next, ModelData data) => switch (next.change(ModelCommands(data), null)) {
    ModelChanged(data: final after) => after,
    ModelUnchanged() when data.picture == null && data.file != null => data,
    _ => null,
  };

  Future<void> _picture(_Waiting first) async {
    final flushes = _flushes;
    // Twice: once more when the look changed meanwhile.
    for (var attempt = 0; attempt < 2; attempt++) {
      final before = current;
      final after = before == null ? null : _drawnAfter(first, before);
      if (after == null) break;
      ModelPicture? made;
      try {
        made = await first.picture!(after);
      } on Object catch (e) {
        debugPrint('Noted: making a model\'s picture failed: ${e.runtimeType}');
      }
      // Put in meanwhile.
      if (_isDisposed || flushes != _flushes) return;
      final now = current;
      final again = now == null ? null : _drawnAfter(first, now);
      if (again == null || again.look == after.look) return _commitFirst(made);
    }
    _commitFirst(null);
  }

  @override
  void dispose() {
    _isDisposed = true;
    if (_queue.isNotEmpty) {
      canvas.removeEditorCommit(flush);
      // Deleted while it waited: nothing else says so.
      if (current == null) notify(ModelText.dropped);
    }
    for (final waiting in _queue) {
      waiting.done?.call(false);
    }
    _queue.clear();
    super.dispose();
  }
}
