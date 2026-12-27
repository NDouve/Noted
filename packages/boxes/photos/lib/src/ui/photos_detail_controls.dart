// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'active_photos.dart';
import 'photos_controls.dart';
import 'photos_field_keys.dart';

/// The key of the panel's field with [name].
Key photosFieldKey(String name) => ValueKey('photos-field-$name');

/// Has the outline of the theme's buttons around a control that isn't one, while
/// it has the keyboard.
class PhotosFocusRing extends StatefulWidget {
  const PhotosFocusRing({super.key, required this.child});

  final Widget child;

  @override
  State<PhotosFocusRing> createState() => _PhotosFocusRingState();
}

class _PhotosFocusRingState extends State<PhotosFocusRing> {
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

/// One line of the panel: what it is, and its control or its value. The control
/// is under a label that has no room beside it.
class PhotosDetailRow extends StatelessWidget {
  const PhotosDetailRow({super.key, required this.label, this.isWide = false, required this.child});

  final String label;

  /// The control has all the width, whatever room its label leaves.
  final bool isWide;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), text = Text(label, style: _label(context));
    return Padding(
      padding: EdgeInsets.symmetric(vertical: metrics.space1 / 2),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final width = constraints.maxWidth, room = width - metrics.space2;
          final isUnder = isWide || room * 2 / 5 < _widestWord(context);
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
class PhotosDetailValue extends StatelessWidget {
  const PhotosDetailValue(this.label, this.value, {super.key, this.maxLines});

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
      child: PhotosDetailRow(
        label: label,
        // The text says all of it already.
        child: maxLines == null || value.isEmpty
            ? text
            : Tooltip(message: value, excludeFromSemantics: true, child: text),
      ),
    );
  }
}

class PhotosDetailHeading extends StatelessWidget {
  const PhotosDetailHeading(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(vertical: NotedMetrics.of(context).space2),
    child: Semantics(header: true, child: Text(text, style: NotedTypography.of(context).bodyStrong)),
  );
}

/// A sentence, with a warning sign when it [isProblem].
class PhotosDetailText extends StatelessWidget {
  const PhotosDetailText(this.text, {super.key, this.isProblem = false});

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

/// A text, a number or a date that can be typed. What is typed is the box's
/// open field from the first character on, so everything that ends such a field
/// ends this one; until then it follows the box.
class PhotosDetailField extends StatefulWidget {
  PhotosDetailField({
    required this.box,
    required this.name,
    required this.label,
    required this.target,
    required this.onLeave,
    String item = '',
    this.hint,
  }) : super(key: ValueKey(('photos-field', name, item)));

  final ActivePhotos box;

  /// For [photosFieldKey].
  final String name;
  final String label;
  final PhotosTextTarget target;

  /// What an empty field says.
  final String? hint;

  /// The keyboard goes back to the photo.
  final VoidCallback onLeave;

  @override
  State<PhotosDetailField> createState() => _PhotosDetailFieldState();
}

class _PhotosDetailFieldState extends State<PhotosDetailField> {
  late final TextEditingController _text = TextEditingController(text: _value);
  late final FocusNode _focus = FocusNode(debugLabel: 'Photos ${widget.name}')..addListener(_onFocus);

  // There from the first typed character until that is written or dropped.
  PhotosTextEntry? _entry;

  ActivePhotos get _box => widget.box;
  String get _value => _box.textOf(widget.target);

  @override
  void initState() {
    super.initState();
    _answer();
  }

  @override
  void didUpdateWidget(PhotosDetailField oldWidget) {
    super.didUpdateWidget(oldWidget);
    _follow();
    _answer();
  }

