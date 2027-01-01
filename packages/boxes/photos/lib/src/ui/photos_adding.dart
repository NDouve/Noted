// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import '../../photos_model.dart';
import 'photo_pictures.dart';

/// Said once for a batch that ended because its page or box did.
const String photosStoppedNotice = 'No photos were added: this box can\'t be changed now.';

const String _embedNotice =
    'Photos over ${PhotosLimits.embeddedBytes ~/ (1024 * 1024)} MB together are kept in the folder beside the page, '
    'not in the page file.';

const String _heicReason = 'Save it as a JPEG first.';
const String _animatedReason = 'Animated and too large.';
const Set<String> _heicExtensions = {'heic', 'heif'};

/// What a file is, by its first bytes.
enum _FileKind { picture, heic, other }

_FileKind _kindOf(IncomingFile file) {
  final bytes = file.bytes;
  bool has(String text, [int at = 0]) =>
      bytes.length >= at + text.length &&
      [for (var i = 0; i < text.length; i++) i].every((i) => bytes[at + i] == text.codeUnitAt(i));
  if (isPngBytes(bytes) || has('\u00ff\u00d8\u00ff') || has('GIF8') || has('BM') || has('RIFF') && has('WEBP', 8)) {
    return _FileKind.picture;
  }
  final isHeic = has('ftyp', 4) && const ['hei', 'hev', 'mif1', 'msf1'].any((brand) => has(brand, 8));
  return isHeic || _heicExtensions.contains(file.extension) ? _FileKind.heic : _FileKind.other;
}

/// The page and store a batch is for.
typedef _Goal = ({String pageId, AttachmentStore? store});

/// A stored photo that is to be added.
typedef _Stored = ({NewPhoto photo, IncomingFile file, bool isOverTotal});

/// Ends a batch: its box can't be changed any more.
final class _Stopped implements Exception {
  const _Stopped();
}

/// Why one file isn't added.
final class _LeftOut implements Exception {
  const _LeftOut(this.reason);

  final String reason;
}

/// Adds photos to one box: picked, dropped, pasted or imported. A batch is one
/// undo step on what the box holds when its files are stored, and has at most
/// one notice.
///
/// Make one for each canvas controller and box, and [dispose] it with the
/// widget.
final class PhotosAdding {
  PhotosAdding({
    required this.canvas,
    required this.boxId,
    required this.codec,
    required this.store,
    required this.isMounted,
    required this.notify,
    this.onAdded,
  });

  final CanvasController canvas;
  final String boxId;
  final BoxCodec<PhotosData> codec;

  /// The page's files now; null for a page that keeps none.
  final AttachmentStore? Function() store;

  /// Whether the box is still there to add to. When it isn't, a batch under way
  /// ends, and its notice goes to the store it began with.
  final bool Function() isMounted;

  final void Function(String message) notify;

  /// Gets the ids of the new photos, in order, once they are in the page.
  final void Function(List<String> photoIds)? onAdded;

  /// Takes the files put on the box, for `CanvasController.addFileTaker`.
  late final FileTaker taker = _PhotosTaker(this);

  /// Whether a batch is being added.
  ValueListenable<bool> get isBusy => _isBusy;
  final ValueNotifier<bool> _isBusy = ValueNotifier(false);

  int _batches = 0;
  Future<void> _last = Future.value();
  bool _isPicking = false;
  bool _isDisposed = false;

  /// What the box held when it was last read.
  (RawJson, PhotosData)? _read;

  /// Asks for photos and adds them. Nothing happens while it asks already.
  Future<void> pick() async {
    if (_isPicking) return;
    final goal = _goal, store = goal.store;
    if (store == null || _dataFor(goal) == null) return _say(goal, photosStoppedNotice);
    _isPicking = true;
    final FileBatch batch;
    try {
      batch = store is LimitedPickStore
          ? await store.pickWithin(
              imagesOnly: true,
              maxFileBytes: taker.maxFileBytes,
              maxBatchBytes: taker.maxBatchBytes,
            )
          : FileBatch(await store.pick(imagesOnly: true));
    } on Object catch (e) {
      debugPrint('Noted: picking photos failed: ${e.runtimeType}');
      return _say(goal, 'The photos can\'t be read.');
    } finally {
      _isPicking = false;
    }
    final FileBatch(:files, :tooLarge, :overTotal, :unreadable) = batch;
    if ([files, tooLarge, overTotal, unreadable].any((some) => some.isNotEmpty)) await _add(batch, goal);
  }

