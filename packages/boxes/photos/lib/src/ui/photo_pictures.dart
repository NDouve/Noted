// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../photos_model.dart';

/// Where the picture of a photo is.
enum PhotoPictureState {
  loading,
  shown,

  /// Its file isn't there, or not all of it.
  missing,

  /// Its bytes aren't the ones the box names.
  damaged,

  /// It has too many pixels, or can't be decoded.
  broken;

  /// What is said where the picture would be; empty when it is there.
  String get text => switch (this) {
    loading => 'Loading',
    shown => '',
    missing => 'Still syncing',
    damaged => 'This photo is damaged',
    broken => 'This photo can\'t be shown',
  };
}

typedef LoadedPhotoPicture = ({ui.Image? image, PhotoPictureState state});

/// The sizes a photo is decoded at: its longer side, in pixels.
const List<int> photoPictureSteps = [256, 1600, 4096];

/// The most pixels of a decoded photo, whatever the step.
const int photoPicturePixels = 16 * 1000 * 1000;

/// The most thumbnails that are kept while they aren't on the screen.
const int spareThumbnails = 24;

/// The step for a picture [longSide] pixels long on the screen.
int photoPictureStep(int longSide) =>
    photoPictureSteps.firstWhere((step) => step >= longSide, orElse: () => photoPictureSteps.last);

/// What a photo of [width] by [height] is decoded to for [step]: never above its
/// own size or [photoPicturePixels].
({int width, int height}) photoPictureSize(int width, int height, int step) {
  final scale = [
    1.0,
    step / math.max(width, height),
    math.sqrt(photoPicturePixels / (width * height)),
  ].reduce(math.min);
  if (scale == 1) return (width: width, height: height);
  // Down, so that no cap is passed by the rounding.
  int scaled(int side) => math.max(1, (side * scale + 1e-6).floor());
  return (width: scaled(width), height: scaled(height));
}

/// What loading photos has done, for the tests that count work.
@visibleForTesting
abstract final class PhotoWork {
  /// The originals asked for, and those opened to be decoded.
  static int reads = 0;
  static int decodes = 0;

  /// The most decodes at once.
  static int mostDecoding = 0;

  /// The base64 and hashing jobs that ran in an isolate.
  static int isolates = 0;

  /// Called before a frame is redrawn: one that throws is a redraw that fails.
  static void Function()? onRedraw;

  static void reset() {
    reads = decodes = mostDecoding = isolates = 0;
    onRedraw = null;
  }
}

/// Runs [work], which takes time for each of the [bytes] in [message], in an
/// isolate when there are many.
Future<R> _apart<M, R>(R Function(M message) work, M message, int bytes) async {
  if (bytes <= 1024 * 1024) return work(message);
  PhotoWork.isolates++;
  return compute(work, message, debugLabel: 'photo');
}

/// The [contentHash] of a photo's file.
Future<String> photoHash(Uint8List bytes) => _apart(contentHash, bytes, bytes.length);

/// A photo's file as a box embeds it.
Future<String> photoBase64(Uint8List bytes) => _apart(base64Encode, bytes, bytes.length);

/// The file of [photo]; null when it names none. Embedded bytes are decoded and
/// checked against their hash here.
Future<AttachmentRef?> photoRef(Photo photo) =>
    _apart(AttachmentRef.fromJson, photo.file, photo.isEmbedded ? embeddedBytesOf(photo.json) : 0);

/// Thrown before a pixel is decoded, for a picture over [PhotosLimits.pixels], or
/// an animated one over [photoPicturePixels]: the engine decodes the frames of
/// that one at their own size.
final class PhotoTooLarge implements Exception {
  const PhotoTooLarge({this.isAnimated = false});

  final bool isAnimated;
}

const int _mostDecoding = 2;
int _decoding = 0;
final Queue<Completer<void>> _waiting = Queue();

/// Decodes the photo in [bytes] (the first frame of a GIF) for [step], two at a
/// time in the whole app. `width` and `height` are the photo's own size as it is
/// shown, after its EXIF rotation: that is what the engine gives, for the size
/// it asks for too. The caller disposes the image.
///
/// Null when [isWanted] says no once it is its turn. Throws a [PhotoTooLarge],
/// or something else for bytes that can't be decoded.
Future<({ui.Image image, int width, int height})?> decodePhoto(
  Uint8List bytes, {
  required int step,
  bool Function()? isWanted,
}) async {
  // In the root zone a decode ends, and gives its turn on, also when the widget
  // test that began it is over. An error can't leave that zone, so it is given.
  final (decoded, error) = await Zone.root.run(() async {
    try {
      return (await _decode(bytes, step, isWanted), null);
    } on Object catch (e) {
      return (null, e);
    }
  });
  if (error != null) throw error;
  return decoded;
}

