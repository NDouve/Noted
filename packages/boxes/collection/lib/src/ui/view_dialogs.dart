// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart' show formatFlowDate, flowDayOf;

import '../../collection_model.dart';
import 'collection_cell_view.dart';
import 'collection_editor.dart';
import 'dialog_parts.dart';
import 'field_dialogs.dart';

// Each of these dialogs stays open while the page changes. It writes to the
// view it was opened for, by its id, or not at all, and says so.

const String _viewGone = 'This view was deleted, so nothing was changed.';

String _fieldDeleted(String? name) => name == null ? 'A field was deleted.' : 'The field "$name" was deleted.';

/// The names of fields and choices by their id, those that are deleted while a
/// dialog is open too, so that it can say which one went.
final class _Names {
  final Map<String, String> _byId = {};
  CollectionData? _seen;

  String? operator [](Object? id) => _byId[id];

  void see(CollectionData data) {
    if (identical(data, _seen)) return;
    _seen = data;
    for (final field in data.fields) {
      _byId[field.id] = field.name;
      for (final choice in field.choices) {
        _byId[choice.id] = choice.name;
      }
    }
  }
}

String _changedElsewhere(String what) => 'The $what was changed elsewhere. Apply again to replace it.';

/// Edits the filter of the view [view].
Future<void> showFilterDialog(BuildContext context, CollectionEditor editor, String view) => showDialog<void>(
  context: context,
  builder: (_) => _FilterDialog(editor: editor, view: view),
);

/// Edits the sort of the view [view].
Future<void> showSortDialog(BuildContext context, CollectionEditor editor, String view) => showDialog<void>(
  context: context,
  builder: (_) => _SortDialog(editor: editor, view: view),
);

/// Picks the choice field that groups the cards of the view [view].
Future<void> showGroupDialog(BuildContext context, CollectionEditor editor, String view) => showDialog<void>(
  context: context,
  builder: (_) => _GroupDialog(editor: editor, view: view),
);

/// Shows, hides and orders the fields in the view [view], and orders those of
/// the box.
Future<void> showFieldsDialog(BuildContext context, CollectionEditor editor, String view) => showDialog<void>(
  context: context,
  builder: (_) => _FieldsDialog(editor: editor, view: view),
);

List<({String value, String label, IconData? icon})> _fieldItems(Iterable<CollectionField> fields) => [
  for (final field in fields)
    if (field.type != null) (value: field.id, label: field.name, icon: fieldTypeIcon(field.type)),
];

// Filter --------------------------------------------------------------------------

/// What the value of a rule is typed or picked as.
enum _ValueKind { none, text, number, date, days, choices }

_ValueKind _kindOf(CollectionFieldType type, CollectionOperator operator) => switch (operator) {
  _ when operator.isPlain => _ValueKind.none,
  CollectionOperator.nextDays || CollectionOperator.pastDays => _ValueKind.days,
  _ => switch (type) {
    CollectionFieldType.number => _ValueKind.number,
    CollectionFieldType.date => _ValueKind.date,
    CollectionFieldType.choice || CollectionFieldType.choices => _ValueKind.choices,
    _ => _ValueKind.text,
  },
};

/// A rule that is edited. One that isn't touched stays as it was stored.
final class _RuleDraft {
  _RuleDraft(this.rule, {required this.isNew})
    : text = TextEditingController(
        text: switch (rule.value) {
          final num number => NumberCell(number).text,
          final String text => text,
          _ => '',
        },
      );

  CollectionRule rule;

  /// Whether it was added here.
  final bool isNew;
  final TextEditingController text;

  /// What is wrong with the typed text.
  String? problem;
  final Key key = UniqueKey();
}

class _FilterDialog extends StatefulWidget {
  const _FilterDialog({required this.editor, required this.view});

  final CollectionEditor editor;
  final String view;

  @override
  State<_FilterDialog> createState() => _FilterDialogState();
}

class _FilterDialogState extends State<_FilterDialog> {
  CollectionEditor get _editor => widget.editor;
  CollectionData get _data => _editor.data;
  CollectionLimits get _limits => _editor.module.limits;

