// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show scheduleMicrotask;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show BoxRecord;

import '../data/chart_query.dart';
import '../model/visual_snapshot.dart' show kindName;

/// The key of the setup's control named [name].
Key setupKey(String name) => ValueKey('visual-setup-$name');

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
          side: _hasFocus ? BorderSide(color: Theme.of(context).colorScheme.primary, width: 2) : BorderSide.none,
        ),
      ),
      child: widget.child,
    ),
  );
}

/// One line of the setup: what it is, and its control. The control is under a
/// label that has no room beside it.
class SetupRow extends StatelessWidget {
  const SetupRow({super.key, required this.label, required this.child});

  final String label;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    final style = NotedTypography.of(context).body.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    return Padding(
      padding: EdgeInsets.symmetric(vertical: metrics.space1 / 2),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth, room = width - metrics.space2;
          final isUnder = room * 2 / 5 < _widestWord(context, style);
          // The same widgets either way: a field keeps what is typed in it.
          return ConstrainedBox(
            constraints: BoxConstraints(minHeight: metrics.controlSize),
            child: Wrap(
              runAlignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              children: [
                SizedBox(
                  width: isUnder ? width : room * 2 / 5,
                  child: ExcludeSemantics(child: Text(label, style: style)),
                ),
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
  double _widestWord(BuildContext context, TextStyle style) {
    var widest = 0.0;
    for (final word in label.split(' ')) {
      final painter = TextPainter(
        text: TextSpan(text: word, style: DefaultTextStyle.of(context).style.merge(style)),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
      )..layout();
      widest = math.max(widest, painter.width);
      painter.dispose();
    }
    return widest;
  }
}

class SetupHeading extends StatelessWidget {
  const SetupHeading(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: NotedMetrics.of(context).space4, bottom: NotedMetrics.of(context).space1),
    child: Semantics(header: true, child: Text(text, style: NotedTypography.of(context).bodyStrong)),
  );
}

/// A sentence, with a warning sign when it [isProblem].
class SetupText extends StatelessWidget {
  const SetupText(this.text, {super.key, this.isProblem = false});

  final String text;
  final bool isProblem;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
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
            child: Text(
              text,
              style: NotedTypography.of(context).small
                  .copyWith(color: isProblem ? colors.error : colors.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

/// Something that is typed: one change from the first character until the field is
/// left, on Enter, or when the page is saved or left. Escape drops it.
class SetupField extends StatefulWidget {
  SetupField({
    required this.name,
    required this.label,
    required this.value,
    required this.canvas,
    required this.boxId,
    required this.onDone,
    required this.notice,
    this.hint,
    this.isNumber = false,
  }) : super(key: ValueKey(('visual-setup-field', name)));

  /// For [setupKey].
  final String name;
  final String label;

  /// What the page has.
  final String value;
  final CanvasController canvas;
  final String boxId;

  /// Makes [text] a change, and gives why it can't be one. [isLast] when the page
  /// is about to be saved or left, so nothing can be waited for.
  final String? Function(String text, {required bool isLast}) onDone;

  /// Says why text wasn't taken when this can't: it closes, or its page does.
  final void Function(String message)? notice;
  final String? hint;
  final bool isNumber;

  @override
  State<SetupField> createState() => _SetupFieldState();
}

class _SetupFieldState extends State<SetupField> {
  late final TextEditingController _text = TextEditingController(text: widget.value);
  late final FocusNode _focus = FocusNode(debugLabel: 'Visual ${widget.name}')..addListener(_onFocus);

  /// What the page had when the typing began; null while nothing is typed.
  String? _before;
  String? _problem;

  /// The text that a notice was about.
  String? _said;

  @override
  void didUpdateWidget(SetupField oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Typed text stays, unless the same thing changed under it.
    if (_before != null && _before == widget.value) return;
    _end();
    _follow();
  }

  @override
  void dispose() {
    _focus
      ..removeListener(_onFocus)
      ..dispose();
    if (_before != null && widget.value == _before) {
      final text = _text.text, widget = this.widget, isSaid = _said == text;
      // Nothing can change while the tree is built.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final problem = widget.onDone(text, isLast: true);
        if (problem != null && !isSaid) _say(widget, problem);
      });
    }
    _end();
    _text.dispose();
    super.dispose();
  }

  /// Says that the text of [field] wasn't taken, unless its box is gone.
  static void _say(SetupField field, String problem) {
    final box = field.canvas.page.node(field.boxId);
    if (box is! BoxRecord || box.isSealed) return;
    field.notice?.call('“${field.label}” of the chart wasn\'t changed. $problem');
  }

  void _follow() {
    if (_text.text != widget.value) _text.value = TextEditingValue(text: widget.value, selection: _all(widget.value));
  }

  TextSelection _all(String text) => _focus.hasFocus
      ? TextSelection(baseOffset: 0, extentOffset: text.length)
      : TextSelection.collapsed(offset: text.length);

  void _onFocus() {
    if (_focus.hasFocus) {
      if (_before == null) _text.selection = _all(_text.text);
      return;
    }
    // The app that loses the focus takes nothing from the user.
    final state = WidgetsBinding.instance.lifecycleState;
    if (state == null || state == AppLifecycleState.resumed) _done(isLast: false);
  }

  void _onChanged(String text) {
    if (_before == null) {
      _before = widget.value;
      widget.canvas.addEditorCommit(_save, boxId: widget.boxId);
    }
    if (_problem != null) setState(() => _problem = null);
  }

  void _save() => _done(isLast: true);

  /// Whether nothing is left to write.
  bool _done({required bool isLast}) {
    if (_before == null) return true;
    // First, since the change builds this again.
    final before = _before!;
    _end();
    final problem = widget.onDone(_text.text, isLast: isLast);
    if (!mounted || problem == null) return true;
    if (isLast && _said != _text.text) {
      _said = _text.text;
      // A box that is being deleted is still there until its text is asked for.
      final field = widget;
      scheduleMicrotask(() => _say(field, problem));
    }
    _before = before;
    widget.canvas.addEditorCommit(_save, boxId: widget.boxId);
    setState(() => _problem = problem);
    return false;
  }

  void _end() {
    if (_before == null) return;
    _before = null;
    _problem = null;
    widget.canvas.removeEditorCommit(_save);
  }

  void _drop() {
    setState(_end);
    _follow();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.escape || _before == null) return KeyEventResult.ignored;
    // It ends what an input method composes, and nothing else.
    final value = _text.value;
    if (value.isComposingRangeValid && !value.composing.isCollapsed) return KeyEventResult.skipRemainingHandlers;
    if (event is KeyDownEvent) _drop();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), scheme = Theme.of(context).colorScheme;
    final outline = NotedColors.of(context).outlineControl, problem = _problem;
    OutlineInputBorder border(Color color, [double width = 1]) => OutlineInputBorder(
      borderRadius: metrics.borderMd,
      borderSide: BorderSide(color: color, width: width),
      // The text stands where that of a menu does.
      gapPadding: 0,
    );
    final style = NotedTypography.of(context).body.copyWith(letterSpacing: 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SetupRow(
          label: widget.label,
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _onKey,
            child: Semantics(
              label: widget.label,
              child: TextField(
                key: setupKey(widget.name),
                controller: _text,
                focusNode: _focus,
                inputFormatters: [FilteringTextInputFormatter.singleLineFormatter],
                keyboardType: widget.isNumber ? TextInputType.number : null,
                textInputAction: TextInputAction.done,
                style: style,
                decoration: InputDecoration(
                  isDense: true,
                  hintText: widget.hint,
                  hintStyle: style.copyWith(color: scheme.onSurfaceVariant),
                  constraints: BoxConstraints(minHeight: metrics.controlSize),
                  contentPadding: EdgeInsets.symmetric(
                    horizontal: metrics.space2,
                    vertical: math.max(0, (metrics.controlSize - style.fontSize! * style.height!) / 2),
                  ),
                  enabledBorder: border(problem == null ? outline : scheme.error),
                  focusedBorder: border(problem == null ? scheme.primary : scheme.error, 2),
                ),
                onChanged: _onChanged,
                onEditingComplete: () {
                  if (_done(isLast: false)) _text.selection = _all(_text.text);
                },
              ),
            ),
          ),
        ),
        if (problem != null) Semantics(liveRegion: true, child: SetupText(problem, isProblem: true)),
      ],
    );
  }
}

