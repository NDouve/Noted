// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'active_plan.dart';
import 'plan_controls.dart';
import 'plan_keys.dart';

/// The key of the panel's field with [name].
Key planFieldKey(String name) => ValueKey('plan-field-$name');

/// Has the outline of the theme's buttons around a control that isn't one, while
/// it has the keyboard.
class _FocusRing extends StatefulWidget {
  const _FocusRing({required this.child});

  final Widget child;

  @override
  State<_FocusRing> createState() => _FocusRingState();
}

class _FocusRingState extends State<_FocusRing> {
  bool _hasFocus = false;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onFocusChange: (hasFocus) => setState(() => _hasFocus = hasFocus),
    child: DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: RoundedRectangleBorder(
          borderRadius: NotedMetrics.of(context).borderMd,
          side: _hasFocus
              ? BorderSide(color: Theme.of(context).colorScheme.primary, width: 2)
              : BorderSide.none,
        ),
      ),
      child: widget.child,
    ),
  );
}

/// One line of the panel: what it is, and its control or its value. The control
/// is under a label that has no room beside it.
class PlanDetailRow extends StatelessWidget {
  const PlanDetailRow({super.key, required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), text = Text(label, style: _label(context));
    return Padding(
      padding: EdgeInsets.symmetric(vertical: metrics.space1 / 2),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth, room = width - metrics.space2;
          final isUnder = room * 2 / 5 < _widestWord(context);
          // The same widgets either way: a field keeps what is typed in it.
          return ConstrainedBox(
            constraints: BoxConstraints(minHeight: metrics.controlSize),
            child: Wrap(
              runAlignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                SizedBox(width: isUnder ? width : room * 2 / 5, child: text),
                // Less a hair, so a rounded sum doesn't break the line.
                SizedBox(width: isUnder ? width : room * 3 / 5 - 0.01, child: child),
              ],
            ),
          );
        },
      ),
    );
  }

  // A label breaks between its words only.
  double _widestWord(BuildContext context) {
    var widest = 0.0;
    for (final word in label.split(' ')) {
      final painter = TextPainter(
        text: TextSpan(text: word, style: DefaultTextStyle.of(context).style.merge(_label(context))),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      widest = math.max(widest, painter.width);
      painter.dispose();
    }
    return widest;
  }
}

TextStyle _label(BuildContext context) =>
    NotedTypography.of(context).body.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);

/// A value that is only read.
class PlanDetailValue extends StatelessWidget {
  const PlanDetailValue(this.label, this.value, {super.key, this.maxLines});

  final String label;
  final String value;

  /// How much of a long value shows; the rest is in its tooltip.
  final int? maxLines;

  @override
  Widget build(BuildContext context) {
    final text = Text(
      value,
      maxLines: maxLines,
      overflow: maxLines == null ? null : TextOverflow.ellipsis,
      style: NotedTypography.of(context).body,
    );
    return MergeSemantics(
      child: PlanDetailRow(
        label: label,
        // The text says all of it already.
        child: maxLines == null || value.isEmpty ? text : Tooltip(message: value, excludeFromSemantics: true, child: text),
      ),
    );
  }
}

class PlanDetailHeading extends StatelessWidget {
  const PlanDetailHeading(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(vertical: NotedMetrics.of(context).space2),
    child: Semantics(header: true, child: Text(text, style: NotedTypography.of(context).bodyStrong)),
  );
}

/// A sentence, with a warning sign when it [isProblem].
class PlanDetailText extends StatelessWidget {
  const PlanDetailText(this.text, {super.key, this.isProblem = false});

  final String text;
  final bool isProblem;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    final style = NotedTypography.of(context).small;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: metrics.space1),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isProblem) ...[
            Icon(Icons.warning_rounded, size: metrics.icon, color: colors.error),
            SizedBox(width: metrics.space2),
          ],
          Expanded(
            child: Text(text, style: style.copyWith(color: isProblem ? colors.error : colors.onSurfaceVariant)),
          ),
        ],
      ),
    );
  }
}