  // What the view had when it was read last.
  late CollectionFilter? _start = _data.view(widget.view)?.filter;
  late String _match = _start?.match ?? CollectionFilter.matchAll;
  late final List<_RuleDraft> _rules = [
    for (final rule in _start?.rules ?? const <CollectionRule>[]) _RuleDraft(rule, isNew: false),
  ];
  String? _problem;
  final _Names _names = _Names();

  // Every key pressed would read all records.
  Timer? _wait;
  int _matching = 0;
  CollectionData? _counted;

  @override
  void initState() {
    super.initState();
    if (_rules.isEmpty) _add();
  }

  @override
  void dispose() {
    _wait?.cancel();
    for (final rule in _rules) {
      rule.text.dispose();
    }
    super.dispose();
  }

  // A rule on the active field, or else the first one there is.
  void _add() {
    final fields = _data.fields.where((field) => field.type != null);
    final active = _editor.activeField;
    final field = active?.type != null ? active : fields.firstOrNull;
    if (field == null) return;
    _rules.add(_RuleDraft(CollectionRule(field.id, CollectionOperator.forType(field.type!).first.key), isNew: true));
  }

  CollectionFilter get _filter => CollectionFilter(
    match: _match,
    rules: [
      for (final draft in _rules)
        if (!_saysNothing(draft)) draft.rule,
    ],
    extra: _start?.extra ?? const {},
  );

  // It was added and never got a value.
  bool _saysNothing(_RuleDraft draft) =>
      draft.isNew &&
      (ruleProblem(_data, draft.rule) == CollectionRuleProblem.noValue ||
          (draft.rule.value == null && !(CollectionOperator.of(draft.rule.op)?.isPlain ?? false)));

  // Why a rule can't be saved because its field or a choice of it was deleted,
  // or null. One that is stored in [now] as it is stays.
  String? _goneProblem(CollectionFilter? now) {
    for (final draft in _rules) {
      final rule = draft.rule, field = _data.field(rule.field);
      if (_saysNothing(draft) || (now?.rules.contains(rule) ?? false)) continue;
      if (field == null) return '${_fieldDeleted(_names[rule.field])} Pick another one for its rule, or remove the rule.';
      final ids = rule.value;
      if (!(field.type?.hasChoices ?? false) || ids is! List<Object?>) continue;
      final left = [
        for (final id in ids)
          if (id is! String || field.choice(id) != null) id,
      ];
      if (left.length == ids.length) continue;
      final name = _names[ids.firstWhere((id) => !left.contains(id))];
      // It can't be unticked, because it isn't in the list.
      draft.rule = rule.withValue(left.isEmpty ? null : left);
      return '${name == null ? 'A choice of "${field.name}"' : 'The choice "$name"'} was deleted, '
          'and is out of the rule now. Apply again to save it.';
    }
    return null;
  }

  void _count() {
    _wait?.cancel();
    _counted = _data;
    final view = _data.view(widget.view);
    _matching = view == null
        ? 0
        : shownRecords(
            _data,
            view.copyWith(filter: (_filter,), sort: const []),
            today: _editor.module.clock(),
          ).length;
  }

  // Something was picked or removed.
  void _changed(VoidCallback change) => setState(() {
    _problem = null;
    change();
    _count();
  });

  void _setRule(_RuleDraft draft, String field, CollectionOperator operator) {
    final old = draft.rule, oldType = _data.field(old.field)?.type, oldOperator = CollectionOperator.of(old.op);
    final kind = _kindOf(_data.field(field)!.type!, operator);
    final keeps =
        oldType != null &&
        oldOperator != null &&
        _kindOf(oldType, oldOperator) == kind &&
        (field == old.field || kind != _ValueKind.choices);
    if (!keeps) {
      draft.text.clear();
      draft.problem = null;
    }
    draft.rule = CollectionRule(field, operator.key, value: keeps ? old.value : null, extra: old.extra);
  }

  void _pickField(_RuleDraft draft, String id) {
    if (id == draft.rule.field) return;
    final operators = CollectionOperator.forType(_data.field(id)!.type!);
    final now = CollectionOperator.of(draft.rule.op);
    _changed(() => _setRule(draft, id, operators.contains(now) ? now! : operators.first));
  }

