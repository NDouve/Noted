// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run 2026-12-15-01, task 2c: the engine's start-of-round sweep keeps to the
// coordination that held when it decided to sweep. A root released while it
// runs leaves the set-aside file where it is.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'harness.dart';

/// Releases its own root as the sweep's coordinated call starts.
class _ReleasingCoordinator implements StorageCoordinator {
  _ReleasingCoordinator(this.root);

  final String root;

  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) async {
    unregisterCoordinator(root);
    return body();
  }
}

/// Runs every call's body at once.
class _PassThroughCoordinator implements StorageCoordinator {
  @override
  Future<T> coordinate<T>(CoordinatedWrite write, Future<T> Function() body) => body();
}

void main() {
  late Harness h;
  setUp(() async => h = await Harness.create());
  tearDown(() async {
    debugResetCoordination();
    await h.close();
  });

  test('the start-of-round sweep: a root released after the decision puts nothing back', () async {
    for (var i = 0; i < 3; i++) {
      h.remote.addFile('Noted/p$i.canvas', Harness.b('page $i'));
    }
    await h.round();
    final aside = '${h.path('p0.canvas')}.1-2-3.cas-old';
    h.file('p0.canvas').renameSync(aside);
    h.restart();
    final real = h.work.resolveSymbolicLinksSync();
    registerCoordinator(real, _ReleasingCoordinator(real));
    await h.round();
    expect(File(aside).existsSync(), isTrue, reason: 'the sweep lost its coordination and moved nothing');
    expect(File(h.path('p0.canvas')).existsSync(), isFalse);
  });

  // R-8: the root is released before the sweep enters coordination (at the seam
  // after its folder check), not in the coordinator's grant, which protects a
  // call on its own; only the engine's earlier decision can refuse the sweep.
  test('the start-of-round sweep: a root released before the sweep enters coordination puts nothing back', () async {
    for (var i = 0; i < 3; i++) {
      h.remote.addFile('Noted/p$i.canvas', Harness.b('page $i'));
    }
    await h.round();
    final aside = '${h.path('p0.canvas')}.1-2-3.cas-old';
    h.file('p0.canvas').renameSync(aside);
    h.restart();
    final real = h.work.resolveSymbolicLinksSync();
    registerCoordinator(real, _PassThroughCoordinator());
    debugSweepExists = () async => unregisterCoordinator(real);
    addTearDown(() => debugSweepExists = null);
    await h.round();
    expect(File(aside).existsSync(), isTrue, reason: 'the sweep ran with no coordination');
    expect(File(h.path('p0.canvas')).existsSync(), isFalse);
  });

  test('a root nested in the working copy, released during its sweep grant: its leftover stays', () async {
    h.remote.addFile('Noted/p0.assets/a.bin', Harness.b('page'));
    await h.round();
    final aside = '${h.path('p0.assets/a.bin')}.1-2-3.cas-old';
    h.file('p0.assets/a.bin').renameSync(aside);
    h.restart();
    final real = Directory(h.path('p0.assets')).resolveSymbolicLinksSync();
    registerCoordinator(real, _ReleasingCoordinator(real));
    await h.round();
    expect(File(aside).existsSync(), isTrue, reason: 'the sweep lost its coordination and moved nothing');
    expect(File(h.path('p0.assets/a.bin')).existsSync(), isFalse);
  });
}