/// A name, a label or a number that can be typed. What is typed is the plan's
/// open field from the first character on, so everything that ends such a field
/// ends this one; until then it follows the plan.
class PlanDetailField extends StatefulWidget {
  PlanDetailField({
    required this.plan,
    required this.name,
    required this.label,
    required this.target,
    required this.onLeave,
    String item = '',
    this.asksFocus = false,
    this.unit,
  }) : super(key: ValueKey(('plan-field', name, item)));

  final ActivePlan plan;

  /// For [planFieldKey].
  final String name;
  final String label;
  final PlanTextTarget target;

  /// The keyboard goes back to the drawing.
  final VoidCallback onLeave;

  /// It takes the keyboard when the plan asks for the scale.
  final bool asksFocus;

  /// The unit that is taken for the typed text, for a field that is empty until
  /// then; empty when there is none.
  final String Function(String typed)? unit;

  @override
  State<PlanDetailField> createState() => _PlanDetailFieldState();
}

class _PlanDetailFieldState extends State<PlanDetailField> {
  late final TextEditingController _text = TextEditingController(text: _value);
  late final FocusNode _focus = FocusNode(debugLabel: 'Plan ${widget.name}')..addListener(_onFocus);

  // There from the first typed character until that is written or dropped.
  PlanTextEntry? _entry;

  // The keys pressed before it had the keyboard, and after them while one waits.
  late final PlanKeyQueue _early = PlanKeyQueue(_press);

  ActivePlan get _plan => widget.plan;
  String get _value => _plan.textOf(widget.target);

  @override
  void initState() {
    super.initState();
    _answer();
  }

