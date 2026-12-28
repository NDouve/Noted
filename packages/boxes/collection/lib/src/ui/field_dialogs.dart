// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../collection_model.dart';
import 'collection_dialogs.dart';
import 'collection_editor.dart';
import 'dialog_parts.dart';

const String _fieldGone = collectionFieldGoneNotice;

/// Edits the field [field]: its name, type, unit and choices. The name and the
/// unit are written together when the dialog is left, in any way, the others at
/// once. Nothing opens for a box that is gone from the screen.
Future<void> showFieldSettings(BuildContext context, CollectionEditor editor, String field) async {
  if (editor.hasLeft) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _FieldSettings(editor: editor, field: field),
  );
}

/// Shows what giving the field [field] the type [to] would do, and does it when
/// the user says so.
Future<void> showTypeChange(
  BuildContext context,
  CollectionEditor editor,
  String field,
  CollectionFieldType to,
) async {
  // A page's address becomes a page with its title.
  if (to == CollectionFieldType.page) await editor.loadTitles();
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _TypeChangeDialog(editor: editor, field: field, to: to),
  );
}

class _FieldSettings extends StatefulWidget {
  const _FieldSettings({required this.editor, required this.field});

  final CollectionEditor editor;
  final String field;

  @override
  State<_FieldSettings> createState() => _FieldSettingsState();
}

class _FieldSettingsState extends State<_FieldSettings> {
  CollectionEditor get _editor => widget.editor;
  CollectionField? get _field => _editor.data.field(widget.field);

  late final String _startName = _field?.name ?? '', _startUnit = _field?.unit ?? '';
  late final TextEditingController _name = TextEditingController(text: _startName);
  late final TextEditingController _unit = TextEditingController(text: _startUnit);
  final TextEditingController _choice = TextEditingController();
  final FocusNode _choiceFocus = FocusNode(debugLabel: 'New choice');
  String? _problem;
  String? _choiceProblem;

  // Leaving was refused once, with the reason, so the next time it leaves the
  // typed text.
  bool _isLeft = false;

  @override
  void dispose() {
    _name.dispose();
    _unit.dispose();
    _choice.dispose();
    _choiceFocus.dispose();
    super.dispose();
  }

  void _done() {
    if (_save()) Navigator.pop(context);
  }

  // Escape, a tap outside, or the system's way back.
  void _leave() {
    if (_isLeft || _save()) return Navigator.pop(context);
    _isLeft = true;
  }

  void _typed() {
    _isLeft = false;
    if (_problem != null) setState(() => _problem = null);
  }

  // Writes what was typed. False when it was refused, and the dialog says why.
  bool _save() {
    final field = _field;
    // The dialog says that it is gone.
    if (field == null) return true;
    // A typed choice that wasn't added yet is meant too.
    if ((field.type?.hasChoices ?? false) && !_addChoice()) return false;
    // What wasn't touched here may have changed elsewhere since, and stays.
    final name = _name.text == _startName ? field.name : _name.text;
    final hasUnit = field.type == CollectionFieldType.number && _unit.text != _startUnit;
    if (_name.text == _startName && !hasUnit) return true;
    final unit = hasUnit ? _unit.text : field.unit;
    final problem = _editor.writeFromDialog((commands) => commands.editField(field.id, name: name, unit: unit));
    if (problem != null) setState(() => _problem = problem);
    return problem == null;
  }

  // The choices are written at once, a step each.
  void _write(CollectionOutcome Function(CollectionCommands commands) change) =>
      setState(() => _problem = _editor.writeFromDialog(change));

  // False when the typed choice was refused, and stays.
  bool _addChoice() {
    if (_choice.text.trim().isEmpty) return true;
    final problem = _editor.writeFromDialog((commands) => commands.addChoice(widget.field, _choice.text));
    setState(() => _choiceProblem = problem);
    if (problem == null) _choice.clear();
    _choiceFocus.requestFocus();
    return problem == null;
  }

  Future<void> _renameChoice(CollectionChoice choice) async {
    final name = await askCollectionName(
      context,
      title: 'Rename choice',
      action: 'Rename',
      name: choice.name,
      problem: (name) => switch (_editor.commands.renameChoice(widget.field, choice.id, name)) {
        CollectionRefused(:final message) => message,
        _ => null,
      },
    );
    if (name == null || !mounted) return;
    _write((commands) => commands.renameChoice(widget.field, choice.id, name));
    if (_problem case final why?) offerCollectionName(ScaffoldMessenger.maybeOf(context), name, why);
  }

