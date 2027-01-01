// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../data/data_field.dart' show DataField;
import '../data/data_value.dart' show DataFault;
import '../data/query_result.dart';
import '../data/refusal.dart';
import '../data/source_table.dart' show SourceTable;
import '../model/slicer_data.dart';
import '../model/visual_data.dart';

/// What a Visual shows. Only [VisualReady] has values of the source.
sealed class VisualState {
  const VisualState();

  /// What the box says in place of the chart; null when there is one.
  String? get text;
}

/// No source is picked.
final class NoSource extends VisualState {
  const NoSource();

  @override
  String get text => 'Pick a Sheet or a file.';
}

/// Why the source can't be read now. Nothing of it is known.
sealed class SourceProblem extends VisualState {
  const SourceProblem();
}

/// The Sheet box, or the sheet in it, isn't there; for a Slicer on a file, no
/// Visual on the page has the file.
final class SourceGone extends SourceProblem {
  const SourceGone({this.isFile = false});

  final bool isFile;

  @override
  String get text => isFile ? noChartReads : 'The Sheet isn\'t on this page any more.';
}

/// What a Slicer says whose source no Visual on the page reads: it filters
/// nothing.
const String noChartReads = 'No chart on this page uses this data.';

/// The same, where a Visual's source can't be told.
const String unreadChartMayRead = 'A chart that can\'t be read here may use this data.';

final class SourceEncrypted extends SourceProblem {
  const SourceEncrypted();

  @override
  String get text => 'The source is encrypted.';
}

/// The page or its binder disallows Sheet boxes.
final class SourceNotAllowed extends SourceProblem {
  const SourceNotAllowed();

  @override
  String get text => 'Sheet boxes aren\'t allowed on this page.';
}

/// Sheet boxes are switched off on this device.
final class SourceOff extends SourceProblem {
  const SourceOff();

  @override
  String get text => 'Sheet boxes are switched off on this device.';
}

/// The Sheet is of a newer version, or its data is bad.
final class SourceUnreadable extends SourceProblem {
  const SourceUnreadable();

  @override
  String get text => 'This version of Noted can\'t read the source.';
}

/// The file isn't there yet, or not all of it.
final class SourceSyncing extends SourceProblem {
  const SourceSyncing();

  @override
  String get text => 'The file is still syncing.';
}

/// The file doesn't hold the bytes its hash names.
final class SourceDamaged extends SourceProblem {
  const SourceDamaged();

  @override
  String get text => 'The file is damaged.';
}

/// The source or the result is over a cap, which [text] names.
final class TooLarge extends SourceProblem {
  const TooLarge(this.text);

  @override
  final String text;
}

/// The file isn't a table Noted reads; [text] says where and why.
final class BadFile extends SourceProblem {
  const BadFile(this.text);

  @override
  final String text;
}

/// The place of the file can't be one that Noted wrote. A source has it without a
/// [name]: each box names the file as it has it.
final class FileNotFound extends BadFile {
  const FileNotFound([this.name = '']) : super('File not found: $name');

  final String name;

  @override
  bool operator ==(Object other) => other is FileNotFound && name == other.name;

  @override
  int get hashCode => name.hashCode;
}

/// The source has no column [name] any more, or it [hasSeveral]: another number
/// of columns with that name than when the field was picked, so which one it was
/// can't be told.
final class FieldMissing extends VisualState {
  const FieldMissing(this.name, {this.hasSeveral = false});

  /// For [field], which has no column in [table].
  factory FieldMissing.of(DataField field, SourceTable table) =>
      FieldMissing(field.name, hasSeveral: table.columns.any((column) => column.name == field.name));

  final String name;
  final bool hasSeveral;

  @override
  String get text {
    final column = name.isEmpty ? 'without a name' : '“$name”';
    return hasSeveral
        ? 'The source has or had several columns $column. Pick the column again.'
        : 'The source has no column $column any more.';
  }
}

/// Something went wrong in Noted itself. It says nothing of the chart, so its
/// stored rows stay.
final class ReadingFailed extends VisualState {
  const ReadingFailed();

  @override
  String get text => 'Something went wrong, so there is nothing to show here.';
}

/// The chart can't be drawn, or [isNewer]: a newer version made it.
final class CannotDraw extends VisualState {
  const CannotDraw(this.text) : isNewer = false, isOfDevice = false;

  const CannotDraw.newer() : text = 'A newer version of Noted made this chart.', isNewer = true, isOfDevice = true;

