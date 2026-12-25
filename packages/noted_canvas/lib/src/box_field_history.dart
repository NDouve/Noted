// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';

import 'canvas_controller.dart';
import 'page_canvas.dart';

/// Undo and redo for a text field that commits its box with every key.
///
/// The field's own history would put text from before an outside change over it.
/// This one starts again when the field follows such a change ([restart]). After
/// keys typed over a change that wasn't shown yet, the step before them is the
/// page's, which gives the other version back exactly
/// ([CanvasController.recordEditOver]).
class BoxFieldHistory {
  BoxFieldHistory(this._field, {required this.boxId, required this.onEdit}) : _now = _field.value {
    _field.addListener(_follow);
  }

  final TextEditingController _field;
  final String boxId;

  /// Commits the field after an undo or redo changed its text.
  final VoidCallback onEdit;

  // Keys closer together than this are one step, as in Flutter's own history.
  static const Duration _oneStep = Duration(milliseconds: 500);

  final List<TextEditingValue> _undo = [];
  final List<TextEditingValue> _redo = [];
  TextEditingValue _now;
  Timer? _typing;
  bool _isApplying = false;

  // Which way the page's step for keys over an outside change can go, or null.
  _PageStep? _page;

  void _follow() {
    final before = _now;
    _now = _field.value;
    if (_isApplying || before.text == _now.text) return;
    if (_page == _PageStep.redo) _page = null;
    _redo.clear();
    // A half-composed character is no step of its own.
    if ((_typing?.isActive ?? false) || before.isComposingRangeValid) return;
    _undo.add(before);
    _typing = Timer(_oneStep, () {});
  }

  /// Shows [text], which came from elsewhere: the steps before it are gone.
  void restart(String text) {
    _set(() => _field.text = text);
    _forget();
  }

  void _forget() {
    _undo.clear();
    _redo.clear();
    _typing?.cancel();
  }

  void _set(VoidCallback change) {
    _isApplying = true;
    try {
      change();
    } finally {
      _isApplying = false;
    }
  }

  /// After every commit of the box from its editor.
  void committed(BuildContext context) {
    if (!(_controllerOf(context)?.recordEditOver(boxId) ?? false)) return;
    _forget();
    _page = _PageStep.undo;
  }

  static CanvasController? _controllerOf(BuildContext context) => context.findAncestorStateOfType<PageCanvasState>()?.controller;

  void _step(BuildContext context, {required bool isRedo}) {
    final from = isRedo ? _redo : _undo;
    if (from.isNotEmpty) {
      (isRedo ? _undo : _redo).add(_now.copyWith(composing: TextRange.empty));
      final to = from.removeLast();
      _typing?.cancel();
      _set(() => _field.value = to);
      onEdit();
      return;
    }
    final c = _controllerOf(context);
    if (c == null || c.readOnly || _page != (isRedo ? _PageStep.redo : _PageStep.undo)) return;
    _page = isRedo ? _PageStep.undo : _PageStep.redo;
    isRedo ? c.redo() : c.undo();
  }

  /// [field] with this history in place of its own.
  Widget wrap(BuildContext context, Widget field) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    onFocusChange: (has) {
      // Steps made elsewhere on the page may be the last ones after this.
      if (!has) _page = null;
    },
    child: Actions(
      actions: {
        UndoTextIntent: CallbackAction<UndoTextIntent>(onInvoke: (_) => _step(context, isRedo: false)),
        RedoTextIntent: CallbackAction<RedoTextIntent>(onInvoke: (_) => _step(context, isRedo: true)),
      },
      child: field,
    ),
  );

  void dispose() {
    _typing?.cancel();
    _field.removeListener(_follow);
  }
}

enum _PageStep { undo, redo }
