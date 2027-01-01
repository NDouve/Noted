// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A conflict copy whose chart differs only in the saved text, through the app:
// merged without a conflict, passed by the checks of the merged file, and the
// kept copy retired by the later check.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/busy_retry.dart';
import 'support/notebook_folder.dart';
import 'support/page_save.dart';

void main() {
  late Directory dir;
  late Directory recDir;
  late Notebook nb;
  late PageStore other;
  late ModuleRegistry modules;
  late DateTime clock;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_chart_copy');
    recDir = Directory('${dir.path}-rec');
    clock = DateTime(2026, 11, 16, 12);
    modules = buildModules();
    nb = Notebook(
      PageStore(dir),
      modules,
      saveDelay: const Duration(hours: 1),
      watchFiles: false,
      recoveryDirectory: recDir,
      copyRetireAfter: const Duration(hours: 1),
    )..now = () => clock;
    other = PageStore(dir);
    await nb.load();
    await other.scan();
  });

  tearDown(() async {
    nb.dispose();
    await deleteTestFolder(dir);
    if (recDir.existsSync()) await busyRetry(() => recDir.delete(recursive: true));
  });

  BoxRecord wrote(BoxRecord chart, String text, int at) =>
      chart.withContent(data: chart.data!, dataVersion: chart.dataVersion, snapshotText: text, newRev: newId(), device: 'd', at: at);

  /// Puts a chart on the open page, which is left open or not, and merges a
  /// copy of the page whose chart has other text, written later or earlier.
  Future<(String, BoxRecord)> mergeCopy({required bool open, bool copyLater = true, bool allowed = true}) async {
    final id = nb.currentId!;
    final chart = createBox(modules.codecs.codecFor('noted.visual')!, const Bounds(10, 10, 300, 200));
    var page = (await other.load(id)).insertNode(wrote(chart, 'Column chart\n\nrows here', copyLater ? 1 : 2));
    if (!allowed) page = page.withMeta(page.meta.withBoxType('noted.visual', false));
    await busyRetry(() => savePageDirect(other, page));
    if (!open) await nb.createPage();
    final path = '${dir.path}${Platform.pathSeparator}$id.canvas';
    await nb.checkFile(path);
    final copyPath = '${dir.path}${Platform.pathSeparator}$id-DESKTOP-4QK2N8L.canvas';
    // Written from the same version as the other, so neither descends.
    final copy = page.replaceNode(wrote(chart, 'Column chart\n\nrows there', copyLater ? 2 : 1));
    await busyRetry(() => File(copyPath).writeAsString(writePage(copy)));
    await nb.checkFile(copyPath);
    expect(File(copyPath).existsSync(), isFalse, reason: 'merged');
    final merged = readPage(File(path).readAsStringSync()).node(chart.id)! as BoxRecord;
    return (id, merged);
  }

  for (final (open, copyLater) in [(false, true), (false, false), (true, true), (true, false)]) {
    final which = '${open ? 'the open' : 'a closed'} page, the ${copyLater ? 'copy' : 'page'} written later';
    test('$which: no conflict, and the kept copy retires', () async {
      final (_, chart) = await mergeCopy(open: open, copyLater: copyLater);
      expect(chart.conflicts, isEmpty);
      expect(chart.snapshotText, 'Column chart\n\nrows ${copyLater ? 'there' : 'here'}');
      expect((await nb.recoveryStoreForTest!.list()).entries, hasLength(1));
      if (open) await nb.createPage(); // the check waits until the page is left
      clock = clock.add(const Duration(hours: 2));
      await nb.recoverNowForTest();
      expect((await nb.recoveryStoreForTest!.list()).entries, isEmpty);
    });
  }

  test('a page that disallows charts records the conflict', () async {
    final (_, chart) = await mergeCopy(open: false, allowed: false);
    expect(chart.conflicts, hasLength(1));
  });
}
