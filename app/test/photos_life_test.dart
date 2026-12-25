// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What a Photo comparison goes through with its page: embedding, a move, a
// template, a zip, deletion, a conflict and the recovery store. The files of its
// photos and its data are compared by their bytes.

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart';
import 'package:noted/src/binder_zip/binder_open.dart';
import 'package:noted/src/binder_zip/binder_share.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_box_photos/noted_box_photos.dart';
import 'package:noted_box_photos/src/ui/photos_box_view.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'support/notebook_folder.dart';
import 'support/shell_world.dart';

const PhotosCodec _codec = PhotosCodec();

Uint8List _bytes(String name) => Uint8List.fromList(utf8.encode('the picture $name'));
String _file(Uint8List bytes) => attachmentFileName(contentHash(bytes), 'jpg');

final Uint8List _may = _bytes('of May'), _july = _bytes('of July'), _august = _bytes('of August');

/// A photo with a mark, and with keys this version doesn't know.
Map<String, Object?> _photo(String id, Uint8List bytes, String date) => {
  'later': {'k': 1},
  'id': id,
  'file': {
    'name': '$id.jpg',
    'size': bytes.length,
    'hash': contentHash(bytes),
    'file': _file(bytes),
    'origin': 'camera',
  },
  'width': 400,
  'height': 300,
  'date': date,
  'caption': 'North wall',
  'marks': [
    {
      'id': 'line-$id',
      'kind': 'line',
      'track': 't',
      'pen': 'later',
      'points': [
        [20, 280],
        [120.5, 280],
      ],
    },
  ],
};

final Map<String, Object?> _stored = {
  'later': [1, null],
  'v': 1,
  'tracks': [
    {'id': 't', 'name': 'Crack'},
  ],
  'photos': [_photo('may', _may, '2026-05-01'), _photo('july', _july, '2026-07-01')],
};