  /// Adds the photos of [batch], after the batches before it. It never throws.
  Future<void> add(FileBatch batch) => _add(batch, _goal);

  Future<void> _add(FileBatch batch, _Goal goal) {
    _batches++;
    if (!_isDisposed) _isBusy.value = true;
    return _last = _last.then((_) => _run(batch, goal)).whenComplete(() {
      _batches--;
      if (!_isDisposed) _isBusy.value = _batches > 0;
    });
  }

  void dispose() {
    _isDisposed = true;
    _isBusy.dispose();
  }

  _Goal get _goal => (pageId: canvas.page.id, store: store());

  /// What the box holds now, or null when it isn't [goal]'s any more or can't be
  /// changed.
  PhotosData? _dataFor(_Goal goal) {
    if (_isDisposed || !isMounted() || canvas.readOnly || canvas.page.id != goal.pageId) return null;
    if (!identical(store(), goal.store)) return null;
    final node = canvas.page.node(boxId);
    if (node is! BoxRecord ||
        node.isSealed ||
        node.typeId != codec.typeId ||
        !canvas.modules.codecs.isEnabled(node.typeId) ||
        canvas.disallowedTypes.contains(node.typeId) ||
        node.dataVersion > codec.dataVersion) {
      return null;
    }
    final raw = node.data;
    if (raw == null) return null;
    if (_read case (final read, final data) when identical(read, raw)) return data;
    try {
      final data = codec.decode(raw.decode(), node.dataVersion);
      _read = (raw, data);
      return data;
    } on Object {
      return null;
    }
  }

  /// [_dataFor], asked after every wait.
  PhotosData _check(_Goal goal) => _dataFor(goal) ?? (throw const _Stopped());

  Future<T> _wait<T>(_Goal goal, Future<T> work) async {
    try {
      return await work;
    } finally {
      _check(goal);
    }
  }

  void _say(_Goal goal, String message) {
    final store = goal.store;
    isMounted() || store == null ? notify(message) : store.notify(message);
  }

  Future<void> _run(FileBatch batch, _Goal goal) async {
    try {
      final notice = await _addNow(batch, goal);
      if (notice != null) _say(goal, notice);
    } on _Stopped {
      _say(goal, photosStoppedNotice);
    } on Object catch (e) {
      debugPrint('Noted: adding photos failed: ${e.runtimeType}');
      _say(goal, 'The photos couldn\'t be added.');
    }
  }

  /// Adds what it can; gives what there is to say, or null.
  Future<String?> _addNow(FileBatch batch, _Goal goal) async {
    final data = _check(goal), store = goal.store;
    if (store == null) throw const _Stopped();
    if (!data.isWritable) return photosRefusalMessage(PhotosRefusalReason.unwritable);

    final notice = _BatchNotice(), ready = <_Stored>[];
    for (final file in batch.tooLarge) {
      notice.leaveOut(file.name, photosRefusalMessage(PhotosRefusalReason.fileTooLarge));
    }
    for (final file in batch.files) {
      try {
        ready.add(await _prepare(file, goal, store, ready));
      } on _LeftOut catch (e) {
        notice.leaveOut(file.name, e.reason);
      }
    }
    for (final file in batch.overTotal) {
      notice.leaveOut(file.name, 'That is too much at once. Add the rest in a second go.');
    }
    for (final name in batch.unreadable) {
      notice.leaveOut(name, _reasonOf(PhotosRefusalReason.invalidPhoto));
    }

    while (ready.isNotEmpty) {
      // The box may have changed while the files were stored. From here to the
      // edit nothing waits.
      final now = _check(goal);
      final result = PhotosCommands(now).addPhotos([for (final stored in ready) stored.photo]);
      final overTotal = {
        for (final left in result.leftOut)
          if (left.reason == PhotosRefusalReason.embedTotal) left.photo,
      };
      if (overTotal.isNotEmpty) {
        for (final (index, stored) in [...ready].indexed.toList().reversed) {
          if (!overTotal.contains(stored.photo)) continue;
          try {
            ready[index] = await _toFolder(stored, goal, store);
          } on _LeftOut catch (e) {
            ready.removeAt(index);
            notice.leaveOut(stored.file.name, e.reason);
          }
        }
        continue;
      }
      for (final left in result.leftOut) {
        notice.leaveOut(left.photo.name, _reasonOf(left.reason));
      }
      switch (result.outcome) {
        case PhotosChanged(:final data, :final undo, :final created):
          if (canvas.editBox(boxId, data, undo: undo) == null) throw const _Stopped();
          notice.isOverTotal = ready.any((stored) => stored.isOverTotal && result.added.contains(stored.photo));
          try {
            onAdded?.call(created);
          } on Object catch (e) {
            // They are in the page.
            debugPrint('Noted: showing added photos failed: ${e.runtimeType}');
          }
        case PhotosRefused(:final message):
          for (final photo in result.added) {
            notice.leaveOut(photo.name, message);
          }
        case PhotosUnchanged():
          break;
      }
      break;
    }
    return notice.text;
  }

