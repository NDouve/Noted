// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../collection_model.dart';
import 'collection_cell_view.dart';

/// The key of the field that a cell is typed in.
const Key collectionCellEditorKey = ValueKey('collection-cell-editor');

/// The key of the list of choices.
const Key collectionChoicesKey = ValueKey('collection-choices');

/// What the list under a choice's typed text offers: the choices whose names
/// have the text, then the choice it would make.
final class ChoiceOptions {
  ChoiceOptions(CollectionField field, String typed) {
    final text = typed.trim(), wanted = text.toLowerCase();
    choices = wanted.isEmpty
        ? field.choices
        : [
            for (final choice in field.choices)
              if (choice.name.toLowerCase().contains(wanted)) choice,
          ];
    create = text.isNotEmpty && field.choiceNamed(text) == null && isChoiceName(text) ? text : null;
  }

  late final List<CollectionChoice> choices;

  /// The name of the choice to make; null when there is one called that.
  late final String? create;

  int get length => choices.length + (create == null ? 0 : 1);
}

/// The editor of one value: a text field, and what its type needs beside it. It
/// is laid over a cell, and a form can show it in place.
class CollectionValueEditor extends StatelessWidget {
  const CollectionValueEditor({
    super.key,
    required this.field,
    required this.text,
    required this.focus,
    required this.onDone,
    required this.readOnly,
    this.isMultiline = false,
    this.onPickDate,
    this.onPickPage,
  });

  final CollectionField field;
  final TextEditingController text;
  final FocusNode focus;

  /// The keyboard's own Done key.
  final VoidCallback onDone;
  final bool readOnly;

  /// Whether the keyboard's Enter makes a line break instead of [onDone].
  final bool isMultiline;

  /// Opens the calendar of a date.
  final VoidCallback? onPickDate;

  /// Opens the app's page picker.
  final VoidCallback? onPickPage;

  @override
  Widget build(BuildContext context) {
    final type = field.type;
    final long = type == CollectionFieldType.longText;
    final pick = switch (type) {
      CollectionFieldType.date => onPickDate,
      CollectionFieldType.page => onPickPage,
      _ => null,
    };
    final input = Semantics(
      label: field.heading,
      child: TextField(
        key: collectionCellEditorKey,
        controller: text,
        focusNode: focus,
        readOnly: readOnly,
        style: collectionCellStyle(context),
        // Several lines, so a line break in the value stays; Enter ends the
        // draft all the same.
        maxLines: null,
        minLines: long ? 4 : null,
        keyboardType: switch (type) {
          _ when isMultiline => TextInputType.multiline,
          CollectionFieldType.number => const TextInputType.numberWithOptions(signed: true, decimal: true),
          CollectionFieldType.url => TextInputType.url,
          _ => TextInputType.text,
        },
        textInputAction: isMultiline ? TextInputAction.newline : TextInputAction.done,
        autocorrect: long,
        enableSuggestions: long,
        smartDashesType: SmartDashesType.disabled,
        smartQuotesType: SmartQuotesType.disabled,
        decoration: const InputDecoration(
          isCollapsed: true,
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          contentPadding: EdgeInsets.symmetric(horizontal: collectionCellPadding, vertical: 5),
        ),
        onTapOutside: (_) {},
        onEditingComplete: onDone,
      ),
    );
    if (pick == null) return input;
    final metrics = NotedMetrics.of(context);
    final isDate = type == CollectionFieldType.date;
    return Row(
      children: [
        Expanded(child: input),
        Tooltip(
          message: isDate ? 'Pick a date' : 'Pick a page',
          child: InkWell(
            key: const ValueKey('collection-pick'),
            canRequestFocus: false,
            onTap: pick,
            child: SizedBox(
              width: metrics.touch ? metrics.touchTarget : 24,
              height: metrics.touch ? metrics.touchTarget : 24,
              child: Icon(
                isDate ? Icons.calendar_month_rounded : Icons.description_outlined,
                size: 16,
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// The choices of a field under the text that filters them.
class ChoiceList extends StatefulWidget {
  const ChoiceList({
    super.key,
    required this.field,
    required this.text,
    required this.highlight,
    required this.chosen,
    required this.onPick,
    required this.onCreate,
  });

  final CollectionField field;
  final TextEditingController text;

  /// The place in the list that Enter takes, or -1.
  final ValueNotifier<int> highlight;

  /// The ids of the choices the cell has.
  final Set<String> chosen;
  final ValueChanged<CollectionChoice> onPick;
  final VoidCallback onCreate;

  /// The height of a row; it follows the text size.
  static double rowHeight(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    return math.max(metrics.rowSize, MediaQuery.textScalerOf(context).scale(20) + 8);
  }

  @override
  State<ChoiceList> createState() => _ChoiceListState();
}

class _ChoiceListState extends State<ChoiceList> {
  final ScrollController _scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.highlight.addListener(_show);
  }

  @override
  void dispose() {
    widget.highlight.removeListener(_show);
    _scroll.dispose();
    super.dispose();
  }

  // The arrows go past the end of what shows.
  void _show() {
    final at = widget.highlight.value;
    if (at < 0 || !_scroll.hasClients) return;
    final height = ChoiceList.rowHeight(context), position = _scroll.position;
    final top = at * height, bottom = top + height - position.viewportDimension;
    if (position.pixels > top) {
      _scroll.jumpTo(top);
    } else if (position.pixels < bottom) {
      _scroll.jumpTo(bottom);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ChoiceList(:field, :text, :highlight, :chosen, :onPick, :onCreate) = widget;
    final scheme = Theme.of(context).colorScheme;
    final metrics = NotedMetrics.of(context);
    final style = collectionCellStyle(context);
    final height = ChoiceList.rowHeight(context);
    return ListenableBuilder(
      listenable: Listenable.merge([text, highlight]),
      builder: (context, _) {
        final options = ChoiceOptions(field, text.text);
        if (options.length == 0) {
          return Padding(
            padding: EdgeInsets.all(metrics.space2),
            child: Text(
              'No choices yet. Type a name to create one.',
              style: NotedTypography.of(context).small.copyWith(color: scheme.onSurfaceVariant),
            ),
          );
        }
        return ListView.builder(
          key: collectionChoicesKey,
          controller: _scroll,
          padding: EdgeInsets.zero,
          shrinkWrap: true,
          itemExtent: height,
          itemCount: options.length,
          itemBuilder: (context, i) {
            final choice = i < options.choices.length ? options.choices[i] : null;
            final isChosen = choice != null && chosen.contains(choice.id);
            final label = choice?.name ?? 'Create "${options.create}"';
            return Semantics(
              button: true,
              selected: isChosen,
              label: label,
              onTap: () => choice == null ? onCreate() : onPick(choice),
              excludeSemantics: true,
              child: InkWell(
                key: ValueKey(choice == null ? 'collection-create-choice' : 'collection-choice-${choice.id}'),
                canRequestFocus: false,
                onTap: () => choice == null ? onCreate() : onPick(choice),
                child: ColoredBox(
                  color: i == highlight.value ? NotedColors.of(context).surfaceHover : Colors.transparent,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: collectionCellPadding),
                    child: Row(
                      children: [
                        choice == null
                            ? Icon(Icons.add_rounded, size: metrics.icon, color: scheme.primary)
                            : MenuCheckMark(checked: isChosen),
                        SizedBox(width: metrics.space2),
                        Expanded(
                          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