  void _typed(_RuleDraft draft, _ValueKind kind, {bool isPicked = false}) {
    final text = draft.text.text, field = _data.field(draft.rule.field);
    final (Object? value, CollectionRefusalReason? problem) = switch (kind) {
      _ValueKind.number => (
        readNumber(text.trim(), unit: field?.unit, leadingZeros: true),
        CollectionRefusalReason.notANumber,
      ),
      _ValueKind.date => (readDate(text.trim()), CollectionRefusalReason.notADate),
      _ValueKind.days => (_readDays(text.trim()), null),
      _ => (text, null),
    };
    setState(() {
      _problem = null;
      draft
        ..rule = draft.rule.withValue(text.isEmpty ? null : value)
        ..problem = text.trim().isEmpty || value != null
            ? null
            : problem == null
            ? 'Type a number of days from 0 to 1,000,000.'
            : collectionRefusalMessage(problem, _limits);
    });
    _wait?.cancel();
    if (isPicked) return setState(_count);
    _wait = Timer(const Duration(milliseconds: 150), () => setState(_count));
  }

  static int? _readDays(String text) {
    final days = RegExp(r'^\d{1,7}$').hasMatch(text) ? int.parse(text) : null;
    return days == null || days > 1000000 ? null : days;
  }

  Future<void> _pickDate(_RuleDraft draft) async {
    final first = DateTime(1900), last = DateTime(2200, 12, 31);
    final now = DateTime.tryParse(readDate(draft.text.text.trim()) ?? '');
    final start = now == null || now.isBefore(first) || now.isAfter(last)
        ? DateUtils.dateOnly(_editor.module.clock())
        : now;
    final date = await showDatePicker(context: context, initialDate: start, firstDate: first, lastDate: last);
    if (date == null || !mounted || !_rules.contains(draft)) return;
    draft.text.text = formatFlowDate(flowDayOf(date));
    _typed(draft, _ValueKind.date, isPicked: true);
  }

  void _apply() {
    final now = _data.view(widget.view);
    if (now == null) return setState(() => _problem = _viewGone);
    if (_goneProblem(now.filter) case final problem?) {
      return setState(() {
        _problem = problem;
        _count();
      });
    }
    if (_rules.any((draft) => draft.problem != null)) {
      return setState(() => _problem = 'Correct the marked rule first.');
    }
    if (now.filter != _start) {
      return setState(() {
        _start = now.filter;
        _problem = _changedElsewhere('filter');
      });
    }
    final filter = _filter;
    final problem = _editor.writeFromDialog(
      (commands) => commands.setFilter(widget.view, filter),
      isNewOrder: true,
    );
    problem == null ? Navigator.pop(context) : setState(() => _problem = problem);
  }

