// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../collection_model.dart';
import 'dialog_parts.dart';

/// The name typed in a dialog.
const Key collectionNameFieldKey = ValueKey('collection-name-field');

/// Asks for a name. [problem] says why one can't be taken, or null. The answer
/// is null when the dialog was left.
Future<String?> askCollectionName(
  BuildContext context, {
  required String title,
  required String action,
  required String? Function(String name) problem,
  String name = '',
}) async {
  final answer = await showDialog<NewField>(
    context: context,
    builder: (_) =>
        _NameDialog(title: title, action: action, name: name, hasType: false, problem: (name, _, _) => problem(name)),
  );
  return answer?.$1;
}

/// Says that [name], typed in a dialog that has closed, isn't saved because of [why],
/// and offers it.
void offerCollectionName(ScaffoldMessengerState? messenger, String name, String why) =>
    showTypedTextNotice(messenger, message: "What you typed isn't saved. $why", text: name);

/// The name, the type and the unit of a new field. Only a number has a unit.
typedef NewField = (String name, CollectionFieldType type, String? unit);

/// Asks for a [NewField].
Future<NewField?> askNewField(
  BuildContext context, {
  required String? Function(String name, CollectionFieldType type, String? unit) problem,
}) => showDialog<NewField>(
  context: context,
  builder: (_) => _NameDialog(title: 'Add field', action: 'Add', name: '', hasType: true, problem: problem),
);

class _NameDialog extends StatefulWidget {
  const _NameDialog({
    required this.title,
    required this.action,
    required this.name,
    required this.hasType,
    required this.problem,
  });

  final String title;
  final String action;
  final String name;
  final bool hasType;
  final String? Function(String name, CollectionFieldType type, String? unit) problem;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final TextEditingController _name = TextEditingController(text: widget.name)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.name.length);
  final TextEditingController _unit = TextEditingController();
  CollectionFieldType _type = CollectionFieldType.text;
  String? _problem;

  @override
  void dispose() {
    _name.dispose();
    _unit.dispose();
    super.dispose();
  }

  void _done() {
    final unit = _type == CollectionFieldType.number && _unit.text.trim().isNotEmpty ? _unit.text : null;
    final problem = widget.problem(_name.text, _type, unit);
    if (problem == null) {
      Navigator.pop(context, (_name.text, _type, unit));
    } else {
      setState(() => _problem = problem);
    }
  }

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context);
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 320,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: collectionNameFieldKey,
                controller: _name,
                autofocus: true,
                decoration: InputDecoration(labelText: 'Name', errorText: _problem, errorMaxLines: 3),
                onChanged: (_) {
                  if (_problem != null) setState(() => _problem = null);
                },
                onSubmitted: (_) => _done(),
              ),
              if (widget.hasType) ...[
                SizedBox(height: metrics.space3),
                PickField<CollectionFieldType>(
                  key: const ValueKey('collection-type-field'),
                  label: 'Type',
                  value: _type,
                  items: fieldTypeItems,
                  onPicked: (to) => setState(() {
                    _type = to;
                    _problem = null;
                  }),
                ),
                if (_type == CollectionFieldType.number) ...[
                  SizedBox(height: metrics.space3),
                  TextField(
                    key: const ValueKey('collection-unit-field'),
                    controller: _unit,
                    decoration: const InputDecoration(labelText: 'Unit', hintText: 'For example kg'),
                    onSubmitted: (_) => _done(),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(key: const ValueKey('collection-name-done'), onPressed: _done, child: Text(widget.action)),
      ],
    );
  }
}

/// Asks before a field with [values] values is deleted.
Future<bool> confirmDeleteField(BuildContext context, CollectionField field, int values) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete "${field.name}"?'),
        content: Text(values == 1 ? '1 record has a value in it.' : '$values records have a value in it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('collection-delete-field'),
            style: notedDestructiveButtonStyle(context),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    ) ??
    false;

/// Asks what to do with the [extra] columns of a paste that have no field. Null
/// to paste nothing.
Future<PasteColumns?> askExtraColumns(BuildContext context, int extra) => showDialog<PasteColumns>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('More columns than fields'),
    content: Text(
      extra == 1
          ? 'The last copied column has no field to go to.'
          : 'The last $extra copied columns have no field to go to.',
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      TextButton(
        key: const ValueKey('collection-leave-out'),
        onPressed: () => Navigator.pop(context, PasteColumns.leaveOut),
        child: const Text('Leave out'),
      ),
      FilledButton(
        key: const ValueKey('collection-add-columns'),
        onPressed: () => Navigator.pop(context, PasteColumns.add),
        child: Text(extra == 1 ? 'Add a text field' : 'Add $extra text fields'),
      ),
    ],
  ),
);
