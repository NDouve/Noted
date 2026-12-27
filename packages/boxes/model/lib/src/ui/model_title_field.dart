// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import '../model/model_data_limits.dart';
import 'model_control.dart';

/// The box's title. What is typed is written on Enter, when the field is left,
/// when the panel closes or the view is left, and by whatever asks open editors
/// to commit. Escape drops it.
class ModelTitleField extends StatefulWidget {
  const ModelTitleField({super.key, required this.control, required this.onLeave});

  final ModelControl control;
  final VoidCallback onLeave;

  @override
  State<ModelTitleField> createState() => _ModelTitleFieldState();
}

class _ModelTitleFieldState extends State<ModelTitleField> {
  late final TextEditingController _text = TextEditingController(text: _shown);
  late final FocusNode _focus = FocusNode(debugLabel: 'Model title')..addListener(_focusChanged);
  // What the field holds, and the box's title as it was last seen: a title that
  // waits isn't in it yet. Both set when the field is made.
  late String _last;
  late String _seen;

  ModelControl get control => widget.control;

  String get _shown => control.titleDraft ?? control.data.title;

  @override
  void initState() {
    super.initState();
    _last = _text.text;
    _seen = control.data.title;
  }

  @override
  void didUpdateWidget(ModelTitleField oldWidget) {
    super.didUpdateWidget(oldWidget);
    final isOther = !identical(oldWidget.control, control);
    if (isOther) _commitLater(oldWidget.control);
    final title = control.data.title;
    if (isOther || (control.titleDraft == null && title != _seen)) {
      _seen = title;
      _last = _text.text = _shown;
    }
  }

  void _typed(String text) {
    control.draftTitle(text, was: _last);
    _last = text;
  }

  // Not while the tree is built or taken down.
  void _commitLater(ModelControl of) => SchedulerBinding.instance
    ..addPostFrameCallback((_) => of.commitTitle())
    ..scheduleFrame();

  void _focusChanged() {
    if (!_focus.hasFocus) control.commitTitle();
  }

  // Escape drops what is typed; without any it is the view's.
  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape || control.titleDraft == null) return KeyEventResult.ignored;
    if (event is KeyDownEvent) {
      control.dropTitle();
      _last = _text.text = control.data.title;
    }
    return KeyEventResult.handled;
  }

  @override
  void dispose() {
    // The panel was closed, or the view it is in left.
    _commitLater(control);
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _key,
    child: TextField(
      controller: _text,
      focusNode: _focus,
      enabled: control.canEdit,
      inputFormatters: [LengthLimitingTextInputFormatter(ModelDataLimits.titleLength)],
      decoration: const InputDecoration(labelText: 'Title', isDense: true),
      onChanged: _typed,
      onSubmitted: (_) {
        control.commitTitle();
        widget.onLeave();
      },
    ),
  );
}
