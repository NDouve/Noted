// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:noted_core/noted_core.dart';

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
  BoxFieldHistory(this._field, {required this.onEdit}) : _now = _field.value {
    _field.addListener(_follow);
  }

  final TextEditingController _field;

  /// Commits the field after an undo or redo changed its text.
  final VoidCallback onEdit;

  // Keys closer together than this are one step, as in Flutter's own history.
  static const Duration _oneStep = Duration(milliseconds: 500);

  final List<TextEditingValue> _undo = [];
  final List<TextEditingValue> _redo = [];
  TextEditingValue _now;
  Timer? _typing;
  // Whether text was put in since the last step.
  bool _hasNew = false;
  // Whether the last change of the text left it half composed. A keyboard also
  // marks the word a tap is in, which is no composition.
  bool _isComposing = false;
  bool _isApplying = false;

  // How many of the page's steps, for keys over an outside change, are the field's
  // to undo and to redo.
  int _pageUndo = 0, _pageRedo = 0;

  void _follow() {
    final before = _now;
    _now = _field.value;
    if (_isApplying || before.text == _now.text) {
      if (_isApplying || !_now.isComposingRangeValid) _isComposing = false;
      return;
    }
    _pageRedo = 0;
    _redo.clear();
    final wasComposing = _isComposing;
    _isComposing = _now.isComposingRangeValid;
    // A half-composed character is no step of its own, nor is one given up.
    if (wasComposing) {
      if (!_isComposing && _undo.isNotEmpty && _undo.last.text == _now.text) _undo.removeLast();
      return;
    }
    final (:removed, :added) = _change(before.text, _now.text);
    // Text put in since the last step goes into one of its own before it is taken
    // out.
    if ((_typing?.isActive ?? false) && !(removed && _hasNew)) {
      _hasNew |= added;
      return;
    }
    _undo.add(before.copyWith(composing: TextRange.empty));
    _hasNew = added;
    _typing?.cancel();
    _typing = Timer(_oneStep, () {});
  }

  static ({bool removed, bool added}) _change(String from, String to) {
    final most = from.length < to.length ? from.length : to.length;
    var start = 0, end = 0;
    while (start < most && from.codeUnitAt(start) == to.codeUnitAt(start)) {
      start++;
    }
    while (end < most - start && from.codeUnitAt(from.length - 1 - end) == to.codeUnitAt(to.length - 1 - end)) {
      end++;
    }
    return (removed: from.length > start + end, added: to.length > start + end);
  }

  /// [show] puts text from elsewhere in the field: the steps before it are gone.
  void restart(VoidCallback show) {
    _set(show);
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

  /// After every commit of box [id] from its editor.
  void committed(BuildContext context, String id) {
    if (_controllerOf(context)?.recordEditOver(id) ?? false) typedOver();
  }

  /// The last key was typed over an outside change, and is a step of the page.
  void typedOver() {
    _forget();
    _pageUndo = 1;
    _pageRedo = 0;
  }

  static CanvasController? _controllerOf(BuildContext context) => context.findAncestorStateOfType<PageCanvasState>()?.controller;

  bool _own({required bool isRedo}) {
    final from = isRedo ? _redo : _undo;
    if (from.isEmpty) return false;
    (isRedo ? _undo : _redo).add(_now.copyWith(composing: TextRange.empty));
    final to = from.removeLast();
    _typing?.cancel();
    _set(() => _field.value = to);
    onEdit();
    return true;
  }

  void _step(BuildContext context, String id, {required bool isRedo}) {
    if (_own(isRedo: isRedo)) return;
    final c = _controllerOf(context);
    if (c == null || c.readOnly || (isRedo ? _pageRedo : _pageUndo) == 0) return;
    if (isRedo) {
      _pageRedo--;
      _pageUndo++;
      c
        ..commitOpenEditors()
        ..redo();
      return;
    }
    // The field starts again with the page's step: what it can redo comes after
    // that.
    BoxRecord? redone;
    var steps = 0;
    while (_own(isRedo: true)) {
      steps++;
    }
    if (steps > 0) {
      final box = c.page.node(id);
      if (box is BoxRecord) redone = box;
    }
    for (; steps > 0; steps--) {
      _own(isRedo: false);
    }
    _pageUndo--;
    _pageRedo += redone == null ? 1 : 2;
    c.undo(redone: redone);
  }

  /// [field], of box [id], with this history in place of its own.
  Widget wrap(BuildContext context, String id, Widget field) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    onFocusChange: (has) {
      // Steps made elsewhere on the page may be the last ones after this.
      if (!has) _pageUndo = _pageRedo = 0;
    },
    child: Actions(
      actions: {
        UndoTextIntent: CallbackAction<UndoTextIntent>(onInvoke: (_) => _step(context, id, isRedo: false)),
        RedoTextIntent: CallbackAction<RedoTextIntent>(onInvoke: (_) => _step(context, id, isRedo: true)),
      },
      child: field,
    ),
  );

  void dispose() {
    _typing?.cancel();
    _field.removeListener(_follow);
  }
}
