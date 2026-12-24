// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A stored plan with a key this version doesn't know at every level, on a page
// that moves to another folder, by a rename and by a copy.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_plan/noted_box_plan.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

void main() {
  const codec = PlanCodec();
  final bytes = Uint8List.fromList(utf8.encode('a scan'));
  final file = attachmentFileName(contentHash(bytes), 'png');
  final stored = {
    'later': {
      'k': [1, null],
    },
    'v': 1,
    'units': 'metric',
    'display': {'theme': 'x', 'decimals': 3},
    'layers': {
      'hvac': {'visible': false},
      'electrical': {'color': 'red', 'locked': true},
    },
    'image': {
      'file': {'name': 'scan.png', 'size': bytes.length, 'hash': contentHash(bytes), 'file': file, 'origin': 'scanner'},
      'width': 400,
      'height': 300,
      'at': [0, 3],
      'metersPerPixel': 0.01,
      'lens': {'k': 1},
    },
    'walls': [
      {
        'thick': 0.2,
        'id': 's',
        'a': [0, 0],
        'b': [4.0, 0],
      },
    ],
    'openings': [
      {
        'id': 'd',
        'kind': 'door',
        'wall': 's',
        'offset': 1,
        'width': 0.9,
        'hinge': 'start',
        'swing': 'in',
        'glass': true,
      },
    ],
    'rooms': [
      {
        'id': 'r',
        'name': 'Kitchen',
        'walls': ['s'],
        'at': [2, 1],
        'tags': ['a'],
      },
    ],
    'symbols': [
      {
        'id': 'y',
        'kind': 'bed',
        'layer': 'furniture',
        'at': [2, 2],
        'size': [1, 2],
        'maker': 'ACME',
      },
    ],
    'pins': [
      {
        'id': 'p',
        'at': [1, 1],
        'href': 'noted:page/0123456789abcdef',
        'note': 1,
      },
    ],
  };

  for (final isCopy in [false, true]) {
    test('unknown keys at every level survive a page move by ${isCopy ? 'a copy' : 'a rename'}', () async {
      final root = await Directory.systemTemp.createTemp('noted_plan_move');
      final pages = await Directory('${root.path}/pages').create();
      final extra = await Directory('${root.path}/Elsewhere').create();
      Notebook.forceCopyMoveForTest = isCopy;
      final nb = Notebook(
        PageStore(pages),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${root.path}/app/binders.json'),
        recoveryDirectory: Directory('${root.path}/rec'),
      );
      addTearDown(() async {
        Notebook.forceCopyMoveForTest = false;
        nb.dispose();
        await deleteTestFolder(root);
      });
      await nb.load();
      final id = nb.currentId!, box = createBox(codec, const Bounds(40, 40, 480, 360));
      nb.current!.applyExternal(
        nb.current!.page.insertNode(commitBox(box, codec, codec.decode(stored, 1))),
        save: true,
      );
      await nb.flush();
      File('${pages.path}/$id.assets/$file')
        ..createSync(recursive: true)
        ..writeAsBytesSync(bytes);

      String at(Directory folder) =>
          (readPage(File('${folder.path}/$id.canvas').readAsStringSync()).node(box.id)! as BoxRecord).data!.text;
      final text = jsonEncode(stored);
      expect(at(pages), text);
      final move = nb.moveToFolder(id, extra.path);
      // A copy leaves the original, and says so.
      await (isCopy
          ? expectLater(move, throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('was copied'))))
          : move);
      await nb.flush();
      expect(nb.currentId, id);
      expect(at(extra), text);
      expect((nb.current!.page.node(box.id)! as BoxRecord).data!.text, text);
      expect(File('${extra.path}/$id.assets/$file').readAsBytesSync(), bytes);
      // And the next save, of the page as it was opened there.
      await nb.rename(id, 'Moved');
      await nb.flush();
      expect(readPage(File('${extra.path}/$id.canvas').readAsStringSync()).meta.title, 'Moved');
      expect(at(extra), text);
    });
  }
}
