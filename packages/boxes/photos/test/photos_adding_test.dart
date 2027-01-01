// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';
import 'package:noted_box_photos/src/ui/photo_pictures.dart';
import 'package:noted_box_photos/src/ui/photos_adding.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'photos_test_support.dart';
import 'pictures_test_support.dart';

final class _Module extends BoxModule<PhotosData> {
  const _Module();

  @override
  PhotosCodec get codec => const PhotosCodec();

  @override
  Widget buildEditor(BuildContext context, BoxContext<PhotosData> box) => const SizedBox();

  @override
  Widget buildView(BuildContext context, BoxContext<PhotosData> box) => const SizedBox();
}

const int _mb = 1024 * 1024;

/// A page with one box, and what adds photos to it.
final class _World {
  _World([PhotosData? data]) {
    var box = createBox(codec, const Bounds(0, 0, 400, 300));
    if (data != null) box = commitBox(box, codec, data);
    id = box.id;
    canvas = CanvasController(
      NotedPage.create(PageMeta.create(id: 'p', title: '', order: 0)).insertNode(box),
      ModuleRegistry()..register(const _Module(), isDefault: true),
    );
    adding = PhotosAdding(
      canvas: canvas,
      boxId: id,
      codec: codec,
      store: () => current,
      isMounted: () => isMounted,
      notify: notices.add,
      onAdded: (ids) => added.add(ids),
    );
    addTearDown(() {
      if (!isDisposed) adding.dispose();
      canvas.dispose();
    });
  }

  late final String id;
  late final CanvasController canvas;
  late final PhotosAdding adding;
  final CheckingStore store = CheckingStore();
  late AttachmentStore? current = store;
  bool isMounted = true;
  bool isDisposed = false;
  final List<String> notices = [];
  final List<List<String>> added = [];

  BoxRecord get record => canvas.page.node(id)! as BoxRecord;
  PhotosData get data => codec.decode(record.data!.decode(), 1);
  List<String> get names => [for (final photo in data.photos) photo.file['name']! as String];

  Future<void> add(List<IncomingFile> files) => adding.add(FileBatch(files));

  void edit(PhotosOutcome Function(PhotosCommands commands) change) {
    final changed = change(PhotosCommands(data)) as PhotosChanged;
    canvas.editBox(id, changed.data, undo: changed.undo);
  }

  /// [data] comes from another device.
  void outside(PhotosData data) =>
      canvas.applyExternal(canvas.page.replaceNode(commitBox(record, codec, data, device: 'other')), save: false);
}

/// A [CheckingStore] that checks the sizes of what is picked.
final class _LimitedStore extends CheckingStore implements LimitedPickStore {
  FileBatch batch = const FileBatch([]);
  (int, int)? limits;

  @override
  Future<FileBatch> pickWithin({
    required bool imagesOnly,
    required int maxFileBytes,
    required int maxBatchBytes,
  }) async {
    expect(imagesOnly, isTrue);
    limits = (maxFileBytes, maxBatchBytes);
    return batch;
  }
}

IncomingFile _png(String name, {int shade = 0, int padding = 0, String? taken}) =>
    IncomingFile(name, pngOf(40, 30, shade: shade, padding: padding, taken: taken));