  static String _reasonOf(PhotosRefusalReason reason) => switch (reason) {
    PhotosRefusalReason.duplicate => 'Already in this box.',
    PhotosRefusalReason.invalidPhoto => 'Can\'t be read.',
    _ => photosRefusalMessage(reason),
  };

  /// Checks [file] and stores it. Throws a [_LeftOut].
  Future<_Stored> _prepare(IncomingFile file, _Goal goal, AttachmentStore store, List<_Stored> before) async {
    Never leaveOut(PhotosRefusalReason reason) => throw _LeftOut(_reasonOf(reason));
    final bytes = file.bytes;
    if (bytes.length > PhotosLimits.fileBytes) leaveOut(PhotosRefusalReason.fileTooLarge);
    switch (_kindOf(file)) {
      case _FileKind.picture:
        break;
      case _FileKind.heic:
        throw const _LeftOut(_heicReason);
      case _FileKind.other:
        throw const _LeftOut('Not a PNG, JPEG, GIF, WebP or BMP picture.');
    }
    final hash = await _wait(goal, photoHash(bytes)), data = _check(goal);
    if (data.hashes.contains(hash) || before.any((stored) => stored.photo.file['hash'] == hash)) {
      leaveOut(PhotosRefusalReason.duplicate);
    }
    // Known before the file is stored for nothing.
    if (data.photoCount + before.length >= PhotosLimits.photos) leaveOut(PhotosRefusalReason.tooManyPhotos);

    final (width, height) = await _wait(goal, _sizeOf(bytes));
    final embedded = before.fold(
      _check(goal).embeddedBytes,
      (sum, stored) => sum + embeddedBytesOf({'file': stored.photo.file}),
    );
    final isOverTotal =
        store.storage == AttachmentStorage.embedded && embedded + bytes.length > PhotosLimits.embeddedBytes;
    return (
      photo: NewPhoto(
        file: await _store(file, goal, store, isOverTotal ? AttachmentStorage.folder : null),
        width: width,
        height: height,
        date: readPhotoDate(bytes),
      ),
      file: file,
      isOverTotal: isOverTotal,
    );
  }

  /// The size of a photo as it is shown, once it is known to decode.
  static Future<(int, int)> _sizeOf(Uint8List bytes) async {
    try {
      final (:image, :width, :height) = (await decodePhoto(bytes, step: photoPictureSteps.first))!;
      image.dispose();
      return (width, height);
    } on PhotoTooLarge catch (e) {
      throw _LeftOut(e.isAnimated ? _animatedReason : _reasonOf(PhotosRefusalReason.tooManyPixels));
    } on Object {
      throw _LeftOut(_reasonOf(PhotosRefusalReason.invalidPhoto));
    }
  }

  Future<_Stored> _toFolder(_Stored stored, _Goal goal, AttachmentStore store) async {
    final (:photo, :file, isOverTotal: _) = stored;
    return (
      photo: NewPhoto(
        file: await _store(file, goal, store, AttachmentStorage.folder),
        width: photo.width,
        height: photo.height,
        date: photo.date,
      ),
      file: file,
      isOverTotal: true,
    );
  }

