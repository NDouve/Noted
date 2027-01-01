// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/photos_model.dart';
import 'package:noted_box_photos/src/ui/photo_pictures.dart';
import 'package:noted_canvas/noted_canvas.dart';

import 'photos_test_support.dart';
import 'pictures_test_support.dart';

const _shown = PhotoPictureState.shown;
const _loading = PhotoPictureState.loading;
const _missing = PhotoPictureState.missing;
const _damagedState = PhotoPictureState.damaged;
const _broken = PhotoPictureState.broken;

void main() {
  late MemoryStore store;
  late DecodedImages images;
  late PhotoPictures pictures;
  var told = 0;

  setUp(() {
    store = MemoryStore();
    images = DecodedImages();
    PhotoWork.reset();
    told = 0;
    pictures = PhotoPictures()..addListener(() => told++);
    addTearDown(() async {
      pictures.dispose();
      await pictures.settled();
      expect(images.alive, isEmpty, reason: 'every picture is freed');
    });
  });

  Photo inFolder(String id, Uint8List bytes) {
    store.folder[fileNameOf(bytes)] = bytes;
    return pictureOf(id, bytes);
  }

  List<Photo> photos(int count, {int width = 300}) => [
    for (var i = 0; i < count; i++) inFolder('p$i', pngOf(width, 200, shade: i)),
  ];

  void show(Iterable<Photo> photos, [int longSide = 100]) =>
      pictures.show([for (final photo in photos) (photo: photo, longSide: longSide)], store);

  Future<void> load(Iterable<Photo> photos, [int longSide = 100]) async {
    show(photos, longSide);
    await pictures.settled();
  }

  PhotoPictureState stateOf(Photo photo) => pictures.of(photo.id).state;
  (int, int)? sizeOf(Photo photo) => switch (pictures.of(photo.id).image) {
    final image? => (image.width, image.height),
    null => null,
  };

  group('sizes', () {
    test('a step is the first that has the size on the screen', () {
      expect([1, 256, 257, 1600, 1601, 9000].map(photoPictureStep), [256, 256, 1600, 1600, 4096, 4096]);
    });

    for (final (width, height, step, expected) in [
      (4032, 3024, 256, (256, 192)),
      (3024, 4032, 1600, (1200, 1600)),
      (4032, 3024, 4096, (4032, 3024)),
      (200, 100, 256, (200, 100)),
      (8000, 2000, 4096, (4096, 1024)),
      (10000, 10000, 4096, (4000, 4000)),
      (50000, 10, 256, (256, 1)),
    ]) {
      test('$width by $height for $step is $expected', () {
        final size = photoPictureSize(width, height, step);
        expect((size.width, size.height), expected);
      });
    }

    test('no size is over 16 megapixels or its step', () {
      for (var height = 900; height < 10000; height += 7) {
        final size = photoPictureSize(9973, height, 4096);
        expect(size.width * size.height, lessThanOrEqualTo(16000000));
        expect(size.width, lessThanOrEqualTo(4096));
      }
    });

    test('a photo is decoded at the step, not at its size', () async {
      final photo = inFolder('a', pngOf(5000, 2000));
      for (final (longSide, size) in [(200, (256, 102)), (257, (1600, 640)), (1601, (4096, 1638))]) {
        await load([photo], longSide);
        expect(sizeOf(photo), size);
      }
      expect(PhotoWork.decodes, 3);
    });

    // What is in each of 3 by 2 (2 by 3 when it is turned on its side) cells.
    const turned = <int, List<int>>{
      1: [20, 60, 100, 140, 180, 220],
      2: [100, 60, 20, 220, 180, 140],
      3: [220, 180, 140, 100, 60, 20],
      4: [140, 180, 220, 20, 60, 100],
      5: [20, 140, 60, 180, 100, 220],
      6: [140, 20, 180, 60, 220, 100],
      7: [220, 100, 180, 60, 140, 20],
      8: [100, 220, 60, 180, 20, 140],
    };
    for (final MapEntry(key: orientation, value: grays) in turned.entries) {
      test('EXIF orientation $orientation: shown turned, not squashed', () async {
        // 960 by 640 as it is stored.
        final bytes = jpegOf(turned[1]!, columns: 3, block: 40, orientation: orientation);
        final isOnSide = orientation >= 5;
        final decoded = (await decodePhoto(bytes, step: 256))!;
        addTearDown(decoded.image.dispose);
        // The size a photo is added with.
        expect((decoded.width, decoded.height), isOnSide ? (640, 960) : (960, 640));
        expect((decoded.image.width, decoded.image.height), isOnSide ? (170, 256) : (256, 170));
        final found = await graysOf(decoded.image, columns: isOnSide ? 2 : 3, rows: isOnSide ? 3 : 2);
        for (final (index, gray) in found.indexed) {
          expect(gray, closeTo(grays[index], 4), reason: '$found');
        }
      });
    }
  });

  group('kinds', () {
    for (final (name, bytes) in [
      ('GIF', gifOf(3000, 2000, [0xFF0000])),
      ('WebP', webpOf(3000, 2000, [0xFF0000])),
      ('BMP', bmpOf(300, 200, 0xFF0000)),
      ('animated GIF', gifOf(3000, 2000, [0xFF0000, 0x0000FF])),
      ('animated WebP', webpOf(3000, 2000, [0xFF0000, 0x0000FF])),
    ]) {
      test('$name: its first frame, at the step', () async {
        final photo = inFolder('a', bytes);
        await load([photo]);
        expect((stateOf(photo), sizeOf(photo)), (_shown, (256, 170)));
        expect(await middleOf(pictures.of('a').image!), 0xFF0000);
        expect(images.alive.length, 1, reason: 'no larger frame is kept');
      });
    }

    for (final frames in [
      [0xFF0000],
      [0xFF0000, 0x0000FF],
    ]) {
      test('WebP of ${frames.length} on its side: shown turned, not squashed', () async {
        final decoded = (await decodePhoto(webpOf(3000, 2000, frames, orientation: 6), step: 256))!;
        addTearDown(decoded.image.dispose);
        expect((decoded.width, decoded.height), (2000, 3000));
        expect((decoded.image.width, decoded.image.height), (170, 256));
        expect(await middleOf(decoded.image), 0xFF0000);
        // Smaller than the step it is the engine's own frame, which must be turned.
        final small = (await decodePhoto(webpOf(200, 100, frames, orientation: 6), step: 256))!;
        addTearDown(small.image.dispose);
        expect((small.width, small.height, small.image.width, small.image.height), (100, 200, 100, 200));
      });
    }

    for (final (name, make) in [('GIF', gifOf), ('WebP', webpOf)]) {
      test('animated $name over 16 megapixels: no frame is decoded', () async {
        final over = inFolder('a', make(4001, 4000, [0xFF0000, 0x0000FF]));
        await load([over]);
        expect((stateOf(over), images.made), (_broken, 0));
        final still = inFolder('b', make(4001, 4000, [0xFF0000]));
        final most = inFolder('c', make(4000, 4000, [0xFF0000, 0x0000FF]));
        await load([still, most]);
        expect((sizeOf(still), sizeOf(most)), ((256, 255), (256, 256)));
        expect(images.alive.length, 2);
      });
    }

    test('a large frame is freed when redrawing it fails', () async {
      PhotoWork.onRedraw = () => throw StateError('no room');
      final photo = inFolder('a', gifOf(300, 200, [1, 2]));
      await load([photo]);
      expect((stateOf(photo), images.made, images.alive.length), (_broken, 1, 0));
      PhotoWork.onRedraw = null;
      await load([
        inFolder('b', gifOf(300, 200, [3, 4])),
      ]);
      expect(images.alive.length, 1, reason: 'its turn was given on');
    });
  });

  group('kept and freed', () {
    test('a photo smaller than its step is decoded once', () async {
      final photo = photos(1, width: 250).single;
      await load([photo], 100);
      await load([photo], 1000);
      await load([photo], 4000);
      expect((PhotoWork.decodes, sizeOf(photo)), (1, (250, 200)));
      final large = inFolder('b', pngOf(1000, 500));
      await load([large], 1000);
      await load([large], 4000);
      expect((PhotoWork.decodes, sizeOf(large)), (2, (1000, 500)));
    });

    test('a larger step replaces the one before, which shows until then', () async {
      final photo = inFolder('a', pngOf(3000, 100));
      await load([photo], 100);
      show([photo], 1000);
      expect((stateOf(photo), sizeOf(photo)?.$1), (_shown, 256));
      await pictures.settled();
      show([photo], 3000);
      expect(sizeOf(photo)?.$1, 1600);
      await pictures.settled();
      expect(sizeOf(photo)?.$1, 3000);
      // The thumbnail and the large one.
      expect((images.alive.length, pictures.liveCount), (2, 2));
      await load([photo], 1000);
      expect((PhotoWork.decodes, sizeOf(photo)?.$1), (3, 3000), reason: 'a smaller size needs no other');
    });

    test('a large picture is freed when its photo goes, and its thumbnail stays', () async {
      final photo = inFolder('a', pngOf(3000, 100));
      await load([photo], 100);
      await load([photo], 1000);
      show([]);
      expect((sizeOf(photo)?.$1, images.alive.length), (256, 1));
      final other = inFolder('b', pngOf(3000, 100, shade: 9));
      await load([other], 1000);
      show([]);
      expect((sizeOf(other), stateOf(other), images.alive.length), (null, _loading, 1));
    });

    test('a large picture shows until there is a thumbnail in its place', () async {
      final photo = inFolder('a', pngOf(3000, 100));
      await load([photo], 1000);
      show([photo], 100);
      expect(sizeOf(photo)?.$1, 1600);
      await pictures.settled();
      expect((sizeOf(photo)?.$1, images.alive.length), (256, 1));
    });

    test('24 thumbnails are kept beside those on the screen, the last shown ones', () async {
      final all = photos(40);
      await load(all.take(30));
      expect(images.alive.length, 30, reason: 'on the screen there may be more');
      await load(all.skip(30));
      expect((images.alive.length, pictures.liveCount), (34, 34));
      expect([for (final photo in all) sizeOf(photo) != null], [for (var i = 0; i < 40; i++) i >= 6]);
      await load(all.skip(6));
      expect(PhotoWork.decodes, 40, reason: 'kept ones are not decoded again');
    });

    test('a photo shown again counts as shown last', () async {
      final all = photos(25);
      await load(all.take(24));
      await load(all.take(1));
      await load(all.skip(24));
      show([]);
      expect([for (final photo in all.take(3)) sizeOf(photo) != null], [true, false, true]);
    });

    test('a thumbnail under a large picture counts as one that is kept', () async {
      final all = photos(30, width: 300);
      await load(all, 100);
      await load(all, 1000);
      expect(images.alive.length, 30 + spareThumbnails);
    });

    test('a photo with another file is loaded again, the same content is not', () async {
      final bytes = pngOf(300, 200), other = pngOf(200, 300);
      final photo = inFolder('a', bytes);
      await load([photo]);
      show([pictureOf('a', bytes, embedded: true)]);
      expect(sizeOf(photo), (256, 170));
      await pictures.settled();
      expect(PhotoWork.reads, 1);
      show([inFolder('a', other)]);
      expect((sizeOf(photo), stateOf(photo), images.alive.length), (null, _loading, 0));
      await pictures.settled();
      expect((sizeOf(photo), PhotoWork.reads), ((170, 256), 2));
    });

    test('dispose frees what is there and what comes after', () async {
      final all = photos(3);
      await load(all.take(1));
      show(all);
      pictures.dispose();
      await pictures.settled();
      expect(images.alive, isEmpty);
      expect(pictures.of('p0'), (image: null, state: _loading));
      // For the end of the test.
      pictures = PhotoPictures();
    });
  });

  group('loading', () {
    test('two decodes at a time, of all boxes together', () async {
      final others = [PhotoPictures(), PhotoPictures()];
      final all = photos(9);
      show(all);
      for (final other in others) {
        addTearDown(other.dispose);
        other.show([for (final photo in all) (photo: photo, longSide: 100)], store);
      }
      final alone = await loadPhotoPicture(all.first, store, longSide: 100);
      alone.image!.dispose();
      await Future.wait([pictures, ...others].map((some) => some.settled()));
      expect((PhotoWork.decodes, PhotoWork.mostDecoding), (28, 2));
    });

    test('two files at a time are read, the first ones first', () async {
      store.readGate = Completer();
      final all = photos(6);
      show(all);
      await until(() => store.reads == 2);
      // The others don't show what they are waiting for.
      expect(PhotoWork.reads, 2);
      store.readGate!.complete();
      await pictures.settled();
      expect((PhotoWork.reads, told), (6, 6));
    });

    test('what is no longer wanted is not read, and not decoded', () async {
      store.readGate = Completer();
      final all = photos(6);
      show(all);
      await until(() => store.reads == 2);
      show([all.last]);
      store.readGate!.complete();
      await pictures.settled();
      expect((PhotoWork.reads, PhotoWork.decodes), (3, 1));
      expect([for (final photo in all) sizeOf(photo) != null], [false, false, false, false, false, true]);
      expect(told, 1);
    });

    test('what goes while it is decoded is freed', () async {
      images.onMade = () => show([]);
      await load(photos(1));
      expect((images.made, images.alive.length, told), (1, 0, 0));
    });

    test('what goes at once is never read', () async {
      show(photos(2));
      show([]);
      await pictures.settled();
      expect((PhotoWork.reads, told), (0, 0));
    });

    test('a large picture that is no longer wanted is not decoded', () async {
      store.readGate = Completer();
      final photo = photos(1).single;
      show([photo], 1000);
      await until(() => store.reads == 1);
      show([photo], 100);
      store.readGate!.complete();
      await pictures.settled();
      expect((PhotoWork.decodes, sizeOf(photo)), (1, (256, 170)));
    });

    test('nothing is told inside show', () async {
      final photo = photos(1).single;
      show([photo]);
      show([photo], 1000);
      show([]);
      show([photo]);
      expect((told, stateOf(photo)), (0, _loading));
      await pictures.settled();
      expect((told, stateOf(photo)), (1, _shown));
      show([photo]);
      await pictures.settled();
      expect((told, PhotoWork.reads), (1, PhotoWork.reads));
    });

    test('a photo that is there twice gets the larger size', () async {
      final photo = inFolder('a', pngOf(3000, 100));
      pictures.show([(photo: photo, longSide: 1000), (photo: photo, longSide: 100)], store);
      await pictures.settled();
      expect((sizeOf(photo)?.$1, PhotoWork.decodes), (1600, 1));
    });

    test('base64 and hashing over 1 MB run in an isolate', () async {
      final small = pngOf(300, 200), large = pngOf(300, 200, padding: 1100000);
      await load([pictureOf('a', small, embedded: true), inFolder('b', pngOf(300, 200, shade: 1))]);
      expect((PhotoWork.isolates, images.alive.length), (0, 2));
      await load([pictureOf('c', large, embedded: true)]);
      expect((PhotoWork.isolates, images.alive.length), (1, 3));
      await load([inFolder('d', pngOf(300, 200, shade: 2, padding: 1100000))]);
      expect((PhotoWork.isolates, images.alive.length), (2, 4));
    });

    test('what a finished test left does not hold up the next', () async {
      final photo = photos(1).single;
      // As the fake clock of a widget test, once the test is over.
      final dead = ZoneSpecification(scheduleMicrotask: (_, _, _, _) {});
      final lost = [PhotoPictures(), PhotoPictures()];
      runZoned(() {
        for (final some in lost) {
          some.show([(photo: photo, longSide: 100)], store);
        }
      }, zoneSpecification: dead);
      await load([photo]);
      expect(stateOf(photo), _shown);
      for (final some in lost) {
        await some.settled();
        some.dispose();
      }
    });
  });

  group('states', () {
    test('each has its text', () {
      expect(
        [for (final state in PhotoPictureState.values) state.text],
        ['Loading', '', 'Still syncing', 'This photo is damaged', 'This photo can\'t be shown'],
      );
    });

    test('a file that isn\'t there is shown when it comes', () async {
      final bytes = pngOf(300, 200), photo = pictureOf('a', bytes);
      await load([photo]);
      expect(stateOf(photo), _missing);
      show([photo]);
      await pictures.settled();
      expect(PhotoWork.reads, 1, reason: 'nothing changed');
      store.arrive(Uint8List.sublistView(bytes, 0, 40), as: bytes);
      expect(stateOf(photo), _missing);
      await pictures.settled();
      expect((stateOf(photo), PhotoWork.reads), (_missing, 2), reason: 'not all of it');
      store.arrive(bytes);
      await pictures.settled();
      expect((stateOf(photo), PhotoWork.reads), (_shown, 3));
      store.tell();
      await pictures.settled();
      expect(PhotoWork.reads, 3);
    });

    test('a file that comes while it is looked for is shown', () async {
      final bytes = pngOf(300, 200), photo = pictureOf('a', bytes);
      store.readGate = Completer();
      show([photo]);
      await until(() => store.reads == 1);
      store.arrive(bytes);
      store.readGate!.complete();
      await pictures.settled();
      expect(stateOf(photo), _shown);
    });

    test('a file with other bytes is damaged, and never decoded', () async {
      final bytes = pngOf(300, 200), other = pngOf(300, 200, shade: 5);
      final photo = pictureOf('a', bytes);
      store.folder[fileNameOf(bytes)] = other;
      await load([photo]);
      expect((stateOf(photo), PhotoWork.decodes, store.notices.length), (_damagedState, 0, 1));
      store.arrive(bytes);
      await pictures.settled();
      expect(stateOf(photo), _shown);
    });

    test('a damaged file that was set aside stays damaged, and is looked for once', () async {
      final bytes = pngOf(300, 200), other = pngOf(300, 200, shade: 5);
      final checking = store = CheckingStore(), photo = pictureOf('a', bytes);
      checking.folder[fileNameOf(bytes)] = other;
      await load([photo]);
      expect((stateOf(photo), PhotoWork.reads), (_damagedState, 1));
      checking.tell();
      await pictures.settled();
      expect((stateOf(photo), PhotoWork.reads), (_damagedState, 2));
      show([]);
      await load([photo]);
      expect(stateOf(photo), _damagedState);
      checking.arrive(bytes);
      await pictures.settled();
      expect((stateOf(photo), PhotoWork.decodes), (_shown, 1));
    });

    group('with a thumbnail from before', () {
      late Uint8List bytes, other;
      late Photo photo;

      // The file is lost, or is another one, before a larger picture is asked for.
      Future<void> enlarge({required bool isLost}) async {
        bytes = pngOf(3000, 100);
        other = pngOf(3000, 100, shade: 5);
        photo = inFolder('a', bytes);
        await load([photo]);
        expect((stateOf(photo), sizeOf(photo)?.$1), (_shown, 256));
        isLost ? store.folder.clear() : store.folder[fileNameOf(bytes)] = other;
        await load([photo], 1000);
      }

      for (final (name, isLost, state) in [('damaged', false, _damagedState), ('missing', true, _missing)]) {
        test('a $name file is said, as on a first load, and shows when it is back', () async {
          await enlarge(isLost: isLost);
          expect((stateOf(photo), sizeOf(photo), images.alive.length), (state, null, 0));
          store.arrive(bytes);
          await pictures.settled();
          expect((stateOf(photo), sizeOf(photo)?.$1), (_shown, 1600));
        });

        test('a $name file is said at the small size too, and shows when it is back', () async {
          await enlarge(isLost: isLost);
          await load([photo]);
          expect((stateOf(photo), sizeOf(photo)), (state, null));
          store.arrive(bytes);
          await pictures.settled();
          expect((stateOf(photo), sizeOf(photo)?.$1), (_shown, 256));
        });
      }

      test('a damaged file set aside stays damaged', () async {
        store = CheckingStore();
        await enlarge(isLost: false);
        expect((stateOf(photo), sizeOf(photo)), (_damagedState, null));
        store.tell();
        await pictures.settled();
        expect((stateOf(photo), sizeOf(photo)), (_damagedState, null));
      });

      test('a file that is there and can\'t be read now hides no picture, and is looked at again', () async {
        final bytes = pngOf(3000, 100);
        final photo = inFolder('a', bytes);
        await load([photo]);
        store.fails = true;
        await load([photo], 1000);
        expect((stateOf(photo), sizeOf(photo)?.$1), (_shown, 256));
        store
          ..fails = false
          ..tell();
        await pictures.settled();
        expect((stateOf(photo), sizeOf(photo)?.$1), (_shown, 1600));
      });

      for (final (name, size) in [('smaller', 100), ('gone from the screen', 0)]) {
        test('damage found for a picture that is $name by then is said too', () async {
          store = CheckingStore();
          final bytes = pngOf(3000, 100);
          final photo = inFolder('a', bytes);
          await load([photo]);
          store.folder[fileNameOf(bytes)] = pngOf(3000, 100, shade: 5);
          store.readGate = Completer();
          final reads = store.reads;
          show([photo], 1000);
          await until(() => store.reads > reads);
          size == 0 ? show([]) : show([photo], size);
          final before = told;
          store.readGate!.complete();
          store.readGate = null;
          await pictures.settled();
          expect((sizeOf(photo), told), (null, before + 1));
          if (size > 0) expect(stateOf(photo), _damagedState);
          await load([photo], 1000);
          expect((stateOf(photo), sizeOf(photo)), (_damagedState, null));
          store.arrive(bytes);
          await pictures.settled();
          expect((stateOf(photo), sizeOf(photo)?.$1), (_shown, 1600));
        });
      }

      test('a larger picture from before hides it no more than a thumbnail', () async {
        bytes = pngOf(4000, 100);
        photo = inFolder('a', bytes);
        await load([photo]);
        await load([photo], 1000);
        store.folder[fileNameOf(bytes)] = pngOf(4000, 100, shade: 5);
        await load([photo], 4000);
        expect((stateOf(photo), sizeOf(photo), images.alive.length), (_damagedState, null, 0));
      });

      test('a repaired file shows although its size changed while it was read', () async {
        await enlarge(isLost: false);
        store.readGate = Completer();
        final reads = store.reads;
        store.arrive(bytes);
        await until(() => store.reads > reads);
        show([photo]);
        store.readGate!.complete();
        await pictures.settled();
        expect((stateOf(photo), sizeOf(photo)?.$1), (_shown, 256));
      });
    });

    test('damaged embedded data is said once', () async {
      final json = pictureJson('a', pngOf(300, 200), embedded: true);
      (json['file']! as Map)['data'] = 'AAAA';
      final photo = boxOf(photos: [json]).photos.single;
      await load([photo]);
      store.tell();
      await pictures.settled();
      expect((stateOf(photo), PhotoWork.reads, store.notices.length), (_damagedState, 1, 1));
    });

    test('over 100 megapixels can\'t be shown, and no pixel is decoded', () async {
      final photo = inFolder('a', pngOf(10001, 10000, isEmpty: true));
      await load([photo]);
      expect((stateOf(photo), images.made), (_broken, 0));
      await expectLater(decodePhoto(pngOf(10001, 10000, isEmpty: true), step: 256), throwsA(isA<PhotoTooLarge>()));
      store.tell();
      await pictures.settled();
      expect(PhotoWork.reads, 1, reason: 'the file is what it is');
    });

    test('100 megapixels can', () async {
      final photo = inFolder('a', pngOf(10000, 10000));
      await load([photo]);
      expect((stateOf(photo), sizeOf(photo)), (_shown, (256, 256)));
    });

    test('bytes that are no picture, and a name no file has', () async {
      final text = inFolder('a', Uint8List.fromList(List.filled(50, 65)));
      final path = boxOf(
        photos: [
          photo('b', file: {'file': '../secret.png'}),
        ],
      ).photos.single;
      await load([text, path]);
      expect((stateOf(text), stateOf(path), store.reads), (_broken, _broken, 1));
    });

    test('a store that throws, and none', () async {
      final photo = photos(1).single;
      store.fails = true;
      await load([photo]);
      expect(stateOf(photo), _missing);
      pictures.show([(photo: photo, longSide: 100)], null);
      await pictures.settled();
      expect(stateOf(photo), _missing);
      store.fails = false;
      await load([photo]);
      expect(stateOf(photo), _shown, reason: 'another store is asked');
    });

    test('a photo that was embedded since is looked at again', () async {
      final bytes = pngOf(300, 200), photo = pictureOf('a', bytes);
      await load([photo]);
      expect(stateOf(photo), _missing);
      await load([pictureOf('a', bytes, embedded: true)]);
      expect(stateOf(photo), _shown);
    });

    test('a photo nobody asked for is loading', () {
      expect(pictures.of('x'), (image: null, state: _loading));
    });
  });

  test('loading one for an export gives it away', () async {
    final photo = inFolder('a', pngOf(5000, 2000));
    final (:image, :state) = await loadPhotoPicture(photo, store, longSide: 2000);
    expect((image!.width, state, images.alive.length), (4096, _shown, 1));
    image.dispose();
    final AttachmentStore away = MemoryStore();
    expect(await loadPhotoPicture(photo, away, longSide: 2000), (image: null, state: _missing));
  });

  testWidgets('on the screen, until runAsync has loaded them', (t) async {
    final photo = photos(1).single;
    await t.pumpWidget(
      ListenableBuilder(
        listenable: pictures,
        builder: (_, _) {
          show([photo]);
          return RawImage(image: pictures.of(photo.id).image);
        },
      ),
    );
    expect(t.widget<RawImage>(find.byType(RawImage)).image, isNull);
    await t.runAsync(pictures.settled);
    await t.pump();
    expect(t.widget<RawImage>(find.byType(RawImage)).image?.width, 256);
    await t.pumpWidget(const SizedBox());
  });
}
