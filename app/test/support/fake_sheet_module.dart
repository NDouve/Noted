// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/widgets.dart';
import 'package:noted_box_sheet/sheet_model.dart';
import 'package:noted_canvas/noted_canvas.dart';

/// Registers a stand-in for the Sheet module when the app has none, so the
/// tests go on with the real one once it is there.
void registerSheet(ModuleRegistry modules) {
  if (!modules.codecs.isEnabled(SheetCodec.id)) modules.register(FakeSheetModule());
}

/// The Sheet box's data without its screen: it reads a sheet file and writes an
/// `.xlsx` and a CSV of its first sheet.
class FakeSheetModule extends BoxModule<SheetData> {
  @override
  SheetCodec get codec => const SheetCodec();

  @override
  Widget buildEditor(BuildContext context, BoxContext<SheetData> box) => const SizedBox.expand();

  @override
  Widget buildView(BuildContext context, BoxContext<SheetData> box) => const SizedBox.expand();

  @override
  Future<(SheetData, Size)?> createFromFile(IncomingFile file, AttachmentStore store) async =>
      switch (decodeSheetFile(file.bytes)) {
        SheetFileOk(:final data) => (data, const Size(640, 360)),
        SheetFileRefused() => null,
      };

  @override
  List<ExportFormat> exportFormats(SheetData data) => const [ExportFormat.xlsx, ExportFormat.csv];

  @override
  Future<ExportedFile?> export(SheetData data, ExportFormat format, ExportContext context) async {
    final results = (SheetCalculation(data, clock: DateTime.now)..run()).result;
    final made = format.id == ExportFormat.xlsx.id ? sheetToXlsx(data, results) : sheetToCsv(data, 0, results);
    return made.bytes == null ? throw ExportRefused(made.notice!) : ExportedFile('', made.bytes!, notice: made.notice);
  }
}
