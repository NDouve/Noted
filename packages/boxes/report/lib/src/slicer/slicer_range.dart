// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../data/data_field.dart';
import '../data/data_value.dart';
import '../model/shown_value.dart';

/// What the box can do with the draft of its [SlicerRange].
final class RangeDraft {
  /// Gives up what was typed; null while there are no fields.
  VoidCallback? drop;

  /// Whether the box's menu has the focus: the draft waits for what is chosen.
  bool isHeld = false;
}

/// The From and To of a range of numbers or dates.
///
/// What is typed is one edit, made when the field is left, on Enter, and when
/// the page asks for open drafts. A text that is no bound, and a From above To,
/// are refused in place: the last good pick stays, and the draft stays open.
class SlicerRange extends StatefulWidget {
  const SlicerRange({
    super.key,
    required this.type,
    required this.min,
    required this.max,
    required this.lowest,
    required this.highest,
    required this.enabled,
    required this.canvas,
    required this.boxId,
    required this.draft,
    required this.onPick,
  });

  final FieldType type;

  /// The picked bounds as stored; null is open.
  final Object? min;
  final Object? max;

  /// The lowest and highest value of the source, for the hints.
  final Object? lowest;
  final Object? highest;

  final bool enabled;
  final CanvasController? canvas;
  final String boxId;
  final RangeDraft draft;
  final void Function(Object? min, Object? max) onPick;

  @override
  State<SlicerRange> createState() => _SlicerRangeState();
}

class _Bound {
  _Bound(this.name);

  final String name;
  final TextEditingController text = TextEditingController();
  final FocusNode focus = FocusNode();

  /// Whether the text was typed and isn't picked yet.
  bool isDirty = false;
}

class _SlicerRangeState extends State<SlicerRange> {
  final _Bound _from = _Bound('From'), _to = _Bound('To');
  String? _refusal;

  bool get _isDate => widget.type.isTemporal;

  @override
  void initState() {
    super.initState();
    _show(_from, widget.min);
    _show(_to, widget.max);
    for (final bound in [_from, _to]) {
      bound.focus.addListener(() {
        if (!bound.focus.hasFocus && mounted && !widget.draft.isHeld) _commit();
      });
    }
    widget.draft.drop = _drop;
  }

  @override
  void didUpdateWidget(SlicerRange oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.min == widget.min && oldWidget.max == widget.max) return;
    // The pick changed elsewhere, or by these fields. A bound being typed
    // keeps its text.
    if (!_from.isDirty) _show(_from, widget.min);
    if (!_to.isDirty) _show(_to, widget.max);
    if (!_isDirty) _refusal = null;
  }

  @override
  void dispose() {
    if (widget.draft.drop == _drop) widget.draft.drop = null;
    widget.canvas?.removeEditorCommit(_commit);
    for (final bound in [_from, _to]) {
      bound.text.dispose();
      bound.focus.dispose();
    }
    super.dispose();
  }

  static String _plain(Object? stored) => switch (stored) {
    null => '',
    final num number when number == number.roundToDouble() && number.abs() < 1e15 => number.toStringAsFixed(0),
    _ => '$stored',
  };

  void _show(_Bound bound, Object? stored) {
    bound.text.text = _plain(stored);
    bound.isDirty = false;
  }

  String _hint(Object? value) => switch (value) {
    final DataTime time => '${time.date}',
    final double number => _plain(number),
    null => _isDate ? '2024-02-29' : '',
    _ => shownValue(value),
  };

  bool get _isDirty => _from.isDirty || _to.isDirty;

  // Registered again each time: a refused draft must still be asked for.
  void _typed(_Bound bound) {
    widget.canvas?.addEditorCommit(_commit, boxId: widget.boxId);
    setState(() {
      bound.isDirty = true;
      _refusal = null;
    });
  }

  void _drop() {
    widget.canvas?.removeEditorCommit(_commit);
    setState(() {
      _show(_from, widget.min);
      _show(_to, widget.max);
      _refusal = null;
    });
  }

  void _commit() {
    if (!widget.enabled || !_isDirty) return;
    final type = _isDate ? FieldType.date : FieldType.number;
    final bounds = <Object?>[];
    for (final (bound, stored) in [(_from, widget.min), (_to, widget.max)]) {
      final value = convertValue(type, bound.isDirty ? bound.text.text.trim() : stored);
      if (value is DataFault) {
        setState(() {
          _refusal = _isDate
              ? '“${bound.name}” needs a date such as 2024-02-29.'
              : '“${bound.name}” needs a number such as 1250.5.';
        });
        return;
      }
      bounds.add(value);
    }
    final [min, max] = bounds;
    if (min != null && max != null && compareValues(min, max) > 0) {
      setState(() => _refusal = '“From” is ${_isDate ? 'after' : 'above'} “To”.');
      return;
    }
    _from.isDirty = _to.isDirty = false;
    widget.canvas?.removeEditorCommit(_commit);
    widget.onPick(min, max);
  }

  // Escape gives up what was typed.
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.escape) return KeyEventResult.ignored;
    if (!_isDirty) return KeyEventResult.ignored;
    _drop();
    return KeyEventResult.handled;
  }

  Future<void> _pickDate(_Bound bound) async {
    _commit();
    final typed = DataDate.parse(bound.text.text.trim());
    final other = bound == _from ? widget.lowest : widget.highest;
    final start = typed ?? (other is DataTime ? other.date : other as DataDate?);
    final first = DateTime(1), last = DateTime(9999, 12, 31);
    var initial = DateTime.now();
    if (start != null) {
      final (:year, :month, :day) = start.parts;
      initial = DateTime(year, month, day);
    }
    final picked = await showDatePicker(context: context, initialDate: initial, firstDate: first, lastDate: last);
    if (picked == null || !mounted || !widget.enabled) return;
    bound.text.text = '${DataDate.of(picked.year, picked.month, picked.day)}';
    _typed(bound);
    _commit();
  }

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    final scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    Widget field(_Bound bound, Object? value) => Padding(
      padding: EdgeInsets.only(bottom: metrics.space2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExcludeSemantics(
            child: Text(bound.name, style: type.small.copyWith(color: scheme.onSurfaceVariant)),
          ),
          Row(
            children: [
              Expanded(
                child: Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: _onKey,
                  child: Semantics(
                    label: bound.name,
                    child: TextField(
                      key: ValueKey('slicer-${bound.name.toLowerCase()}'),
                      controller: bound.text,
                      focusNode: bound.focus,
                      readOnly: !widget.enabled,
                      keyboardType: _isDate
                          ? TextInputType.datetime
                          : const TextInputType.numberWithOptions(signed: true, decimal: true),
                      style: type.body,
                      decoration: InputDecoration(isDense: true, hintText: _hint(value)),
                      onChanged: (_) => _typed(bound),
                      onEditingComplete: _commit,
                      // A click on Clear or on the toolbar must not write the
                      // draft before the command runs. Whatever takes the
                      // focus still does.
                      onTapOutside: (_) {},
                    ),
                  ),
                ),
              ),
              if (_isDate && widget.enabled)
                IconButton(
                  iconSize: metrics.icon,
                  tooltip: 'Pick the “${bound.name}” date',
                  icon: const Icon(Icons.calendar_today_rounded),
                  onPressed: () => _pickDate(bound),
                ),
            ],
          ),
        ],
      ),
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        field(_from, widget.lowest),
        field(_to, widget.highest),
        if (_refusal case final refusal?)
          Semantics(
            liveRegion: true,
            child: Text(refusal, style: type.small.copyWith(color: scheme.error)),
          ),
      ],
    );
  }
}
