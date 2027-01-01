// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The module: files, sizes and exports.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_sheet/noted_box_sheet.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'model_test_support.dart';
import 'xlsx_test_reader.dart';

final class _Store extends Fake implements AttachmentStore {
  final List<String> notices = [];
  @override
  void notify(String message) => notices.add(message);
}

SheetData heavy() => box([
  for (var row = 0; row < 12000; row++)
    [
      1,
      {'f': '=SUM(A1:A12000)+SUMIF(A1:A12000,1)'},
    ],
]);

void main() {
  final module = SheetModule(clock: () => DateTime(2024, 2, 29));
  const context = ExportContext(size: Size(640, 360));
  final data = boxOf([
    sheetJson([
      [
        'a',
        2,
        {'f': '=B1*2'},
      ],
    ]),
    sheetJson([
      ['other'],
    ], name: 'Other'),
  ]);

  IncomingFile file(String name, List<int> bytes) => IncomingFile(name, Uint8List.fromList(bytes));

  test('a sheet file makes a box; another is refused with the reason', () async {
    final store = _Store();
    final good = file('Costs.noted-sheet.json', encodeSheetFile(data));
    expect((module.fileAffinity(good), module.fileAffinity(file('a.json', const []))), (2, 0));
    final made = await module.createFromFile(good, store);
    expect((made!.$1, made.$2), (data, newSheetBoxSize));
    expect(await module.createFromFile(file('x.noted-sheet.json', utf8.encode('{}')), store), isNull);
    expect(store.notices, ['"x.noted-sheet.json" is not a sheet file.']);
  });

  test('a template\'s box fits the used range, within its bounds', () {
    Size? size(int rows, int columns) => module.templateSize(
      box([
        for (var row = 0; row < rows; row++) [for (var column = 0; column < columns; column++) 1],
      ]),
      const Size(500, 500),
    );
    expect(size(1, 1), const Size(320, 200));
    expect(size(12, 5), const Size(550, 322));
    expect(size(200, 30), const Size(960, 640));
  });

  test('CSV is the sheet that shows, with results; xlsx is the whole box', () async {
    expect(module.exportFormats(data).map((f) => f.id), ['png', 'csv', 'xlsx']);
    final first = await module.export(data, ExportFormat.csv, context);
    expect(utf8.decode(first!.bytes), contains('a,2,4'));
    module.showsSheet('some box', 'id-Other');
    final other = await module.export(data, ExportFormat.csv, context);
    expect(utf8.decode(other!.bytes), contains('other'));
    expect(other.notice, 'Only "Other" is in the file. Left out: Main.');
    final book = await module.export(data, ExportFormat.xlsx, context);
    expect(book!.notice, isNull, reason: 'nothing is left out');
    expect(readXlsx(book.bytes).map((sheet) => sheet.name), ['Main', 'Other']);
  });

  test('a picture says which sheets and cells are not in it', () async {
    Future<String?> noticeOf(SheetData data) async => (await module.export(
      data,
      ExportFormat.png,
      ExportContext(size: context.size, viewRenderer: () async => Uint8List(1)),
    ))!.notice;
    Object? rows(int count, [String name = 'Main']) => sheetJson([
      for (var row = 0; row < count; row++) [row],
    ], name: name);

    expect(await noticeOf(boxOf([rows(2)])), isNull);
    expect(await noticeOf(boxOf([rows(500)])), 'Only the cells that fit in the box are in the picture.');
    expect(
      await noticeOf(boxOf([rows(2), rows(1, 'Other')])),
      matches(r'^Only "(Main|Other)" is in the picture\. Left out: (Main|Other)\.$'),
    );
  });

  test('the digest is that of the data read again, and any cell changes it', () {
    SheetData with_(Object? last) => boxOf([
      sheetJson([
        ['a', 2.5, true, '2024-02-29', {'f': '=1/0'}],
        [null, 'b'],
      ]),
      sheetJson([
        ['c', last],
      ], name: 'Other'),
    ]);
    const codec = SheetCodec();
    final one = with_(1);
    final again = codec.decode(jsonDecode(jsonEncode(codec.encode(one))), 1);
    expect(again, one);
    expect(again.digest, one.digest);
    expect({for (final last in [1, 2, '1', true, {'f': '=1'}]) with_(last).digest}, hasLength(5));
    expect(with_(2).hashCode, one.hashCode, reason: 'which is why it isn\'t used');
  });

  test('formulas over the limit: no CSV and no picture, with the reason', () async {
    await expectLater(module.export(heavy(), ExportFormat.csv, context), throwsA(isA<ExportRefused>()));
    await expectLater(
      module.export(
        box([
          for (var row = 0; row < 60000; row++)
            [
              1,
              if (row < 14) {'f': '=SUMIF(A1:A60000,${row + 1})'},
            ],
        ]),
        ExportFormat.png,
        context,
      ),
      throwsA(isA<ExportRefused>()),
    );
  });
}
