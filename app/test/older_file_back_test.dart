// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A sync client puts an older version of the open page's file back over what
// this computer saved (a stale upload that won, a restore). The rule itself is
// tested in noted_core's replaced_versions_test.dart.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart' show EncryptedBoxData;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../packages/boxes/encrypted/test/support.dart' show encryptedRecord, noteInner, sealBodyFor, sealedData;
import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';

Map<String, Object?> _doc(String text) => {
  'document': {
    'type': 'page',
    'children': [
      {
        'type': 'paragraph',
        'data': {
          'delta': [
            {'insert': text},
          ],
        },
      },
    ],
  },
};

void main() {
  late Directory dir;
  late Directory recDir;
  late ModuleRegistry modules;
  late Notebook nb;
  late File page;
  late String box;

  Notebook notebook() => Notebook(
    PageStore(dir),
    modules,
    saveDelay: const Duration(hours: 1),
    watchFiles: false,
    recoveryDirectory: recDir,
  );

  void type(String text) => nb.current!.commit(box, modules.codecs.codecFor('noted.note')!.decode(_doc(text), 1));

  // Saves [text]; the file.
  Future<String> save(String text) async {
    type(text);
    await nb.flush();
    return page.readAsStringSync();
  }

  Future<void> arrives(String file) async {
    File('${dir.path}${Platform.pathSeparator}t.tmp')
      ..writeAsStringSync(file)
      ..renameSync(page.path);
    await nb.filesChanged([page.path]);
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_older_back');
    recDir = Directory('${dir.path}-rec');
    modules = buildModules();
    nb = notebook();
    await nb.load();
    page = File('${dir.path}${Platform.pathSeparator}${nb.currentId}.canvas');
    box = nb.current!.createBoxAt(const Bounds(10, 10, 0, 0)).id;
  });

  tearDown(() async {
    nb.dispose();
    await deleteTestFolder(dir);
    if (recDir.existsSync()) await busyRetry(() => recDir.delete(recursive: true));
  });

  // The text the box shows, then the recorded ones.
  List<String> texts(NotedPage p) {
    final b = p.node(box)! as BoxRecord;
    return [b.snapshotText, for (final c in b.conflicts) (readNode(c.node!, fallbackId: '') as BoxRecord).snapshotText];
  }

  // The screen, the file once saved, and a notebook started on it all hold [want].
  Future<void> holds(List<String> want) async {
    expect(texts(nb.current!.page), want, reason: 'screen');
    await nb.flush();
    expect(texts(readPage(page.readAsStringSync())), want, reason: 'file');
    final id = nb.currentId!;
    nb.dispose();
    nb = notebook();
    await nb.load();
    await nb.open(id);
    expect(nb.currentId, id);
    expect(texts(nb.current!.page), want, reason: 'after a restart');
  }

  test('put back when all is saved: the newer text stays, the older is recorded', () async {
    final old = await save('old');
    await save('new');
    await arrives(old);
    await holds(['new', 'old']);
  });

  test('put back while something typed is not saved: it stays (guard)', () async {
    final old = await save('old');
    await save('new');
    type('newer');
    await arrives(old);
    await holds(['newer', 'old']);
  });

  test('put back ten times while typing: what was typed stays (guard)', () async {
    final old = await save('old');
    await save('new');
    for (var i = 0; i < 10; i++) {
      type('typed $i');
      await arrives(old);
      expect(texts(nb.current!.page), ['typed $i', 'old']);
      await nb.flush();
    }
    await holds(['typed 9', 'old']);
  });

  for (final times in [2, 3, 10]) {
    test('put back $times times, nothing typed: both texts are kept', () async {
      final old = await save('old');
      await save('new');
      for (var i = 0; i < times; i++) {
        await nb.flush();
        await arrives(old);
      }
      await holds(['old', 'new']);
    });
  }

  test('a version from another device put back again and again: both texts are kept', () async {
    final theirs = (await save('old'))
        .replaceAll('"old"', '"theirs"')
        .replaceAll(RegExp(r'"rev"\s*:\s*"[^"]*"'), '"rev": "00000000000000aa"');
    await save('new');
    await arrives(theirs);
    expect(texts(nb.current!.page), ['theirs'], reason: 'control');
    await save('newest');
    for (var i = 0; i < 4; i++) {
      await arrives(theirs);
      expect(texts(nb.current!.page).toSet(), {'newest', 'theirs'}, reason: 'time $i');
      await nb.flush();
    }
  });

  test('a recorded version settled here with Keep this version, then put back: the newer text stays', () async {
    final theirs = (await save('old'))
        .replaceAll('"old"', '"theirs"')
        .replaceAll(RegExp(r'"rev"\s*:\s*"[^"]*"'), '"rev": "00000000000000aa"');
    final newest = readPage(await save('newest'));
    // Another device recorded it, so this one never showed or replaced it.
    final version = readPage(theirs).node(box)! as BoxRecord;
    final conflicted = writePage(
      newest.replaceNode(
        (newest.node(box)! as BoxRecord).withConflict(BoxConflict.other(node: version.toRaw(), at: 3)),
      ),
    );
    await arrives(conflicted);
    expect(texts(nb.current!.page), ['newest', 'theirs'], reason: 'control');
    nb.current!.resolveKeepMine(box);
    await nb.flush();
    expect(texts(readPage(page.readAsStringSync())), ['newest'], reason: 'control');
    await arrives(theirs);
    await holds(['newest', 'theirs']);
  });

  test('the newer file comes back after it: no conflict is left (guard)', () async {
    final old = await save('old');
    final newer = await save('new');
    await arrives(old);
    await nb.flush();
    await arrives(newer);
    await holds(['new']);
  });

  test('put back after another page was open', () async {
    final id = nb.currentId!;
    final old = await save('old');
    await save('new');
    await nb.createPage();
    await nb.open(id);
    await arrives(old);
    await holds(['new', 'old']);
  });

  test('a conflict settled on another computer does not return (guard)', () async {
    await save('old');
    final file = readPage(page.readAsStringSync());
    final codec = modules.codecs.codecFor('noted.note')!;
    type('mine');
    await arrives(
      writePage(file.replaceNode(commitBox(file.node(box)! as BoxRecord, codec, codec.decode(_doc('theirs'), 1)))),
    );
    // Whatever the two were made into, one of them is chosen there.
    await nb.flush();
    final conflicted = readPage(page.readAsStringSync());
    expect(texts(conflicted), hasLength(2), reason: 'control');
    final chosen = texts(conflicted)[1];
    await arrives(writePage(keepOther(conflicted, box)));
    await holds([chosen]);
  });

  test('a read-only page takes the file as it is', () async {
    final old = await save('old');
    await save('new');
    nb.current!.readOnly = true;
    await arrives(old);
    expect(texts(nb.current!.page), ['old']);
  });

  test('an encrypted box: its newer bytes stay and the older ones are recorded', () async {
    final (data, key) = await sealedData(inner: noteInner('secret'));
    BoxRecord locked(EncryptedBoxData d, String rev) => encryptedRecord('e', d, rev: rev);
    final c = nb.current!;
    c.applyExternal(c.page.insertNode(locked(data, 'r1')), save: true);
    final old = await save('note');
    final newer = locked(data.withBody(sealBodyFor(key, data, 'secret and more')), 'r2');
    c.applyExternal(c.page.replaceNode(newer), save: true);
    await nb.flush();
    await arrives(old);
    await nb.flush();
    final now = readPage(page.readAsStringSync()).node('e')! as BoxRecord;
    expect(now.data, newer.data);
    expect((readNode(now.conflicts.single.node!, fallbackId: '') as BoxRecord).data, locked(data, 'r1').data);
    expect(page.readAsStringSync(), isNot(contains('secret')));
  });
}
