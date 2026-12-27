// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'fake_store.dart';
import 'image_page.dart';

/// A store whose page-folder stores run [during] (with how many came before)
/// and throw when it returns true.
class _FailingStore extends PageFolderFakeStore {
  bool Function(int call, Uint8List bytes)? during;
  int calls = 0;

  @override
  Future<StoredAttachment> putInPageFolder(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    await Future<void>.value();
    if (during?.call(calls++, bytes) ?? false) throw const FileSystemException('The folder rejects new files');
    return super.putInPageFolder(bytes, extension: extension, storage: storage);
  }
}

void main() {
  late _FailingStore store;
  late CanvasController c;
  final hash = contentHash(redPng);
  final embedded = AttachmentRef(name: 'red.png', size: redPng.length, hash: hash, bytes: redPng);
  final other = Uint8List.fromList([...redPng, 0]);

  setUp(() {
    store = _FailingStore();
    c = CanvasController(pageOf([imageRecord(embedded)]), attachmentModules());
  });
  tearDown(() => store.cacheDirectory.deleteSync(recursive: true));

  void sync(BoxRecord box) => c.applyExternal(c.page.replaceNode(box), save: false);
  ImageData image() => (c.modules.codecs.resolve(c.page.node('img')! as BoxRecord) as LiveBox).data! as ImageData;
  Future<AttachmentConversion> convert() =>
      convertPageAttachments(c, store, AttachmentStorage.folder, failedDestinations: store.failedDestinations);

  test('a box whose embedded copy is not in the saved page stays embedded and counts as failed', () async {
    final second = AttachmentRef(name: 'b.png', size: other.length, hash: contentHash(other), bytes: other);
    c = CanvasController(pageOf([imageRecord(embedded), imageRecord(second, id: 'b')]), attachmentModules());
    final r = await convertPageAttachments(
      c,
      store,
      AttachmentStorage.folder,
      failedDestinations: store.failedDestinations,
      sourceSaved: (id) => id == 'b',
    );
    expect((r.changed, r.failed), (1, 1));
    expect(image().ref.isEmbedded, isTrue);
  });

  group('a failed conversion counts only for the box it started from (2026-12-21 R-4)', () {
    test('a box sync moved to the folder meanwhile is not failed', () async {
      store.during = (_, _) {
        store.folder['$hash.png'] = redPng;
        sync(imageRecord(embedded.inFolder('$hash.png'), rev: 'r-2'));
        return true;
      };
      final r = await convert();
      expect((r.failed, r.skipped.join(), r.changed), (0, '', 0));
      expect((c.page.node('img')! as BoxRecord).rev, 'r-2');
    });

    test('a box still embedded after a change is converted again', () async {
      store.during = (call, _) {
        if (call > 0) return false;
        sync(imageRecord(embedded, alt: 'B', rev: 'r-2'));
        return true;
      };
      final r = await convert();
      expect((r.failed, r.skipped.join(), r.changed), (0, '', 1));
      expect((image().alt, image().ref.file), ('B', '$hash.png'));
    });

    test('a box that failed, then changed while another box converts, is converted again', () async {
      final second = AttachmentRef(name: 'b.png', size: other.length, hash: contentHash(other), bytes: other);
      c = CanvasController(pageOf([imageRecord(embedded), imageRecord(second, id: 'b')]), attachmentModules());
      store.during = (call, _) {
        if (call == 1) {
          store.folder['$hash.png'] = redPng;
          sync(imageRecord(embedded.inFolder('$hash.png'), rev: 'r-2'));
        }
        return call == 0;
      };
      final r = await convert();
      expect((r.failed, r.skipped.join(), r.changed), (0, '', 1));
    });

    test('a box that changes at every failure is skipped after three attempts', () async {
      store.during = (call, _) {
        sync(imageRecord(embedded, alt: 'B$call', rev: 'n-$call'));
        return true;
      };
      final r = await convert();
      expect(store.calls, 3);
      expect((r.failed, r.skipped.join(), r.changed), (0, 'img', 0));
      expect(image().ref.isEmbedded, isTrue);
    });

    test('a box that did not change is failed, tried once', () async {
      store.during = (_, _) => true;
      final r = await convert();
      expect(store.calls, 1);
      expect((r.failed, r.skipped.join(), r.changed), (1, '', 0));
      expect(image().ref.isEmbedded, isTrue);
    });
  });
}
