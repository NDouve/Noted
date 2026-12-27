// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A photo that is dropped, pasted or imported while sync replaces the box ends
// in the box, or the user is told. The host and the box run together.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_photos/src/ui/photos_adding.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'photos_test_support.dart';
import 'photos_ui_support.dart';

PhotosData _data([String caption = '']) => boxOf(photos: [photo('one', date: '2026-05-01', more: {'caption': caption})]);

final class _Unread implements UnreadFile {
  _Unread(this.bytes, this.gate);

  final Uint8List bytes;
  final Future<void> gate;

  @override
  String get name => 'new.png';
  @override
  Future<int> Function() get length => () async => bytes.length;
  @override
  Future<Uint8List> Function() get read => () async {
    await gate;
    return bytes;
  };
  @override
  bool get isFolder => false;
}

/// How a file comes to the box. [gate] holds what it waits for before the box
/// has it.
typedef _Way = void Function(PhotosWorld w, Uint8List bytes, Future<void> gate);

final Map<String, _Way> _ways = {
  // A drop's files are read already: it waits for the box to decode and keep them.
  'drop': (w, bytes, gate) {
    w.store!.putGate = Completer<void>()..complete(gate);
    unawaited(w.canvas.currentState!.dropFiles([IncomingFile('new.png', bytes)], w.middle));
  },
  'paste': (w, bytes, gate) {
    FileClipboard.read = () async {
      await gate;
      return [IncomingFile('new.png', bytes)];
    };
    addTearDown(() => FileClipboard.read = () async => const []);
    unawaited(w.canvas.currentState!.pasteFiles());
  },
  'import': (w, bytes, gate) {
    final host = w.canvas.currentState!, target = host.captureImportTarget(null)!;
    unawaited(host.offerFiles(target, [_Unread(bytes, gate)]));
  },
};

/// The same, but what is waited for is the store's keeping of the file.
final Map<String, _Way> _storing = {
  for (final MapEntry(key: name, value: way) in _ways.entries)
    name: (w, bytes, gate) {
      w.store!.putGate = Completer<void>()..complete(gate);
      way(w, bytes, Future.value());
    },
};

/// What sync does to the box.
final Map<String, (void Function(PhotosWorld w), bool isKept)> _syncs = {
  'changes it': ((w) => w.outside(_data('from another device')), true),
  'deletes it': ((w) => w.c.applyExternal(w.c.page.removeNode(w.id), save: false), false),
  'seals it': (
    (w) => w.c.applyExternal(
      w.c.page.replaceNode(w.record!.withSeal(BoxSeal(rev: w.record!.rev, at: 5, by: 'steward'))),
      save: false,
    ),
    false,
  ),
};

Future<void> _until(PhotosWorld w, bool Function() done) async {
  for (var i = 0; !done(); i++) {
    expect(i, lessThan(1000), reason: 'the file is added, or the user told');
    await w.t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
    await w.t.pump();
  }
}

void main() {
  for (final (waits, ways) in [('read', _ways), ('stored', _storing)]) {
    for (final MapEntry(key: name, value: way) in ways.entries) {
      for (final MapEntry(key: what, value: (sync, isKept)) in _syncs.entries) {
        testWidgets('$name, and sync $what while the file is $waits', (t) async {
          final w = PhotosWorld(t, _data(), store: MemoryStore());
          await w.pump();
          await w.enter();
          final gate = Completer<void>();
          way(w, pngOf(40, 30, (x, y) => const Color(0xFF336699)), gate.future);
          await w.settle();
          sync(w);
          await w.settle();
          gate.complete();
          await _until(w, () => w.store!.notices.isNotEmpty || (w.record != null && w.saved.photos.length > 1));
          final record = w.record, told = w.store!.notices;
          if (isKept) {
            expect([for (final photo in w.saved.photos) photo.file['name']], hasLength(2));
            expect(w.saved.photo('one')!.caption, 'from another device');
            expect(told, isEmpty);
          } else {
            expect(record == null ? 1 : w.saved.photos.length, 1);
            expect(w.c.page.nodes.length, record == null ? 0 : 1, reason: 'no box of its own');
            expect(told.single, anyOf(photosStoppedNotice, importStoppedNotice, contains('paste stopped')));
          }
        });
      }
    }
  }
}
