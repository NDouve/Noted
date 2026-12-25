// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The module's files: what it exports, and the collection file an import gives.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_collection/noted_box_collection.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'collection_ui_support.dart' show small;
import 'model_test_support.dart';

final class _Store extends Fake implements AttachmentStore {
  final List<String> notices = [];
  @override
  void notify(String message) => notices.add(message);
}

void main() {
  final module = CollectionModule();
  const context = ExportContext(size: newCollectionBoxSize);

  test('CSV beside PNG, and only a picture of a box that is still new', () {
    expect(module.exportFormats(small), [ExportFormat.png, ExportFormat.csv]);
    expect(module.exportFormats(codec.create()), [ExportFormat.png]);
  });

  test('CSV has every record and field in saved order, whatever the shown view does', () async {
    final view = box(
      {
        'r1': {'text': 'b', 'number': 1},
        'r2': {'text': 'a', 'number': 2},
      },
      fields: fieldsJson.take(3).toList(),
      view: {
        'fields': [
          {'id': 'number', 'hidden': true},
        ],
        'sort': [
          {'field': 'text'},
        ],
        'filter': {
          'rules': [
            {'field': 'text', 'op': 'contains', 'value': 'a'},
          ],
        },
      },
    );
    final file = await module.export(view, ExportFormat.csv, context);
    expect(utf8.decode(file!.bytes), 'The text,The longText,The number (W)\r\nb,,1\r\na,,2\r\n');
    expect(file.bytes.take(3), [0xEF, 0xBB, 0xBF]);
    expect(file.notice, isNull);
  });

  test('values the app can\'t read are blank in it, and the notice says so', () async {
    final file = await module.export(
      box({
        'r1': {
          'date': {'odd': 1},
        },
      }),
      ExportFormat.csv,
      context,
    );
    expect(file!.notice, '1 value from a newer version of Noted left blank.');
  });

  test('a collection file makes a box; another is refused with the reason', () async {
    final store = _Store();
    IncomingFile file(String name, List<int> bytes) => IncomingFile(name, Uint8List.fromList(bytes));
    final good = file('Tools.noted-collection.json', encodeCollectionFile(small));
    expect((module.fileAffinity(good), module.fileAffinity(file('a.json', const []))), (2, 0));
    expect(await module.createFromFile(good, store), (small, newCollectionBoxSize));
    expect(await module.createFromFile(file('x.noted-collection.json', utf8.encode('{}')), store), isNull);
    final tight = CollectionModule(limits: const CollectionLimits(records: 2));
    expect(await tight.createFromFile(good, store), isNull);
    expect(store.notices, [
      '"x.noted-collection.json" is not a collection file.',
      '"Tools.noted-collection.json" is over a limit. A Collection box holds 2 records.',
    ]);
  });
}
