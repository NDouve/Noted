// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:noted_core/noted_core.dart';

/// A file pasted, dropped or picked onto a page (Box API 0.7).
@immutable
final class IncomingFile {
  const IncomingFile(this.name, this.bytes);

  /// The file name the user sees, with its extension.
  final String name;
  final Uint8List bytes;

  /// The extension, lowercase and without the dot ([normalizedExtension]).
  String get extension => normalizedExtension(name);
}

/// A file the user picked or dropped that hasn't been read (Box API 0.31), so
/// its size can be checked before it takes memory.
@immutable
final class OfferedFile {
  const OfferedFile(this.name, {required this.length, required this.read});

  /// The file name the user sees, with its extension.
  final String name;

  /// Its size in bytes when it was offered; what [read] gives may differ if
  /// the file changed since.
  final int length;

  /// Reads the file. Throws a `FileSystemException` when it can't be read.
  final Future<Uint8List> Function() read;
}

/// Takes files the user dropped (Box API 0.31).
typedef FileTaker = Future<void> Function(List<OfferedFile> files);

/// What [AttachmentStore.put] did with a file.
@immutable
final class StoredAttachment {
  const StoredAttachment({
    required this.hash,
    required this.fileName,
    this.embedded,
    this.overLimit = false,
  });

  /// The file's [contentHash].
  final String hash;

  /// Its name in the page's assets folder ([attachmentFileName]), whether or
  /// not it was written there.
  final String fileName;

  /// The bytes to keep in the box when the file is embedded; null when it
  /// went to the folder.
  final Uint8List? embedded;

  /// Embedding was asked for but the file is larger than [embedLimitBytes],
  /// so it went to the folder.
  final bool overLimit;
}

/// The images and files of the open page (Box API 0.7): its assets folder,
/// `<page id>.assets/` beside the page file, and the "Store images and
/// files" setting that applies to it.
///
/// A module keeps what [put] returns in its box data: the folder file name
/// and hash, or the embedded bytes and hash. The core never reads box data;
/// it only moves, copies and removes the folder with its page.
abstract interface class AttachmentStore {
  /// The setting that applies to the page (its own, a parent's, its
  /// binder's, or the folder default).
  AttachmentStorage get storage;

  /// Stores [bytes]: embedded if [storage] (default: this page's setting)
  /// says so and the file is at most [embedLimitBytes], otherwise in the
  /// folder under its content hash. Throws a `FileSystemException` when no
  /// copy could be stored. A folder file that exists already is
  /// left alone (same name, same content). Over the limit, the user is told
  /// once in a one-line notice.
  Future<StoredAttachment> put(
    Uint8List bytes, {
    required String extension,
    AttachmentStorage? storage,
  });

  /// The bytes of the folder file [fileName], or null if it isn't there yet
  /// (for example still syncing from another device).
  Future<Uint8List?> read(String fileName);

  /// Whether the folder file [fileName] is there.
  bool exists(String fileName);

  /// Notifies when files arrive in or leave the assets folder, so a box
  /// waiting for one can fill in.
  Listenable get changes;

  /// A folder outside the page folders (never synced) for derived files,
  /// such as downscaled display copies of images.
  Directory get cacheDirectory;

  /// Shows a one-line notice.
  void notify(String message);

  /// Opens a copy named [name] of a file with the system's default app: of the
  /// folder file [fileName], or of [bytes] (an embedded file). Never the stored
  /// file itself, and a copy edited there is never written to again.
  Future<void> open(String name, {String? fileName, Uint8List? bytes});

  /// Asks the user for files (only images when [imagesOnly]); empty if they
  /// cancel.
  Future<List<IncomingFile>> pick({required bool imagesOnly});
}

/// Reads files (an image) from the system clipboard, for pasting onto a
/// page. The app sets [read]; without it, nothing is pasted.
abstract final class FileClipboard {
  static Future<List<IncomingFile>> Function() read = () async => const [];
}

