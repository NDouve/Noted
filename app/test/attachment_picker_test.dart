// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';
import 'dart:typed_data';

// ignore: depend_on_referenced_packages
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/attachment_platform.dart';
import 'package:noted/src/page_attachments.dart';
import 'package:noted_box_photos/noted_box_photos.dart';
import 'package:noted_core/noted_core.dart';

import 'support/shell_world.dart';

/// Refuses what the iOS plugin refuses: a group that filters without
/// identifiers.
final class _IosPicker extends FileSelectorPlatform {
  _IosPicker(this.files);

  List<XFile> files;
  List<XTypeGroup> asked = const [];

  @override
  Future<List<XFile>> openFiles({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async {
    asked = acceptedTypeGroups ?? const [];
    for (final group in asked) {
      if (!group.allowsAny && (group.uniformTypeIdentifiers?.isEmpty ?? true)) {
        throw ArgumentError('uniformTypeIdentifiers is needed on iOS');
      }
    }
    return files;
  }
}

/// A chosen file that says it has [size] bytes, and counts its reads.
final class _Chosen extends XFile {
  _Chosen(super.path, this.size, {this.fails = false});

  final int size;
  final bool fails;
  int reads = 0;

  @override
  Future<int> length() async => size;

  @override
  Future<Uint8List> readAsBytes() async {
    reads++;
    if (fails) throw const FileSystemException('gone');
    return Uint8List(size < 100 ? size : 100);
  }
}

void main() {
  _IosPicker picker() {
    final before = FileSelectorPlatform.instance;
    addTearDown(() => FileSelectorPlatform.instance = before);
    final picker = _IosPicker([
      XFile.fromData(Uint8List.fromList([1, 2]), name: 'a.png', path: 'a.png'),
    ]);
    FileSelectorPlatform.instance = picker;
    return picker;
  }

  test('on iOS, images can be picked: every kind has its identifier', () async {
    final ios = picker();
    expect(await pickAttachments(imagesOnly: true), hasLength(1));
    expect(ios.asked.single.extensions, pickableImageExtensions);
    expect(ios.asked.single.uniformTypeIdentifiers, [
      'public.png',
      'public.jpeg',
      'com.compuserve.gif',
      'org.webmproject.webp',
      'com.microsoft.bmp',
    ]);
  });

  test('on iOS, any file can be picked', () async {
    picker();
    expect(await pickAttachments(imagesOnly: false), hasLength(1));
  });

  group('a page\'s files', () {
    late Directory dir;
    late PageAttachments page;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('noted_picker');
      page = PageAttachments(
        pageFolder: Directory('${dir.path}/pages'),
        pageId: 'p',
        storage: () => AttachmentStorage.folder,
        cacheDirectory: Directory('${dir.path}/cache'),
        picker: pickAttachments,
        watch: false,
      );
      addTearDown(() async {
        page.dispose();
        await dir.delete(recursive: true);
      });
    });

    test('picked within limits: what is left out is named, and only what may fit is read', () async {
      final big = _Chosen('big.png', 11), lost = _Chosen('lost.png', 1, fails: true);
      final a = _Chosen('a.png', 10),
          b = _Chosen('b.png', 9),
          full = _Chosen('full.png', 2),
          after = _Chosen('c.png', 1);
      picker().files = [big, a, lost, b, full, after];
      final batch = await page.pickWithin(imagesOnly: true, maxFileBytes: 10, maxBatchBytes: 20);
      expect([for (final f in batch.files) (f.name, f.bytes.length)], [('a.png', 10), ('b.png', 9)]);
      expect(batch.tooLarge, [(name: 'big.png', bytes: 11)]);
      expect(batch.overTotal, [(name: 'full.png', bytes: 2), (name: 'c.png', bytes: 1)]);
      expect(batch.unreadable, ['lost.png']);
      expect(
        [
          for (final f in [big, a, lost, b, full, after]) f.reads,
        ],
        [0, 1, 1, 1, 0, 0],
      );
    });

    test('picked without limits: all are read, and one that can\'t be read throws', () async {
      final ios = picker()..files = [_Chosen('a.png', 10), _Chosen('b.png', 90)];
      expect([for (final f in await page.pick(imagesOnly: false)) f.bytes.length], [10, 90]);
      ios.files = [_Chosen('a.png', 10, fails: true)];
      await expectLater(page.pick(imagesOnly: false), throwsA(isA<FileSystemException>()));
    });
  });

  // Windows allows no `\` in a name.
  test('a picked file keeps its whole name', skip: Platform.isWindows, () async {
    picker().files = [XFile.fromData(Uint8List.fromList([1]), name: r'a\b.png', path: r'a\b.png')];
    expect((await pickAttachments(imagesOnly: true)).single.name, r'a\b.png');
  });

  testWidgets('Add photos leaves a photo over its limit unread, and names it', (t) async {
    final big = _Chosen('big.png', PhotosLimits.fileBytes + 1), lost = _Chosen('lost.png', 5, fails: true);
    picker().files = [big, lost];
    final w = await ShellWorld.open(t, picker: pickAttachments);
    final notices = <String>[];
    w.nb.attachmentNotices.listen(notices.add);
    w.canvas(t).commands[PhotosCommandIds.insert]!.run();
    await w.settle(t);
    final box = w.nb.current!.page.nodes.whereType<BoxRecord>().single;
    expect(w.nb.current!.enterFocusView(box.id), isTrue);
    await w.settle(t);
    w.canvas(t).commands[PhotosCommandIds.addPhotos]!.run();
    for (var i = 0; i < 50 && notices.isEmpty; i++) {
      await w.settle(t);
    }
    expect((big.reads, lost.reads), (0, 1));
    expect(notices.single, allOf(contains('"big.png"'), contains('"lost.png"')));
    await w.close(t);
  });
}