/// A choice of many, in a menu.
class SetupMenu<T extends Object> extends StatelessWidget {
  const SetupMenu({
    super.key,
    required this.label,
    required this.value,
    required this.choices,
    required this.onChosen,
    this.none = 'Pick one',
  });

  final String label;

  /// Null, or not one of [choices], when nothing is chosen.
  final T? value;
  final Map<T, String> choices;
  final void Function(T value) onChosen;

  /// What it says then.
  final String none;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), now = choices[value] ?? none;
    return SetupRow(
      label: label,
      child: Semantics(
        label: label,
        value: now,
        child: _FocusRing(
          child: PopupMenuButton<T>(
            // For a name that is cut.
            tooltip: now,
            initialValue: value,
            constraints: BoxConstraints(maxWidth: 360, maxHeight: MediaQuery.sizeOf(context).height * 0.7),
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
                    child: ExcludeSemantics(
                      child: Text(now, style: NotedTypography.of(context).body, overflow: TextOverflow.ellipsis),
                    ),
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
class SetupSwitch extends StatelessWidget {
  const SetupSwitch({super.key, required this.label, required this.value, required this.onChanged});

  final String label;
  final bool value;
  final void Function(bool value) onChanged;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), outline = NotedColors.of(context).outlineControl;
    return MergeSemantics(
      child: Semantics(
        label: label,
        child: InkWell(
          onTap: () => onChanged(!value),
          canRequestFocus: false,
          borderRadius: metrics.borderMd,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: metrics.controlSize),
            child: Row(
              children: [
                Expanded(
                  child: ExcludeSemantics(
                    child: Text(
                      label,
                      style: NotedTypography.of(
                        context,
                      ).body.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                    ),
                  ),
                ),
                _FocusRing(
                  child: Switch(
                    value: value,
                    onChanged: onChanged,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    // The default for off is as faint as something that can't be used.
                    thumbColor: _whileOff(outline),
                    trackOutlineColor: _whileOff(outline),
                    trackColor: _whileOff(Theme.of(context).colorScheme.surface),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static WidgetStateProperty<Color?> _whileOff(Color color) =>
      WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? null : color);
}

/// A button with an outline.
class SetupButton extends StatelessWidget {
  const SetupButton({super.key, required this.text, required this.onPressed, this.icon, this.focusNode});

  final String text;
  final IconData? icon;
  final FocusNode? focusNode;

  /// Null when it can't be pressed now.
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), icon = this.icon;
    return Padding(
      padding: EdgeInsets.symmetric(vertical: metrics.space1),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        heightFactor: 1,
        widthFactor: 1,
        child: OutlinedButton.icon(
          focusNode: focusNode,
          onPressed: onPressed,
          style: OutlinedButton.styleFrom(
            minimumSize: Size(0, metrics.controlSize),
            padding: EdgeInsets.symmetric(horizontal: metrics.space3),
            textStyle: NotedTypography.of(context).body,
            shape: RoundedRectangleBorder(borderRadius: metrics.borderMd),
            side: BorderSide(color: NotedColors.of(context).outlineControl),
          ),
          icon: icon == null ? null : Icon(icon, size: metrics.icon),
          label: Text(text),
        ),
      ),
    );
  }
}

/// The picture of a kind of chart.
IconData kindIcon(ChartKind kind) => switch (kind) {
  ChartKind.bar => Icons.align_horizontal_left_rounded,
  ChartKind.column => Icons.bar_chart_rounded,
  ChartKind.line => Icons.show_chart_rounded,
  ChartKind.area => Icons.area_chart_rounded,
  ChartKind.scatter => Icons.scatter_plot_rounded,
  ChartKind.pie => Icons.pie_chart_rounded,
  ChartKind.donut => Icons.donut_large_rounded,
  ChartKind.kpi => Icons.pin_rounded,
  ChartKind.table => Icons.table_chart_outlined,
  ChartKind.matrix => Icons.grid_on_rounded,
  ChartKind.histogram => Icons.equalizer_rounded,
  ChartKind.combo => Icons.stacked_line_chart_rounded,
};

/// The kinds of chart, as pictures with names.
class KindPicker extends StatelessWidget {
  const KindPicker({super.key, required this.kinds, required this.value, required this.onChosen});

  final List<ChartKind> kinds;
  final ChartKind? value;
  final void Function(ChartKind kind) onChosen;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), type = NotedTypography.of(context);
    final scheme = Theme.of(context).colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final least = MediaQuery.textScalerOf(context).scale(60), width = constraints.maxWidth;
        final fit = math.max(1, (width + metrics.space1) ~/ (least + metrics.space1));
        // Not one alone in the last line.
        final across = fit < kinds.length && fit > 1 && kinds.length % fit == 1 ? math.max(2, fit - 1) : fit;
        return Wrap(
          spacing: metrics.space1,
          runSpacing: metrics.space1,
          children: [
            for (final kind in kinds)
              SizedBox(
                width: (width - metrics.space1 * (across - 1)) / across - 0.01,
                child: MergeSemantics(
                  child: Semantics(
                    label: kindName(kind),
                    inMutuallyExclusiveGroup: true,
                    selected: kind == value,
                    child: OutlinedButton(
                      key: setupKey('kind-${kind.name}'),
                      onPressed: () {
                        if (kind != value) onChosen(kind);
                      },
                      style: OutlinedButton.styleFrom(
                        minimumSize: Size(0, metrics.controlSize),
                        padding: EdgeInsets.symmetric(vertical: metrics.space2, horizontal: metrics.space1),
                        textStyle: kind == value ? type.small.copyWith(fontWeight: FontWeight.w600) : type.small,
                        shape: RoundedRectangleBorder(borderRadius: metrics.borderMd),
                        side: BorderSide(
                          color: kind == value ? scheme.primary : NotedColors.of(context).outlineControl,
                        ),
                        backgroundColor: kind == value ? scheme.primaryContainer : null,
                        foregroundColor: kind == value ? scheme.primary : scheme.onSurface,
                      ),
                      child: ExcludeSemantics(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(kindIcon(kind), size: metrics.icon),
                            SizedBox(height: metrics.space1),
                            Text(kindName(kind).replaceFirst(' chart', ''), maxLines: 1, softWrap: false),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
