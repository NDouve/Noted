// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_box_model/model_model.dart' show ModelFileUnit;
import 'package:noted_box_model/noted_box_model.dart' show modelUnitName;

import 'csv_delimiter.dart';
import 'import_format.dart';

/// What the user chose for one file.
final class ImportDecision {
  const ImportDecision(this.choice, {this.useForAll = false, this.delimiter, this.unit});

  /// The unit of an STL imported as a model.
  final ModelFileUnit? unit;

  final ImportChoice choice;

  /// The delimiter of a CSV imported as a sheet or a collection, if the user was asked.
  final CsvDelimiter? delimiter;

  /// The same choice for the rest of the files of this format.
  final bool useForAll;
}

/// Asks how to import the file [fileName] of [format]: its [options], the
/// first enabled one chosen. [more] is how many other files of the same
/// format follow; with any, *Use for all* is offered. With more than one
/// of [delimiters], "As a sheet" and "As a collection" ask which it is, the
/// first one set. With [asksUnit], "3D model" asks which unit the file is in,
/// millimeters set. [allByDefault] ticks *Use for all* at the start. Null if
/// cancelled.
Future<ImportDecision?> showImportDialog(
  BuildContext context, {
  required String fileName,
  required List<ImportOption> options,
  int more = 0,
  List<CsvDelimiter> delimiters = const [],
  bool asksUnit = false,
  bool allByDefault = false,
}) => showDialog<ImportDecision>(
  context: context,
  builder: (context) => ImportDialog(
    fileName: fileName,
    options: options,
    more: more,
    delimiters: delimiters,
    asksUnit: asksUnit,
    allByDefault: allByDefault,
  ),
);

class ImportDialog extends StatefulWidget {
  const ImportDialog({
    super.key,
    required this.fileName,
    required this.options,
    this.more = 0,
    this.delimiters = const [],
    this.asksUnit = false,
    this.allByDefault = false,
  });

  final bool asksUnit;
  final bool allByDefault;

  final String fileName;
  final List<ImportOption> options;
  final int more;
  final List<CsvDelimiter> delimiters;

  @override
  State<ImportDialog> createState() => _ImportDialogState();
}

class _ImportDialogState extends State<ImportDialog> {
  late ImportChoice? _choice = _first();
  late bool _all = widget.allByDefault;
  ModelFileUnit _unit = ModelFileUnit.mm;
  late CsvDelimiter? _delimiter = widget.delimiters.firstOrNull;

  bool get _asksUnit => widget.asksUnit && _choice == ImportChoice.asModel;

  bool get _asksDelimiter =>
      (_choice == ImportChoice.asSheet || _choice == ImportChoice.asCollection) && widget.delimiters.length > 1;

  Widget _delimiterChoice(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Columns are separated by', style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final d in widget.delimiters)
              ChoiceChip(
                key: ValueKey('import-delimiter-${d.name}'),
                label: Text(d.label),
                selected: _delimiter == d,
                side: WidgetStateBorderSide.resolveWith(
                  (states) => states.contains(WidgetState.focused)
                      ? BorderSide(color: Theme.of(context).colorScheme.primary, width: 2)
                      : null,
                ),
                onSelected: (_) => setState(() => _delimiter = d),
              ),
          ],
        ),
      ],
    ),
  );

  Widget _unitChoice(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Unit of the file', style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final unit in ModelFileUnit.values)
              ChoiceChip(
                key: ValueKey('import-unit-${unit.name}'),
                label: Text(modelUnitName(unit)),
                selected: _unit == unit,
                side: WidgetStateBorderSide.resolveWith(
                  (states) => states.contains(WidgetState.focused)
                      ? BorderSide(color: Theme.of(context).colorScheme.primary, width: 2)
                      : null,
                ),
                onSelected: (_) => setState(() => _unit = unit),
              ),
          ],
        ),
      ],
    ),
  );

  ImportChoice? _first() {
    for (final o in widget.options) {
      if (o.enabled) return o.choice;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      key: const ValueKey('import-dialog'),
      title: Text(widget.fileName, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final o in widget.options)
                ListTile(
                  key: ValueKey('import-choice-${o.choice.name}'),
                  dense: true,
                  enabled: o.enabled,
                  leading: Icon(
                    _choice == o.choice ? Icons.radio_button_checked_rounded : Icons.radio_button_unchecked_rounded,
                  ),
                  title: Text(o.choice.label),
                  subtitle: o.off == null ? null : Text(o.off!),
                  selected: _choice == o.choice,
                  onTap: o.enabled ? () => setState(() => _choice = o.choice) : null,
                ),
              if (_asksDelimiter) _delimiterChoice(context),
              if (_asksUnit) _unitChoice(context),
              if (widget.more > 0)
                CheckboxListTile(
                  key: const ValueKey('import-use-all'),
                  dense: true,
                  controlAffinity: ListTileControlAffinity.leading,
                  // The checkbox is 40 wide and the choices' icons 24: this
                  // puts it and its text under theirs.
                  contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                  horizontalTitleGap: 8,
                  value: _all,
                  title: const Text('Use for all'),
                  subtitle: Text('${widget.more} more of this type'),
                  onChanged: (v) => setState(() => _all = v ?? false),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('import-cancel'),
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('import-ok'),
          // Enter imports with the choice already made; Tab goes on to the choices.
          autofocus: true,
          onPressed: _choice == null
              ? null
              : () => Navigator.pop(
                  context,
                  ImportDecision(
                    _choice!,
                    useForAll: _all && widget.more > 0,
                    delimiter: _asksDelimiter ? _delimiter : null,
                    unit: _asksUnit ? _unit : null,
                  ),
                ),
          child: const Text('Import'),
        ),
      ],
    );
  }
}