  /// Stores [file], by the page's setting without a [storage], and gives what
  /// the box keeps of it.
  Future<Map<String, Object?>> _store(
    IncomingFile file,
    _Goal goal,
    AttachmentStore store,
    AttachmentStorage? storage,
  ) async {
    final StoredAttachment stored;
    try {
      stored = await _wait(goal, store.put(file.bytes, extension: file.extension, storage: storage));
    } on _Stopped {
      rethrow;
    } on Object catch (e) {
      if (e is StorageBusy && e.reason == StorageBusyReason.dataless) {
        // The page has it already, and that copy isn't here yet.
        throw const _LeftOut(downloadingPasteNotice);
      }
      debugPrint('Noted: storing a photo failed: ${e.runtimeType}');
      throw const _LeftOut('Couldn\'t be saved.');
    }
    final embedded = stored.embedded;
    return {
      'name': file.name,
      'size': file.bytes.length,
      'hash': stored.hash,
      if (embedded == null) 'file': stored.fileName else 'data': await _wait(goal, photoBase64(embedded)),
    };
  }
}

/// Takes the files of a [PhotosAdding], HEIC ones too, to say why they can't be
/// added.
final class _PhotosTaker with FileTaker {
  _PhotosTaker(this._adding);

  final PhotosAdding _adding;

  @override
  bool takesFile(String name) {
    final extension = normalizedExtension(name);
    return imageExtensions.contains(extension) || _heicExtensions.contains(extension);
  }

  @override
  int get maxFileBytes => PhotosLimits.fileBytes;

  @override
  void takeFiles(FileBatch batch) => unawaited(_adding.add(batch));
}

/// What a batch has to say: the files that weren't added, by reason.
final class _BatchNotice {
  /// The most names for one reason, and the most reasons.
  static const int _names = 3;
  static const int _reasons = 3;

  final Map<String, List<String>> _leftOut = {};

  /// Whether a photo went to the folder that the page would have embedded.
  bool isOverTotal = false;

  void leaveOut(String name, String reason) => (_leftOut[reason] ??= []).add(name);

  /// Null when there is nothing to say.
  String? get text {
    final parts = [
      for (final MapEntry(key: reason, value: names) in _leftOut.entries.take(_reasons))
        'Not added: ${_listed(names)}. $reason',
      if (_leftOut.length > _reasons)
        'Not added: ${_leftOut.values.skip(_reasons).fold(0, (sum, names) => sum + names.length)} more.',
      if (isOverTotal) _embedNotice,
    ];
    return parts.isEmpty ? null : parts.join(' ');
  }

  static String _listed(List<String> names) {
    final shown = [for (final name in names.take(_names)) '"${cleanNameForDisplay(name, maxLength: 40)}"'],
        more = names.length - shown.length;
    if (more > 0) return '${shown.join(', ')} and $more more';
    return shown.length == 1 ? shown.single : '${shown.take(shown.length - 1).join(', ')} and ${shown.last}';
  }
}

/// The photos of [data] with their files kept the [to] way, or null when none
/// changes: for `BoxModule.convertAttachments`. A photo that would take the
/// embedded ones over their total stays in the folder, and its name goes into
/// [overLimit]; one that isn't here or is damaged stays as it is. Throws when a
/// file can't be stored, and nothing is converted then.
Future<PhotosData?> convertPhotos(
  PhotosData data,
  AttachmentStorage to,
  AttachmentStore store,
  List<String> overLimit,
) async {
  final isEmbedding = to == AttachmentStorage.embedded;
  var converted = data, embedded = data.embeddedBytes;
  for (final photo in data.photos) {
    final isInFolder = photo.file['file'] is String;
    if (isEmbedding ? !isInFolder : !photo.isEmbedded) continue;
    final ref = await photoRef(photo);
    if (ref == null || ref.isEmbedded == isEmbedding) continue;
    // By its recorded size, so it isn't read for nothing.
    if (isEmbedding && ref.damagedData == null && embedded + ref.size > PhotosLimits.embeddedBytes) {
      overLimit.add(ref.name);
      continue;
    }
    final next = await convertAttachment(ref, to, store, overLimit);
    if (next == null) continue;
    if (next.bytes case final bytes?) {
      // The recorded size may be wrong.
      if (embedded + bytes.length > PhotosLimits.embeddedBytes) {
        overLimit.add(ref.name);
        continue;
      }
      embedded += bytes.length;
      converted = converted.withPhotoFile(photo.id, data: await photoBase64(bytes));
    } else {
      converted = converted.withPhotoFile(photo.id, file: next.file);
    }
  }
  return identical(converted, data) ? null : converted;
}