  @override
  void didUpdateWidget(PlanDetailField oldWidget) {
    super.didUpdateWidget(oldWidget);
    _follow();
    _answer();
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_keyFirst);
    _early.stop();
    _focus
      ..removeListener(_onFocus)
      ..dispose();
    final plan = _plan, entry = _entry, text = _text;
    plan.panelFocusChanged(this, hasFocus: false);
    if (entry != null && identical(plan.text, entry)) {
      // Nothing can change while the tree is built, and the text is read once
      // more.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        plan.endPanelText(entry);
        text.dispose();
      });
    } else {
      text.dispose();
    }
    super.dispose();
  }

  void _answer() {
    final keys = widget.asksFocus ? _plan.takeScaleRequest() : null;
    if (keys == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focus.requestFocus();
      // It has the keyboard then, and its text selected.
      if (keys.isEmpty) return;
      scheduleMicrotask(() {
        if (!mounted) return;
        FocusManager.instance
          ..removeEarlyKeyEventHandler(_keyFirst)
          ..addEarlyKeyEventHandler(_keyFirst);
        _early.addAll(keys);
      });
    });
  }

  // A key after one that waits, now that the field has the keyboard.
  KeyEventResult _keyFirst(KeyEvent event) {
    if (!_early.isWaiting || !_focus.hasFocus || event is KeyUpEvent) return KeyEventResult.ignored;
    if (_entry != null && !identical(_plan.text, _entry)) {
      // They ended with what was typed.
      _early.clear();
      return KeyEventResult.ignored;
    }
    final key = PlanFieldKey(event);
    if (!key.isForField) return KeyEventResult.ignored;
    _early.add(key);
    return KeyEventResult.handled;
  }

  // Does what a key does in the field, in its turn.
  Future<void>? _press(PlanFieldKey key) {
    if (!mounted) {
      _early.clear();
    } else if (key.isSubmit) {
      if (_entry != null && identical(_plan.text, _entry)) _plan.commitText();
    } else if (key.isEnter) {
      if (key.isRepeat) return null;
      _onDone();
      if (NotedMetrics.of(context).touch && _entry?.problem == null) _early.clear();
    } else if (key.key == LogicalKeyboardKey.escape) {
      if (!key.isRepeat && !_escape()) _early.clear();
    } else if (key.key == LogicalKeyboardKey.tab) {
      // Losing the keyboard writes it.
      key.isShift ? _focus.previousFocus() : _focus.nextFocus();
      _early.clear();
    } else {
      final before = _text.text, turn = _early.turn;
      // What is typed after it is this field's, also when the field was as it is
      // in the plan until now.
      if (key.waits) _onChanged(before);
      final open = _entry;
      bool isOpen() => mounted && turn == _early.turn && open != null && identical(_plan.text, open);
      void changed() {
        if (_text.text != before) _onChanged(_text.text);
      }

      final wait = key.edit(
        _text,
        start: _entry?.start ?? _value,
        isOpen: isOpen,
        onRefused: () => _early.refused(_text, isNumber: true),
      );
      // The keys that wait end with it.
      if (wait != null) {
        return wait.then((_) {
          if (isOpen()) return changed();
          if (turn == _early.turn) _early.clear();
        });
      }
      changed();
    }
    return null;
  }

  // Takes back what is typed; false when nothing was, and the field is left.
  bool _escape() {
    if (_entry != null && identical(_plan.text, _entry)) {
      _plan.dropText();
      // Now, not with the next frame: a key may come first.
      _follow();
      return true;
    }
    widget.onLeave();
    return false;
  }

  // Shows what the plan has now, unless something is typed.
  void _follow() {
    if (identical(_plan.text, _entry) && _entry != null) return;
    _entry = null;
    if (_text.text != _value) _text.value = TextEditingValue(text: _value, selection: _all(_value));
  }

  TextSelection _all(String text) => _focus.hasFocus
      ? TextSelection(baseOffset: 0, extentOffset: text.length)
      : TextSelection.collapsed(offset: text.length);

  // The way to go on was barred by what is typed here: it is shown with why.
  void _recall() {
    _focus.requestFocus();
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        if (mounted) Scrollable.ensureVisible(context, alignment: 0.5);
      })
      ..scheduleFrame();
  }

  void _onFocus() {
    _plan.panelFocusChanged(this, hasFocus: _focus.hasFocus);
    if (_focus.hasFocus) {
      if (_entry == null) _text.selection = _all(_text.text);
      return;
    }
    // The app that loses the focus takes nothing from the user.
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) return;
    // What was refused has been said, as when a menu opens over the field.
    if (_entry != null && _entry!.problem == null && identical(_plan.text, _entry)) _plan.commitText();
  }

  void _onChanged(String text) {
    _entry = _plan.typeInPanel(widget.target, _text, onRecall: _recall)?..waiting = _early;
    if (_entry == null) _follow();
    // The unit goes when one is typed.
    if (widget.unit != null) setState(() {});
  }

  void _onDone() {
    if (_entry != null && !_plan.commitText()) return;
    if (NotedMetrics.of(context).touch) return widget.onLeave();
    _text.selection = _all(_text.text);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.escape && key != LogicalKeyboardKey.tab) return KeyEventResult.ignored;
    // It ends or changes what an input method composes, and nothing else.
    final value = _text.value;
    if (value.isComposingRangeValid && !value.composing.isCollapsed) return KeyEventResult.skipRemainingHandlers;
    // Leaving the field by Tab writes it.
    if (key == LogicalKeyboardKey.tab) return KeyEventResult.ignored;
    if (event is KeyDownEvent) _escape();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), style = NotedTypography.of(context).body;
    final problem = _entry?.problem;
    final unit = widget.unit?.call(_text.text) ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PlanDetailRow(
          label: widget.label,
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _onKey,
            // The label is read with the field, not before it.
            child: Semantics(
              label: widget.label,
              child: TextField(
                key: planFieldKey(widget.name),
                controller: _text,
                focusNode: _focus,
                inputFormatters: [PlanTypedInTurn(() => _early), const PlanOneLine()],
                textInputAction: TextInputAction.done,
                style: style,
                decoration: planFieldDecoration(context, isProblem: problem != null).copyWith(
                  // Unlike a suffix text it shows in an empty field too.
                  suffixIcon: unit.isEmpty
                      ? null
                      : Padding(
                          padding: EdgeInsetsDirectional.only(end: metrics.space2),
                          child: Text(
                            unit,
                            style: style.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                          ),
                        ),
                  suffixIconConstraints: const BoxConstraints(),
                ),
                // A press on the plan ends it when it is no pinch.
                onTapOutside: (_) {},
                onChanged: _onChanged,
                onEditingComplete: () => _early.submit(_onDone),
              ),
            ),
          ),
        ),
        if (problem != null) PlanDetailText(problem, isProblem: true),
      ],
    );
  }
}

