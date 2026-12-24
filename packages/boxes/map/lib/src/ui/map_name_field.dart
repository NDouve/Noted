// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../map_model.dart';
import 'map_active.dart';

/// The field for a layer's or a pin's name, or for the map's title with no
/// [item].
class MapNameField extends StatefulWidget {
  const MapNameField({super.key, required this.map, required this.label, this.item, this.takesFocus = false});

  final ActiveMap map;
  final String label;
  final String? item;

  /// Takes the keyboard when it comes.
  final bool takesFocus;

  @override
  State<MapNameField> createState() => _MapNameFieldState();
}

class _MapNameFieldState extends State<MapNameField> {
  late final TextEditingController _controller = TextEditingController(text: widget.map.nameOf(widget.item));
  late final FocusNode _focus = FocusNode(debugLabel: 'Map name', onKeyEvent: _onKey)..addListener(_focusChanged);

  @override
  void initState() {
    super.initState();
    widget.map.addListener(_refresh);
    // Not by the field's autofocus: the drawing has the keyboard.
    if (widget.takesFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focus.requestFocus();
      });
    }
  }

  @override
  void dispose() {
    widget.map.removeListener(_refresh);
    _focus.dispose();
    // The map may still hold it for the commit that follows.
    final controller = _controller;
    WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
    super.dispose();
  }

  // The name changed by undo or by another device, and nothing is typed.
  void _refresh() {
    if (identical(widget.map.text?.controller, _controller)) return;
    final name = widget.map.nameOf(widget.item);
    if (_controller.text != name) _controller.text = name;
  }

  void _focusChanged() {
    if (!_focus.hasFocus && identical(widget.map.text?.controller, _controller)) widget.map.commitText();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape || !identical(widget.map.text?.controller, _controller)) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      widget.map.dropText();
      _refresh();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    return TextField(
      controller: _controller,
      focusNode: _focus,
      inputFormatters: [
        FilteringTextInputFormatter.singleLineFormatter,
        LengthLimitingTextInputFormatter(MapDataLimits.nameLength),
      ],
      textInputAction: TextInputAction.done,
      style: NotedTypography.of(context).body,
      decoration: InputDecoration(
        labelText: widget.label,
        isDense: true,
        constraints: BoxConstraints(minHeight: metrics.controlSize),
        border: OutlineInputBorder(borderRadius: metrics.borderMd),
      ),
      onChanged: (_) => widget.map.typing(widget.item, _controller),
      onEditingComplete: widget.map.commitText,
    );
  }
}
