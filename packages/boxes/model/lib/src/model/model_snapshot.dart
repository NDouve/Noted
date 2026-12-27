// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'json_value.dart';
import 'model_data.dart';
import 'model_data_limits.dart';
import 'model_data_text.dart';
import 'model_mesh.dart';

/// The most UTF-8 bytes of a snapshot.
const int snapshotBytes = 16 * 1024;

/// The most parts a snapshot names.
const int _partNames = 50;

/// The model as plain text, the same for the same model, from the data alone.
/// It never has the address of a page: a reader may not be allowed to know what
/// the box links to (0253).
String modelSnapshot(ModelData data) {
  final text = _Snapshot(), summary = data.summary, units = data.units, unit = data.fileUnit;
  final name = switch (oneLine(data.title)) {
    '' => oneLine(data.fileName),
    final title => title,
  };
  text.line(name.isEmpty ? 'Model' : 'Model: $name');
  if (data.file == null) text.line('No file');
  if (data.format case final format?) {
    text.line(
      'Format: ${switch (format) {
        ModelFormat.stl => 'STL',
        ModelFormat.threeMf => '3MF',
      }}',
    );
  }
  if ((summary.size, unit) case (final size?, final unit?)) {
    text.line('Size: ${units.size(size, unit)} (width x depth x height)');
  }
  if (summary.triangles > 0) text.line('Triangles: ${groupedCount(summary.triangles)}');

  final link = _linkText(data);
  final problems = data.problems.isEmpty ? null : 'Entries that need repair: ${groupedCount(data.problems.length)}';
  // The lists share what the lines after them leave: names can be long,
  // lengths are short.
  final last = [?link, ?problems];
  final left = snapshotBytes - last.fold<int>(text.bytes, (sum, line) => sum + utf8Bytes(line) + 1);
  text.list('Parts', left * 2 ~/ 3, summary.parts.take(_partNames).toList(), summary.partCount, (part) {
    final name = oneLine(part.name, ModelDataLimits.partNameLength);
    return '${name.isEmpty ? 'Part without a name' : name}${data.hidden.contains(part.key) ? ' (hidden)' : ''}';
  });
  final measurements = data.measurements;
  text.list(
    'Measurements',
    left - left * 2 ~/ 3,
    measurements,
    measurements.length,
    (measurement) => unit == null ? 'length not known' : units.length(measurement.distance, unit),
  );
  last.forEach(text.line);
  return text.toString();
}

/// Also one inside another address, however it is written.
final RegExp _notedAddress = RegExp('noted(?::|%3a)', caseSensitive: false);

final RegExp _at = RegExp('@|%40');

String? _linkText(ModelData data) {
  final link = data.link;
  if (link?.pageId != null) return 'Linked to a page';
  final text = oneLine(link?.label ?? data.linkText, ModelDataLimits.linkLength);
  if (text.isEmpty) return null;
  // Where a password ends in what is no address isn't known.
  final isHidden = text.contains(_notedAddress) || (link == null && text.contains(_at));
  return isHidden ? 'Link: not shown' : 'Link: $text';
}

final class _Snapshot {
  final StringBuffer _text = StringBuffer();

  /// Written so far, with a line end after each line.
  int bytes = 0;

  /// What the lists before this one left of their shares.
  int _spare = 0;

  void line(String line) {
    if (_text.isNotEmpty) _text.write('\n');
    _text.write(line);
    bytes += utf8Bytes(line) + 1;
  }

  /// Writes [items], the first of [count], under [title], as many as fit in
  /// [share] bytes and what earlier lists left.
  void list<T>(String title, int share, List<T> items, int count, String Function(T item) textOf) {
    final most = bytes + share + _spare;
    if (count > 0) {
      line('$title: ${groupedCount(count)}');
      var written = 0;
      for (final entry in items) {
        final item = '- ${textOf(entry)}';
        // 'and 2,000 more' and its line end, with room for a longer count.
        final rest = written + 1 == count ? 0 : 40;
        if (bytes + utf8Bytes(item) + 1 + rest > most) break;
        line(item);
        written++;
      }
      if (items.isNotEmpty && written < count) line('and ${groupedCount(count - written)} more');
    }
    _spare = most - bytes;
  }

  @override
  String toString() => _text.toString();
}
