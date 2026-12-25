// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../chart/chart_view.dart' show canDraw;
import '../data/aggregate.dart' show Aggregation;
import '../data/chart_query.dart';
import '../data/data_field.dart';
import '../data/delimited_table.dart' show DelimitedTable;
import '../data/query.dart' show DateBucket;
import '../data/refusal.dart' show ReportRefusal;
import '../model/report_source.dart';
import '../model/shown_value.dart' show measureName;
import '../model/visual_commands.dart';
import '../model/visual_data.dart';
import '../model/visual_query.dart';
import '../source/source_label.dart' show areaText;
import 'setup_controls.dart';
import 'sheet_offers.dart';
import 'source_picker.dart';
import 'visual_edits.dart';

/// The key of the setup panel, beside the chart or below it.
const Key visualSetupKey = ValueKey('visual-setup');

/// The setup panel of a Visual: its source, its kind of chart, and what that
/// kind uses. Each change is made at once.
class VisualSetupPanel extends StatefulWidget {
  const VisualSetupPanel({
    super.key = visualSetupKey,
    required this.data,
    required this.edits,
    required this.sourceName,
    required this.isBelow,
    required this.onClose,
  });

  final VisualData data;
  final VisualEdits edits;

  /// The name of the source; null while it can't be read.
  final String? sourceName;

  /// Below the chart, not beside it.
  final bool isBelow;
  final VoidCallback onClose;

  @override
  State<VisualSetupPanel> createState() => _VisualSetupPanelState();
}

class _VisualSetupPanelState extends State<VisualSetupPanel> {
  final ScrollController _scroll = ScrollController();
  bool _isReplacing = false;

  // The field whose type and unit show.
  String? _field;