Future<({ui.Image image, int width, int height})?> _decode(Uint8List bytes, int step, bool Function()? isWanted) async {
  if (_decoding == _mostDecoding) {
    final turn = Completer<void>();
    _waiting.add(turn);
    await turn.future;
  } else {
    _decoding++;
  }
  try {
    if (isWanted?.call() == false) return null;
    PhotoWork.decodes++;
    PhotoWork.mostDecoding = math.max(PhotoWork.mostDecoding, _decoding);
    late int width, height;
    final codec = await ui.instantiateImageCodecWithSize(
      await ui.ImmutableBuffer.fromUint8List(bytes),
      getTargetSize: (ownWidth, ownHeight) {
        if (ownWidth > PhotosLimits.pixels ~/ ownHeight) throw const PhotoTooLarge();
        width = ownWidth;
        height = ownHeight;
        final size = photoPictureSize(width, height, step);
        return ui.TargetImageSize(width: size.width, height: size.height);
      },
    );
    try {
      if (codec.frameCount > 1 && width > photoPicturePixels ~/ height) throw const PhotoTooLarge(isAnimated: true);
      final frame = (await codec.getNextFrame()).image, size = photoPictureSize(width, height, step);
      final isLarger = frame.width > size.width || frame.height > size.height;
      return (image: isLarger ? await _redrawn(frame, size) : frame, width: width, height: height);
    } finally {
      codec.dispose();
    }
  } finally {
    if (_waiting.isEmpty) {
      _decoding--;
    } else {
      _waiting.removeFirst().complete();
    }
  }
}

