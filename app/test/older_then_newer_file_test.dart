// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A sync client puts back an older file of the open page while the user has
// text in a box that isn't saved, and then the newer ones again. Nothing may be
// there twice that was written once, nothing written twice may be there once,
// and nothing may go.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';

void main() {
  late Directory dir;
  late Notebook nb;
  late File file;
  late String box;
  final modules = buildModules();

  Future<void> boot(String type) async {
    nb = Notebook(PageStore(dir), modules, saveDelay: const Duration(hours: 1), watchFiles: false, deviceName: 'PC');
    await nb.load();
    file = File('${dir.path}/${nb.currentId}.canvas');
    final b = createBox(modules.codecs.codecFor(type)!, const Bounds(40, 40, 300, 200));
    nb.current!.insertBox(b);
    box = b.id;
  }

  setUp(() => dir = Directory.systemTemp.createTempSync('noted_older_newer'));
  tearDown(() async {
    nb.dispose();
    await settleNotebooks(notebooks: [nb]);
    await deleteTestFolder(dir);
  });

  BoxRecord inPage(NotedPage page) => page.node(box)! as BoxRecord;

  /// [b] with the paragraph [text] at its end, in a revision of its own.
  BoxRecord withText(BoxRecord b, String text, {String device = 'PC'}) {
    final codec = modules.codecs.codecFor(b.typeId)!;
    final json = (jsonDecode(b.data!.text) as Map).cast<String, Object?>();
    ((json['document'] as Map)['children'] as List).add({
      'type': 'paragraph',
      'data': {
        'delta': [
          {'insert': text},
        ],
      },
    });
    return commitBox(b, codec, codec.decode(json, 1), device: device, at: 1);
  }

  void type(String text) {
    final codec = modules.codecs.codecFor(inPage(nb.current!.page).typeId)!;
    final next = withText(inPage(nb.current!.page), text);
    nb.current!.commit(box, codec.decode(next.data!.decode(), 1));
  }

  Future<String> saved(String text) async {
    type(text);
    await nb.flush();
    return file.readAsStringSync();
  }

  /// The page [text] as another device saves it after adding [added].
  String elsewhere(String text, String added) {
    final p = readPage(text);
    return writePage(p.replaceNode(withText(inPage(p), added, device: 'Phone')));
  }

  Future<void> arrives(String text) async {
    file.writeAsStringSync(text);
    await nb.checkFile(file.path);
  }

  List<String> texts(BoxRecord b) => [
    for (final m in RegExp(r'"insert":"([^"]+)"').allMatches(b.data!.text)) m[1]!,
  ];
  Future<List<String>> ended() async {
    await nb.flush();
    return texts(inPage(readPage(file.readAsStringSync())));
  }

  for (final boxType in ['noted.ai', 'noted.note']) {
    group(boxType, () {
      test('the older version, then the one with the paragraph: it is there once', () async {
        await boot(boxType);
        final v1 = await saved('one'), v2 = await saved('two');
        type('typed');
        await arrives(v1);
        await arrives(v2);
        expect(await ended(), ['one', 'two', 'typed']);
      });

      test('every version again, in order', () async {
        await boot(boxType);
        final v1 = await saved('one'), v2 = await saved('two'), v3 = await saved('three');
        type('typed');
        await arrives(v1);
        await arrives(v2);
        await arrives(v3);
        expect(await ended(), ['one', 'two', 'three', 'typed']);
      });

      test('the older version, then one another device wrote after the paragraph', () async {
        await boot(boxType);
        final v1 = await saved('one'), v2 = await saved('two');
        type('typed');
        await arrives(v1);
        await arrives(elsewhere(v2, 'phone'));
        expect(await ended(), ['one', 'two', 'typed', 'phone']);
      });

      test('the older version, then one another device wrote after that: both additions stay', () async {
        await boot(boxType);
        final v1 = await saved('one');
        await saved('two');
        type('typed');
        await arrives(v1);
        await arrives(elsewhere(v1, 'phone'));
        expect(await ended(), ['one', 'two', 'typed', 'phone']);
      });

      test('a paragraph written twice on purpose stays twice', () async {
        await boot(boxType);
        final v1 = await saved('one'), v2 = await saved('two'), v3 = await saved('two');
        type('two');
        await arrives(v1);
        await arrives(v2);
        await arrives(v3);
        expect(await ended(), ['one', 'two', 'two', 'two']);
      });

      test('the same words written on another device after the older version stay beside ours', () async {
        await boot(boxType);
        final v1 = await saved('one');
        await saved('two');
        type('typed');
        await arrives(v1);
        await arrives(elsewhere(v1, 'two'));
        expect(await ended(), ['one', 'two', 'typed', 'two']);
      });

      test('text taken away by an older file, with nothing typed, comes back with the newer', () async {
        await boot(boxType);
        final v1 = await saved('one'), v2 = await saved('two');
        await arrives(v1);
        type('typed');
        await arrives(v2);
        expect(await ended(), unorderedEquals(['one', 'two', 'typed']));
      });

      test('random versions back and forth, with typing: once each, and nothing goes', () async {
        const seeds = int.fromEnvironment('OLDER_SEEDS', defaultValue: 40);
        await boot(boxType);
        final wrong = <String>[];
        for (var seed = 0; seed < seeds; seed++) {
          final r = Random(seed);
          final versions = [for (var i = 0; i < 2 + r.nextInt(4); i++) await saved('s$seed-$i')];
          final want = texts(inPage(nb.current!.page));
          final log = <String>['${versions.length} saved'];
          type('typed$seed');
          // The file goes back, then on to the last version, now and then with
          // more typed or a paragraph from another device on the way.
          var at = r.nextInt(versions.length - 1);
          final extra = ['typed$seed'];
          while (true) {
            await arrives(versions[at]);
            log.add('v$at');
            if (r.nextInt(3) == 0) {
              type('more$seed-$at');
              extra.add('more$seed-$at');
            }
            if (at == versions.length - 1) break;
            at += 1 + r.nextInt(versions.length - 1 - at);
          }
          if (r.nextBool()) {
            await arrives(elsewhere(versions.last, 'phone$seed'));
            extra.add('phone$seed');
          }
          final got = [...await ended()]..sort();
          if (!listsEqual(got, [...want, ...extra]..sort())) wrong.add('seed $seed (${log.join(', ')}): $got');
          // The next seed starts from a box with no recorded version.
          final c = nb.current!;
          c.delete(box);
          final b = createBox(modules.codecs.codecFor(boxType)!, const Bounds(40, 40, 300, 200));
          c.insertBox(b);
          box = b.id;
          await nb.flush();
        }
        expect(wrong, isEmpty);
      });
    });
  }
}

bool listsEqual(List<String> a, List<String> b) => a.length == b.length && Iterable<int>.generate(a.length).every((i) => a[i] == b[i]);