  VisualData get _data => _edits.offered(widget.data);
  VisualChart get _chart => widget.data.chart;
  VisualEdits get _edits => widget.edits;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), scheme = Theme.of(context).colorScheme;
    final side = BorderSide(color: scheme.outline);
    return Semantics(
      container: true,
      label: 'Chart setup',
      explicitChildNodes: true,
      // Tab goes through all of it, as it is read, before what is beside it.
      child: FocusTraversalGroup(
        child: Material(
          color: scheme.surface,
          shape: widget.isBelow ? Border(top: side) : Border(left: side),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsetsDirectional.only(start: metrics.space3, end: metrics.space1),
                child: Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Text('Set up chart', style: NotedTypography.of(context).bodyStrong),
                      ),
                    ),
                    IconButton(
                      key: setupKey('close'),
                      tooltip: 'Close setup',
                      iconSize: metrics.icon,
                      constraints: BoxConstraints.tightFor(width: metrics.controlSize, height: metrics.controlSize),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.close_rounded),
                      onPressed: widget.onClose,
                    ),
                  ],
                ),
              ),
              Divider(height: 1, thickness: 1, color: scheme.outline),
              // In view wherever the rest is scrolled to.
              ListenableBuilder(
                listenable: _edits,
                builder: (context, _) => switch (_edits.problem) {
                  final problem? when !_isReplacing => Padding(
                    padding: EdgeInsets.symmetric(horizontal: metrics.space3),
                    child: Semantics(liveRegion: true, child: SetupText(problem, isProblem: true)),
                  ),
                  _ => const SizedBox.shrink(),
                },
              ),
              Expanded(
                // Its own group: what is scrolled away isn't above the button.
                child: FocusTraversalGroup(
                  child: BoxScrollScope(
                    child: Scrollbar(
                      controller: _scroll,
                      child: SingleChildScrollView(
                        controller: _scroll,
                        padding: EdgeInsets.fromLTRB(metrics.space3, 0, metrics.space3, metrics.space4),
                        child: ListenableBuilder(
                          listenable: _edits,
                          builder: (context, _) =>
                              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: _content(context)),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _content(BuildContext context) => [
    const SetupHeading('Source'),
    ..._source(context),
    if (_data.fields.isNotEmpty) ...[
      const SetupHeading('Chart'),
      KindPicker(kinds: ChartKind.values.where(canDraw).toList(), value: _chart.kind, onChosen: _setKind),
      SizedBox(height: NotedMetrics.of(context).space2),
      if (_chart.kind case final kind?) ..._fields(kind),
      const SetupHeading('Title'),
      SetupField(
        name: 'title',
        label: 'Chart title',
        value: _data.title,
        canvas: _edits.canvas,
        boxId: _edits.boxId,
        notice: _edits.notice,
        onDone: (text, {required isLast}) {
          _edits.change((now) => VisualCommands.setTitle(now, text.trim()));
          return null;
        },
      ),
      const SetupHeading('Settings of a column'),
      ..._units(),
    ],
  ];

  // Source --------------------------------------------------------------------

  List<Widget> _source(BuildContext context) {
    if (_isReplacing) {
      void end() {
        if (mounted) setState(() => _isReplacing = false);
      }

      return [SourcePicker(edits: _edits, onPicked: end, onCancel: end)];
    }
    final source = _data.source;
    final name = switch (source) {
      FileRef(:final name) when name.isNotEmpty => name,
      FileRef() => 'A file',
      _ => widget.sourceName ?? 'A Sheet',
    };
    return [
      Padding(
        padding: EdgeInsets.symmetric(vertical: NotedMetrics.of(context).space1),
        child: Text(name, style: NotedTypography.of(context).body),
      ),
      SetupButton(
        key: setupKey('replace'),
        text: 'Pick another source',
        onPressed: () => setState(() => _isReplacing = true),
      ),
      // Also while it is still being read.
      ...switch (_edits.asked) {
        final SheetRef ref => _sheet(ref),
        final FileRef ref when ref.isCsv => _file(ref),
        _ => const <Widget>[],
      },
    ];
  }

  Future<bool> _setHeader(bool header) => _edits.pickOption(
    (now) => switch (now) {
      final SheetRef ref => ref.having(range: ref.range, header: header),
      final FileRef ref => FileRef(file: ref.file, isCsv: ref.isCsv, delimiter: ref.delimiter, header: header),
      _ => now,
    },
  );

  List<Widget> _sheet(SheetRef ref) => [
    SetupSwitch(
      key: setupKey('header'),
      label: 'First row has the names',
      value: ref.header,
      onChanged: _setHeader,
    ),
    SetupField(
      name: 'range',
      label: 'Cells',
      hint: 'All, or A1:D20',
      value: areaText(ref.range),
      canvas: _edits.canvas,
      boxId: _edits.boxId,
      notice: _edits.notice,
      onDone: (text, {required isLast}) {
        final SheetArea? area;
        try {
          area = readArea(text);
        } on ReportRefusal catch (refusal) {
          return refusal.sentence;
        }
        final now = _edits.asked;
        if (now is! SheetRef || (now.range == area && !isLast)) return null;
        if (isLast) {
          _edits.pickRangeUnread(area);
        } else {
          _edits.pickOption((now) => now is SheetRef ? now.having(range: area, header: now.header) : now);
        }
        return null;
      },
    ),
  ];

  static const Map<String, String> _delimiters = {
    ',': 'Comma',
    ';': 'Semicolon',
    '\t': 'Tab',
    DelimitedTable.noDelimiter: 'None',
  };

  List<Widget> _file(FileRef ref) => [
    SetupMenu<String>(
      key: setupKey('separator'),
      label: 'Separator',
      value: ref.delimiter,
      choices: _delimiters,
      onChosen: (value) => _edits.pickOption(
        (now) => now is FileRef
            ? FileRef(file: now.file, isCsv: now.isCsv, delimiter: value, header: now.header)
            : now,
      ),
    ),
    SetupSwitch(
      key: setupKey('header'),
      label: 'First row has the names',
      value: ref.header,
      onChanged: _setHeader,
    ),
  ];

  // Chart ---------------------------------------------------------------------

  void _setKind(ChartKind kind) => _edits.change((now) => VisualCommands.setKind(now, kind));

  // Of equal names, the later ones are told apart as the table does it.
  static String _nameOf(DataField field) {
    final name = field.name.trim().isEmpty ? '(no name)' : field.name;
    return field.nth == 0 ? name : '$name (${field.nth + 1})';
  }

  /// The fields that [isOffered], by id, behind [none], which has an empty one.
  Map<String, String> _choices({String? none, bool Function(DataField field)? isOffered}) => {
    '': ?none,
    for (final field in _data.fields)
      if (isOffered?.call(field) ?? true) field.id: _nameOf(field),
  };

  SetupMenu<String> _pick(
    String name,
    String label,
    String? value,
    Map<String, String> choices,
    VisualData Function(VisualData now, String? id) edit,
  ) => SetupMenu<String>(
    key: setupKey(name),
    label: label,
    value: value ?? '',
    choices: choices,
    onChosen: (id) => _edits.change((now) => edit(now, id.isEmpty ? null : id)),
  );

  List<Widget> _fields(ChartKind kind) {
    final chart = _chart, isTable = kind == ChartKind.table;
    if (kind == ChartKind.scatter) {
      final numbers = _choices(isOffered: (field) => field.type.isNumeric);
      return [
        if (numbers.isEmpty) const SetupText('The source has no number fields.', isProblem: true),
        _pick('x', 'Across', chart.x, numbers, VisualCommands.setX),
        _pick('y', 'Up', chart.y, numbers, VisualCommands.setY),
        _splitBy(),
      ];
    }
    final showsRows = isTable && chart.columns.isNotEmpty;
    return [
      if (isTable)
        SetupMenu<bool>(
          key: setupKey('rows'),
          label: 'Shows',
          value: showsRows,
          choices: const {true: 'Every row', false: 'Groups'},
          onChosen: (value) => _edits.change((now) => _setShowsRows(now, showsRows: value)),
        ),
      if (showsRows) ..._columns() else ...[if (kind != ChartKind.kpi) ..._groups(kind), ..._values(kind)],
      if (showsRows || kind != ChartKind.kpi) ..._sort(showsRows: showsRows),
      if (!showsRows && kind != ChartKind.kpi && usedMeasures(chart).isNotEmpty) ..._top(),
    ];
  }

  /// Rows start with every field; groups with a field and a value.
  static VisualData _setShowsRows(VisualData now, {required bool showsRows}) {
    if (showsRows) return VisualCommands.setColumns(now, [for (final field in now.fields) field.id]);
    final next = VisualCommands.setColumns(now, const []);
    if (next.chart.dimension != null || next.chart.measures.isNotEmpty) return next;
    final by = now.fields.where((field) => !field.type.isNumeric).firstOrNull ?? now.fields.firstOrNull;
    return VisualCommands.addMeasure(VisualCommands.setDimension(next, by?.id));
  }

  List<Widget> _columns() => [
    const SetupText('Columns'),
    for (final field in _data.fields)
      SetupSwitch(
        key: setupKey('column-${field.id}'),
        label: _nameOf(field),
        value: _chart.columns.contains(field.id),
        onChanged: (isOn) {
          final columns = _edits.live?.chart.columns ?? const [];
          if (!isOn && columns.length < 2) {
            _edits.refuse('A table needs a column.');
            return;
          }
          _edits.change((now) {
            final shown = now.chart.columns.toSet();
            isOn ? shown.add(field.id) : shown.remove(field.id);
            // In the order of the source.
            return VisualCommands.setColumns(now, [
              for (final field in now.fields)
                if (shown.contains(field.id)) field.id,
            ]);
          });
        },
      ),
  ];

  Widget _splitBy() => _pick('series', 'Split by', _chart.series, _choices(none: 'Nothing'), VisualCommands.setSeries);

  List<Widget> _groups(ChartKind kind) {
    final chart = _chart, isRound = kind == ChartKind.pie || kind == ChartKind.donut;
    final by = _data.field(chart.dimension);
    return [
      _pick(
        'dimension',
        'Group by',
        chart.dimension,
        _choices(none: kind == ChartKind.table ? 'Nothing' : null),
        VisualCommands.setDimension,
      ),
      if (by != null && by.type.isTemporal)
        SetupMenu<String>(
          key: setupKey('bucket'),
          label: 'Dates by',
          value: chart.bucket?.name ?? '',
          choices: {
            '': by.type == FieldType.date ? 'Each date' : 'Each time',
            // Each date is a day already.
            if (by.type != FieldType.date || chart.bucket == DateBucket.day) 'day': 'Day',
            'week': 'Week',
            'month': 'Month',
            'quarter': 'Quarter',
          },
          onChosen: (name) => _edits.change((now) => VisualCommands.setBucket(now, enumNamed(DateBucket.values, name))),
        ),
      if (!isRound && chart.dimension != null) _splitBy(),
      if ((kind == ChartKind.bar || kind == ChartKind.column) && chart.dimension != null && chart.series != null)
        SetupSwitch(
          key: setupKey('stacked'),
          label: 'Stack the parts',
          value: chart.isStacked,
          onChanged: (value) => _edits.change((now) => VisualCommands.setStacked(now, isStacked: value)),
        ),
    ];
  }

  // Values --------------------------------------------------------------------

  static const Map<Aggregation, String> _summaries = {
    Aggregation.sum: 'Sum',
    Aggregation.average: 'Average',
    Aggregation.min: 'Lowest',
    Aggregation.max: 'Highest',
    Aggregation.median: 'Median',
    Aggregation.count: 'Count',
    Aggregation.distinctCount: 'Count of different',
  };

  List<Widget> _values(ChartKind kind) {
    final shown = usedMeasures(_chart);
    final isOne = switch (kind) {
      ChartKind.kpi || ChartKind.pie || ChartKind.donut => true,
      ChartKind.bar || ChartKind.column => _chart.isStacked,
      _ => false,
    };
    return [
      SetupHeading(isOne ? 'Value' : 'Values'),
      for (final (i, measure) in shown.indexed)
        ..._value(measure, isOne || shown.length == 1 ? '' : ' ${i + 1}', isOne),
      if (shown.isEmpty || (!isOne && shown.length < 8))
        SetupButton(
          key: setupKey('add-value'),
          text: 'Add a value',
          icon: Icons.add_rounded,
          onPressed: () => _edits.change((now) {
            // A number that isn't shown yet, or else the rows counted.
            final taken = {for (final measure in now.chart.measures) measure.field};
            final next = now.fields.where((field) => field.type.isNumeric && !taken.contains(field.id)).firstOrNull;
            return VisualCommands.addMeasure(
              now,
              field: next?.id,
              aggregation: next == null ? Aggregation.count : Aggregation.sum,
            );
          }),
        ),
    ];
  }

  List<Widget> _value(VisualMeasure measure, String nth, bool isOne) {
    final id = measure.id, field = _data.field(measure.field);
    return [
      _pick('value-$id', 'Value$nth', measure.field, _choices(none: 'Rows'), (now, id) {
        final next = VisualCommands.setMeasureField(now, measure.id, id), field = now.field(id);
        final old = now.chart.measures.where((other) => other.id == measure.id).firstOrNull;
        if (old == null) return now;
        // What the new field can't have, or what the rows had, isn't kept.
        final isSame = field != null && old.field != null && (field.type.isNumeric || !old.aggregation.needsNumbers);
        if (isSame) return next;
        final summary = field != null && field.type.isNumeric ? Aggregation.sum : Aggregation.count;
        return VisualCommands.setAggregation(next, measure.id, summary);
      }),
      if (field != null)
        SetupMenu<Aggregation>(
          key: setupKey('summary-$id'),
          label: 'Summary$nth',
          value: measure.aggregation,
          choices: {
            for (final MapEntry(:key, :value) in _summaries.entries)
              if (field.type.isNumeric || !key.needsNumbers || key == measure.aggregation) key: value,
          },
          onChosen: (value) => _edits.change((now) => VisualCommands.setAggregation(now, id, value)),
        ),
      SetupField(
        name: 'name-$id',
        label: 'Name$nth',
        value: measure.name ?? '',
        hint: measureName(_data, VisualMeasure(id: id, field: measure.field, aggregation: measure.aggregation)),
        canvas: _edits.canvas,
        boxId: _edits.boxId,
        notice: _edits.notice,
        onDone: (text, {required isLast}) {
          _edits.change((now) => VisualCommands.setMeasureName(now, id, text.trim()));
          return null;
        },
      ),
      if (!isOne && (_chart.kind == ChartKind.table || usedMeasures(_chart).length > 1))
        SetupButton(
          key: setupKey('remove-$id'),
          text: 'Remove value$nth',
          icon: Icons.remove_rounded,
          onPressed: () => _edits.change((now) => VisualCommands.removeMeasure(now, id)),
        ),
    ];
  }

  // Order ---------------------------------------------------------------------

  List<Widget> _sort({required bool showsRows}) {
    final sort = _chart.sort, by = _data.field(_chart.dimension);
    if (!showsRows && by == null) return const [];
    final choices = showsRows
        ? _choices(none: 'Order of the source')
        : {'': _nameOf(by!), for (final measure in usedMeasures(_chart)) measure.id: measureName(_data, measure)};
    final value = choices.containsKey(sort?.by) ? sort!.by! : '';
    return [
      const SetupHeading('Order'),
      _pick('sort', 'Sort by', value, choices, (now, id) {
        if (showsRows && id == null) return VisualCommands.clearSort(now);
        // The largest first, as a list of values is mostly read.
        final descending = now.chart.sort?.by == null ? !showsRows && id != null : now.chart.sort!.descending;
        return VisualCommands.setSort(now, by: id, descending: descending);
      }),
      if (!showsRows || value.isNotEmpty)
        SetupMenu<bool>(
          key: setupKey('direction'),
          label: 'Direction',
          value: sort?.descending ?? false,
          choices: const {false: 'Ascending', true: 'Descending'},
          onChosen: (value) =>
              _edits.change((now) => VisualCommands.setSort(now, by: now.chart.sort?.by, descending: value)),
        ),
    ];
  }

  List<Widget> _top() {
    final top = _chart.top, measures = usedMeasures(_chart);
    return [
      SetupField(
        name: 'top',
        label: 'Show top',
        hint: 'All',
        value: top == null ? '' : '${top.n}',
        isNumber: true,
        canvas: _edits.canvas,
        boxId: _edits.boxId,
        notice: _edits.notice,
        onDone: (text, {required isLast}) {
          final typed = text.trim(), n = int.tryParse(typed);
          if (typed.isNotEmpty && (n == null || n < 1 || n > 1000000)) {
            return 'Type a whole number from 1, or nothing for all.';
          }
          _edits.change((now) => VisualCommands.setTop(now, n));
          return null;
        },
      ),
      if (top != null && measures.length > 1)
        _pick('top-by', 'Top by', top.measure, {
          for (final measure in measures) measure.id: measureName(_data, measure),
        }, (now, id) => VisualCommands.setTop(now, now.chart.top?.n, id)),
    ];
  }

  // Units ---------------------------------------------------------------------

  static const Map<FieldType, String> _types = {
    FieldType.text: 'Text',
    FieldType.number: 'Number',
    FieldType.integer: 'Whole number',
    FieldType.boolean: 'Yes or no',
    FieldType.date: 'Date',
    FieldType.datetime: 'Date and time',
  };

  List<Widget> _units() {
    final field =
        _data.field(_field) ??
        _data.field(usedMeasures(_chart).map((measure) => measure.field).nonNulls.firstOrNull) ??
        _data.fields.first;
    final id = field.id;
    return [
      SetupMenu<String>(
        key: setupKey('field'),
        label: 'Column',
        value: id,
        choices: _choices(),
        onChosen: (id) => setState(() => _field = id),
      ),
      SetupMenu<FieldType>(
        key: setupKey('type'),
        label: 'Kind of data',
        value: field.type,
        choices: _types,
        onChosen: (type) => _edits.change((now) => VisualCommands.setFieldType(now, id, type)),
      ),
      if (field.type.isNumeric)
        SetupField(
          name: 'unit-$id',
          label: 'Unit',
          hint: 'Such as kg',
          value: field.unit ?? '',
          canvas: _edits.canvas,
          boxId: _edits.boxId,
          notice: _edits.notice,
          onDone: (text, {required isLast}) {
            _edits.change((now) => VisualCommands.setUnit(now, id, text.trim()));
            return null;
          },
        ),
    ];
  }
}