/// [image] at [size], in its place: [image] is freed.
Future<ui.Image> _redrawn(ui.Image image, ({int width, int height}) size) async {
  final recorder = ui.PictureRecorder();
  ui.Picture? picture;
  try {
    PhotoWork.onRedraw?.call();
    ui.Canvas(recorder).drawImageRect(
      image,
      ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      ui.Rect.fromLTWH(0, 0, size.width.toDouble(), size.height.toDouble()),
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    picture = recorder.endRecording();
    return await picture.toImage(size.width, size.height);
  } finally {
    picture?.dispose();
    image.dispose();
  }
}

Future<AttachmentRead> _read(AttachmentRef ref, AttachmentStore? store) async {
  final file = ref.file;
  // A store that checks a file doesn't leave it to this isolate.
  if (!ref.isEmbedded &&
      file != null &&
      store != null &&
      store is! VerifyingAttachmentStore &&
      isAttachmentFileName(file) &&
      !namedByOtherHash(ref)) {
    final bytes = await store.read(file);
    if (bytes == null) return (state: AttachmentState.syncing, bytes: null);
    if (await photoHash(bytes) == ref.hash) return (state: AttachmentState.ok, bytes: bytes);
    // What is wrong with it is found and said there.
  }
  return readAttachment(ref, store);
}

typedef _Loaded = ({ui.Image? image, PhotoPictureState state, bool isWhole});

/// Loads [photo] for [step]; null when [isWanted] says no on the way.
Future<_Loaded?> _load(Photo photo, AttachmentStore? store, int step, {bool Function()? isWanted}) async {
  _Loaded failed(PhotoPictureState state) => (image: null, state: state, isWhole: false);
  // What a store says of a file, it doesn't say while a widget is built.
  await null;
  if (isWanted?.call() == false) return null;
  final AttachmentRead read;
  try {
    PhotoWork.reads++;
    final ref = await photoRef(photo);
    // A name no file of a page has is no file to wait for.
    if (ref == null || attachmentNameInvalid(ref)) return failed(PhotoPictureState.broken);
    read = await _read(ref, store);
  } on Object catch (e) {
    debugPrint('Noted: reading a photo failed: ${e.runtimeType}');
    return failed(PhotoPictureState.missing);
  }
  final bytes = read.bytes;
  if (bytes == null) {
    return failed(switch (read.state) {
      AttachmentState.syncing => PhotoPictureState.missing,
      AttachmentState.damaged => PhotoPictureState.damaged,
      AttachmentState.ok => PhotoPictureState.broken,
    });
  }
  try {
    final decoded = await decodePhoto(bytes, step: step, isWanted: isWanted);
    if (decoded == null) return null;
    final (:image, :width, :height) = decoded;
    return (image: image, state: PhotoPictureState.shown, isWhole: image.width == width && image.height == height);
  } on Object catch (e) {
    debugPrint('Noted: decoding a photo failed: ${e.runtimeType}');
    return failed(PhotoPictureState.broken);
  }
}

/// Loads the picture of [photo] for [longSide] pixels on the screen or in an
/// export, from its original, which is checked against its hash before it is
/// decoded. It never throws; the caller disposes the image.
Future<LoadedPhotoPicture> loadPhotoPicture(Photo photo, AttachmentStore? store, {required int longSide}) async {
  final (:image, :state, isWhole: _) = (await _load(photo, store, photoPictureStep(longSide)))!;
  return (image: image, state: state);
}

/// A photo that is wanted now, or whose thumbnail is kept.
final class _Entry {
  _Entry(this.photo);

  Photo photo;

  /// On the screen, in pixels; 0 when it isn't there.
  int longSide = 0;

  ui.Image? thumbnail;
  ui.Image? large;
  int largeStep = 0;

  /// Whether the larger picture there is has all the photo's pixels.
  bool isWhole = false;

  /// What the last load found; null when it found the picture.
  PhotoPictureState? failure;

  /// Whether to look again although it failed.
  bool isRetried = false;

  /// The load that counts; null when there is none.
  Object? load;

  /// Whether files came or went during that load.
  bool isChanged = false;

  bool get isLargeWanted => longSide > photoPictureSteps.first;

  /// The step to load, or null when there is nothing to. What is there without
  /// being on the screen has a thumbnail.
  int? get step {
    if (load != null || (failure != null && !isRetried)) return null;
    if (!isLargeWanted) return thumbnail == null ? photoPictureSteps.first : null;
    final step = photoPictureStep(longSide), held = large == null ? (thumbnail == null ? 0 : 1) : largeStep;
    return held > 0 && isWhole || held >= step ? null : step;
  }

  void freeLarge() {
    if (large == null) return;
    large!.dispose();
    large = null;
    largeStep = 0;
    isWhole = false;
  }

  void freeThumbnail() {
    thumbnail?.dispose();
    thumbnail = null;
    if (large == null) isWhole = false;
  }
}

/// The pictures of the photos of one box on the screen, at the size they are
/// shown at: loaded when they come, at most two at a time, and freed when they
/// go, but for some thumbnails.
///
/// It tells its listeners when a load ends, not in [show].
final class PhotoPictures extends ChangeNotifier {
  /// By photo; the ones wanted now are last, in the order they are wanted.
  final Map<String, _Entry> _entries = {};

  /// The hashes of files found damaged. Such a file is set aside, so it is gone
  /// after: it won't come by itself.
  final Set<String> _damaged = {};

  AttachmentStore? _store;
  Listenable? _changes;
  int _running = 0;
  Completer<void>? _ended;
  bool _isDisposed = false;

  /// How many decoded pictures there are now.
  @visibleForTesting
  int get liveCount =>
      _entries.values.fold(0, (sum, entry) => sum + (entry.thumbnail == null ? 0 : 1) + (entry.large == null ? 0 : 1));

  /// Shows the photos in [wanted] from [store] in place of those before, loading
  /// the first ones first. `longSide` is in pixels of the screen; a photo that is
  /// there twice gets the larger one.
  void show(Iterable<({Photo photo, int longSide})> wanted, AttachmentStore? store) {
    if (_isDisposed) return;
    final isOther = !identical(store, _store);
    if (isOther) _follow(store);
    for (final entry in _entries.values) {
      entry.longSide = 0;
    }
    final seen = <String>{};
    for (final (:photo, :longSide) in wanted) {
      if (seen.add(photo.id)) {
        final entry = _entries.remove(photo.id) ?? _Entry(photo);
        _entries[photo.id] = entry;
        _update(entry, photo);
        if (isOther) entry.isChanged = entry.isRetried = true;
      }
      final entry = _entries[photo.id]!;
      entry.longSide = math.max(entry.longSide, math.max(1, longSide));
    }
    _tidy();
    _begin();
  }

  /// The best picture there is of the photo, which stays this object's: use it
  /// until this tells its listeners or [show] is called.
  LoadedPhotoPicture of(String photoId) {
    final entry = _entries[photoId], image = entry?.large ?? entry?.thumbnail;
    return (image: image, state: image != null ? PhotoPictureState.shown : entry?.failure ?? PhotoPictureState.loading);
  }

  /// Ends when nothing is loaded any more. In a widget test, wait for it in
  /// `runAsync`.
  @visibleForTesting
  Future<void> settled() async {
    while (_running > 0) {
      await (_ended ??= Completer<void>()).future;
    }
  }

  // An edit makes a new map of the same texts.
  void _update(_Entry entry, Photo photo) {
    final old = entry.photo.file, file = photo.file;
    entry.photo = photo;
    if (identical(old, file)) return;
    if (old['hash'] != file['hash']) {
      entry
        ..freeLarge()
        ..freeThumbnail()
        ..failure = null
        ..load = null;
    } else if (const ['file', 'data', 'size'].any((key) => old[key] != file[key])) {
      // The same content, kept another way.
      entry
        ..isChanged = true
        ..isRetried = true;
    }
  }

  void _follow(AttachmentStore? store) {
    _store = store;
    // A getter can give a new one each time.
    final changes = store?.changes;
    if (identical(changes, _changes)) return;
    _changes?.removeListener(_filesChanged);
    _changes = changes?..addListener(_filesChanged);
  }

  // A file came or went.
  void _filesChanged() {
    _entries.values.forEach(_lookAgain);
    _begin();
  }

  void _lookAgain(_Entry entry) {
    // What a load under way finds decides then.
    entry.isChanged = true;
    if (entry.load != null) return;
    if (entry.failure == PhotoPictureState.missing ||
        entry.failure == PhotoPictureState.damaged && entry.photo.file['file'] is String) {
      entry.isRetried = true;
    }
  }

  void _begin() {
    for (final entry in _entries.values) {
      if (_running == _mostDecoding) return;
      if (entry.step case final step?) {
        _running++;
        // As a decode does: it ends whatever becomes of the test around it.
        Zone.root.run(() => _loadEntry(entry, step));
      }
    }
  }

  Future<void> _loadEntry(_Entry entry, int step) async {
    final load = entry.load = Object(), photo = entry.photo, isThumbnail = step == photoPictureSteps.first;
    entry
      ..isRetried = false
      ..isChanged = false;
    bool isCurrent() => !_isDisposed && identical(entry.load, load) && identical(_entries[photo.id], entry);
    bool isWanted() => isCurrent() && (isThumbnail ? entry.longSide > 0 : entry.isLargeWanted);

    final loaded = await _load(photo, _store, step, isWanted: isWanted);
    _running--;
    final isUsed = loaded != null && isWanted();
    // Damage is the file's, whatever size is wanted by now, and the file may be
    // set aside already: nothing finds it again.
    final isDamage = loaded?.state == PhotoPictureState.damaged && !_isDisposed;
    if (isDamage) _damaged.add(photo.hash);
    final isSaid = isUsed || isDamage && isCurrent();
    if (isSaid) {
      // It wasn't for what is wanted now: what failed is still to be looked at.
      final isRetried = !isUsed && entry.failure != null;
      _place(entry, loaded!, step);
      if (isRetried) entry.isRetried = true;
    } else {
      loaded?.image?.dispose();
      if (identical(entry.load, load) && entry.failure != null) entry.isRetried = true;
    }
    if (identical(entry.load, load)) entry.load = null;
    if (!_isDisposed) {
      _tidy();
      _begin();
      if (isSaid) notifyListeners();
    }
    _ended?.complete();
    _ended = null;
  }

  void _place(_Entry entry, _Loaded loaded, int step) {
    final (:image, :state, :isWhole) = loaded;
    final hash = entry.photo.hash;
    if (image == null) {
      if (state == PhotoPictureState.damaged) _damaged.add(hash);
      final isDamaged = state == PhotoPictureState.missing && _damaged.contains(hash);
      entry.failure = isDamaged ? PhotoPictureState.damaged : state;
      // What the file was before doesn't hide what it is now. One that is there
      // and can't be read (locked, say) isn't known to have changed.
      final file = entry.photo.file['file'];
      final isUnread = entry.failure == PhotoPictureState.missing && file is String && (_store?.exists(file) ?? false);
      if (entry.failure != PhotoPictureState.broken && !isUnread) {
        entry
          ..freeLarge()
          ..freeThumbnail();
      }
      // Setting a damaged file aside is a change too, and no reason to look
      // again.
      entry.isRetried = entry.isRetried || entry.isChanged && entry.failure == PhotoPictureState.missing;
      return;
    }
    _damaged.remove(hash);
    if (step == photoPictureSteps.first) {
      entry.thumbnail = image;
      if (entry.large == null) entry.isWhole = isWhole;
    } else {
      entry
        ..freeLarge()
        ..large = image
        ..largeStep = step
        ..isWhole = isWhole;
    }
    entry
      ..failure = null
      ..isRetried = false;
  }

  // Frees what isn't to be kept.
  void _tidy() {
    for (final entry in _entries.values) {
      if (!entry.isLargeWanted && (entry.longSide == 0 || entry.thumbnail != null)) entry.freeLarge();
    }
    bool isSpare(_Entry entry) => entry.thumbnail != null && (entry.longSide == 0 || entry.large != null);
    var over = _entries.values.where(isSpare).length - spareThumbnails;
    for (final entry in _entries.values) {
      if (over <= 0) break;
      if (!isSpare(entry)) continue;
      entry.freeThumbnail();
      over--;
    }
    _entries.removeWhere((_, entry) => entry.longSide == 0 && entry.thumbnail == null);
  }

  @override
  void dispose() {
    _isDisposed = true;
    _changes?.removeListener(_filesChanged);
    for (final entry in _entries.values) {
      entry
        ..freeLarge()
        ..freeThumbnail();
    }
    _entries.clear();
    super.dispose();
  }
}
