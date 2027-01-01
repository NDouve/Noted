// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart';

import 'attachment_store.dart';

/// Takes files that are dropped, pasted, picked or imported onto a box, in
/// place of the new boxes the canvas would make of them (Box API 0.34). A
/// module's widget registers one with `CanvasController.addFileTaker`.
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
abstract interface class OfferedFile {
  /// The file name the user sees, with its extension.
  String get name;
  Future<int> Function() get length;
  Future<Uint8List> Function() get read;
}

/// Collects the files of one [FileBatch] within its limits (Host only: not part
/// of the Box API).
final class FileBatchMaker {
  FileBatchMaker(this.maxFile, this.maxTotal);

  /// For [taker]'s limits, or null if it throws when asked for them.
  static FileBatchMaker? of(FileTaker taker) {
    try {
      return FileBatchMaker(taker.maxFileBytes, taker.maxBatchBytes);
    } on Object catch (e) {
      debugPrint('A file taker failed: ${e.runtimeType}');
      return null;
    }
  }

  final int maxFile;
  final int maxTotal;
  final List<IncomingFile> _files = [];
  final List<({String name, int bytes})> _tooLarge = [];
  final List<({String name, int bytes})> _overTotal = [];
  final List<String> _unreadable = [];
  int _total = 0;

  /// Whether the file [name] of [bytes] fits; one that doesn't is noted. Once
  /// a file would pass the total, no later one fits.
  bool _admits(String name, int bytes) {
    if (bytes > maxFile) {
      _tooLarge.add((name: name, bytes: bytes));
    } else if (_overTotal.isNotEmpty || _total + bytes > maxTotal) {
      _overTotal.add((name: name, bytes: bytes));
    } else {
      return true;
    }
    return false;
  }

  void add(IncomingFile f) {
    if (!_admits(f.name, f.bytes.length)) return;
    _total += f.bytes.length;
    _files.add(f);
  }

  /// Adds [f], which is read only if its size fits. False, and nothing is
  /// added, once [holds] says no after a wait.
  Future<bool> read(OfferedFile f, {bool Function()? holds}) async {
    bool isOver() => holds != null && !holds();
    try {
      final size = await f.length();
      if (isOver()) return false;
      if (!_admits(f.name, size)) return true;
      final bytes = await f.read();
      if (isOver()) return false;
      // Checked again: the file may have grown since its size was asked.
      add(IncomingFile(f.name, bytes));
    } on Object catch (e) {
      debugPrint('Reading a file for a box failed: ${e.runtimeType}');
      if (isOver()) return false;
      _unreadable.add(f.name);
    }
    return true;
  }

  FileBatch get batch => FileBatch(_files, tooLarge: _tooLarge, overTotal: _overTotal, unreadable: _unreadable);
}