  /// Its kind is known, and isn't drawn yet.
  const CannotDraw.notYet() : text = 'This kind of chart can\'t be drawn yet.', isNewer = false, isOfDevice = true;

  @override
  final String text;
  final bool isNewer;

  /// Says something of this device, not of the chart: another one may draw it.
  final bool isOfDevice;
}

List<({String name, int count})> invalidOf(QueryResult result) => [
  for (final (:field, :count) in result.invalidValues) (name: field.name, count: count),
];

/// No row passes the slicers, or the source has none.
final class NothingMatches extends VisualState {
  const NothingMatches(this.filters, {this.invalid = const []});

  final VisualFilters filters;

  /// See [VisualReady.invalid]. They can be why.
  final List<({String name, int count})> invalid;

  @override
  String get text => 'No rows match.';
}

/// The result has been worked out for more than 300 ms.
final class Calculating extends VisualState {
  const Calculating();

  @override
  String get text => 'Calculating…';
}

final class VisualReady extends VisualState {
  const VisualReady({
    required this.data,
    required this.result,
    required this.sourceName,
    required this.filters,
    this.sourceNote,
  });

  /// The Visual that [result] answers. Until a new result is there it can be
  /// another one than the box holds.
  final VisualData data;
  final QueryResult result;

  /// The name of the file, or of the sheet with its range: `Main, A1:B3`.
  final String sourceName;
  final VisualFilters filters;

  /// What is wrong with the whole source, for the user: its formulas have no
  /// results.
  final String? sourceNote;

  /// The fields with values that aren't of their type, and how many.
  List<({String name, int count})> get invalid => invalidOf(result);

  @override
  String? get text => null;
}

/// A Slicer, as a Visual names it.
typedef SlicerName = ({String id, String name});

/// What the Slicers of the page do to a Visual.
final class VisualFilters {
  const VisualFilters({this.active = const [], this.skipped = const [], this.unreadable = const []});

  /// Those that filter.
  final List<SlicerName> active;

  /// Those on the same source whose column it doesn't have.
  final List<SlicerName> skipped;

  /// Those that can't be read here, so nobody knows whether they would filter.
  final List<SlicerName> unreadable;

  @override
  bool operator ==(Object other) =>
      other is VisualFilters &&
      _same(other.active, active) &&
      _same(other.skipped, skipped) &&
      _same(other.unreadable, unreadable);

  static bool _same(List<SlicerName> a, List<SlicerName> b) =>
      a.length == b.length && a.indexed.every((entry) => entry.$2 == b[entry.$1]);

  @override
  int get hashCode => Object.hash(active.length, skipped.length, unreadable.length);
}

/// What the notice of an export says beside the file: the Slicers that filtered
/// it, and those that couldn't. Null when there is nothing to say.
String? filterNotice(VisualReady ready) {
  final VisualFilters(:active, :skipped, :unreadable) = ready.filters;
  String names(List<SlicerName> slicers) => slicers.map((slicer) => '“${slicer.name}”').join(', ');
  final parts = [
    if (active.isNotEmpty) 'Filtered by ${names(active)}.',
    if (skipped.isNotEmpty) 'Not filtered by ${names(skipped)}: its column can\'t be found in the source.',
    if (unreadable.isNotEmpty) 'Not filtered by ${names(unreadable)}: this version of Noted can\'t read it.',
    ?ready.sourceNote,
  ];
  return parts.isEmpty ? null : parts.join(' ');
}

/// What a Slicer shows.
sealed class SlicerState {
  const SlicerState();
}

/// There is nothing to pick from; [why] is any state but [VisualReady] and
/// [NothingMatches].
final class SlicerBlocked extends SlicerState {
  const SlicerBlocked(this.why);

  final VisualState why;
}

final class SlicerReady extends SlicerState {
  const SlicerReady({required this.data, required this.sourceName, required this.choices, this.min, this.max});

  /// The Slicer the choices are for.
  final SlicerData data;
  final String sourceName;

  /// Every value of the field in the whole source, in order, and how many rows
  /// have it; null last. Null when there are too many for a list.
  final List<({Object? value, int rows})>? choices;

  /// The lowest and highest value; null without values.
  final Object? min;
  final Object? max;
}

/// The state for a refusal of a source or of a query.
VisualState stateOfRefusal(ReportRefusal refusal) => switch (refusal.code) {
  NoteCode.tooLarge => TooLarge(refusal.sentence),
  NoteCode.badFile => BadFile(refusal.sentence),
  _ => CannotDraw(refusal.sentence),
};

/// A formula without a result: over the work limit of its Sheet.
const DataFault formulaPending = DataFault('no result');