/// What checking a folder file against its content hash found.
enum AttachmentState {
  /// The file is there and holds the bytes its hash names.
  ok,

  /// The file isn't there yet, is shorter than the size the box recorded, or
  /// was still changing while it was checked ("Still syncing").
  syncing,

  /// The file is at its full size but does not hold the bytes its hash names.
  damaged,
}

/// The result of [VerifyingAttachmentStore.readVerified] and [VerifyingAttachmentStore.verify].
@immutable
final class VerifiedAttachment {
  const VerifiedAttachment(this.state, {this.bytes, this.keptAs, this.leftAt});

  final AttachmentState state;

  /// The bytes, when [state] is [AttachmentState.ok].
  final Uint8List? bytes;

  /// When [state] is [AttachmentState.damaged]: the name the damaged copy was
  /// kept under beside the file, or null if it could not be set aside.
  final String? keptAs;

  /// When [state] is [AttachmentState.damaged] and [keptAs] is null: the name
  /// of the file it was left under (it may have moved part-way).
  final String? leftAt;
}

/// An [AttachmentStore] that can check a folder file against the hash in its
/// name (the notebook side names every attachment by its hash) before anyone
/// trusts it, and that keeps a damaged file aside instead of using or
/// deleting it. Optional: modules use it when the store has it, and check the
/// bytes against the hash stored in the box themselves when it doesn't.
abstract interface class VerifyingAttachmentStore implements AttachmentStore {
  /// Reads the folder file [fileName] (the page's folder, then the recovery
  /// folder) and checks it. [size] is the size the box recorded: a shorter
  /// file is [AttachmentState.syncing], never damaged. Streams the file once;
  /// call it when a file is loaded, never per frame.
  Future<VerifiedAttachment> readVerified(String fileName, {required int size});

  /// The same check without keeping the bytes (for a large file that is only
  /// handed to another program).
  Future<VerifiedAttachment> verify(String fileName, {required int size});
}

/// A [VerifyingAttachmentStore] that can also store and check a file in the
/// page's own assets folder only, never in a recovery folder. Optional: a
/// conversion to the folder ("Move attachments to folder") drops a box's
/// embedded copy only after the file is stored and verified there, so it
/// refuses to convert for a store that does not implement this.
abstract interface class PageFolderAttachmentStore implements VerifyingAttachmentStore {
  /// [AttachmentStore.put] without the recovery fallback: stores [bytes] in the
  /// page's own assets folder, or throws a `FileSystemException`.
  Future<StoredAttachment> putInPageFolder(
    Uint8List bytes, {
    required String extension,
    AttachmentStorage? storage,
  });

  /// [VerifyingAttachmentStore.verify] on the page's own assets folder only:
  /// a copy in a recovery folder is never looked at.
  Future<VerifiedAttachment> verifyInPageFolder(String fileName, {required int size});
}

/// An [AttachmentStore] that knows a folder file's size without reading it (Box
/// API 0.31). Optional: a module that must check a size before it reads treats
/// the files of a store without it as unavailable.
abstract interface class SizedAttachmentStore implements AttachmentStore {
  /// The size in bytes of the folder file [AttachmentStore.read] would return
  /// (the page's folder, then the recovery folder), or null if it isn't there
  /// or [fileName] is no attachment name. The content is never read, so a file
  /// that turns out to be locked has a size all the same.
  Future<int?> length(String fileName);
}

/// An [AttachmentStore] that keeps a damaged folder file aside (0132) and can
/// still say so after the file is gone from its name (Box API 0.35). Optional: a
/// module that meets a missing file asks, so that one set aside isn't called
/// still arriving.
abstract interface class SetAsideAttachmentStore implements AttachmentStore {
  /// The name of a damaged copy of the folder file [fileName] that is kept (in
  /// the page's folder, then the recovery folder), or null. Nothing is read or
  /// changed.
  Future<String?> damagedCopy(String fileName);
}