/// A choice of a few, all in view.
class PlanDetailChoice<T> extends StatelessWidget {
  const PlanDetailChoice({
    super.key,
    required this.label,
    required this.value,
    required this.choices,
    required this.onChosen,
  });

  final String label;
  final T value;
  final Map<T, String> choices;
  final void Function(T value) onChosen;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), scheme = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context);
    return PlanDetailRow(
      label: label,
      child: Wrap(
        children: [
          for (final MapEntry(key: choice, value: text) in choices.entries)
            Semantics(
              label: label,
              inMutuallyExclusiveGroup: true,
              selected: choice == value,
              child: TextButton(
                onPressed: () {
                  if (choice != value) onChosen(choice);
                },
                style: TextButton.styleFrom(
                  minimumSize: Size(metrics.touch ? metrics.controlSize : metrics.row, metrics.controlSize),
                  padding: EdgeInsets.symmetric(horizontal: metrics.space2),
                  textStyle: type.body,
                  backgroundColor: choice == value ? scheme.primaryContainer : null,
                  foregroundColor: choice == value ? scheme.primary : scheme.onSurface,
                ),
                child: Text(text),
              ),
            ),
        ],
      ),
    );
  }
}

/// A choice of many, in a menu.
class PlanDetailMenu<T> extends StatelessWidget {
  const PlanDetailMenu({
    super.key,
    required this.label,
    required this.value,
    required this.choices,
    required this.onChosen,
  });

  final String label;
  final T value;
  final Map<T, String> choices;
  final void Function(T value) onChosen;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), type = NotedTypography.of(context);
    return PlanDetailRow(
      label: label,
      child: Semantics(
        label: label,
        child: _FocusRing(
          child: PopupMenuButton<T>(
            tooltip: '',
            initialValue: value,
            onSelected: (choice) {
              if (choice != value) onChosen(choice);
            },
            itemBuilder: (context) => [
              for (final MapEntry(key: choice, value: text) in choices.entries)
                NotedMenuItem<T>(
                  value: choice,
                  label: text,
                  leading: MenuCheckMark(checked: choice == value),
                ),
            ],
            child: Container(
              constraints: BoxConstraints(minHeight: metrics.controlSize),
              padding: EdgeInsets.symmetric(horizontal: metrics.space2),
              decoration: BoxDecoration(
                border: Border.all(color: NotedColors.of(context).outlineControl),
                borderRadius: metrics.borderMd,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(choices[value]!, style: type.body, overflow: TextOverflow.ellipsis),
                  ),
                  Icon(Icons.arrow_drop_down_rounded, size: metrics.icon),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Something that is on or off.
class PlanDetailSwitch extends StatelessWidget {
  const PlanDetailSwitch({super.key, required this.label, required this.value, required this.onChanged});

  final String label;
  final bool value;
  final void Function(bool value) onChanged;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: PlanDetailRow(
      label: label,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: _FocusRing(
          child: Switch(
            value: value,
            onChanged: onChanged,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            // The default for off is as faint as something that can't be used.
            thumbColor: _whileOff(NotedColors.of(context).outlineControl),
            trackOutlineColor: _whileOff(NotedColors.of(context).outlineControl),
            trackColor: _whileOff(Theme.of(context).colorScheme.surface),
          ),
        ),
      ),
    ),
  );

  static WidgetStateProperty<Color?> _whileOff(Color color) =>
      WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? null : color);
}

/// A command of the panel.
class PlanDetailButton extends StatelessWidget {
  const PlanDetailButton({super.key, required this.text, required this.onPressed, this.focusNode});

  final String text;

  /// Null when it can't be pressed now.
  final VoidCallback? onPressed;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: metrics.space1),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: OutlinedButton(
          focusNode: focusNode,
          onPressed: onPressed,
          style: OutlinedButton.styleFrom(
            minimumSize: Size(0, metrics.controlSize),
            padding: EdgeInsets.symmetric(horizontal: metrics.space3),
            textStyle: NotedTypography.of(context).body,
            shape: RoundedRectangleBorder(borderRadius: metrics.borderMd),
            side: BorderSide(color: NotedColors.of(context).outlineControl),
          ),
          child: Text(text),
        ),
      ),
    );
  }
}
