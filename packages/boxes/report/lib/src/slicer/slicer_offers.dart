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
/// Sheet that can't be read.
List<SlicerOffer> slicerOffers(PageBoxes boxes) {
  final offers = <SlicerOffer>[];
  for (final box in boxes.ofType(VisualCodec.id)) {
    final data = box.data;
    if (data is! VisualData) continue;
    final source = data.source;
    if (source == null || offers.any((offer) => sameSource(offer.source, source))) continue;
    offers.add((source: source, name: _name(boxes, source)));
  }
  bool isAlone(SlicerOffer offer) => offers.where((other) => other.name == offer.name).length == 1;
  return [
    for (final offer in offers)
      switch (offer.source) {
        SheetRef(:final box) when !isAlone(offer) && boxes[box] != null => (
          source: offer.source,
          name: '${offer.name} · ${sheetBoxPlace(boxes, box)}',
        ),
        _ => offer,
      },
  ];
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
      if (range == null) return name;
      String cell(int row, int column) => '${columnLetters(column)}${row + 1}';
      return '$name · ${cell(range.top, range.left)}:${cell(range.bottom, range.right)}';
  }
}
