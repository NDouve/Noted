// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// BinderStore.create makes the binder folder through coordinated() (R5.4, N4):
// once, as a write on the folder that holds it.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/coordination_support.dart';

void main() {
  group('a folder that vanishes', vanishing);
  late Directory root;
  late RecordingCoordinator c;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('noted_bcreate');
    c = RecordingCoordinator();
    registerCoordinator(tempRoot, c);
  });
  tearDown(() async {
    unregisterCoordinator(tempRoot);
    await root.delete(recursive: true);
  });

  String norm(String p) => p.replaceAll(r'\', '/');

  test('the folder create is one coordinated write on the parent, made before the publish', () async {
    final parent = root.resolveSymbolicLinksSync();
    final store = BinderStore(Directory('$parent/New binder'));
    final r = await store.create(Binder.create(title: 'x', color: binderPalette.first));
    expect(r, BinderCreated.created);
    final first = c.calls.first;
    expect(first.intents, hasLength(1));
    expect(first.intents.single.kind, CoordinationKind.write);
    expect(norm(first.intents.single.path), norm(parent));
    expect(
      c.calls.where((w) => w.intents.length == 1 && norm(w.intents.single.path) == norm(parent)),
      hasLength(1),
    );
  });

  test('a refusal makes no folder and is a StorageBusy', () async {
    final parent = root.resolveSymbolicLinksSync();
    c.refuse = StorageBusy(StorageBusyReason.coordination, [parent]);
    final store = BinderStore(Directory('$parent/New binder'));
    await expectLater(
      store.create(Binder.create(title: 'x', color: binderPalette.first)),
      throwsA(isA<StorageBusy>()),
    );
    expect(Directory('$parent/New binder').existsSync(), isFalse);
  });

  test('an existing folder costs no coordinated call for the create', () async {
    final parent = root.resolveSymbolicLinksSync();
    Directory('$parent/B').createSync();
    final store = BinderStore(Directory('$parent/B'));
    await store.create(Binder.create(title: 'x', color: binderPalette.first));
    expect(
      c.calls.where((w) => w.intents.length == 1 && w.intents.single.kind == CoordinationKind.write && norm(w.intents.single.path) == norm(parent)),
      isEmpty,
    );
  });
}

// A folder that is there at the first look and gone at the second.
class _VanishingDir implements Directory {
  _VanishingDir(this.real);
  final Directory real;
  int looks = 0;
  @override
  String get path => real.path;
  @override
  Future<bool> exists() async => ++looks == 1;
  @override
  Future<Directory> create({bool recursive = false}) => real.create(recursive: recursive);
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError('${invocation.memberName}');
}

void vanishing() {
  late Directory root;
  setUp(() async => root = await Directory.systemTemp.createTemp('noted_bcreate_gone'));
  tearDown(() async => root.delete(recursive: true));

  test('createFolder: false never makes a folder that vanishes between its two looks (R-4)', () async {
    final real = Directory('${root.path}/Gone');
    final store = BinderStore(_VanishingDir(real));
    await expectLater(
      store.create(Binder.create(title: 'x', color: binderPalette.first), createFolder: false),
      throwsA(isA<FileSystemException>()),
    );
    expect(real.existsSync(), isFalse);
  });

  test('stillAllowed is asked with the temporary file right before the publish: a no publishes nothing and deletes the temporary', () async {
    final dir = Directory('${root.path}/B')..createSync();
    final store = BinderStore(dir);
    final asked = <String>[];
    await expectLater(
      store.create(
        Binder.create(title: 'x', color: binderPalette.first),
        createFolder: false,
        stillAllowed: (tmp) {
          asked.add(tmp.path);
          expect(tmp.existsSync(), isTrue, reason: 'the temporary is written before the question');
          return false;
        },
      ),
      throwsA(isA<FileSystemException>().having((e) => e.message, 'message', 'The folder changed')),
    );
    expect(asked, hasLength(1));
    expect(dir.listSync(), isEmpty, reason: 'no binder file, and the temporary is gone');
  });

  test('stillAllowed saying yes publishes the binder file', () async {
    final dir = Directory('${root.path}/B')..createSync();
    final store = BinderStore(dir);
    final made = await store.create(Binder.create(title: 'x', color: binderPalette.first), createFolder: false, stillAllowed: (_) => true);
    expect(made, BinderCreated.created);
    expect([for (final e in dir.listSync()) e.path.split(RegExp(r'[\\/]')).last], [binderFileName]);
  });
}