/// Whether a folder file that is not here yet has been asked for (Box API 0.17).
enum AttachmentDownload {
  /// The file is on this device, or nothing is known to hold it back.
  onDevice,

  /// The file is not on this device (a cloud placeholder) and its download was
  /// asked for.
  downloading,

  /// The system refused the request; [DownloadingAttachmentStore.downloadError]
  /// has its message.
  failed,
}

/// An [AttachmentStore] that asks the system to download a folder file that is
/// only a cloud placeholder, and says where that stands (Box API 0.17).
/// Optional: modules use it when the store has it, and a plain store keeps
/// "Still syncing". [AttachmentState] gets no new value for it.
abstract interface class DownloadingAttachmentStore implements AttachmentStore {
  /// The state of the folder file [fileName]. Cached, never starts a read, and
  /// never notifies synchronously; [AttachmentStore.changes] notifies when it
  /// changes.
  AttachmentDownload download(String fileName);

  /// The platform's message when [download] is [AttachmentDownload.failed].
  String? downloadError(String fileName);

  /// Asks for the file again, at once.
  void retryDownload(String fileName);
}

/// The attachment a box opens in another app (Box API 0.26): what
/// [WorkingCopyStore] needs to find its bytes and to tell this box's working
/// copies from another box's.
@immutable
final class CopySource {
  const CopySource({
    required this.boxId,
    required this.name,
    required this.hash,
    required this.size,
    this.fileName,
    this.bytes,
  });

  final String boxId;

  /// The file name the user sees; a working copy keeps its extension.
  final String name;

  /// The [contentHash] the box recorded.
  final String hash;

  /// The size the box recorded.
  final int size;

  /// The folder file, or null for an embedded file.
  final String? fileName;

  /// The embedded file's bytes, or null for a folder file.
  final Uint8List? bytes;
}

/// What a working copy holds, compared with the attachment it was made from.
enum CopyState {
  /// The attachment's own bytes.
  unchanged,

  /// Other bytes: it was saved in the other app.
  edited,

  /// It could not be judged now: locked, or still changing.
  busy,

  /// Its file is gone.
  missing,
}

/// One working copy of an attachment (Box API 0.26).
@immutable
final class CopyEdit {
  const CopyEdit({required this.id, required this.state, this.name, this.length, this.hash, this.modified});

  /// Tells this copy from the box's other copies of the attachment.
  final String id;
  final CopyState state;

  /// The file name it was opened under: the attachment may have been renamed
  /// since. Null when it can't be read now.
  final String? name;

  /// Its size, [contentHash] and modification time, when [state] is
  /// [CopyState.unchanged] or [CopyState.edited].
  final int? length;
  final String? hash;
  final DateTime? modified;
}

/// An [AttachmentStore] that opens a file in another app from a working copy
/// on this device, never the stored file, and finds what was saved there (Box
/// API 0.26). Optional: a box of a store without it opens files through
/// [AttachmentStore.open] and shows no edited copies.
///
/// A working copy is never written to, replaced or deleted once an app may
/// have it. It never reaches the page, an export or an AI.
abstract interface class WorkingCopyStore implements AttachmentStore {
  /// Opens a working copy of [source] with the system's default app: the one
  /// made before while it still holds the attachment's bytes and has its name,
  /// otherwise a new one. Tells the user (a notice) when nothing could be opened.
  Future<void> openCopy(CopySource source);

  /// The working copies of [source], oldest first, also those opened under an
  /// earlier name. Each is read twice, a moment apart, so a save under way is [CopyState.busy].
  Future<List<CopyEdit>> copies(CopySource source);

  /// The bytes of [edit], read once, under the source's name, or the copy's own
  /// when it was opened under another. Throws a
  /// `FileSystemException` when they are no longer the ones [edit] names.
  Future<IncomingFile> snapshot(CopySource source, CopyEdit edit);
}