void main() {
  late Directory root, pages;
  late List<Notebook> opened;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_photos_life');
    pages = await Directory('${root.path}/pages').create();
    opened = [];
  });

  tearDown(() async {
    Notebook.forceCopyMoveForTest = false;
    for (final nb in opened) {
      await nb.flush();
      nb.dispose();
    }
    await deleteTestFolder(root);
  });

  Future<Notebook> start() async {
    final nb = Notebook(
      PageStore(pages),
      buildModules(),
      saveDelay: const Duration(hours: 1), // saves happen only through flush
      bindersFile: File('${root.path}/app/binders.json'),
      cacheDirectory: Directory('${root.path}/cache'),
      recoveryDirectory: Directory('${root.path}/rec'),
      folderCheckInterval: Duration.zero,
    );
    opened.add(nb);
    await nb.load();
    return nb;
  }

  void quit(Notebook nb) {
    nb.dispose();
    opened.remove(nb);
  }

  File asset(String folder, String page, Uint8List bytes) => File('$folder/$page.assets/${_file(bytes)}');

  /// Every photo's file is beside the page [page] in [folder], as it was added.
  void hasFiles(String folder, String page, [List<Uint8List>? photos]) {
    for (final bytes in photos ?? [_may, _july]) {
      expect(asset(folder, page, bytes).readAsBytesSync(), bytes);
    }
  }

  BoxRecord onDisk(String folder, String page, String box) =>
      readPage(File('$folder/$page.canvas').readAsStringSync()).node(box)! as BoxRecord;

  /// Puts a comparison on the page that is open, whose files were added with it.
  Future<BoxRecord> addBox(Notebook nb, String folder) async {
    for (final bytes in [_may, _july]) {
      final stored = await nb.attachments!.put(bytes, extension: 'jpg');
      expect(stored.fileName, _file(bytes));
    }
    final box = commitBox(createBox(_codec, const Bounds(40, 40, 480, 360)), _codec, _codec.decode(_stored, 1));
    nb.current!.insertBox(box);
    await nb.flush();
    expect(onDisk(folder, nb.currentId!, box.id).data!.text, jsonEncode(_stored));
    hasFiles(folder, nb.currentId!);
    return box;
  }

  /// The data that the open page has of [box].
  String now(Notebook nb, String box) => (nb.current!.page.node(box)! as BoxRecord).data!.text;

  /// [data] with another caption for the photo of July.
  PhotosData captioned(PhotosData data, String caption) =>
      (PhotosCommands(data).setCaption('july', caption) as PhotosChanged).data;

  test('embedded in the page and back in the folder, it is as it was', () async {
    final nb = await start(), page = nb.currentId!;
    final box = await addBox(nb, pages.path);
    final embedded = await nb.convertAttachments(page, AttachmentStorage.embedded);
    expect((embedded.changed, embedded.overLimit.length), (1, 0));
    await nb.flush();
    final photos = _codec.decode(onDisk(pages.path, page, box.id).data!.decode(), 1).photos;
    expect([for (final photo in photos) photo.file['file']], [null, null]);
    expect([for (final photo in photos) base64Decode(photo.file['data']! as String)], [_may, _july]);
    expect([for (final photo in photos) photo.marks.single.id], ['line-may', 'line-july']);
    // Nothing is read from the folder then.
    final assets = Directory('${pages.path}/$page.assets');
    if (assets.existsSync()) assets.deleteSync(recursive: true);
    final back = await nb.convertAttachments(page, AttachmentStorage.folder);
    expect((back.changed, back.overLimit.length), (1, 0));
    await nb.flush();
    expect(onDisk(pages.path, page, box.id).data!.decode(), _stored);
    hasFiles(pages.path, page);
  });

  for (final isCopy in [false, true]) {
    test('its page moves to another binder by ${isCopy ? 'a copy' : 'a rename'} with all of it', () async {
      final nb = await start();
      final from = await nb.createBinder(name: 'House'), to = await nb.createBinder(name: 'Garden');
      final page = await nb.createPage(binderPath: from.path);
      await nb.open(page);
      final box = await addBox(nb, from.path), text = jsonEncode(_stored);
      Notebook.forceCopyMoveForTest = isCopy;
      final move = nb.moveToLocation(page, binderPath: to.path);
      // A copy leaves the original, and says so.
      await (isCopy
          ? expectLater(
              move,
              throwsA(isA<NotebookException>().having((e) => e.message, 'message', contains('was copied'))),
            )
          : expectLater(move, completion(isTrue)));
      await nb.flush();
      expect(onDisk(to.path, page, box.id).data!.text, text);
      hasFiles(to.path, page);
      expect(File('${from.path}/$page.canvas').existsSync(), isCopy);
      // And the next save, of the page as it was opened there.
      await nb.rename(page, 'Moved');
      await nb.flush();
      expect((now(nb, box.id), onDisk(to.path, page, box.id).data!.text), (text, text));
      hasFiles(to.path, page);
    });
  }

  test('a page made from a template of its page has its own files', () async {
    final nb = await start(), page = nb.currentId!;
    await addBox(nb, pages.path);
    final template = await nb.savePageAsTemplate(page, name: 'Wall');
    final made = await nb.createPageFromTemplate(template);
    await nb.open(made);
    await nb.flush();
    expect(made, isNot(page));
    final box = nb.current!.page.nodes.whereType<BoxRecord>().single;
    expect(onDisk(pages.path, made, box.id).data!.text, jsonEncode(_stored));
    // Without the page the template was made of.
    Directory('${pages.path}/$page.assets').deleteSync(recursive: true);
    hasFiles(pages.path, made);
  });

  test('a binder shared as a .zip and opened again has it', () async {
    final nb = await start();
    final binder = await nb.createBinder(name: 'House'), page = await nb.createPage(binderPath: binder.path);
    await nb.open(page);
    final box = await addBox(nb, binder.path);
    final work = Directory('${root.path}/work')..createSync(), into = Directory('${root.path}/into')..createSync();
    final made = await BinderZipShare(nb, binder.path, topName: 'House', workDir: work).run();
    final zip = File(made.path).copySync('${root.path}/House.zip');
    await made.remove();
    // On another device: the binder and its files aren't there.
    quit(nb);
    Directory(binder.path).deleteSync(recursive: true);
    final other = Notebook(
      PageStore(Directory('${root.path}/other/pages')..createSync(recursive: true)),
      buildModules(),
      saveDelay: Duration.zero,
      bindersFile: File('${root.path}/other/binders.json'),
      cacheDirectory: Directory('${root.path}/other/cache'),
      recoveryDirectory: Directory('${root.path}/other/rec'),
      folderCheckInterval: Duration.zero,
    );
    opened.add(other);
    await other.load();
    final result = await BinderZipOpen(
      other,
      zipPath: zip.path,
      parent: into.path,
      roots: () => other.exportRefusedFolders,
    ).run();
    expect(result.path, isNotNull, reason: result.message);
    expect(onDisk(result.path!, page, box.id).data!.text, jsonEncode(_stored));
    hasFiles(result.path!, page);
    await other.open(page);
    expect(now(other, box.id), jsonEncode(_stored));
    expect(await other.attachments!.read(_file(_july)), _july);
  });

  test('it is deleted, saved without, and brought back with its files', () async {
    final nb = await start(), page = nb.currentId!;
    final box = await addBox(nb, pages.path);
    nb.current!.delete(box.id);
    await nb.flush();
    bool isSaved() => readPage(File('${pages.path}/$page.canvas').readAsStringSync()).node(box.id) != null;
    expect(isSaved(), isFalse);
    nb.current!.undo();
    await nb.flush();
    expect(isSaved(), isTrue, reason: 'Undo brings the box back');
    expect(onDisk(pages.path, page, box.id).data!.text, jsonEncode(_stored));
    hasFiles(pages.path, page);
  });

  test('changed here and elsewhere, both are kept, each with its files', () async {
    final nb = await start(), page = nb.currentId!;
    final box = await addBox(nb, pages.path), path = '${pages.path}/$page.canvas';
    // Elsewhere a photo is added; here the first is deleted.
    final other = PageStore(pages);
    await other.scan();
    final theirPage = await other.load(page), before = theirPage.node(box.id)! as BoxRecord;
    final theirData = {
      ..._stored,
      'photos': [..._stored['photos']! as List, _photo('august', _august, '2026-08-01')],
    };
    final theirs = commitBox(before, _codec, _codec.decode(theirData, 1));
    asset(pages.path, page, _august).writeAsBytesSync(_august);
    File(path).writeAsStringSync(writePage(theirPage.replaceNode(theirs)));
    final mine = (PhotosCommands(_codec.decode(_stored, 1)).deletePhoto('may') as PhotosChanged).data;
    nb.current!.commit(box.id, mine);
    await nb.checkFile(path);
    final conflicted = nb.current!.page.node(box.id)! as BoxRecord;
    expect(conflicted.data!.text, jsonEncode(mine.json));
    expect(conflicted.conflicts.single.node, theirs.toRaw());

    nb.current!.resolveKeepBoth(box.id);
    await nb.flush();
    expect(nb.hasConflict(page), isFalse);
    final boxes = readPage(File(path).readAsStringSync()).nodes.whereType<BoxRecord>().toList();
    expect({for (final kept in boxes) kept.data!.text}, {jsonEncode(mine.json), jsonEncode(theirData)});
    // Both open with what they show.
    quit(nb);
    final again = await start();
    await again.open(page);
    for (final bytes in [_may, _july, _august]) {
      expect(await again.attachments!.read(_file(bytes)), bytes);
    }
    hasFiles(pages.path, page, [_may, _july, _august]);
  });

  test('an edit that wasn\'t saved when its folder went away lands after a restart', () async {
    final nb = await start();
    final folder = await Directory('${root.path}/Drive').create();
    final page = await nb.createPage(folderPath: folder.path);
    await nb.open(page);
    final box = await addBox(nb, folder.path);
    final data = captioned(_codec.decode(_stored, 1), 'After the rain');
    nb.current!.commit(box.id, data);
    await folder.rename('${root.path}/away');
    await nb.checkFolders();
    expect((await nb.pendingRecovery()).entries.single.pageId, page);
    expect(onDisk('${root.path}/away', page, box.id).data!.text, jsonEncode(_stored));
    quit(nb);
    await Directory('${root.path}/away').rename(folder.path);
    final again = await start();
    final landed = onDisk(folder.path, page, box.id);
    expect(landed.data!.text, jsonEncode(data.json));
    expect((landed.isConflicted, (await again.pendingRecovery()).entries.length), (false, 0));
    // The one caption, and nothing else.
    expect(
      landed.data!.text,
      jsonEncode(_stored).replaceFirst('North wall', 'After the rain', jsonEncode(_stored).lastIndexOf('North wall')),
    );
    hasFiles(folder.path, page);
  });

  testWidgets('Ctrl+V in the caption of a photo pastes text, and adds no photo', (t) async {
    final picture = (await t.runAsync(() async {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder).drawColor(const Color(0xFFB0A890), BlendMode.src);
      final image = await recorder.endRecording().toImage(40, 30);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return bytes!.buffer.asUint8List();
    }))!;
    // Text and a picture, as a browser puts them there.
    final read = FileClipboard.read;
    var reads = 0;
    FileClipboard.read = () async {
      reads++;
      return [IncomingFile('Pasted image.png', picture)];
    };
    final messenger = t.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async => switch (call.method) {
        'Clipboard.getData' => {'text': 'by the door'},
        'Clipboard.hasStrings' => {'value': true},
        _ => null,
      },
    );
    addTearDown(() {
      FileClipboard.read = read;
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    final w = await ShellWorld.open(t, size: const Size(1500, 1000));
    final box = commitBox(createBox(_codec, const Bounds(40, 40, 480, 360)), _codec, _codec.decode(_stored, 1));
    w.nb.current!.insertBox(box);
    await w.settle(t);
    expect(w.nb.current!.enterFocusView(box.id), isTrue);
    await w.settle(t);
    final PhotosBoxViewState view = t.state(find.byType(PhotosBoxView));
    view.active!.showDetailsTab(PhotosDetailsTab.photo);
    await w.settle(t);
    Future<void> paste() async {
      await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await t.sendKeyEvent(LogicalKeyboardKey.keyV);
      await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await w.settle(t);
    }

    final caption = find.widgetWithText(TextField, 'North wall');
    await t.tap(caption);
    await t.pump();
    final field = t.widget<TextField>(caption).controller!;
    field.selection = const TextSelection.collapsed(offset: 5);
    await paste();
    expect((field.text, reads), ('Northby the door wall', 0));
    FocusManager.instance.primaryFocus!.unfocus();
    await w.settle(t);
    PhotosData data() => _codec.decode((w.nb.current!.page.node(box.id)! as BoxRecord).data!.decode(), 1);
    expect([for (final photo in data().photos) photo.caption], ['North wall', 'Northby the door wall']);
    // The same clipboard has a photo for the Paste command.
    w.canvas(t).commands[CanvasCommands.paste]!.run();
    for (var i = 0; i < 50 && data().photos.length < 3; i++) {
      await w.settle(t);
    }
    expect((reads, data().photos.length), (1, 3));
    expect(w.nb.current!.page.nodes, hasLength(1));
    await w.close(t);
  });
}
