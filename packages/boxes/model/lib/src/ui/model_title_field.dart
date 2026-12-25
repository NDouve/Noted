// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../model/model_data_limits.dart';
import 'model_control.dart';

/// The box's title. What is typed is written on Enter, when the field is left,
/// and by whatever asks open editors to commit.
class ModelTitleField extends StatefulWidget {
  const ModelTitleField({super.key, required this.control, required this.onLeave});

  final ModelControl control;
  final VoidCallback onLeave;

  @override
  State<ModelTitleField> createState() => _ModelTitleFieldState();
}

class _ModelTitleFieldState extends State<ModelTitleField> {
  late final TextEditingController _text = TextEditingController(text: widget.control.data.title);
  late final FocusNode _focus = FocusNode(debugLabel: 'Model title')..addListener(_focusChanged);
  // Both set when the field is made, not when first read: by then it holds what
  // was typed.
  late String _start;
  // The box's title as it was last seen: a title that waits isn't in it yet.
  late String _seen;
  CanvasController? _registered;

  @override
  void initState() {
    super.initState();
    _start = _seen = _text.text;
  }

  @override
  void didUpdateWidget(ModelTitleField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final title = widget.control.data.title;
    if (_registered == null && title != _seen) {
      _seen = title;
      _start = title;
      _text.text = title;
    }
  }

  void _typed(String _) {
    if (_registered != null) return;
    _registered = widget.control.canvas;
    // A title must not be lost with the view.
    _registered?.addEditorCommit(_commit, boxId: widget.control.boxId);
  }

  void _commit() {
    final canvas = _registered;
    if (canvas == null) return;
    _registered = null;
    canvas.removeEditorCommit(_commit);
    if (_text.text == _start) return;
    // Behind a picture that waits, if one does.
    widget.control.setTitle(_text.text);
    _start = _text.text;
  }

  void _focusChanged() {
    if (!_focus.hasFocus) _commit();
  }

  @override
  void dispose() {
    _registered?.removeEditorCommit(_commit);
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _text,
    focusNode: _focus,
    enabled: widget.control.canEdit,
    inputFormatters: [LengthLimitingTextInputFormatter(ModelDataLimits.titleLength)],
    decoration: const InputDecoration(labelText: 'Title', isDense: true),
    onChanged: _typed,
    onSubmitted: (_) {
      _commit();
      widget.onLeave();
    },
  );
}