  Future<void> _deleteChoice(CollectionChoice choice) async {
    int uses() => _editor.commands.choiceUses(widget.field, choice.id);
    // More records may have got it while the question was open.
    for (var asked = 0; uses() > asked;) {
      asked = uses();
      if (!await confirmDeleteChoice(context, choice, asked) || !mounted) return;
    }
    _write((commands) => commands.deleteChoice(widget.field, choice.id));
  }

  @override
  Widget build(BuildContext context) => BoxListener(
    listenable: _editor,
    builder: (context) {
      final field = _field, metrics = NotedMetrics.of(context), type = NotedTypography.of(context);
      final gap = SizedBox(height: metrics.space3);
      final dialog = CollectionDialog(
        title: 'Field settings',
        problem: _problem ?? (field == null ? _fieldGone : null),
        slivers: [
          if (field != null) ...[
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // The floating label of a field needs a line of its own.
                  SizedBox(height: metrics.space1),
                  TextField(
                    key: const ValueKey('collection-field-name'),
                    controller: _name,
                    autofocus: true,
                    decoration: const InputDecoration(labelText: 'Name'),
                    onChanged: (_) => _typed(),
                    onSubmitted: (_) => _done(),
                  ),
                  gap,
                  PickField<CollectionFieldType>(
                    key: const ValueKey('collection-field-type'),
                    label: 'Type',
                    value: field.type,
                    hint: field.typeName,
                    items: fieldTypeItems,
                    onPicked: field.type == null
                        ? null
                        : (to) => to == field.type ? null : unawaited(showTypeChange(context, _editor, field.id, to)),
                  ),
                  if (field.type == null)
                    DialogNote(
                      collectionRefusalMessage(CollectionRefusalReason.unknownType, _editor.module.limits),
                    ),
                  if (field.type == CollectionFieldType.number) ...[
                    gap,
                    TextField(
                      key: const ValueKey('collection-field-unit'),
                      controller: _unit,
                      decoration: const InputDecoration(labelText: 'Unit', hintText: 'For example kg'),
                      onChanged: (_) => _typed(),
                      onSubmitted: (_) => _done(),
                    ),
                  ],
                ],
              ),
            ),
            if (field.type?.hasChoices ?? false) ...[
              SliverToBoxAdapter(
                child: Semantics(
                  header: true,
                  child: Text('Choices', style: type.bodyStrong),
                ),
              ),
              OrderedRows(
                rows: [
                  for (final choice in field.choices)
                    OrderedRow(
                      id: choice.id,
                      label: choice.name,
                      onTap: () => unawaited(_renameChoice(choice)),
                      more: [
                        (
                          id: 'rename',
                          label: 'Rename',
                          icon: Icons.drive_file_rename_outline_rounded,
                          isDestructive: false,
                          run: () => unawaited(_renameChoice(choice)),
                        ),
                        (
                          id: 'delete',
                          label: 'Delete',
                          icon: Icons.delete_outline_rounded,
                          isDestructive: true,
                          run: () => unawaited(_deleteChoice(choice)),
                        ),
                      ],
                    ),
                ],
                onMove: (id, {before, after}) =>
                    _write((commands) => commands.moveChoice(field.id, id, before: before, after: after)),
              ),
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.only(top: metrics.space1),
                  child: TextField(
                    key: const ValueKey('collection-new-choice'),
                    controller: _choice,
                    focusNode: _choiceFocus,
                    decoration: InputDecoration(
                      labelText: 'New choice',
                      errorText: _choiceProblem,
                      errorMaxLines: 3,
                      suffixIcon: IconButton(
                        key: const ValueKey('collection-add-choice'),
                        tooltip: 'Add choice',
                        icon: const Icon(Icons.add_rounded),
                        onPressed: _addChoice,
                      ),
                    ),
                    onChanged: (_) {
                      _typed();
                      if (_choiceProblem != null) setState(() => _choiceProblem = null);
                    },
                    // It stays for the next one.
                    onEditingComplete: _addChoice,
                  ),
                ),
              ),
            ],
          ],
        ],
        actions: [
          FilledButton(key: const ValueKey('collection-done'), onPressed: _done, child: const Text('Done')),
        ],
      );
      return PopScope<Object?>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _leave();
        },
        child: dialog,
      );
    },
  );
}

/// Asks before a choice that [uses] records have is deleted.
Future<bool> confirmDeleteChoice(BuildContext context, CollectionChoice choice, int uses) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete "${choice.name}"?'),
        content: Text(uses == 1 ? '1 record has it, and loses it.' : '$uses records have it, and lose it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          OutlinedButton(
            key: const ValueKey('collection-delete-choice'),
            style: notedDestructiveButtonStyle(context),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    ) ??
    false;

