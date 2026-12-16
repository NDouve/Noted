// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Run 2026-12-15-01, task 2c: every caller that decides to sweep, delete or
// move takes its coordination check in that step and hands it to the storage
// call. Each test registers a coordinator, starts the call (which takes the
// check before its first await), releases the root at once, and lets the call
// run: it must find the check lapsed and move or delete nothing.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';

import 'support/coordination_support.dart';

void main() {
  late Directory dir;
  late String real;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('noted_caller');
    real = dir.resolveSymbolicLinksSync();
    registerCoordinator(real, RecordingCoordinator());
  });
  tearDown(() async {
    debugResetCoordination();
    await dir.delete(recursive: true);
  });

  String p(String n) => '$real${Platform.pathSeparator}$n';
  List<String> names() => [for (final f in Directory(real).listSync()) f.path.split(RegExp(r'[\\/]')).last]..sort();

  test('BinderStore.sweepLeftovers: a root released after the decision puts nothing back', () async {
    File(p('noted-binder.json.1-2-3$asideSuffix')).writeAsStringSync('{}');
    final before = names();
    final done = BinderStore(Directory(real)).sweepLeftovers(restore: true);
    unregisterCoordinator(real);
    await done;
    expect(names(), before);
  });

  test('TemplateStore.scan(sweep): a root released after the decision puts nothing back', () async {
    File(p('a$templateExtension.1-2-3$asideSuffix')).writeAsStringSync('{}');
    final before = names();
    final done = TemplateStore(Directory(real)).scan(sweep: true);
    unregisterCoordinator(real);
    await done;
    expect(names(), before);
  });

  test('TemplateStore.scan(sweep, expect): the caller\'s check, lapsed before the call, puts nothing back', () async {
    File(p('a$templateExtension.1-2-3$asideSuffix')).writeAsStringSync('{}');
    final before = names();
    final check = captureCoordinationCheck([real]);
    unregisterCoordinator(real);
    await TemplateStore(Directory(real)).scan(sweep: true, expect: check);
    expect(names(), before);
  });

  test('PageStore.deleteIfUnchanged: a lapsed check is busy and the page file stays', () async {
    final store = PageStore(Directory(real));
    final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
    await store.saveNew(page);
    final text = writePage(page);
    final before = names();
    final check = captureCoordinationCheck([real]);
    unregisterCoordinator(real);
    await expectLater(
      store.deleteIfUnchanged('p1', text, expect: check),
      throwsA(isA<StorageBusy>().having((e) => e.reason, 'reason', StorageBusyReason.coordination)),
    );
    expect(names(), before);
  });

  test('PageStore.moveTo: a lapsed check is busy and the page file stays', () async {
    final other = Directory(p('other'))..createSync();
    final from = PageStore(Directory(real));
    final to = PageStore(other);
    final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
    await from.saveNew(page);
    final before = names();
    final check = captureCoordinationCheck([real, other.path]);
    unregisterCoordinator(real);
    expect(await from.moveTo('p1', to, expect: check), MoveOutcome.busy);
    expect(names(), before);
    expect(other.listSync(), isEmpty);
  });

  test('PageStore.scan(sweep): a lapsed check puts nothing back and lists the leftover', () async {
    final store = PageStore(Directory(real));
    final page = NotedPage.create(PageMeta.create(id: 'p1', title: 'One', order: 0));
    await store.saveNew(page);
    final file = p(Directory(real).listSync().whereType<File>().single.path.split(RegExp(r'[\\/]')).last);
    File(file).renameSync('$file.1-2-3$asideSuffix');
    final before = names();
    final check = captureCoordinationCheck([real]);
    unregisterCoordinator(real);
    await PageStore(Directory(real)).scan(expect: check);
    expect(names(), before);
  });
}
