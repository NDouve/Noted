// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:collection';
import 'dart:developer' show NativeRuntime;
import 'dart:io';
import 'dart:typed_data';

// Only read here: leak_tracker brings it.
// ignore: depend_on_referenced_packages
import 'package:vm_service/vm_service.dart' show HeapSnapshotGraph;

import 'collected.dart';

/// Where a string that [matches] is held: for each, the objects from the root to it.
/// Empty when none is, whatever garbage is still there.
///
/// It reads a snapshot of the whole heap, taken without yielding, and follows strong
/// references only: a weak reference holds nothing, and an Expando holds a value
/// only while something else holds its key. A snapshot has the first 128 characters
/// of a string, and no bytes of a typed list.
List<String> heldStrings(bool Function(String text) matches) {
  // What an earlier search left would be in the snapshot, and it is large.
  collectGarbage([]);
  final folder = Directory.systemTemp.createTempSync('noted-heap');
  final Uint8List bytes;
  try {
    final file = '${folder.path}/heap';
    NativeRuntime.writeHeapSnapshotToFile(file);
    bytes = File(file).readAsBytesSync();
  } finally {
    folder.deleteSync(recursive: true);
  }
  final objects = HeapSnapshotGraph.fromChunks([ByteData.sublistView(bytes)]).objects;
  // The object each was reached from; the root is object 1.
  final from = Int32List(objects.length)..fillRange(0, objects.length, -1);
  final next = Queue<int>()..add(1);
  from[1] = 1;
  void reach(int object, int by) {
    if (from[object] >= 0) return;
    from[object] = by;
    next.add(object);
  }

  final entries = <int>[];
  do {
    while (next.isNotEmpty) {
      final i = next.removeFirst();
      switch (objects[i].klass.name) {
        case '_WeakReference' || '_FinalizerEntry' || 'WeakArray':
          break;
        case '_WeakProperty':
          entries.add(i);
        case _:
          for (final r in objects[i].references) {
            reach(r, i);
          }
      }
    }
    for (final e in entries) {
      final keyAndValue = objects[e].references.toList();
      if (keyAndValue.isNotEmpty && from[keyAndValue.first] >= 0) {
        for (final r in keyAndValue) {
          reach(r, e);
        }
      }
    }
  } while (next.isNotEmpty);

  final held = <String>[];
  for (var i = 0; i < objects.length; i++) {
    if (from[i] < 0) continue;
    final text = objects[i].data;
    if (text is! String || !matches(text)) continue;
    final path = <String>[];
    for (var o = i; o != 1; o = from[o]) {
      path.add(objects[o].klass.name);
    }
    held.add(path.reversed.join(' > '));
  }
  return held;
}
