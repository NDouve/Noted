// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'fake_store.dart';
import 'image_page.dart';

void main() {
  testWidgets('the same edit as an incoming image with no revision is merged (0299, 2026-12-21 R-3)', (t) async {
    BoxRecord image(String text, {String rev = 'r-1'}) => imageRecord(
      AttachmentRef(name: 'red.png', size: redPng.length, hash: contentHash(redPng), bytes: redPng),
      alt: text,
      rev: rev,
    );
    var saves = 0;
    final c = CanvasController(pageOf([image('A')]), attachmentModules(), onChanged: (_) => saves++);
    await pumpPage(t, c, PageFolderFakeStore());
    await t.tap(find.byKey(const ValueKey('image-alt-text')));
    await t.pump();
    final text = image('B', rev: 'r-9').toRaw().text;
    expect(text, contains('"rev":"r-9",'));
    final theirs = readNode(RawJson.trusted(text.replaceFirst('"rev":"r-9",', '')), fallbackId: 'img') as BoxRecord;
    expect(theirs.rev, isNull);
    c.applyExternal(c.page.replaceNode(theirs), save: false);
    saves = 0;
    t.testTextInput.enterText('B');
    await t.pump();
    final now = c.page.node('img')! as BoxRecord;
    expect(now.rev, isNotNull);
    expect(saves, 1);
    expect(((c.modules.codecs.resolve(now) as LiveBox).data! as ImageData).alt, 'B');
    expect(now.isConflicted, isFalse);
  });

  testWidgets('an incoming image with no revision and text of its own is recorded (2026-12-30 discovery-7 R-2)', (t) async {
    BoxRecord image(String text, {String rev = 'r-1'}) => imageRecord(
      AttachmentRef(name: 'red.png', size: redPng.length, hash: contentHash(redPng), bytes: redPng),
      alt: text,
      rev: rev,
    );
    final c = CanvasController(pageOf([image('A')]), attachmentModules());
    await pumpPage(t, c, PageFolderFakeStore());
    await t.tap(find.byKey(const ValueKey('image-alt-text')));
    await t.pump();
    final text = image('B', rev: 'r-9').toRaw().text;
    expect(text, contains('[image: B]'));
    final theirs =
        readNode(
              RawJson.trusted(text.replaceFirst('"rev":"r-9",', '').replaceFirst('[image: B]', 'written elsewhere')),
              fallbackId: 'img',
            )
            as BoxRecord;
    expect((theirs.rev, theirs.snapshotText), (null, 'written elsewhere'));
    c.applyExternal(c.page.replaceNode(theirs), save: false);
    t.testTextInput.enterText('B');
    await t.pump();
    final now = c.page.node('img')! as BoxRecord;
    expect(now.snapshotText, '[image: B]');
    expect(now.conflicts.map((x) => x.node), [theirs.toRaw()]);
  });
}
