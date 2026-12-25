// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';

import 'attachment_store.dart';

/// Takes files that are dropped, pasted, picked or imported onto a box, in
/// place of the new boxes the canvas would make of them (Box API 0.34). A
/// module's widget registers one with `CanvasController.addFileTaker`. A box
/// that reads its files itself ([readsFiles]) gets dropped files only.
///
/// It is asked in Focus view for the box shown, and on the page for a drop on
/// the topmost box under the point; only while the page can be changed and the
/// box isn't sealed, its module is on, its type is allowed and its data version
/// is one the codec reads.
///
/// Mix it in (`with FileTaker`) to get the default [maxBatchBytes]. A question
/// that throws counts as a no, and the file goes on as if there were no taker.
abstract mixin class FileTaker {
  /// Whether this box takes a file called [name]. Asked before the file is
  /// read (a pasted file is in memory already). A file it declines goes on as
  /// if there were no taker.
  bool takesFile(String name);

  /// The largest file it takes, in bytes. A larger one is never read; it is
  /// named in [FileBatch.tooLarge].
  int get maxFileBytes;

  /// The most bytes one batch holds together: it is in memory whole. The first
  /// file that would pass it, and every file it takes after that one, isn't
  /// read; they are named in [FileBatch.overTotal].
  int get maxBatchBytes => 500 * 1024 * 1024;

  /// Gets every file of one drop, paste, pick or import that [takesFile] said
  /// yes to, in one call. The host doesn't wait for what it starts: after each
  /// wait of its own the taker checks that its box can still be changed, and it
  /// handles its own later failures.
  void takeFiles(FileBatch batch);

  /// Whether this box reads its files itself. It then gets only files dropped
  /// while it is in Focus view, through [takeOffered]; [takesFile], the limits
  /// and [takeFiles] are not used, and a paste or an import asks it nothing.
  bool get readsFiles => false;

  /// Gets every file of one drop, unread, when [readsFiles] is true. All or
  /// none: a folder, or a file whose size can't be had, keeps the rest out and
  /// the user is told. A failure of the returned future is told too.
  Future<void> takeOffered(List<OfferedFile> files) async {}
}

/// The files one [FileTaker.takeFiles] call hands over, and those it can't, so
/// that the box can say so. The host shows no notice for them.
@immutable
final class FileBatch {
  const FileBatch(this.files, {this.tooLarge = const [], this.overTotal = const [], this.unreadable = const []});

  /// The files that were read, in the order they came.
  final List<IncomingFile> files;

  /// The files over [FileTaker.maxFileBytes], with their size in bytes.
  final List<({String name, int bytes})> tooLarge;

  /// The files left out because the batch was full ([FileTaker.maxBatchBytes]),
  /// with their size in bytes: they can be added in a second go.
  final List<({String name, int bytes})> overTotal;

  /// The names of the files that couldn't be read.
  final List<String> unreadable;
}

/// A file that can be offered to a [FileTaker] by its name and size before its
/// bytes are read (Host only: not part of the Box API).
abstract interface class UnreadFile {
  /// The file name the user sees, with its extension.
  String get name;
  Future<int> Function() get length;
  Future<Uint8List> Function() get read;

  /// Whether it is a folder; asked to say why [length] failed.
  bool get isFolder;
}