void main() {
  setUp(PhotoWork.reset);

  group('a batch', () {
    test('is one step, in order, with sizes and own dates, and says nothing', () async {
      final images = DecodedImages(), w = _World();
      await w.add([
        _png('a.png', taken: '2026:05:01 10:30:00'),
        IncomingFile('b.jpg', jpegOf([20, 60, 100, 140, 180, 220], columns: 3)),
        _png('c.png', shade: 3, taken: '0000:00:00 00:00:00'),
      ]);
      expect(w.names, ['a.png', 'b.jpg', 'c.png']);
      expect([for (final photo in w.data.photos) (photo.width, photo.height)], [(40, 30), (24, 16), (40, 30)]);
      expect([for (final photo in w.data.photos) photo.date?.json], ['2026-05-01T10:30:00', null, null]);
      expect(w.data.photos.first.isDateFromPhoto, isTrue);
      expect(w.data.folderFiles, unorderedEquals(w.store.folder.keys));
      expect(w.added, [
        [for (final photo in w.data.photos) photo.id],
      ]);
      expect([...w.notices, ...w.store.notices], isEmpty);
      expect((images.made, images.alive.length), (3, 0));
      w.canvas.undo();
      expect((w.data.photoCount, w.canvas.canUndo), (0, false));
      w.canvas.redo();
      expect(w.names, ['a.png', 'b.jpg', 'c.png']);
    });

    for (var orientation = 1; orientation <= 8; orientation++) {
      test('the size is as shown, EXIF orientation $orientation', () async {
        final w = _World();
        final bytes = jpegOf([20, 60, 100, 140, 180, 220], columns: 3, orientation: orientation);
        await w.add([IncomingFile('a.jpg', bytes)]);
        final photo = w.data.photos.single;
        expect((photo.width, photo.height), orientation >= 5 ? (16, 24) : (24, 16));
        final (:image, state: _) = await loadPhotoPicture(photo, w.store, longSide: 100);
        expect((image!.width, image.height), (photo.width, photo.height));
        image.dispose();
      });
    }

    test('each file that can\'t go in is named with why, and the others go in', () async {
      final w = _World(boxOf(photos: [pictureJson('old', pngOf(40, 30, shade: 9))]));
      w.store.onPut = (bytes) {
        if (listEquals(bytes, pngOf(40, 30, shade: 7))) throw const FileSystemException('full');
      };
      Future<String> reasonFor(IncomingFile file) async {
        w.notices.clear();
        await w.add([file]);
        return w.notices.single;
      }

      Uint8List heic(String brand) => Uint8List.fromList([0, 0, 0, 24, ...ascii.encode('ftyp$brand'), 0, 0, 0, 0]);
      const heicNotice = 'Save it as a JPEG first.';
      expect(await reasonFor(IncomingFile('a.heic', heic('heic'))), 'Not added: "a.heic". $heicNotice');
      expect(await reasonFor(IncomingFile('b.jpg', heic('mif1'))), 'Not added: "b.jpg". $heicNotice');
      expect(await reasonFor(IncomingFile('c.HEIF', Uint8List(0))), 'Not added: "c.HEIF". $heicNotice');
      expect(
        await reasonFor(IncomingFile('d.png', ascii.encode('<svg/>'))),
        'Not added: "d.png". Not a PNG, JPEG, GIF, WebP or BMP picture.',
      );
      expect(
        await reasonFor(IncomingFile('e.png', Uint8List.sublistView(pngOf(40, 30), 0, 20))),
        'Not added: "e.png". Can\'t be read.',
      );
      expect(
        await reasonFor(IncomingFile('f.png', pngOf(10001, 10000, isEmpty: true))),
        'Not added: "f.png". A photo has up to 100 megapixels.',
      );
      expect(
        await reasonFor(IncomingFile('g.png', Uint8List(50 * _mb + 1))),
        'Not added: "g.png". A photo is up to 50 MB.',
      );
      expect(w.store.puts, 0, reason: 'nothing of these is stored');
      expect(await reasonFor(_png('h.png', shade: 9)), 'Not added: "h.png". Already in this box.');
      expect(w.store.puts, 0);
      expect(await reasonFor(_png('i.png', shade: 7)), 'Not added: "i.png". Couldn\'t be saved.');
      expect(w.data.photoCount, 1);
      expect(w.canvas.canUndo, isFalse);
      expect(w.added, isEmpty);

      w.notices.clear();
      w.store.puts = 0;
      await w.add([
        _png('one.png', shade: 1),
        _png('i.png', shade: 7),
        _png('two.png', shade: 2),
        _png('1.png', shade: 1),
      ]);
      expect(w.names, ['old.png', 'one.png', 'two.png']);
      expect(w.store.puts, 3, reason: 'the second of the same isn\'t stored');
      expect(w.notices, ['Not added: "i.png". Couldn\'t be saved. Not added: "1.png". Already in this box.']);
    });

    test('a GIF, a WebP and a BMP, animated ones too', () async {
      final w = _World(), images = DecodedImages();
      await w.add([
        IncomingFile('a.gif', gifOf(300, 200, [0xFF0000])),
        IncomingFile('b.webp', webpOf(301, 200, [0xFF0000])),
        IncomingFile('c.bmp', bmpOf(302, 200, 0xFF0000)),
        IncomingFile('d.gif', gifOf(303, 200, [0xFF0000, 0x0000FF])),
        IncomingFile('e.webp', webpOf(304, 200, [0xFF0000, 0x0000FF])),
        IncomingFile('f.gif', gifOf(4001, 4000, [0xFF0000, 0x0000FF])),
        IncomingFile('g.webp', webpOf(4001, 4000, [0xFF0000, 0x0000FF])),
      ]);
      expect(
        [for (final photo in w.data.photos) (photo.width, photo.height)],
        [for (var i = 0; i < 5; i++) (300 + i, 200)],
      );
      expect(w.notices, ['Not added: "f.gif" and "g.webp". Animated and too large.']);
      expect((w.store.puts, images.alive.length), (5, 0));
      for (final photo in w.data.photos) {
        final (:image, state: _) = await loadPhotoPicture(photo, w.store, longSide: 1000);
        expect((image!.width, image.height), (photo.width, photo.height));
        image.dispose();
      }
    });

    test('what the host couldn\'t hand over is named too', () async {
      final w = _World();
      await w.adding.add(
        FileBatch(
          [_png('a.png')],
          tooLarge: const [(name: 'large.png', bytes: 60 * _mb)],
          overTotal: const [(name: 'rest.png', bytes: 40 * _mb)],
          unreadable: const ['gone.png'],
        ),
      );
      expect(w.names, ['a.png']);
      expect(w.notices, [
        'Not added: "large.png". A photo is up to 50 MB. '
            'Not added: "rest.png". That is too much at once. Add the rest in a second go. '
            'Not added: "gone.png". Can\'t be read.',
      ]);
    });

    test('a long list is cut, and a long or odd name', () async {
      final w = _World();
      await w.adding.add(
        FileBatch(
          [_png('a.png'), for (var i = 0; i < 3; i++) IncomingFile('$i.txt', Uint8List(3))],
          tooLarge: [for (var i = 0; i < 9; i++) (name: i == 0 ? '\u202e${'n' * 300}.png' : '$i.png', bytes: 1)],
          overTotal: const [(name: 'x.png', bytes: 1), (name: 'y.png', bytes: 1)],
          unreadable: const ['g', 'h'],
        ),
      );
      final notice = w.notices.single;
      expect(notice, contains('"1.png", "2.png" and 6 more. A photo is up to 50 MB.'));
      expect(notice, contains('"0.txt", "1.txt" and "2.txt". Not a PNG'));
      expect(notice, contains('"x.png" and "y.png". That is'));
      expect(notice, endsWith('Not added: 2 more.'));
      expect(notice, isNot(contains('\u202e')));
      expect(notice.length, lessThan(350));
    });

    test('a file the page has, but not on this device', () async {
      final w = _World()..store.onPut = (_) => throw StorageBusy(StorageBusyReason.dataless, const []);
      await w.add([_png('a.png')]);
      expect(w.notices, ['Not added: "a.png". This file is still downloading. Try again in a moment.']);
      w.store.onPut = (_) =>
          throw StorageBusy(StorageBusyReason.values.firstWhere((r) => r != StorageBusyReason.dataless), const []);
      await w.add([_png('a.png')]);
      expect(w.notices.last, 'Not added: "a.png". Couldn\'t be saved.');
      expect(w.data.photoCount, 0);
    });

    test('photos over the most aren\'t stored', () async {
      final w = _World(boxOf(photos: [for (var i = 0; i < 199; i++) photo('p$i')]));
      await w.add([_png('a.png'), _png('b.png', shade: 1), _png('c.png', shade: 2)]);
      expect((w.data.photoCount, w.store.puts), (200, 1));
      expect(w.notices, ['Not added: "b.png" and "c.png". A box holds 200 photos.']);
    });

    test('a widget that throws doesn\'t make the photos seem lost', () async {
      final w = _World();
      final adding = PhotosAdding(
        canvas: w.canvas,
        boxId: w.id,
        codec: codec,
        store: () => w.store,
        isMounted: () => true,
        notify: w.notices.add,
        onAdded: (_) => throw StateError('gone'),
      );
      addTearDown(adding.dispose);
      await adding.add(FileBatch([_png('a.png')]));
      expect((w.data.photoCount, w.notices.length), (1, 0));
    });

    test('the second waits for the first', () async {
      final w = _World();
      final busy = <bool>[];
      w.adding.isBusy.addListener(() => busy.add(w.adding.isBusy.value));
      w.store.putGate = Completer();
      final first = w.add([_png('a.png'), _png('b.png', shade: 1)]), second = w.add([_png('c.png', shade: 2)]);
      expect(w.adding.isBusy.value, isTrue);
      await until(() => w.store.puts == 1);
      w.store.putGate!.complete();
      await first;
      expect((w.names.length, w.adding.isBusy.value), (2, true));
      await second;
      expect(w.names, ['a.png', 'b.png', 'c.png']);
      expect(w.added.length, 2);
      expect(busy, [true, false]);
    });

    test('hashing and base64 of a large file run in an isolate', () async {
      final w = _World()..store.storage = AttachmentStorage.embedded;
      await w.add([_png('a.png', padding: 2 * _mb), _png('b.png')]);
      expect(PhotoWork.isolates, 2);
      expect([for (final photo in w.data.photos) photo.isEmbedded], [true, true]);
    });

    test('a box with a number that can\'t be saved takes none', () async {
      final w = _World();
      final bad = BoxRecord.create(
        id: w.id,
        typeId: PhotosCodec.id,
        dataVersion: 1,
        bounds: w.record.bounds,
        data: RawJson.parse('{"v":1,"unit":"cm","x":1e999}'),
        snapshotText: '',
        rev: 'r',
      );
      w.canvas.applyExternal(w.canvas.page.replaceNode(bad), save: false);
      await w.add([_png('a.png')]);
      expect(w.notices, ['This box holds a number that can\'t be saved. Remove what can\'t be saved first.']);
      expect(w.store.puts, 0);
    });
  });

  group('while a batch is added', () {
    test('a caption, a mark and a synced change stay', () async {
      final w = _World(boxOf(photos: [photo('a')]));
      w.store.putGate = Completer();
      final done = w.add([_png('new.png')]);
      await until(() => w.store.puts == 1);
      w.edit((commands) => commands.setCaption('a', 'By the door'));
      w.edit((commands) => commands.addMark('a', MarkKind.pin, [at(5, 5)]));
      final synced = jsonDecode(encoded(w.data)) as Map<String, Object?>;
      (synced['photos']! as List).add(photo('b', date: '2026-01-01'));
      w.outside(decoded(synced));
      w.store.putGate!.complete();
      await done;
      expect(w.names, ['a.jpg', 'b.jpg', 'new.png']);
      final old = w.data.photo('a')!;
      expect((old.caption, old.marks.length), ('By the door', 1));
      expect(w.notices, isEmpty);
      w.canvas.undo();
      expect(w.names, ['a.jpg', 'b.jpg'], reason: 'the batch is one step of its own');
      expect(w.data.photo('a')!.caption, 'By the door');
    });

    test('a photo that came another way is not added twice, and the most holds', () async {
      final w = _World(boxOf(photos: [for (var i = 0; i < 198; i++) photo('p$i')]));
      final json = jsonDecode(encoded(w.data)) as Map<String, Object?>;
      (json['photos']! as List).add(pictureJson('same', pngOf(40, 30)));
      w.store.onPut = (_) {
        if (w.store.puts == 2) w.outside(decoded(json));
      };
      await w.add([_png('a.png'), _png('b.png', shade: 1)]);
      expect((w.data.photoCount, w.names.last), (200, 'b.png'));
      expect(w.notices, ['Not added: "a.png". Already in this box.']);
    });

    final events = <String, void Function(_World w)>{
      'the page turns read-only': (w) => w.canvas.readOnly = true,
      'the type is disallowed': (w) => w.canvas.disallowedTypes = {PhotosCodec.id},
      'the module is switched off': (w) => w.canvas.modules.setEnabled(PhotosCodec.id, false),
      'the box is deleted': (w) => w.canvas.applyExternal(w.canvas.page.removeNode(w.id), save: false),
      'the box is sealed': (w) => w.canvas.applyExternal(
        w.canvas.page.replaceNode(w.record.withSeal(BoxSeal(rev: w.record.rev, at: 5, by: 'steward'))),
        save: false,
      ),
      'another page is shown': (w) => w.canvas.applyExternal(
        NotedPage.create(PageMeta.create(id: 'q', title: '', order: 0)).insertNode(w.record),
        save: false,
      ),
      'the page has another store': (w) => w.current = CheckingStore(),
      'the page has no store': (w) => w.current = null,
      'the widget goes': (w) => w.isMounted = false,
    };
    for (final MapEntry(key: name, value: event) in events.entries) {
      test('$name: nothing more is stored or added, and it is said once', () async {
        final w = _World(boxOf(photos: [photo('a')]));
        w.store.putGate = Completer();
        final done = w.add([_png('b.png', shade: 1), _png('c.png', shade: 2), IncomingFile('d.txt', Uint8List(3))]);
        await until(() => w.store.puts == 1);
        event(w);
        final page = w.canvas.page;
        w.store.putGate!.complete();
        await done;
        expect(w.store.puts, 1);
        expect(identical(w.canvas.page, page), isTrue);
        expect(w.added, isEmpty);
        // To the page's store when there is no widget to show it.
        expect(w.isMounted ? w.notices : w.store.notices, [photosStoppedNotice]);
        expect(w.isMounted ? w.store.notices : w.notices, isEmpty);
      });
    }

    test('disposed: nothing is added, and nothing throws', () async {
      final w = _World();
      w.store.putGate = Completer();
      final done = w.add([_png('a.png'), _png('b.png', shade: 1)]);
      await until(() => w.store.puts == 1);
      w.adding.dispose();
      w.isDisposed = true;
      w.store.putGate!.complete();
      await done;
      expect((w.store.puts, w.data.photoCount), (1, 0));
    });

    test('each wait is checked after', () async {
      // While it waits for the batch before it.
      var w = _World();
      var done = w.add([_png('a.png')]);
      w.canvas.readOnly = true;
      await done;
      expect((PhotoWork.decodes, w.store.puts, w.notices.length), (0, 0, 1));

      // While the file is hashed.
      w = _World();
      done = w.add([_png('a.png', padding: 2 * _mb)]);
      await until(() => PhotoWork.isolates == 1);
      w.canvas.readOnly = true;
      await done;
      expect((PhotoWork.decodes, w.store.puts, w.notices.length), (0, 0, 1));

      // While it is decoded.
      w = _World();
      final images = DecodedImages()..onMade = () => w.canvas.readOnly = true;
      await w.add([_png('a.png')]);
      expect((images.made, images.alive.length, w.store.puts, w.notices.length), (1, 0, 0, 1));
      images.onMade = null;

      // While the store fails.
      w = _World();
      w.store.onPut = (_) {
        w.canvas.readOnly = true;
        throw const FileSystemException('full');
      };
      await w.add([_png('a.png')]);
      expect(w.notices, [photosStoppedNotice]);

      // While it is encoded for the page.
      w = _World()..store.storage = AttachmentStorage.embedded;
      PhotoWork.reset();
      done = w.add([_png('a.png', padding: 2 * _mb), _png('b.png')]);
      await until(() => PhotoWork.isolates == 2);
      w.canvas.readOnly = true;
      await done;
      expect((w.store.puts, w.data.photoCount), (1, 0));
      expect(w.notices, [photosStoppedNotice]);

      // And nothing comes after.
      w = _World()..store.storage = AttachmentStorage.embedded;
      PhotoWork.reset();
      done = w.add([_png('a.png', padding: 2 * _mb)]);
      await until(() => PhotoWork.isolates == 2);
      w.isMounted = false;
      await done;
      expect((w.data.photoCount, w.store.notices.length), (0, 1));
    });
  });

  group('embedding', () {
    const folderNotice = 'Photos over 5 MB together are kept in the folder beside the page, not in the page file.';
    List<bool> embeddedOf(_World w) => [for (final photo in w.data.photos) photo.isEmbedded];

    test('goes on to 5 MB together, the rest go to the folder, and it is said', () async {
      final w = _World()..store.storage = AttachmentStorage.embedded;
      await w.add([
        _png('a.png', padding: 3 * _mb),
        _png('b.png', shade: 1, padding: 3 * _mb),
        _png('c.png', shade: 2, padding: _mb),
      ]);
      expect(embeddedOf(w), [true, false, true]);
      expect(w.store.puts, 3, reason: 'each is stored once');
      expect(w.store.folder.keys, [w.data.photos[1].file['file']]);
      expect(w.notices, [folderNotice]);
      expect(w.store.notices, isEmpty);
      await w.add([_png('d.png', shade: 3, padding: 2 * _mb)]);
      expect(embeddedOf(w), [true, false, true, false]);
      final (:image, state: _) = await loadPhotoPicture(w.data.photos.first, null, longSide: 100);
      expect(image, isNotNull);
      image!.dispose();
    });

    test('a file over 5 MB is said here, not by the store too', () async {
      final w = _World()..store.storage = AttachmentStorage.embedded;
      await w.add([_png('a.png', padding: 5 * _mb)]);
      expect(embeddedOf(w), [false]);
      expect([...w.notices, ...w.store.notices], [folderNotice]);
    });

    test('exactly 5 MB fits', () async {
      final room = 5 * _mb - pngOf(40, 30).length - 12;
      final w = _World()..store.storage = AttachmentStorage.embedded;
      await w.add([_png('a.png', padding: room)]);
      expect((w.data.embeddedBytes, w.notices.length), (5 * _mb, 0));
    });

    test('a photo that no longer fits is stored in the folder, then all are added', () async {
      final w = _World()..store.storage = AttachmentStorage.embedded;
      // Embedded elsewhere while b.png is stored.
      w.store.onPut = (_) {
        if (w.store.puts != 2) return;
        w.outside(boxOf(photos: [pictureJson('x', pngOf(40, 30, shade: 5, padding: 3 * _mb), embedded: true)]));
      };
      await w.add([_png('a.png'), _png('b.png', shade: 1, padding: 3 * _mb)]);
      expect(w.names, ['x.png', 'a.png', 'b.png']);
      expect(embeddedOf(w), [true, true, false]);
      expect((w.store.puts, w.store.folder.length), (3, 1));
      expect(w.notices, [folderNotice]);
    });

    test('one that can\'t be stored there is named, and one that stops then adds nothing', () async {
      Future<_World> run(void Function(_World w) onThird) async {
        final w = _World()..store.storage = AttachmentStorage.embedded;
        w.store.onPut = (_) {
          if (w.store.puts == 2) {
            w.outside(boxOf(photos: [pictureJson('x', pngOf(40, 30, shade: 5, padding: 3 * _mb), embedded: true)]));
          }
          if (w.store.puts == 3) onThird(w);
        };
        await w.add([_png('a.png'), _png('b.png', shade: 1, padding: 3 * _mb)]);
        return w;
      }

      var w = await run((_) => throw const FileSystemException('full'));
      expect(w.names, ['x.png', 'a.png']);
      expect(w.notices, ['Not added: "b.png". Couldn\'t be saved.']);
      w = await run((w) => w.canvas.readOnly = true);
      expect(w.names, ['x.png']);
      expect(w.notices, [photosStoppedNotice]);
    });
  });

  group('picking', () {
    test('adds what is picked; nothing picked says nothing', () async {
      final w = _World();
      await w.adding.pick();
      expect((w.store.picks, w.notices.length, w.adding.isBusy.value), (1, 0, false));
      w.store.toPick = [_png('a.png'), IncomingFile('b.txt', Uint8List(2))];
      await w.adding.pick();
      expect(w.names, ['a.png']);
      expect(w.notices.single, startsWith('Not added: "b.txt".'));
    });

    test('gives a store that checks sizes its limits, and names what was left out', () async {
      final store = _LimitedStore(), w = _World()..current = store;
      await w.adding.pick();
      expect((store.limits, store.picks, w.notices.length), ((50 * _mb, 500 * _mb), 0, 0));
      store.batch = FileBatch(
        [_png('a.png')],
        tooLarge: const [(name: 'big.png', bytes: 51 * _mb)],
        overTotal: const [(name: 'rest.png', bytes: 5)],
        unreadable: const ['lost.png'],
      );
      await w.adding.pick();
      expect(w.names, ['a.png']);
      for (final name in ['big', 'rest', 'lost']) {
        expect(w.notices.single, contains('"$name.png"'));
      }
      for (final (name, batch) in [
        ('big', const FileBatch([], tooLarge: [(name: 'big.png', bytes: 51 * _mb)])),
        ('rest', const FileBatch([], overTotal: [(name: 'rest.png', bytes: 5)])),
        ('lost', const FileBatch([], unreadable: ['lost.png'])),
      ]) {
        w.notices.clear();
        store.batch = batch;
        await w.adding.pick();
        expect(w.notices.single, startsWith('Not added: "$name.png".'));
      }
    });

    test('asks once at a time, and not for a box that can\'t take any', () async {
      final w = _World();
      w.store.pickGate = Completer();
      final first = w.adding.pick();
      await w.adding.pick();
      expect(w.store.picks, 1);
      w.store.pickGate!.complete();
      await first;
      w.canvas.readOnly = true;
      await w.adding.pick();
      expect(w.store.picks, 1);
      expect(w.notices, [photosStoppedNotice]);
    });

    test('a page left while it asks gets nothing', () async {
      final w = _World();
      w.store
        ..pickGate = Completer()
        ..toPick = [_png('a.png')];
      final done = w.adding.pick();
      w.current = CheckingStore();
      w.store.pickGate!.complete();
      await done;
      expect((w.store.puts, w.data.photoCount), (0, 0));
      expect(w.notices, [photosStoppedNotice]);
    });
  });

  test('the taker takes pictures by name, HEIC too, up to 50 MB', () async {
    final w = _World(), taker = w.adding.taker;
    for (final name in ['a.png', 'a.JPG', 'a.jpeg', 'a.gif', 'a.webp', 'a.bmp', 'a.heic', 'a.HEIF']) {
      expect(taker.takesFile(name), isTrue, reason: name);
    }
    for (final name in ['a.pdf', 'a.svg', 'png', 'a.png.txt', '']) {
      expect(taker.takesFile(name), isFalse, reason: name);
    }
    expect(taker.maxFileBytes, 50 * _mb);
    expect(identical(taker, w.adding.taker), isTrue);
    taker.takeFiles(FileBatch([_png('a.png')]));
    await until(() => !w.adding.isBusy.value);
    expect(w.names, ['a.png']);
  });

  group('converting', () {
    late CheckingStore store;
    late List<String> over;
    setUp(() {
      store = CheckingStore();
      over = [];
    });

    test('to the folder and back changes only where the file is', () async {
      final bytes = pngOf(40, 30), other = pngOf(40, 30, shade: 1);
      final json = pictureJson('a', bytes, embedded: true)..['caption'] = 'Door';
      (json['file']! as Map)['more'] = 7;
      store.folder[fileNameOf(other)] = other;
      final data = boxOf(photos: [json, pictureJson('b', other)], more: {'x': 1});
      final moved = (await convertPhotos(data, AttachmentStorage.folder, store, over))!;
      expect([for (final photo in moved.photos) photo.isEmbedded], [false, false]);
      expect(moved.photos.first.file, {
        'name': 'a.png',
        'size': bytes.length,
        'hash': contentHash(bytes),
        'more': 7,
        'file': fileNameOf(bytes),
      });
      expect(store.folder[fileNameOf(bytes)], bytes);
      expect(await convertPhotos(moved, AttachmentStorage.folder, store, over), isNull);

      final back = (await convertPhotos(moved, AttachmentStorage.embedded, store, over))!;
      expect([for (final photo in back.photos) photo.isEmbedded], [true, true]);
      expect(back.photo('a'), isNotNull);
      expect(jsonEncode(back.photo('a')!.json['file']), contains(base64Encode(bytes)));
      expect((back.photo('a')!.caption, back.json['x']), ('Door', 1));
      expect(await convertPhotos(back, AttachmentStorage.embedded, store, over), isNull);
      expect(over, isEmpty);
    });

    test('embedding stops at 5 MB together, and names the rest', () async {
      final files = [
        for (final (index, size) in [2, 2, 2, 1].indexed) pngOf(40, 30, shade: index, padding: size * _mb - 2000),
      ];
      for (final file in files) {
        store.folder[fileNameOf(file)] = file;
      }
      final json = [for (final (index, file) in files.indexed) pictureJson('p$index', file)];
      final next = (await convertPhotos(boxOf(photos: json), AttachmentStorage.embedded, store, over))!;
      expect([for (final photo in next.photos) photo.isEmbedded], [true, true, false, true]);
      expect((over.single, store.reads), ('p2.png', 3));

      // What says it is smaller than it is.
      over.clear();
      (json[2]['file']! as Map)['size'] = 10;
      final again = (await convertPhotos(boxOf(photos: json), AttachmentStorage.embedded, store, over))!;
      expect([for (final photo in again.photos) photo.isEmbedded], [true, true, false, true]);
      expect(over, ['p2.png']);
    });

    test('a file that isn\'t here or is damaged stays as it is', () async {
      final bytes = pngOf(40, 30);
      final data = boxOf(photos: [pictureJson('a', bytes)]);
      expect(await convertPhotos(data, AttachmentStorage.embedded, store, over), isNull);
      store.folder[fileNameOf(bytes)] = pngOf(40, 30, shade: 1);
      expect(await convertPhotos(data, AttachmentStorage.embedded, store, over), isNull);
      final damaged = pictureJson('a', bytes, embedded: true);
      (damaged['file']! as Map)['data'] = 'AAAA';
      expect(await convertPhotos(boxOf(photos: [damaged]), AttachmentStorage.folder, store, over), isNull);
      expect(over, isEmpty);
    });

    test('a store that can\'t keep a file converts none', () async {
      final data = boxOf(
        photos: [for (var i = 0; i < 2; i++) pictureJson('p$i', pngOf(40, 30, shade: i), embedded: true)],
      );
      store.onPut = (_) {
        if (store.puts == 2) throw const FileSystemException('full');
      };
      await expectLater(
        convertPhotos(data, AttachmentStorage.folder, store, over),
        throwsA(isA<FileSystemException>()),
      );
    });
  });
}
