// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What a result has to say about itself. Notes are listed in this order.
enum NoteCode {
  /// No row matches or, for points, none has both coordinates.
  emptyResult('empty-result'),

  /// A filter whose column isn't in the source; it filters nothing.
  incompatibleSlicer('incompatible-slicer'),

  /// A group without a value, counted before a top N is taken.
  missingAggregate('missing-aggregate'),

  /// A row left out because a coordinate is missing.
  missingPoint('missing-point'),

  /// A part of a whole below zero.
  negativePie('negative-pie'),

  /// Numbers outside the bins.
  outsideBinDomain('outside-bin-domain'),

  /// More groups than the top N asked for, because the last place is shared.
  topNTies('top-n-ties'),

  /// Parts that add up to nothing.
  zeroPieTotal('zero-pie-total'),

  // From here on there is no result.
  missingSource('missing-source'),
  locked('locked'),
  permissionDenied('permission-denied'),
  tooLarge('too-large'),
  badFile('bad-file'),
  invalidField('invalid-field'),
  invalidQuery('invalid-query'),
  notFinite('not-finite');

  const NoteCode(this.code);

  /// The code in the test vectors.
  final String code;
}

/// Why a file can't be read or a query can't be answered.
final class ReportRefusal implements Exception {
  const ReportRefusal(this.code, this.sentence);

  const ReportRefusal.badFile(String sentence) : this(NoteCode.badFile, sentence);

  const ReportRefusal.query(String sentence) : this(NoteCode.invalidQuery, sentence);

  final NoteCode code;

  /// The reason in plain language, for the user.
  final String sentence;

  @override
  String toString() => '${code.code}: $sentence';
}