  @override
  Widget build(BuildContext context) => BoxListener(
    listenable: _editor,
    builder: (context) {
      _names.see(_data);
      if (!identical(_counted, _data) && !(_wait?.isActive ?? false)) _count();
      final metrics = NotedMetrics.of(context), total = _data.records.length;
      final isFull = _rules.length >= _limits.rules;
      return CollectionDialog(
        title: 'Filter "${_data.view(widget.view)?.name ?? ''}"',
        problem: _problem,
        slivers: [
          SliverToBoxAdapter(
            child: PickField<String>(
              key: const ValueKey('collection-match'),
              label: 'Show records that match',
              value: _match == CollectionFilter.matchAny ? _match : CollectionFilter.matchAll,
              items: const [
                (value: CollectionFilter.matchAll, label: 'All rules', icon: null),
                (value: CollectionFilter.matchAny, label: 'Any rule', icon: null),
              ],
              onPicked: (match) => _changed(() => _match = match),
            ),
          ),
          SliverList.list(children: [for (final (i, draft) in _rules.indexed) _rule(context, draft, i)]),
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('collection-add-rule'),
                  onPressed: isFull ? null : () => _changed(_add),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Add rule'),
                ),
                if (isFull) DialogNote(collectionRefusalMessage(CollectionRefusalReason.tooManyRules, _limits)),
                SizedBox(height: metrics.space2),
                Semantics(
                  liveRegion: true,
                  child: Text(
                    total == 1 ? '$_matching of 1 record matches' : '$_matching of $total records match',
                    key: const ValueKey('collection-matching'),
                    style: NotedTypography.of(context).bodyStrong,
                  ),
                ),
              ],
            ),
          ),
        ],
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('collection-apply'), onPressed: _apply, child: const Text('Apply')),
        ],
      );
    },
  );

  Widget _rule(BuildContext context, _RuleDraft draft, int i) {
    final metrics = NotedMetrics.of(context), scheme = Theme.of(context).colorScheme;
    final rule = draft.rule, field = _data.field(rule.field), type = field?.type;
    final operator = CollectionOperator.of(rule.op);
    final operators = type == null ? const <CollectionOperator>[] : CollectionOperator.forType(type);
    final fits = operators.contains(operator);
    final kind = fits ? _kindOf(type!, operator!) : _ValueKind.none;
    final reason = draft.problem == null ? ruleProblem(_data, rule) : null;
    final asks = PickField<CollectionOperator>(
      key: ValueKey('collection-rule-operator-$i'),
      label: 'Rule',
      value: fits ? operator : null,
      hint: operator?.label ?? rule.op,
      items: [for (final each in operators) (value: each, label: each.label, icon: null)],
      onPicked: type == null ? null : (picked) => _changed(() => _setRule(draft, rule.field, picked)),
    );
    final value = _value(context, draft, field, kind, i);
    return Padding(
      key: draft.key,
      padding: EdgeInsets.only(bottom: metrics.space2),
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        label: 'Rule ${i + 1}',
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border.all(color: scheme.outlineVariant),
            borderRadius: metrics.borderMd,
          ),
          child: Padding(
            padding: EdgeInsets.all(metrics.space2),
            child: LayoutBuilder(
              builder: (context, box) {
                final isWide = box.maxWidth >= MediaQuery.textScalerOf(context).scale(380);
                final beside = isWide && value != null && kind != _ValueKind.choices;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: PickField<String>(
                            key: ValueKey('collection-rule-field-$i'),
                            label: 'Field',
                            value: type == null ? null : rule.field,
                            hint: field?.name ?? 'Deleted field',
                            items: _fieldItems(_data.fields),
                            onPicked: (id) => _pickField(draft, id),
                          ),
                        ),
                        IconButton(
                          key: ValueKey('collection-remove-rule-$i'),
                          tooltip: 'Remove rule ${i + 1}',
                          icon: const Icon(Icons.close_rounded),
                          onPressed: () => _changed(() {
                            _rules.remove(draft);
                            // Its field is still in the tree in this frame.
                            WidgetsBinding.instance.addPostFrameCallback((_) => draft.text.dispose());
                          }),
                        ),
                      ],
                    ),
                    SizedBox(height: metrics.space2),
                    if (beside)
                      Row(
                        // The lines under both are level, unless one says why
                        // its text can't be used.
                        crossAxisAlignment: draft.problem == null ? CrossAxisAlignment.end : CrossAxisAlignment.start,
                        children: [
                          Expanded(child: asks),
                          SizedBox(width: metrics.space2),
                          Expanded(child: value),
                        ],
                      )
                    else ...[
                      asks,
                      if (value != null) ...[SizedBox(height: metrics.space2), value],
                    ],
                    if (reason != null)
                      DialogNote(
                        reason == CollectionRuleProblem.noValue ? reason.message : 'Ignored. ${reason.message}',
                        key: ValueKey('collection-rule-reason-$i'),
                        isProblem: reason != CollectionRuleProblem.noValue,
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget? _value(BuildContext context, _RuleDraft draft, CollectionField? field, _ValueKind kind, int i) {
    if (kind == _ValueKind.none) return null;
    if (kind == _ValueKind.choices) return _choices(context, draft, field!, i);
    return TextField(
      key: ValueKey('collection-rule-value-$i'),
      controller: draft.text,
      keyboardType: switch (kind) {
        _ValueKind.number => const TextInputType.numberWithOptions(signed: true, decimal: true),
        _ValueKind.days => TextInputType.number,
        _ => TextInputType.text,
      },
      decoration: InputDecoration(
        labelText: switch (kind) {
          _ValueKind.days => 'Number',
          _ValueKind.number when field?.unit != null => 'Value (${field!.unit})',
          _ => 'Value',
        },
        // It shows without the focus only while the label is out of its way.
        floatingLabelBehavior: kind == _ValueKind.days ? FloatingLabelBehavior.always : null,
        suffixText: kind == _ValueKind.days ? 'days' : null,
        errorText: draft.problem,
        errorMaxLines: 3,
        suffixIcon: kind != _ValueKind.date
            ? null
            : IconButton(
                key: ValueKey('collection-rule-date-$i'),
                tooltip: 'Pick a date',
                icon: const Icon(Icons.calendar_month_rounded),
                onPressed: () => unawaited(_pickDate(draft)),
              ),
      ),
      onChanged: (_) => _typed(draft, kind),
      onSubmitted: (_) => _apply(),
    );
  }

  Widget _choices(BuildContext context, _RuleDraft draft, CollectionField field, int i) {
    final metrics = NotedMetrics.of(context), scheme = Theme.of(context).colorScheme;
    final wanted = [if (draft.rule.value case final List<Object?> ids) ...ids];
    if (field.choices.isEmpty) return const DialogNote('This field has no choices.');
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: NotedColors.of(context).outlineControl),
        borderRadius: metrics.borderMd,
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 200),
        child: ListView.builder(
          shrinkWrap: true,
          padding: EdgeInsets.zero,
          itemCount: field.choices.length,
          itemBuilder: (context, at) {
            final choice = field.choices[at], isOn = wanted.contains(choice.id);
            void turn() => _changed(() {
              final next = isOn ? wanted.where((id) => id != choice.id).toList() : [...wanted, choice.id];
              draft.rule = draft.rule.withValue(next.isEmpty ? null : next);
            });
            return Semantics(
              container: true,
              checked: isOn,
              label: choice.name,
              onTap: turn,
              excludeSemantics: true,
              child: InkWell(
                key: ValueKey('collection-rule-choice-$i-${choice.id}'),
                onTap: turn,
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: metrics.touch ? metrics.touchTarget : metrics.rowSize),
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: metrics.space2),
                    child: Row(
                      children: [
                        Icon(
                          isOn ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded,
                          size: metrics.icon,
                          color: isOn ? scheme.primary : scheme.onSurfaceVariant,
                        ),
                        SizedBox(width: metrics.space2),
                        Expanded(child: Text(choice.name, style: NotedTypography.of(context).body)),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

// Sort ----------------------------------------------------------------------------

class _SortDialog extends StatefulWidget {
  const _SortDialog({required this.editor, required this.view});

  final CollectionEditor editor;
  final String view;

  @override
  State<_SortDialog> createState() => _SortDialogState();
}

class _SortDialogState extends State<_SortDialog> {
  CollectionEditor get _editor => widget.editor;
  CollectionData get _data => _editor.data;
  CollectionLimits get _limits => _editor.module.limits;

  late List<CollectionSort> _start = _data.view(widget.view)?.sort ?? const [];
  late final List<CollectionSort> _sorts = [..._start];
  String? _problem;
  final _Names _names = _Names();

  @override
  void initState() {
    super.initState();
    if (_sorts.isEmpty) _add();
  }

  Iterable<CollectionField> get _free => _data.fields.where(
    (field) => field.type != null && !_sorts.any((sort) => sort.field == field.id),
  );

  void _add() {
    final active = _editor.activeField, free = _free;
    final field = free.where((field) => field.id == active?.id).firstOrNull ?? free.firstOrNull;
    if (field != null) _sorts.add(CollectionSort(field.id));
  }

  void _changed(VoidCallback change) => setState(() {
    _problem = null;
    change();
  });

  void _apply() {
    final now = _data.view(widget.view);
    if (now == null) return setState(() => _problem = _viewGone);
    // One that is stored as it is stays.
    final gone = _sorts.where((sort) => _data.field(sort.field) == null && !now.sort.contains(sort)).firstOrNull;
    if (gone != null) {
      return setState(() => _problem = '${_fieldDeleted(_names[gone.field])} Pick another one, or remove it.');
    }
    if (now != now.copyWith(sort: _start)) {
      return setState(() {
        _start = now.sort;
        _problem = _changedElsewhere('sort');
      });
    }
    final sorts = [..._sorts];
    final problem = _editor.writeFromDialog((commands) => commands.setSort(widget.view, sorts), isNewOrder: true);
    if (problem != null) return setState(() => _problem = problem);
    _editor.reveal();
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => BoxListener(
    listenable: _editor,
    builder: (context) {
      _names.see(_data);
      final isFull = _sorts.length >= _limits.sorts;
      return CollectionDialog(
        title: 'Sort "${_data.view(widget.view)?.name ?? ''}"',
        problem: _problem,
        slivers: [
          SliverList.list(
            children: [
              if (_sorts.isEmpty) Text('The saved order.', style: NotedTypography.of(context).body),
              for (final (i, sort) in _sorts.indexed) _sort(context, sort, i),
            ],
          ),
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                OutlinedButton.icon(
                  key: const ValueKey('collection-add-sort'),
                  onPressed: isFull || _free.isEmpty ? null : () => _changed(_add),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Add field'),
                ),
                if (isFull) DialogNote(collectionRefusalMessage(CollectionRefusalReason.tooManySorts, _limits)),
              ],
            ),
          ),
        ],
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('collection-apply'), onPressed: _apply, child: const Text('Apply')),
        ],
      );
    },
  );

  Widget _sort(BuildContext context, CollectionSort sort, int i) {
    final metrics = NotedMetrics.of(context);
    final field = _data.field(sort.field);
    final by = PickField<String>(
      key: ValueKey('collection-sort-field-$i'),
      label: i == 0 ? 'Sort by' : 'Then by',
      value: field?.type == null ? null : sort.field,
      hint: field?.name ?? 'Deleted field',
      items: _fieldItems(_data.fields.where((each) => each.id == sort.field || _free.contains(each))),
      onPicked: (id) => _changed(
        () => _sorts[i] = CollectionSort(id, descending: sort.descending, extra: sort.extra),
      ),
    );
    final direction = PickField<bool>(
      key: ValueKey('collection-sort-direction-$i'),
      label: 'Order',
      value: sort.descending,
      items: const [(value: false, label: 'Ascending', icon: null), (value: true, label: 'Descending', icon: null)],
      onPicked: (descending) => _changed(
        () => _sorts[i] = CollectionSort(sort.field, descending: descending, extra: sort.extra),
      ),
    );
    final up = IconButton(
      key: ValueKey('collection-sort-up-$i'),
      tooltip: 'Sort by this first',
      icon: const Icon(Icons.arrow_upward_rounded),
      onPressed: i == 0 ? null : () => _changed(() => _sorts.insert(i - 1, _sorts.removeAt(i))),
    );
    final remove = IconButton(
      key: ValueKey('collection-remove-sort-$i'),
      tooltip: 'Remove "${field?.name ?? 'Deleted field'}"',
      icon: const Icon(Icons.close_rounded),
      onPressed: () => _changed(() => _sorts.removeAt(i)),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: metrics.space3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LayoutBuilder(
            builder: (context, box) => box.maxWidth >= MediaQuery.textScalerOf(context).scale(380)
                ? Row(
                    children: [
                      Expanded(flex: 3, child: by),
                      SizedBox(width: metrics.space2),
                      Expanded(flex: 2, child: direction),
                      up,
                      remove,
                    ],
                  )
                : Column(
                    children: [
                      by,
                      SizedBox(height: metrics.space2),
                      Row(children: [Expanded(child: direction), up, remove]),
                    ],
                  ),
          ),
          if (field?.type == null)
            DialogNote(
              'Ignored. ${(field == null ? CollectionRuleProblem.fieldGone : CollectionRuleProblem.unknown).message}',
              isProblem: true,
            ),
        ],
      ),
    );
  }
}

