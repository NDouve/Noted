// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Two computers type in different boxes of the page open here. The sync client
// on this one renames the page file to a conflict copy and puts the other
// computer's version in its place: what was typed here never leaves the page.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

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
  late Notebook nb;
  late ModuleRegistry modules;

  tearDown(() async {
    nb.dispose();
    await deleteTestFolder(dir);
    if (recDir.existsSync()) await busyRetry(() => recDir.delete(recursive: true));
  });

  Future<void> run({required bool copyFirst, required bool watch, Duration gap = Duration.zero}) async {
    dir = await Directory.systemTemp.createTemp('noted_copy_open');
    recDir = Directory('${dir.path}-rec');
    modules = buildModules();
    nb = Notebook(
      PageStore(dir),
      modules,
      saveDelay: const Duration(hours: 1),
      watchFiles: watch,
      watchDebounce: const Duration(milliseconds: 50),
      recoveryDirectory: recDir,
      copyRetireAfter: const Duration(hours: 1),
    );
    await nb.load();
    final id = nb.currentId!;
    final page = File('${dir.path}${Platform.pathSeparator}$id.canvas');
    final copy = File('${dir.path}${Platform.pathSeparator}$id-PC2.canvas');
    final c = nb.current!;
    final codec = modules.codecs.codecFor('noted.note')!;
    final a = c.createBoxAt(const Bounds(10, 10, 0, 0));
    c.commit(a.id, codec.decode(_doc('one'), 1));
    final b = c.createBoxAt(const Bounds(10, 300, 0, 0));
    c.commit(b.id, codec.decode(_doc('two'), 1));
    await nb.flush();
    final base = readPage(page.readAsStringSync());
    if (watch) await Future<void>.delayed(const Duration(milliseconds: 400));
    // Here: box two, saved twice while typing.
    for (final text in ['two HERE', 'two HERE more']) {
      c.commit(b.id, codec.decode(_doc(text), 1));
      await nb.flush();
    }
    if (watch) await Future<void>.delayed(const Duration(milliseconds: 400));
    // There: box one, from the common version.
    final theirs = base.replaceNode(commitBox(base.node(a.id)! as BoxRecord, codec, codec.decode(_doc('one THERE'), 1)));
    page.renameSync(copy.path);
    if (gap > Duration.zero) await Future<void>.delayed(gap);
    File('${dir.path}${Platform.pathSeparator}t.tmp')
      ..writeAsStringSync(writePage(theirs))
      ..renameSync(page.path);
    if (watch) {
      await Future<void>.delayed(const Duration(seconds: 3));
    } else {
      await nb.filesChanged(copyFirst ? [copy.path, page.path] : [page.path, copy.path]);
    }
    await nb.flush();
    for (final (name, now) in [('screen', nb.current!.page), ('file', readPage(page.readAsStringSync()))]) {
      BoxRecord box(String id) => now.node(id)! as BoxRecord;
      expect(box(a.id).snapshotText, 'one THERE', reason: name);
      expect(box(a.id).conflicts, isEmpty, reason: '$name: only one computer changed it');
      // Box two as the other computer's file has it, with what was typed here
      // recorded. A conflict is what 0053 gives: a copy has no common base, and a
      // box names only the version just before it, so two saves here break the
      // link to the file's version and neither is known to be newer.
      expect(box(b.id).snapshotText, 'two', reason: name);
      expect(
        [for (final c in box(b.id).conflicts) (readNode(c.node!, fallbackId: '') as BoxRecord).snapshotText],
        ['two HERE more'],
        reason: '$name: text typed here left the page',
      );
    }
    expect(copy.existsSync(), isFalse, reason: 'merged');
  }

  test('the copy is noticed first', () => run(copyFirst: true, watch: false));
  test('the replaced original is noticed first', () => run(copyFirst: false, watch: false));
  test('both are noticed by the watcher', () => run(copyFirst: true, watch: true));
  test(
    'the original is replaced a second after the copy',
    () => run(copyFirst: true, watch: true, gap: const Duration(seconds: 1)),
  );
}
