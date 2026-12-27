// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'io_trace.dart';
import 'same_path.dart';

/// Holds reads of chosen files, as a slow drive does, or one that stopped
/// answering: the bytes are read at once and handed over only when the hold
/// ends, so what is written meanwhile makes the answer out of date. Only an
/// asynchronous whole-file read in a job on the file's folder is held; everything
/// else goes to the real file.
///
/// Installed for every zone (a notebook's timers run in their own) until the
/// test ends, which also ends the holds left.
base class HeldReads extends IOOverrides {
  HeldReads._(this._before);

  factory HeldReads.install() {
    final before = IOOverrides.current;
    final reads = HeldReads._(before);
    IOOverrides.global = reads;
    addTearDown(() {
      reads._made.forEach(_end);
      IOOverrides.global = before;
    });
    return reads;
  }

  final IOOverrides? _before;
  final Map<String, HeldRead> _held = {};

  // Every hold, also one whose read was asked, which [_held] lets go of.
  final List<HeldRead> _made = [];

  static void _end(HeldRead h) {
    if (!h._over.isCompleted) h._over.complete();
  }

  /// Holds one read of the file at [path]: the next, or the one after [skip] more.
  HeldRead hold(String path, {int skip = 0}) {
    final hold = _held[pathKey(path)] = HeldRead._(this, pathKey(path), skip);
    _made.add(hold);
    return hold;
  }

  @override
  File createFile(String path) {
    final real = _before?.createFile(path) ?? super.createFile(path);
    return _HeldFile(real, this);
  }
}

/// One hold of [HeldReads].
class HeldRead {
  HeldRead._(this._of, this._path, this._skip);
  final HeldReads _of;
  final String _path;
  int _skip;
  final Completer<void> _over = Completer<void>();

  /// Whether a read is, or was, held.
  bool asked = false;

  /// The reads held answer now, with what they read.
  void end() {
    if (identical(_of._held[_path], this)) _of._held.remove(_path);
    HeldReads._end(this);
  }
}

class _HeldFile extends TracingFile {
  _HeldFile(File real, this._of) : super(real, IoTrace());
  final HeldReads _of;

  @override
  Future<Uint8List> readAsBytes() async {
    final key = pathKey(path);
    final hold = _of._held[key];
    if (hold == null || !FolderLocks.isHeld(File(path).parent) || hold._skip-- > 0) return super.readAsBytes();
    _of._held.remove(key);
    final bytes = await super.readAsBytes();
    hold.asked = true;
    await hold._over.future;
    return bytes;
  }
}
