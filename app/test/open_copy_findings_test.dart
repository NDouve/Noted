// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The findings of the data-integrity area review of 2026-12-21 about opening
// an attachment in another app: R-1 (a save there destroyed the stored copy),
// R-2 (opening again overwrote an edited copy) and R-8 (a verified kept copy
// did not open).

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/page_attachments.dart';
import 'package:noted/src/working_copies.dart';
import 'package:noted_core/noted_core.dart';

void main() {
  late Directory root;
  late Directory assets;
  late List<File> opened;
  late PageAttachments store;

  final good = Uint8List.fromList(List.generate(300, (i) => i % 251));
  final edited = Uint8List.fromList(List.generate(420, (i) => (i * 7) % 253));
  final bad = Uint8List.fromList(good)..[10] ^= 0xff;
  final name = '${contentHash(good)}.txt';

  setUp(() {
    root = Directory.systemTemp.createTempSync('noted_open_findings');
    assets = Directory('${root.path}/pages/p.assets')..createSync(recursive: true);
    opened = [];
    store = PageAttachments(
      pageFolder: assets.parent,
      pageId: 'p',
      storage: () => AttachmentStorage.folder,
      cacheDirectory: Directory('${root.path}/cache'),
      opener: (f) async => opened.add(f),
      workingCopies: WorkingCopies(
        Directory('${root.path}/device/Noted/open'),
        legacyRoot: Directory('${root.path}/legacy'),
      ),
      watch: false,
    );
    addTearDown(() {
      store.dispose();
      root.deleteSync(recursive: true);
    });
  });

  test('R-1: a save in place by the other app leaves the stored attachment as it was', () async {
    final stored = File('${assets.path}/$name')..writeAsBytesSync(good);
    await store.open('Notes.txt', fileName: name);
    opened.single.writeAsBytesSync(edited, flush: true);
    expect(stored.readAsBytesSync(), good);
    expect((await store.readVerified(name, size: good.length)).bytes, good);
  });

  test('R-2: opening an embedded file again keeps the copy edited in the other app', () async {
    await store.open('Findings R2.txt', bytes: good);
    final first = opened.single..writeAsBytesSync(edited, flush: true);
    await store.open('Findings R2.txt', bytes: good);
    expect(first.readAsBytesSync(), edited);
    expect(opened.last.path, isNot(first.path));
    expect(opened.last.readAsBytesSync(), good);
  });

  test('R-8: a verified kept copy opens when the damaged file can\'t be set aside', () async {
    File('${assets.path}/$name').writeAsBytesSync(bad);
    File('${assets.path}/$name.damaged-${contentHash(bad).substring(0, 12)}').writeAsBytesSync(bad);
    File('${assets.path}/$name.kept-1').writeAsBytesSync(good);
    expect((await store.readVerified(name, size: good.length)).bytes, good, reason: 'it reads');
    await store.open('Notes.txt', fileName: name);
    expect(opened, hasLength(1));
    expect(opened.single.path, endsWith('Notes.txt'));
    expect(opened.single.readAsBytesSync(), good);
  });
}
