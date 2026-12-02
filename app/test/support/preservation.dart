// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What a test can say of content that should still be held somewhere.
/// Unreadable is unknown, never proof of preservation: only [preserved] passes.
enum Preservation { preserved, notPreserved, unknown }

/// The answer of a preservation check, and why.
class Held {
  const Held(this.state, this.why);
  const Held.preserved(String why) : this(Preservation.preserved, why);
  const Held.notPreserved(String why) : this(Preservation.notPreserved, why);
  const Held.unknown(String why) : this(Preservation.unknown, why);

  final Preservation state;
  final String why;

  bool get isPreserved => state == Preservation.preserved;

  /// Fails unless the content is preserved; an unknown answer fails too, and the
  /// message says it was unknown and why.
  void expectPreserved(String what) {
    if (isPreserved) return;
    throw TestFailure('$what: ${state == Preservation.unknown ? 'unknown (not proof of preservation)' : 'not preserved'}: $why');
  }

  /// The best of [answers]: preserved over unknown over not preserved (one
  /// holder is enough, but something that could not be read is not "nothing").
  static Held best(Iterable<Held> answers, {String ifNone = 'nothing to look at'}) {
    Held? unknown;
    Held? none;
    for (final a in answers) {
      switch (a.state) {
        case Preservation.preserved:
          return a;
        case Preservation.unknown:
          unknown ??= a;
        case Preservation.notPreserved:
          none ??= a;
      }
    }
    return unknown ?? none ?? Held.notPreserved(ifNone);
  }

  @override
  String toString() => '${state.name}: $why';
}

/// Reads [f], trying again while it can not be read and still exists (a sharing
/// violation). A file that went away is `null` bytes with no error; one that
/// stays unreadable is the error.
({List<int>? bytes, Object? error}) readBytesRetrying(File f, {int attempts = 20, Duration wait = const Duration(milliseconds: 5), List<int> Function(File)? read}) {
  for (var attempt = 0; ; attempt++) {
    try {
      return (bytes: read != null ? read(f) : f.readAsBytesSync(), error: null);
    } on FileSystemException catch (e) {
      if (FileSystemEntity.typeSync(f.path, followLinks: false) == FileSystemEntityType.notFound) return (bytes: null, error: null);
      if (attempt >= attempts) return (bytes: null, error: e);
      sleep(wait);
    }
  }
}

/// Whether [f] holds exactly [expected]. Unreadable is unknown; shorter bytes
/// that are a prefix of [expected] are unknown (truncated); other bytes are not
/// the content (another generation); a file that is not there is not preserved.
Held fileHoldsBytes(File f, List<int> expected, {int attempts = 20, Duration wait = const Duration(milliseconds: 5)}) {
  final name = f.uri.pathSegments.last;
  final r = readBytesRetrying(f, attempts: attempts, wait: wait);
  if (r.error != null) return Held.unknown('$name could not be read: ${r.error}');
  final have = r.bytes;
  if (have == null) return Held.notPreserved('$name is gone');
  if (have.length < expected.length && _isPrefix(have, expected)) {
    return Held.unknown('$name is truncated (${have.length} of ${expected.length} bytes)');
  }
  if (have.length == expected.length && _isPrefix(have, expected)) return Held.preserved('$name holds the bytes');
  return Held.notPreserved('$name holds other bytes (another generation: ${have.length} bytes, not the ${expected.length} expected)');
}

bool _isPrefix(List<int> have, List<int> expected) {
  for (var i = 0; i < have.length && i < expected.length; i++) {
    if (have[i] != expected[i]) return false;
  }
  return true;
}

/// Whether some file of [dir] whose name satisfies [named] holds [expected]. A
/// folder that can not be listed is unknown.
Held directoryHoldsBytes(Directory dir, bool Function(String name) named, List<int> expected, {int attempts = 20, Duration wait = const Duration(milliseconds: 5)}) {
  final List<FileSystemEntity> listed;
  try {
    listed = dir.listSync(followLinks: false);
  } on FileSystemException catch (e) {
    return Held.unknown('${dir.path} could not be listed: $e');
  }
  return Held.best([
    for (final e in listed)
      // Whatever is named like a holder is looked at: one that is not a readable
      // file (a folder, a locked file) is unknown, not nothing.
      if (e is! Link && named(e.uri.pathSegments.where((s) => s.isNotEmpty).last))
        fileHoldsBytes(File(e.path), expected, attempts: attempts, wait: wait),
  ], ifNone: 'no file of the folder to look at');
}

String _same(String s) => s;

/// Whether [marker] is in one of [texts] (the readable files, by name), when the
/// files in [unreadable] (name -> why) could not be read. A marker found is
/// preserved; one not found while something could not be read is unknown.
Held markerIn(String marker, Map<String, String> texts, {Map<String, String> unreadable = const {}, String Function(String key) show = _same}) {
  for (final e in texts.entries) {
    if (e.value.contains(marker)) return Held.preserved('$marker is in ${show(e.key)}');
  }
  if (unreadable.isNotEmpty) {
    return Held.unknown('$marker is in no readable file, and ${unreadable.entries.map((e) => '${show(e.key)} (${e.value})').join(', ')} could not be read');
  }
  return Held.notPreserved('$marker is in no file');
}

/// Whether the file [f] holds [marker] (read as latin1, as the harnesses do).
Held fileHoldsMarker(File f, String marker, {List<int> Function(File)? read}) {
  final name = f.uri.pathSegments.last;
  final r = readBytesRetrying(f, attempts: 0, read: read);
  if (r.error != null) return Held.unknown('$name could not be read: ${r.error}');
  final have = r.bytes;
  if (have == null) return Held.notPreserved('$name is gone');
  return latin1.decode(have).contains(marker) ? Held.preserved('$marker is in $name') : Held.notPreserved('$marker is not in $name');
}

/// Whether the recovery entry [f] is kept for [folder] (its `folder` member,
/// compared through [norm]). An entry that is gone is skipped (false); one that
/// stays unreadable, does not parse, or has no string `folder` is unknown and
/// fails: it would otherwise drop out of a before/after comparison and hide a
/// change. Only valid JSON naming another folder is false.
bool recoveryEntryIsFor(File f, String folder, String Function(String) norm) {
  final r = readBytesRetrying(f);
  if (r.error != null) {
    throw TestFailure('the recovery entry ${f.path} could not be read, so it is unknown whether it is kept for the folder: ${r.error}');
  }
  final have = r.bytes;
  if (have == null) return false;
  final Object? m;
  try {
    m = jsonDecode(utf8.decode(have));
  } on FormatException catch (e) {
    throw TestFailure('the recovery entry ${f.path} does not parse (truncated or damaged), so it is unknown whether it is kept for the folder: $e');
  }
  if (m is! Map || m['folder'] is! String) {
    throw TestFailure('the recovery entry ${f.path} has no folder, so it is unknown whether it is kept for the folder');
  }
  return norm(m['folder'] as String) == norm(folder);
}
