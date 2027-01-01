// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../model_model.dart';
import '../model/json_value.dart';
import 'model_field.dart';
import 'model_words_ui.dart';

/// An edit of a model's data, with the picture of what it shows when it has one.
/// Null when what it is about is gone.
typedef ModelChange = ModelOutcome? Function(ModelCommands commands, ModelPicture? picture);

/// Makes the picture of a model that holds [after]; null when it can't.
typedef ModelPictureMaker = Future<ModelPicture?> Function(ModelData after);

final class _Waiting {
  _Waiting(this.change, this.picture, this.done, this.file, this.field, this.was);

  final ModelChange change;

  /// Null for an edit that changes nothing the picture shows.
  final ModelPictureMaker? picture;

  /// The content hash of the file the picture's edit was asked for: its keys
  /// mean nothing on another.
  final String? file;

  /// What it replaces; null for an edit that isn't a replacement.
  final ModelField? field;

  /// The value of [field] the user saw when they acted, or an edit of this box
  /// made of it since.
  Object? was;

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
    required this.onReplaced,
  });

  /// Told that an edit made [to] of the value [from] of a field: who saw [from]
  /// hasn't been overtaken by another device.
  final void Function(ModelField field, Object? from, Object? to) onReplaced;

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

  /// Whether an edit is being written now.
  bool get isCommitting => _isCommitting;
  bool _isCommitting = false;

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
  ///
  /// An edit that replaces the value of [field] says what the user saw there in
  /// [was]. When another device gave it a new one by then, both are kept (0020).
  void add(
    ModelChange change, {
    ModelPictureMaker? picture,
    String? file,
    ModelField? field,
    Object? was,
    void Function(bool written)? done,
  }) {
    if (_isDisposed) return done?.call(false);
    _queue.add(_Waiting(change, picture, done, file, field, was));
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
    _isCommitting = true;
    try {
      if (data == null) {
        notify(ModelText.dropped);
      } else if ((next.picture != null || next.file != null) && data.fileHash != next.file) {
        notify(ModelText.replaced);
      } else {
        switch (_outcomeOf(next, data, picture)) {
          case final ModelChanged changed:
            written = _write(next, data, changed);
          case ModelRefused(:final message):
            say(message);
          case ModelUnchanged():
            // The other device gave it the same value.
            if (next.field case final field? when !_isAsItWas(next, field, data)) {
              _replaced(field, next.was, field.of(data));
            }
          case null:
            notify(ModelText.dropped);
        }
      }
    } finally {
      _isCommitting = false;
    }
    next.done?.call(written);
  }

  // What [next] makes of [data]. One that leaves what the user saw leaves
  // another device's value too.
  ModelOutcome? _outcomeOf(_Waiting next, ModelData data, ModelPicture? picture) {
    final field = next.field;
    if (field != null && !field.isIn(data, next.was) && _isAsItWas(next, field, data)) return const ModelUnchanged();
    return next.change(ModelCommands(data), picture);
  }

  // Whether [next] leaves the value the user saw.
  bool _isAsItWas(_Waiting next, ModelField field, ModelData data) =>
      next.change(ModelCommands(field.put(data, next.was)), null) is ModelUnchanged;

  bool _write(_Waiting next, ModelData data, ModelChanged changed) {
    final field = next.field, after = changed.data;
    if (field != null && !field.isIn(data, next.was) && !field.isIn(data, field.of(after))) {
      final was = next.was, to = field.of(after);
      final seen = field.put(data, was);
      // What can't be saved can't be merged with.
      if (!_merge(seen.isWritable ? seen : field.put(data, null), after)) return false;
      if (current case final now? when field.isIn(now, to)) _replaced(field, was, to);
      return true;
    }
    if (canvas.editBox(boxId, after, undo: changed.undo) == null) {
      say(ModelText.blocked);
      return false;
    }
    if (changed.note case final note?) say(note);
    if (field != null) _replaced(field, field.of(data), field.of(after));
    return true;
  }

  // The user's own edit is no change from elsewhere to what they did after it.
  void _replaced(ModelField field, Object? from, Object? to) {
    for (final waiting in _queue) {
      if (waiting.field == field && jsonEquals(waiting.was, from)) waiting.was = to;
    }
    onReplaced(field, from, to);
  }

  // Another device changed the value that an edit made of [older] the one of
  // [newer]: the two are merged (0020), so the box holds both. It isn't an undo
  // step.
  bool _merge(ModelData older, ModelData newer) {
    final page = canvas.page, record = page.node(boxId)! as BoxRecord;
    // Stamped as the controller stamps an edit here.
    final time = DateTime.now().millisecondsSinceEpoch, device = canvas.deviceName;
    final base = commitBox(record, codec, older);
    final mine = commitBox(base, codec, newer, device: device, at: device == null ? null : time);
    final basePage = page.replaceNode(base), minePage = page.replaceNode(mine);
    final merged = mergePage(
      basePage,
      minePage,
      page,
      canvas.modules.codecs,
      theirsTime: record.editedAt ?? time,
      markLanded: false,
    ).page;
    // A recorded version this build can't read stays (invariant 2).
    if (mergeLosesRecord(base: basePage, mine: minePage, theirs: page, merged: merged) != null) {
      say(ModelText.blocked);
      return false;
    }
    canvas.applyExternal(merged);
    say(ModelText.changedElsewhere);
    return true;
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
  ModelData? _drawnAfter(_Waiting next, ModelData data) => switch (_outcomeOf(next, data, null)) {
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
