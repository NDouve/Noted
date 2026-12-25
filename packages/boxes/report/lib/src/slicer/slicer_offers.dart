// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../model/report_source.dart';
import '../model/visual_codec.dart';
import '../model/visual_data.dart';
import '../source/source_label.dart';

/// A source that a Visual on the page reads, which a Slicer can filter.
typedef SlicerOffer = ({ReportSource source, String name});

/// The sources of the Visuals in [boxes], each once. The names hold nothing of a
/// Sheet that can't be read, and no two are the same: what tells them apart is
/// the place of the Sheet, the title of a Visual, or a number.
List<SlicerOffer> slicerOffers(PageBoxes boxes) {
  final sources = <ReportSource>[], titles = <String>[];
  for (final box in boxes.ofType(VisualCodec.id)) {
    final data = box.data;
    if (data is! VisualData) continue;
    final source = data.source;
    if (source == null) continue;
    final at = sources.indexWhere((other) => sameSource(other, source));
    if (at < 0) {
      sources.add(source);
      titles.add(data.title.trim());
    } else if (titles[at].isEmpty) {
      titles[at] = data.title.trim();
    }
  }
  final names = [for (final source in sources) _name(boxes, source)];

  // Adds [more] of each source to the names that others have too, where it says
  // something.
  void tellApart(String Function(int at) more) {
    final before = [...names];
    for (final (i, name) in before.indexed) {
      final alike = [
        for (final (j, other) in before.indexed)
          if (other == name) j,
      ];
      final own = more(i);
      if (own.isNotEmpty && alike.any((j) => more(j) != own)) names[i] = '$name · $own';
    }
  }

  tellApart(
    (at) => switch (sources[at]) {
      SheetRef(:final box) when boxes[box] != null => sheetBoxPlace(boxes, box),
      _ => '',
    },
  );
  tellApart((at) => titles[at]);
  final taken = <String>{};
  for (final (i, name) in names.indexed) {
    var number = 1;
    while (!taken.add(number == 1 ? names[i] : '$name ($number)')) {
      number++;
    }
    if (number > 1) names[i] = '$name ($number)';
  }
  return [for (final (i, source) in sources.indexed) (source: source, name: names[i])];
}

String _name(PageBoxes boxes, ReportSource source) {
  switch (source) {
    case FileRef(:final name):
      return name.isEmpty ? 'A file' : name;
    case FileHashRef():
      return 'A file';
    case SheetRef(:final box, :final sheet, :final range):
      final found = boxes[box];
      if (found == null) return 'A Sheet that is gone';
      var name = found.title.isEmpty ? 'Sheet' : found.title;
      if (found.data case final SheetData data) {
        final at = data.indexOf(sheet);
        if (at >= 0) name = data.sheets[at].name;
      }
      return range == null ? name : '$name · ${areaText(range)}';
  }
}
