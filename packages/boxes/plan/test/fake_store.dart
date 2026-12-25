// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// An [AttachmentStore] that keeps the "folder" in memory.
class FakeStore extends ChangeNotifier implements AttachmentStore {
  /// How many `put`s began, and the most running at once.
  int puts = 0;
  int running = 0;
  int maxRunning = 0;

  /// Holds every `put` until completed.
  Completer<void>? putGate;

  FakeStore({this.storage = AttachmentStorage.folder, Directory? cache})
    : cacheDirectory =
          cache ?? Directory.systemTemp.createTempSync('noted_fake_cache');

  @override
  AttachmentStorage storage;

  final Map<String, Uint8List> folder = {};
  final List<String> notices = [];
  final List<(String, String?, Uint8List?)> opened = [];
  List<IncomingFile> toPick = const [];

  @override
  final Directory cacheDirectory;

  @override
  Listenable get changes => this;

  /// A file arrives in the folder (synced from another device).
  void arrive(String fileName, Uint8List bytes) {
    folder[fileName] = bytes;
    notifyListeners();
  }

  @override
  Future<StoredAttachment> put(
    Uint8List bytes, {
    required String extension,
    AttachmentStorage? storage,
  }) async {
    puts++;
    running++;
    if (running > maxRunning) maxRunning = running;
    try {
      await putGate?.future;
      return await _put(bytes, extension: extension, storage: storage);
    } finally {
      running--;
    }
  }

  Future<StoredAttachment> _put(
    Uint8List bytes, {
    required String extension,
    AttachmentStorage? storage,
  }) async {
    final hash = contentHash(bytes);
    final name = attachmentFileName(hash, extension);
    final want = storage ?? this.storage;
    if (want == AttachmentStorage.embedded) {
      if (canEmbed(bytes)) {
        return StoredAttachment(hash: hash, fileName: name, embedded: bytes);
      }
      notices.add('over limit');
    }
    folder.putIfAbsent(name, () => bytes);
    notifyListeners();
    return StoredAttachment(
      hash: hash,
      fileName: name,
      overLimit: want == AttachmentStorage.embedded,
    );
  }

  @override
  Future<Uint8List?> read(String fileName) async => folder[fileName];

  @override
  bool exists(String fileName) => folder.containsKey(fileName);

  @override
  void notify(String message) => notices.add(message);

  @override
  Future<void> open(String name, {String? fileName, Uint8List? bytes}) async =>
      opened.add((name, fileName, bytes));

  /// Holds `pick` until completed (a picker that is still open).
  Completer<void>? pickGate;

  int picks = 0;

  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) async {
    picks++;
    await pickGate?.future;
    return toPick;
  }
}

/// A [FakeStore] that also stores and checks files "in the page folder"
/// ([PageFolderAttachmentStore]), as the app's store does. [corruptOnPut]
/// makes the stored file hold other bytes, [failPut] makes the store throw.
class PageFolderFakeStore extends FakeStore implements PageFolderAttachmentStore {
  PageFolderFakeStore({super.storage, super.cache});

  bool failPut = false;

  /// Throws for bytes this accepts (one failing file among several).
  bool Function(Uint8List bytes)? failWhen;

  bool _fails(Uint8List bytes) => failPut || (failWhen?.call(bytes) ?? false);

  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) {
    if (_fails(bytes)) throw const FileSystemException('The folder rejects new files');
    return super.put(bytes, extension: extension, storage: storage);
  }

  bool corruptOnPut = false;

  @override
  Future<StoredAttachment> putInPageFolder(
    Uint8List bytes, {
    required String extension,
    AttachmentStorage? storage,
  }) async {
    if (_fails(bytes)) throw const FileSystemException('The folder rejects new files');
    final s = await super.put(bytes, extension: extension, storage: storage);
    if (corruptOnPut) folder[s.fileName] = Uint8List.fromList(bytes.sublist(0, bytes.length ~/ 2));
    return s;
  }

  @override
  Future<VerifiedAttachment> readVerified(String fileName, {required int size}) async {
    final bytes = folder[fileName];
    if (bytes == null || bytes.length < size) {
      return const VerifiedAttachment(AttachmentState.syncing);
    }
    return contentHash(bytes) == fileName.split('.').first
        ? VerifiedAttachment(AttachmentState.ok, bytes: bytes)
        : const VerifiedAttachment(AttachmentState.damaged);
  }

  @override
  Future<VerifiedAttachment> verify(String fileName, {required int size}) async {
    final v = await readVerified(fileName, size: size);
    return VerifiedAttachment(v.state);
  }

  @override
  Future<VerifiedAttachment> verifyInPageFolder(String fileName, {required int size}) =>
      verify(fileName, size: size);
}