  @override
  void dispose() {
    _focus
      ..removeListener(_onFocus)
      ..dispose();
    final box = _box, entry = _entry, text = _text;
    box.panelFocusChanged(this, hasFocus: false);
    if (entry != null && identical(box.text, entry)) {
      // Nothing can change while the tree is built, and the text is read once
      // more.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        box.endPanelText(entry);
        text.dispose();
      });
    } else {
      text.dispose();
    }
    super.dispose();
  }

  void _answer() {
    final opening = _box.takeRequest(widget.target);
    if (opening == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return opening.close();
      _focus.requestFocus();
      // It has the keyboard then, and its text selected.
      scheduleMicrotask(() {
        opening
          ..arrived()
          ..writeWith((key) => _write(key, opening));
      });
    });
  }

  // Does what a key does that was pressed before the field had the keyboard.
  FutureOr<void> _write(PhotosFieldKey key, PhotosFieldOpening opening) {
    if (!mounted) return null;
    final before = _text.text;
    void changed() {
      if (mounted && _text.text != before) _onChanged(_text.text);
    }

    if (key.isEnter) {
      if (key.isRepeat) return null;
      _onDone();
      // By touch the field is left, unless what is typed is refused.
      if (NotedMetrics.of(context).touch && _entry?.problem == null) opening.close();
    } else if (key.key == LogicalKeyboardKey.escape) {
      if (!key.isRepeat && !_escape()) opening.close();
    } else if (key.key == LogicalKeyboardKey.tab) {
      // Losing the keyboard writes it.
      key.isShift ? _focus.previousFocus() : _focus.nextFocus();
      opening.close();
    } else if (key.isPaste) {
      return key.paste(_text, widget.target.most, isOpen: () => mounted).then((_) => changed());
    } else {
      key.edit(_text, widget.target.most);
      changed();
    }
    return null;
  }

  // Takes back what is typed; false when nothing was, and the field is left.
  bool _escape() {
    if (_entry != null && identical(_box.text, _entry)) {
      _box.dropText();
      // Now, not with the next frame: a key may come first.
      _follow();
      return true;
    }
    widget.onLeave();
    return false;
  }

  // Shows what the box has now, unless something is typed.
  void _follow() {
    if (identical(_box.text, _entry) && _entry != null) return;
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
    _box.panelFocusChanged(this, hasFocus: _focus.hasFocus);
    if (_focus.hasFocus) {
      if (_entry == null) _text.selection = _all(_text.text);
      return;
    }
    // The app that loses the focus takes nothing from the user.
    final state = WidgetsBinding.instance.lifecycleState;
    if (state != null && state != AppLifecycleState.resumed) return;
    // What was refused has been said, as when a menu opens over the field.
    if (_entry != null && _entry!.problem == null && identical(_box.text, _entry)) _box.commitText();
  }

  void _onChanged(String text) {
    _entry = _box.typeInPanel(widget.target, _text, onRecall: _recall);
    if (_entry == null) _follow();
  }

  void _onDone() {
    if (_entry != null && !_box.commitText()) return;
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
    final style = NotedTypography.of(context).body;
    final problem = _entry?.problem;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        PhotosDetailRow(
          label: widget.label,
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _onKey,
            // The label is read with the field, not before it.
            child: Semantics(
              label: widget.label,
              child: TextField(
                key: photosFieldKey(widget.name),
                controller: _text,
                focusNode: _focus,
                inputFormatters: [PhotosOneLine(widget.target.most)],
                textInputAction: TextInputAction.done,
                style: style,
                decoration: photosFieldDecoration(context, isProblem: problem != null).copyWith(hintText: widget.hint),
                // A press on the photo ends it when it is no pinch.
                onTapOutside: (_) {},
                onChanged: _onChanged,
                onEditingComplete: _onDone,
              ),
            ),
          ),
        ),
        if (problem != null) PhotosDetailText(problem, isProblem: true),
      ],
    );
  }
}

/// A choice of many, in a menu.
class PhotosDetailMenu<T> extends StatelessWidget {
  const PhotosDetailMenu({
    super.key,
    required this.label,
    required this.value,
    required this.choices,
    required this.onChosen,
    this.isWide = false,
  });

  final String label;
  final T value;
  final Map<T, String> choices;
  final void Function(T value) onChosen;

  /// It has the width of the panel, for long names.
  final bool isWide;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), type = NotedTypography.of(context);
    final values = [...choices.keys];
    return PhotosDetailRow(
      label: label,
      isWide: isWide,
      child: Semantics(
        label: label,
        child: PhotosFocusRing(
          child: PopupMenuButton<int>(
            tooltip: '',
            // By its place: a menu tells of no null that is chosen.
            initialValue: values.indexOf(value),
            onSelected: (index) {
              if (values[index] != value) onChosen(values[index]);
            },
            itemBuilder: (context) => [
              for (final (index, choice) in values.indexed)
                NotedMenuItem<int>(
                  value: index,
                  label: choices[choice]!,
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
                    child: Tooltip(
                      // For a name that has no room.
                      message: choices[value],
                      excludeFromSemantics: true,
                      child: Text(choices[value]!, style: type.body, overflow: TextOverflow.ellipsis),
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

/// A command of the panel.
class PhotosDetailButton extends StatelessWidget {
  const PhotosDetailButton({super.key, required this.text, required this.onPressed, this.focusNode});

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
