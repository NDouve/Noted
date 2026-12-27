// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/widgets.dart';
import 'package:noted_canvas/noted_canvas.dart';

/// A view with an inline editor whose draft is committed on submit, tap
/// outside or blur. While a draft is open it is registered with the page's
/// canvas ([CanvasController.addEditorCommit]), so the notebook can have it
/// committed before it saves and closes the page: a keyboard page switch has
/// no pointer event, and the view's own late commit would come after the
/// page's session is gone.
mixin DraftCommitHook<T extends StatefulWidget> on State<T> {
  CanvasController? _hooked;

  /// The box the draft is in: the draft is also committed before an outside
  /// change deletes that box or its type is disallowed.
  String get draftBoxId;

  /// Commits the open draft, if any, and closes its editor. Never starts
  /// another edit.
  void commitDraft();

  /// Call when a draft opens.
  void hookDraft() {
    if (_hooked != null) return;
    final c = context.findAncestorStateOfType<PageCanvasState>()?.controller;
    if (c == null) return;
    c.addEditorCommit(_commitIfMounted, boxId: draftBoxId);
    _hooked = c;
  }

  /// Call when the draft ends, and when the view is disposed.
  void unhookDraft() {
    _hooked?.removeEditorCommit(_commitIfMounted);
    _hooked = null;
  }

  void _commitIfMounted() {
    if (mounted) commitDraft();
  }
}