// Group ---------------------------------------------------------------------------

class _GroupDialog extends StatefulWidget {
  const _GroupDialog({required this.editor, required this.view});

  final CollectionEditor editor;
  final String view;

  @override
  State<_GroupDialog> createState() => _GroupDialogState();
}

class _GroupDialogState extends State<_GroupDialog> {
  String? _problem;

  // The one that is picked is written at once.
  void _pick(String? field) {
    final problem = widget.editor.writeFromDialog(
      (commands) => commands.setGroup(widget.view, field),
      isNewOrder: true,
    );
    if (problem != null) return setState(() => _problem = problem);
    widget.editor.reveal();
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => BoxListener(
    listenable: widget.editor,
    builder: (context) {
      final data = widget.editor.data, view = data.view(widget.view);
      final fields = data.fields.where((field) => field.type == CollectionFieldType.choice);
      final now = fields.where((field) => field.id == view?.group).firstOrNull?.id;
      return CollectionDialog(
        title: 'Group "${view?.name ?? ''}"',
        problem: _problem ?? (view == null ? _viewGone : null),
        slivers: [
          if (view != null)
            SliverList.list(
              children: [
                _row(context, null, 'No groups', isOn: now == null),
                for (final field in fields) _row(context, field.id, 'By ${field.name}', isOn: field.id == now),
                if (fields.isEmpty)
                  DialogNote('A field of the type ${CollectionFieldType.choice.label} groups cards. There is none.'),
              ],
            ),
        ],
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel'))],
      );
    },
  );

  Widget _row(BuildContext context, String? field, String label, {required bool isOn}) {
    final metrics = NotedMetrics.of(context), scheme = Theme.of(context).colorScheme;
    return Semantics(
      container: true,
      inMutuallyExclusiveGroup: true,
      checked: isOn,
      label: label,
      onTap: () => _pick(field),
      excludeSemantics: true,
      child: InkWell(
        key: ValueKey('collection-group-by-${field ?? ''}'),
        autofocus: isOn,
        onTap: () => _pick(field),
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: metrics.touch ? metrics.touchTarget : metrics.rowSize),
          child: Row(
            children: [
              Icon(
                isOn ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                size: metrics.icon,
                color: isOn ? scheme.primary : scheme.onSurfaceVariant,
              ),
              SizedBox(width: metrics.space2),
              Expanded(child: Text(label, style: NotedTypography.of(context).body)),
            ],
          ),
        ),
      ),
    );
  }
}

