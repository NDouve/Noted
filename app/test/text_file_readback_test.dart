// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A text file's save is read back through the page folder's store before the
// draft goes (area-data-integrity R-6): an incomplete file at the new content
// hash name keeps the draft in the page, with the notice.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/page_attachments.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/real_io.dart';

void main() {
  testWidgets('an incomplete file at the hash name: the draft stays, the notice shows, the box keeps its file', (t) async {
    t.view.physicalSize = const Size(1000, 700);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final root = Directory.systemTemp.createTempSync('noted_readback');
    final pages = Directory('${root.path}/pages')..createSync();
    final store = PageAttachments(
      pageFolder: pages,
      pageId: 'p',
      storage: () => AttachmentStorage.folder,
      cacheDirectory: Directory('${root.path}/cache'),
      onNotice: (_) {},
      opener: (_) async {},
      watch: false,
    );
    addTearDown(() {
      store.dispose();
      root.deleteSync(recursive: true);
    });
    const codec = TextFileCodec();
    final assets = Directory('${pages.path}/p.assets');

    final ref = await t.runAsync(() => storeIncoming(IncomingFile('a.txt', Uint8List.fromList(utf8.encode('start'))), store));
    // The file the save will write, half there (still syncing, or cut short).
    final written = Uint8List.fromList(utf8.encode('start edited'));
    final target = File('${assets.path}/${attachmentFileName(contentHash(written), 'txt')}');
    target.writeAsBytesSync(Uint8List.sublistView(written, 0, 5));

    const device = 'device-a';
    final box = commitBox(
      createBox(codec, const Bounds(40, 40, 520, 320)),
      codec,
      TextFileData(file: ref!, preview: 'start', draft: 'start edited', draftBy: device),
    );
    final c = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(TextFileModule(draftOwner: () => device)),
      deviceName: device,
    );
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PageCanvas(controller: c, attachments: store))));
    // Real file reads: poll until the save settled (the notice, or a draft that went).
    for (final going = inRealTime(); going();) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await t.pump();
      final d = codec.decode((c.page.node(box.id)! as BoxRecord).data!.decode(), 1);
      if (d.draft == null || find.text(textFileReadBackNotice).evaluate().isNotEmpty) break;
    }

    final saved = codec.decode((c.page.node(box.id)! as BoxRecord).data!.decode(), 1);
    expect(saved.draft, 'start edited', reason: 'the draft stays in the page');
    expect(saved.file.file, ref.file, reason: 'the box still points at the file it had');
    expect(find.text(textFileReadBackNotice), findsOneWidget);
    expect(find.text('Unsaved'), findsOneWidget);
    expect(target.lengthSync(), 5, reason: 'the short file is left alone');
    final kept = assets.listSync().map((e) => e.path).where((p) => p.contains('.kept-')).toList();
    expect(kept, hasLength(1), reason: 'the writer kept the bytes beside it');
    expect(File(kept.single).readAsBytesSync(), written);

    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 1));
  });
}
