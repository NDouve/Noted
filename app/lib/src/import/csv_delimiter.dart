// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

/// What separates the columns of a CSV file.
enum CsvDelimiter {
  // The order decides between two that fit as well: a tab or a semicolon in
  // every line is hardly ever text, a comma may be a decimal one.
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
/// One fits when it is in the first line and in most lines, outside quotes. If
/// none does, all that are there fit, a tab too in a `.tsv`; if there are none,
/// it is the one the name says.
List<CsvDelimiter> csvDelimiters(String name, Uint8List bytes) {
  final named = name.toLowerCase().endsWith('.tsv') ? CsvDelimiter.tab : CsvDelimiter.comma;
  final cut = bytes.length > csvDelimiterReadBytes;
  final lines = _counts(
    utf8.decode(cut ? Uint8List.sublistView(bytes, 0, csvDelimiterReadBytes) : bytes, allowMalformed: true),
  );
  // The last line may go on past what was read.
  if (cut && lines.length > 1) lines.removeLast();
  if (lines.isEmpty) return [named];

  final share = <CsvDelimiter, double>{};
  final there = <CsvDelimiter>[], fits = <CsvDelimiter>[];
  for (final d in CsvDelimiter.values) {
    final perCount = <int, int>{};
    var having = 0;
    for (final line in lines) {
      final count = line[d.index];
      if (count == 0) continue;
      having++;
      perCount[count] = (perCount[count] ?? 0) + 1;
    }
    if (having == 0) continue;
    there.add(d);
    // How many lines agree on the number of columns.
    share[d] = perCount.values.reduce((a, b) => a > b ? a : b) / lines.length;
    if (lines.first[d.index] > 0 && having * 2 > lines.length) fits.add(d);
  }
  final found = fits.isNotEmpty
      ? fits
      // A `.tsv` of one column may have decimal commas.
      : [if (named == CsvDelimiter.tab && !there.contains(named)) named, ...there];
  if (found.isEmpty) return [named];
  return found..sort((a, b) {
    if (named == CsvDelimiter.tab && a != b && (a == named || b == named)) return a == named ? -1 : 1;
    final byShare = share[b]!.compareTo(share[a]!);
    return byShare != 0 ? byShare : a.index - b.index;
  });
}

/// How often each delimiter is in each line that isn't empty, quoted text
/// aside. A quote opens a field only at its start.
List<List<int>> _counts(String text) {
  final lines = <List<int>>[];
  var line = [0, 0, 0];
  var quoted = false, starts = true, any = false;
  void end() {
    if (any) lines.add(line);
    line = [0, 0, 0];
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
    if (at >= 0) line[at]++;
    // The second quote of `""` opens again at once.
    if (c == '"' && (starts || text[i - 1] == '"')) quoted = true;
    starts = at >= 0;
  }
  end();
  return lines;
}
