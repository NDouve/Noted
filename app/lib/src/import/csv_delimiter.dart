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

/// The delimiter the file name [name] says.
CsvDelimiter _named(String name) => name.toLowerCase().endsWith('.tsv') ? CsvDelimiter.tab : CsvDelimiter.comma;

/// Says that the file [name] was split at [used]; null if that is the
/// delimiter its name says.
String? delimiterNotice(String name, CsvDelimiter used) =>
    used == _named(name) ? null : '"$name": columns split at ${used.label.toLowerCase()}s.';

/// The delimiters that fit the file [bytes] called [name], the likeliest
/// first; never empty. With more than one the user is asked.
///
/// The likeliest is the one the name says, unless the evidence for another is
/// clear: the named one isn't in the first line, the other one is, and nearly
/// every line has as many of it as the first (one line may differ in five or
/// more, one in ten in a longer file).
///
/// One fits when it is in the first line and in most lines, outside quotes. If
/// none does, all that are there fit. The named one is left out only when
/// another is the likeliest.
List<CsvDelimiter> csvDelimiters(String name, Uint8List bytes) {
  final named = _named(name);
  final cut = bytes.length > csvDelimiterReadBytes;
  final lines = _counts(
    utf8.decode(cut ? Uint8List.sublistView(bytes, 0, csvDelimiterReadBytes) : bytes, allowMalformed: true),
  );
  // The last line may go on past what was read.
  if (cut && lines.length > 1) lines.removeLast();
  if (lines.isEmpty) return [named];

  bool isClear(CsvDelimiter d) {
    final columns = lines.first[d.index];
    if (columns == 0) return false;
    final odd = lines.where((line) => line[d.index] != columns).length;
    return odd == 0 || (odd == 1 && lines.length >= 5) || odd * 10 <= lines.length;
  }

  final first = lines.first[named.index] > 0
      ? named
      : CsvDelimiter.values.firstWhere((d) => d != named && isClear(d), orElse: () => named);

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
  final others = [for (final d in fits.isNotEmpty ? fits : there) if (d != first) d];
  others.sort((a, b) {
    final byShare = share[b]!.compareTo(share[a]!);
    return byShare != 0 ? byShare : a.index - b.index;
  });
  return [first, ...others];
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