class _TypeChangeDialog extends StatefulWidget {
  const _TypeChangeDialog({required this.editor, required this.field, required this.to});

  final CollectionEditor editor;
  final String field;
  final CollectionFieldType to;

  @override
  State<_TypeChangeDialog> createState() => _TypeChangeDialogState();
}

class _TypeChangeDialogState extends State<_TypeChangeDialog> {
  late CollectionTypeChange? _plan = _work();
  String? _problem;

  late String _name = widget.editor.data.field(widget.field)?.name ?? '';

  // Why there is nothing to change any more.
  String get _noPlan {
    final field = widget.editor.data.field(widget.field);
    if (field == null) return _fieldGone;
    if (field.type == widget.to) return '"${field.name}" has the type ${widget.to.label} already.';
    return collectionRefusalMessage(CollectionRefusalReason.unknownType, widget.editor.module.limits);
  }

  CollectionTypeChange? _work() => widget.editor.commands.typeChange(widget.field, widget.to);

  // The plan is for the data it was worked out from. When that isn't what the
  // page has any more, nothing changes, and what the change would do now shows.
  void _change() {
    final problem = widget.editor.writeFromDialog((commands) => commands.changeType(_plan!));
    if (problem == null) return Navigator.pop(context);
    setState(() {
      _plan = _work();
      _name = widget.editor.data.field(widget.field)?.name ?? _name;
      _problem = _plan == null && !widget.editor.hasLeft ? _noPlan : problem;
    });
  }

  static String _values(int count, String one, String many) => count == 1 ? '1 value $one' : '$count values $many';

  @override
  Widget build(BuildContext context) {
    final plan = _plan, type = NotedTypography.of(context), metrics = NotedMetrics.of(context);
    // Each part: what it says, and the first ones of it.
    final parts = <(String, List<String>, int)>[
      if (plan != null) ...[
        if (plan.converted + plan.kept + plan.unreadable == 0)
          ('No record has a value in this field.', const [], 0)
        else
          (_values(plan.converted, 'converts.', 'convert.'), const [], 0),
        if (plan.kept > 0)
          (
            _values(plan.kept, "doesn't fit. It is kept as text:", "don't fit. They are kept as text:"),
            plan.firstKept,
            plan.kept,
          ),
        if (plan.rewritten > 0)
          (
            _values(plan.rewritten, 'is written differently:', 'are written differently:'),
            [for (final (from, to) in plan.firstRewritten) '${_short(from)}  →  ${_short(to)}'],
            plan.rewritten,
          ),
        if (plan.lostTitles > 0)
          (
            plan.lostTitles == 1 ? "1 page title isn't kept:" : "${plan.lostTitles} page titles aren't kept:",
            plan.firstLostTitles,
            plan.lostTitles,
          ),
        if (plan.newChoices.isNotEmpty)
          (
            plan.newChoices.length == 1 ? '1 choice is made:' : '${plan.newChoices.length} choices are made:',
            [for (final choice in plan.newChoices.take(_shownNames)) choice.name],
            plan.newChoices.length,
          ),
        if (plan.mergedNames.isNotEmpty)
          (
            'These names differ from a choice only in case, and become that one:',
            [...plan.mergedNames.take(_shownNames)],
            plan.mergedNames.length,
          ),
        if (plan.unreadable > 0)
          (
            _values(plan.unreadable, "can't be read. It stays as it is.", "can't be read. They stay as they are."),
            const [],
            0,
          ),
      ],
    ];
    return CollectionDialog(
      title: 'Change "$_name" to ${widget.to.label}?',
      problem: _problem ?? (plan == null ? _noPlan : null),
      slivers: [
        SliverList.list(
          children: [
            for (final (text, first, count) in parts)
              Padding(
                padding: EdgeInsets.only(bottom: metrics.space2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(text, style: type.body),
                    for (final each in first)
                      Padding(
                        padding: EdgeInsets.only(left: metrics.space3, top: 2),
                        child: Text(
                          _short(each),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: type.small.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                      ),
                    if (count > first.length)
                      Padding(
                        padding: EdgeInsets.only(left: metrics.space3, top: 2),
                        child: Text('and ${count - first.length} more', style: type.small),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ],
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const ValueKey('collection-change-type'),
          onPressed: plan == null ? null : _change,
          child: const Text('Change'),
        ),
      ],
    );
  }

  static const int _shownNames = 10;

  // A value can be very long, and have lines.
  static String _short(String text) =>
      (text.length > 200 ? '${text.substring(0, 200)}…' : text).replaceAll(RegExp(r'[\r\n]+'), ' ');
}
