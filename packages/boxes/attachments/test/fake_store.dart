// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart' show anyOf, expect, isNot;
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

/// A 4 × 4 red PNG.
final Uint8List redPng = Uint8List.fromList(const [
  137,
  80,
  78,
  71,
  13,
  10,
  26,
  10,
  0,
  0,
  0,
  13,
  73,
  72,
  68,
  82,
  0,
  0,
  0,
  4,
  0,
  0,
  0,
  4,
  8,
  6,
  0,
  0,
  0,
  169,
  241,
  158,
  126,
  0, //
  0,
  0,
  18,
  73,
  68,
  65,
  84,
  120,
  218,
  99,
  56,
  161,
  161,
  241,
  31,
  25,
  51,
  144,
  46,
  0,
  0,
  108,
  56,
  33,
  113,
  177,
  44,
  5,
  224,
  0, //
  0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
]);

/// Expects [now], the page after a step was undone or redone, to be [was] byte for
/// byte but for the stamps of the boxes that the step put back over those of [over]:
/// a revision made from the one there, and a time (0315).
void expectPutBack(NotedPage now, NotedPage was, {required NotedPage over}) {
  final put = <CanvasNode>[];
  for (final n in was.nodes) {
    final b = now.node(n.id), there = over.node(n.id);
    if (n is! BoxRecord || b is! BoxRecord || there is! BoxRecord || there.toRaw() == n.toRaw()) {
      put.add(n);
      continue;
    }
    expect(b.rev, isNot(anyOf(n.rev, there.rev)), reason: n.id);
    expect(b.baseRev, there.rev, reason: n.id);
    var noted = n.noted;
    for (final key in ['rev', 'baseRev', 'at']) {
      final stamp = b.noted[key];
      noted = stamp == null ? noted.remove(key) : noted.set(key, stamp);
    }
    final fields = n.fields.set('noted', noted.toRaw());
    put.add(BoxRecord.tryRead(fields, fields.toRaw())!);
  }
  expect(writePage(now), writePage(NotedPage.fromParts(was.top, was.meta, put)));
}

/// An [AttachmentStore] that keeps the "folder" in memory.
class FakeStore extends ChangeNotifier implements AttachmentStore {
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

  @override
  Future<List<IncomingFile>> pick({required bool imagesOnly}) async {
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
    await afterPutInPageFolder?.call(s.fileName);
    return s;
  }

  /// Runs after each [putInPageFolder] has stored its file (sync acting while
  /// a conversion is under way).
  Future<void> Function(String fileName)? afterPutInPageFolder;

  /// Runs at the start of each [failedDestinations] (sync acting just before
  /// the check).
  void Function()? beforeCheck;

  /// How many times [failedDestinations] ran.
  int checks = 0;

  /// The in-memory form of the app's check before a conversion to the folder
  /// commits: the names in [expected] whose file doesn't hold its identity now.
  Set<String> failedDestinations(Map<String, ContentIdentity> expected) {
    checks++;
    beforeCheck?.call();
    return {
      for (final e in expected.entries)
        if (folder[e.key] == null || ContentIdentity.ofBytes(folder[e.key]!) != e.value) e.key,
    };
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

/// A [PageFolderFakeStore] whose working copies are in memory: [plantEdit]
/// stands in for another app that saved.
class WorkingCopyFakeStore extends PageFolderFakeStore implements WorkingCopyStore {
  WorkingCopyFakeStore({super.storage, super.cache});

  /// What a look finds, by box and attachment.
  final Map<(String, String), List<CopyEdit>> found = {};

  /// The bytes of each planted edit.
  final Map<String, Uint8List> copyBytes = {};
  final List<CopySource> openedCopies = [];

  /// How many looks and reads there were.
  int looks = 0, snapshots = 0;

  /// Runs in a [snapshot] before its bytes are returned.
  void Function()? duringSnapshot;

  /// Thrown by every look while set.
  FileSystemException? failLook;

  /// Runs in [putInPageFolder] and [put] once the file is stored.
  void Function()? duringPut;

  @override
  Future<StoredAttachment> put(Uint8List bytes, {required String extension, AttachmentStorage? storage}) async {
    final stored = await super.put(bytes, extension: extension, storage: storage);
    duringPut?.call();
    return stored;
  }

  /// The stored file [fileName] goes away, or gets other bytes, and the store
  /// says its files changed.
  void lose(String fileName, {Uint8List? now}) {
    now == null ? folder.remove(fileName) : folder[fileName] = now;
    notifyListeners();
  }

  void plantEdit(String boxId, String hash, String id, Uint8List bytes, {String? name, DateTime? modified}) {
    copyBytes[id] = bytes;
    (found[(boxId, hash)] ??= []).add(
      CopyEdit(
        id: id,
        name: name,
        state: CopyState.edited,
        length: bytes.length,
        hash: contentHash(bytes),
        modified: modified ?? DateTime(2026, 12, 21, 9, 30),
      ),
    );
  }

  @override
  Future<void> openCopy(CopySource source) async => openedCopies.add(source);

  @override
  Future<List<CopyEdit>> copies(CopySource source) async {
    looks++;
    if (failLook case final e?) throw e;
    return [...?found[(source.boxId, source.hash)]];
  }

  @override
  Future<IncomingFile> snapshot(CopySource source, CopyEdit edit) async {
    snapshots++;
    final bytes = copyBytes[edit.id];
    if (bytes == null) throw const FileSystemException('The copy changed');
    duringSnapshot?.call();
    return IncomingFile(edit.name ?? source.name, bytes);
  }
}