/// The most pages of one PDF an import makes boxes of.
const int maxImportPages = 50;

/// A range of pages, counted from 1, both ends included.
typedef PageRange = ({int from, int to});

/// Why [from] to [to] can't be imported from a document of [pageCount] pages,
/// or null if it can.
String? pageRangeProblem(int? from, int? to, int pageCount) {
  if (from == null || to == null) return 'Enter page numbers';
  if (from < 1 || to > pageCount) return 'Pages are 1 to $pageCount';
  if (from > to) return 'From can’t be after To';
  if (to - from + 1 > maxImportPages) return 'At most $maxImportPages pages at a time';
  return null;
}

/// Asks which pages of the PDF [fileName] ([pageCount] pages) to import:
/// *From* and *To*, 1 to 50 by default, at most [maxImportPages] pages.
/// Null if cancelled.
Future<PageRange?> showPageRangeDialog(BuildContext context, {required String fileName, required int pageCount}) =>
    showDialog<PageRange>(
      context: context,
      builder: (context) => PageRangeDialog(fileName: fileName, pageCount: pageCount),
    );

class PageRangeDialog extends StatefulWidget {
  const PageRangeDialog({super.key, required this.fileName, required this.pageCount});

  final String fileName;
  final int pageCount;

  @override
  State<PageRangeDialog> createState() => _PageRangeDialogState();
}

class _PageRangeDialogState extends State<PageRangeDialog> {
  late final TextEditingController _from = TextEditingController(text: '1');
  late final TextEditingController _to = TextEditingController(text: '${widget.pageCount < maxImportPages ? widget.pageCount : maxImportPages}');

  @override
  void dispose() {
    _from.dispose();
    _to.dispose();
    super.dispose();
  }

  String? get _problem => pageRangeProblem(int.tryParse(_from.text.trim()), int.tryParse(_to.text.trim()), widget.pageCount);

  @override
  Widget build(BuildContext context) {
    final problem = _problem;
    Widget field(String key, String label, TextEditingController c) => Expanded(
      child: TextField(
        key: ValueKey(key),
        controller: c,
        keyboardType: TextInputType.number,
        decoration: InputDecoration(labelText: label, isDense: true),
        onChanged: (_) => setState(() {}),
      ),
    );
    return AlertDialog(
      key: const ValueKey('import-range-dialog'),
      title: Text(widget.fileName, maxLines: 2, overflow: TextOverflow.ellipsis),
      content: SizedBox(
        width: 380,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('This PDF has ${widget.pageCount} pages. At most $maxImportPages can be imported at a time.'),
            const SizedBox(height: 12),
            Row(children: [field('import-range-from', 'From', _from), const SizedBox(width: 12), field('import-range-to', 'To', _to)]),
            if (problem != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(problem, key: const ValueKey('import-range-problem'), style: TextStyle(color: Theme.of(context).colorScheme.error)),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(key: const ValueKey('import-range-cancel'), onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          key: const ValueKey('import-range-ok'),
          onPressed: problem != null
              ? null
              : () => Navigator.pop<PageRange>(context, (from: int.parse(_from.text.trim()), to: int.parse(_to.text.trim()))),
          child: const Text('Import'),
        ),
      ],
    );
  }
}
