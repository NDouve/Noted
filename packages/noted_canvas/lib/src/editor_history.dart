// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

/// The undo history of an editor inside a box (Box API 0.35).
abstract interface class EditorHistory {
  bool get canUndo;
  bool get canRedo;
  void undo();
  void redo();
}

/// The history of the editor the user is in (`CanvasController.editorHistory`):
/// while it has a step, the Undo and Redo commands use it instead of the page's,
/// as Ctrl+Z and Ctrl+Y do in that editor.
///
/// An editor attaches its history when it takes the focus and detaches it when
/// it is left, locked or disposed. The slot holds the history until then.
/// Listeners are told when what can be undone or redone changes, never while a
/// frame is being built.
class EditorHistorySlot extends ChangeNotifier implements EditorHistory {
  EditorHistory? _current;
  (bool, bool) _told = (false, false);
  bool _disposed = false;

  @override
  bool get canUndo => _current?.canUndo ?? false;

  @override
  bool get canRedo => _current?.canRedo ?? false;

  @override
  void undo() => _current?.undo();

  @override
  void redo() => _current?.redo();

  void attach(EditorHistory history) {
    if (_disposed) return;
    _current = history;
    changed();
  }

  /// Does nothing when another editor has attached since.
  void detach(EditorHistory history) {
    if (!identical(_current, history)) return;
    _current = null;
    changed();
  }

  /// Called by the editor when its history changes.
  void changed() {
    if (_disposed || _told == (canUndo, canRedo)) return;
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase == SchedulerPhase.persistentCallbacks) {
      scheduler.addPostFrameCallback((_) => changed());
      return;
    }
    _told = (canUndo, canRedo);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _current = null;
    super.dispose();
  }
}
