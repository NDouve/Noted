// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

/// What separates the columns of a CSV file.
enum CsvDelimiter {
  // The order decides between two that fit as well, neither the file's own: a
  // tab or a semicolon in every line is hardly ever text, a comma may be.
  tab('\t', 'Tab'),
  semicolon(';', 'Semicolon'),
  comma(',', 'Comma');

  const CsvDelimiter(this.character, this.label);

  final String character;
  final String label;
}

/// How much of a file is looked at.
const int csvDelimiterReadBytes = 64 * 1024;

/// The delimiters that fit the file [bytes] called [name], the likeliest
/// first; never empty. With more than one the user is asked.
///
/// The likeliest gives the most lines the same number of columns, and more
/// than half of them. Lines above the first of those are a title if the rest
/// agrees. If the one the name says does as well, or nearly, it is that one;
/// if none does, too. A comma between two digits, alone between two
/// other delimiters, is a decimal one if another delimiter gives as many lines
/// their columns, and in a `.tsv`.
///
/// One fits too when it is in the first line and in most lines, outside quotes.
/// If none does, all that are there fit.
List<CsvDelimiter> csvDelimiters(String name, Uint8List bytes) => _split(name, bytes).fitting;

/// Names the delimiter the file [bytes] called [name] is split at when it isn't
/// asked for; null if there is no doubt: it is the one the name says, and no
/// other is likely.
String? delimiterNotice(String name, Uint8List bytes) {
  final (:fitting, :isSure) = _split(name, bytes);
  return isSure ? null : '"$name": columns split at ${fitting.first.label.toLowerCase()}s.';
}

/// A share of the lines this much lower is as good for the file's own.
const double _nearTie = 0.1;

({List<CsvDelimiter> fitting, bool isSure}) _split(String name, Uint8List bytes) {
  final own = name.toLowerCase().endsWith('.tsv') ? CsvDelimiter.tab : CsvDelimiter.comma;
  final cut = bytes.length > csvDelimiterReadBytes;
  final lines = _counts(
    utf8.decode(cut ? Uint8List.sublistView(bytes, 0, csvDelimiterReadBytes) : bytes, allowMalformed: true),
  );
  // The last line may go on past what was read.
  if (cut && lines.length > 1) lines.removeLast();
  if (lines.isEmpty) return (fitting: [own], isSure: true);

  const comma = CsvDelimiter.comma;
  final columns = {for (final d in CsvDelimiter.values) d: _Columns([for (final line in lines) line.of(d)])};
  if (own != comma || columns.entries.any((e) => e.key != comma && e.value.rows > 0 && e.value.rows >= columns[comma]!.rows)) {
    columns[comma] = _Columns([for (final line in lines) line.of(comma) - line.decimals]);
  }

  final share = <CsvDelimiter, double>{
    for (final MapEntry(key: d, value: c) in columns.entries)
      // A line another one splits is no title.
      d: c.share(titles: !columns.entries.any((e) => e.key != d && e.value.counts.take(c.first).any((n) => n > 0))),
  };
  final likely = [for (final d in CsvDelimiter.values) if (share[d]! > 0.5) d];
  var used = own;
  if (likely.isNotEmpty) {
    final best = likely.reduce((a, b) => share[b]! > share[a]! ? b : a);
    final ownIsNear = share[best]! - share[own]! <= _nearTie && columns[own]!.counts[columns[best]!.first] > 0;
    if (!ownIsNear) used = best;
  }

  final there = <CsvDelimiter>[], fits = <CsvDelimiter>[];
  for (final d in CsvDelimiter.values) {
    final having = lines.where((line) => line.of(d) > 0).length;
    if (having == 0) continue;
    there.add(d);
    if (likely.contains(d) || (lines.first.of(d) > 0 && having * 2 > lines.length)) fits.add(d);
  }
  final others = [for (final d in fits.any((d) => lines.first.of(d) > 0) ? fits : there) if (d != used) d]
    ..sort((a, b) {
      final byShare = share[b]!.compareTo(share[a]!);
      return byShare != 0 ? byShare : a.index - b.index;
    });
  return (fitting: [used, ...others], isSure: used == own && likely.every((d) => d == own));
}

/// How often one delimiter is in each line.
final class _Columns {
  _Columns(this.counts) {
    final perCount = <int, int>{};
    for (final count in counts) {
      if (count > 0) perCount[count] = (perCount[count] ?? 0) + 1;
    }
    var most = 0;
    perCount.forEach((count, lines) {
      if (lines > rows || (lines == rows && count > most)) {
        most = count;
        rows = lines;
      }
    });
    if (rows > 0) first = counts.indexOf(most);
  }

  final List<int> counts;

  /// How many lines have the number of columns that most have (two or more).
  int rows = 0;

  /// The first of them.
  int first = 0;

  /// Their share of the lines. With [titles] the lines above them don't count,
  /// if those are fewer than the rest and nearly all of the rest agrees.
  double share({required bool titles}) {
    final rest = counts.length - first;
    return titles && rest >= 2 && first < rest && rows >= rest * (1 - _nearTie) ? rows / rest : rows / counts.length;
  }
}

/// The delimiters in one line, and how many of its commas may be decimal ones.
final class _Line {
  final List<int> _counts = [0, 0, 0];
  int decimals = 0;

  int of(CsvDelimiter d) => _counts[d.index];
}

final RegExp _digit = RegExp('[0-9]');

/// The delimiters in each line that isn't empty, quoted text aside. A quote
/// opens a field only at its start.
List<_Line> _counts(String text) {
  final lines = <_Line>[];
  var line = _Line();
  // The commas since the last tab or semicolon, and those between two digits.
  var commas = 0, numeric = 0;
  var quoted = false, starts = true, any = false;
  void endField() {
    if (commas == 1 && numeric == 1) line.decimals++;
    commas = numeric = 0;
  }

  void end() {
    endField();
    if (any) lines.add(line);
    line = _Line();
    any = false;
  }

  for (var i = text.startsWith('\ufeff') ? 1 : 0; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (c == '"') quoted = false;
      continue;
    }
    if (c == '\n' || c == '\r') {
      end();
      starts = true;
      continue;
    }
    any = true;
    final at = CsvDelimiter.values.indexWhere((d) => d.character == c);
    if (at >= 0) line._counts[at]++;
    if (c == ',') {
      commas++;
      if (i > 0 && i + 1 < text.length && _digit.hasMatch(text[i - 1]) && _digit.hasMatch(text[i + 1])) numeric++;
    } else if (at >= 0) {
      endField();
    }
    // The second quote of `""` opens again at once.
    if (c == '"' && (starts || text[i - 1] == '"')) quoted = true;
    starts = at >= 0;
  }
  end();
  return lines;
}