// Fields --------------------------------------------------------------------------

class _FieldsDialog extends StatefulWidget {
  const _FieldsDialog({required this.editor, required this.view});

  final CollectionEditor editor;
  final String view;

  @override
  State<_FieldsDialog> createState() => _FieldsDialogState();
}

class _FieldsDialogState extends State<_FieldsDialog> {
  CollectionEditor get _editor => widget.editor;

  // The box's own order, instead of the view's.
  bool _isBox = false;
  String? _problem;

  // Each change is written at once, as one step.
  void _write(CollectionOutcome Function(CollectionCommands commands) change) =>
      setState(() => _problem = _editor.writeFromDialog(change));

  @override
  Widget build(BuildContext context) => BoxListener(
    listenable: _editor,
    builder: (context) {
      final data = _editor.data, view = data.view(widget.view);
      final fields = [
        if (_isBox)
          for (final field in data.fields) (field, null)
        else if (view != null)
          for (final (field, place) in data.fieldsIn(view, withHidden: true)) (field, !place.hidden),
      ];
      return CollectionDialog(
        title: 'Fields',
        problem: _problem ?? (view == null ? _viewGone : null),
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SegmentedButton<bool>(
                  key: const ValueKey('collection-fields-of'),
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: false, label: Text('This view')),
                    ButtonSegment(value: true, label: Text('The box')),
                  ],
                  selected: {_isBox},
                  onSelectionChanged: (picked) => setState(() => _isBox = picked.single),
                ),
                DialogNote(
                  _isBox
                      ? 'The order of new views and of files. The first field names the record.'
                      : 'What "${view?.name ?? ''}" shows, and in which order.',
                ),
              ],
            ),
          ),
          OrderedRows(
            key: ValueKey(_isBox),
            rows: [
              for (final (field, isShown) in fields)
                OrderedRow(
                  id: field.id,
                  label: field.name,
                  icon: fieldTypeIcon(field.type),
                  isOn: isShown,
                  onTap: isShown == null
                      ? () => unawaited(showFieldSettings(context, _editor, field.id))
                      : () => _write((commands) => commands.setHidden(widget.view, field.id, hidden: isShown)),
                  more: [
                    (
                      id: 'settings',
                      label: 'Field settings',
                      icon: Icons.tune_rounded,
                      isDestructive: false,
                      run: () => unawaited(showFieldSettings(context, _editor, field.id)),
                    ),
                  ],
                ),
            ],
            onMove: (id, {before, after}) => _write(
              (commands) => _isBox
                  ? commands.moveField(id, before: before, after: after)
                  : commands.moveFieldInView(widget.view, id, before: before, after: after),
            ),
          ),
        ],
        actions: [
          FilledButton(
            key: const ValueKey('collection-done'),
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ],
      );
    },
  );
}
