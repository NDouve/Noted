// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/save_trouble.dart';
import 'package:noted_core/noted_core.dart';

import 'support/real_io.dart';
import 'support/same_path.dart';
import 'support/trouble_world.dart';

// The user types while the save of the page can't get its turn, or its look at the
// page's file does not return: recovery holds the edits before long, and the bar
// says that the page isn't saved, until a save lands.
void main() {
  late TroubleWorld w;
  late Notebook nb;
  late String id;
  late Completer<void> returns;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
    returns = Completer<void>();
    nb = w.make(saveDelay: const Duration(milliseconds: 50));
    id = await w.editedPage(nb);
    await nb.flush();
  });
  tearDown(() async {
    if (!returns.isCompleted) returns.complete();
    await w.dispose();
  });

  void type(String title) => nb.current!.updateMeta(nb.current!.page.meta.withTitle(title));
  // An entry is set aside for a moment while it changes, so a read of it can fail.
  bool kept(String title) => w.recFiles().any((f) {
    try {
      return f.readAsStringSync().contains(title);
    } on Object {
      return false;
    }
  });
  // The page file is briefly absent while it is replaced; Windows refuses the read as it is renamed.
  String titleInFile() {
    try {
      return readPage(w.pageFile(id).readAsStringSync()).meta.title;
    } on PathNotFoundException {
      return '';
    } on PathAccessException {
      return '';
    }
  }

  final hangs = <String, void Function()>{
    'a job before the save': () => unawaited(nb.runOnChainForTest(() => returns.future)),
    'the save\'s look at the page file': () => nb.syncHook = (point, path) => point == 'check-start' && samePath(path, w.pageFile(id).path) ? returns.future : Future.value(),
  };
  for (final MapEntry(key: what, value: hang) in hangs.entries) {
    test('$what does not return: the edits are kept, and later ones, with the usual bar; they land once it does', () async {
      hang();
      type('First words');
      await realIoUntil(() => kept('First words'), 'the edits to be kept');
      await realIoUntil(() => nb.trouble.isTrouble, 'the bar');
      expect((nb.trouble.kind, nb.trouble.pageId, nb.trouble.reason), (TroubleKind.failing, id, "the drive isn't responding"));
      type('Later words');
      await realIoUntil(() => kept('Later words'), 'the later edits', limit: const Duration(milliseconds: 500));
      expect(w.recFiles(), hasLength(1));
      expect(titleInFile(), isNot(contains('words')), reason: 'set-up');
      returns.complete();
      await realIoUntil(() => !nb.trouble.isTrouble && nb.inFlightForTest == null, 'the save');
      expect(titleInFile(), 'Later words');
      expect(w.recFiles(), isEmpty);
    });

    test('$what does not return, and the app is killed: the next start has the edits', () async {
      hang();
      type('First words');
      await realIoUntil(() => kept('First words') && nb.trouble.isTrouble, 'the edits to be kept');
      w.crash(nb);
      final next = w.make();
      await next.load();
      await next.open(id);
      expect(next.current!.page.meta.title, 'First words');
    });
  }

  test('a job that is only slow: no recovery file, and no bar', () async {
    var writes = 0;
    nb.recoveryStoreForTest!.hook = (point) async {
      if (point == 'write') writes++;
    };
    final bars = <TroubleKind>{};
    nb.addListener(() => bars.add(nb.trouble.kind));
    unawaited(nb.runOnChainForTest(() => returns.future));
    type('First words');
    // no-fixed-wait: a slow job, still under the time a save may take
    await Future<void>.delayed(const Duration(milliseconds: 1500));
    returns.complete();
    await realIoUntil(() => titleInFile() == 'First words' && nb.inFlightForTest == null, 'the save');
    // Past the time at which the edits would have been kept.
    await Future<void>.delayed(const Duration(seconds: 2));
    expect(writes, 0);
    expect(bars.difference({TroubleKind.saved}), isEmpty);
  });

  test('the save lands while its edits are being kept: they do not stay kept', () async {
    final reached = Completer<void>(), goOn = Completer<void>();
    nb.recoveryStoreForTest!.hook = (point) async {
      if (point != 'write' || reached.isCompleted) return;
      reached.complete();
      await goOn.future;
    };
    unawaited(nb.runOnChainForTest(() => returns.future));
    type('First words');
    await reached.future;
    returns.complete();
    await realIoUntil(() => titleInFile() == 'First words', 'the save');
    goOn.complete();
    await realIoUntil(() => nb.inFlightForTest == null, 'the keep');
    expect(w.recFiles(), isEmpty);
    expect(nb.trouble.isTrouble, isFalse);
  });

  test('a slow write finds another version, and the look at that one does not return: the edits are kept', () async {
    final store = w.storeFor(w.pages);
    final gate = store.stall = Completer<void>();
    type('First words');
    // no-fixed-wait: the write outlasts the time a save may take
    await Future<void>.delayed(const Duration(milliseconds: 3500));
    expect(titleInFile(), isNot('First words'), reason: 'set-up: the write is under way');
    final file = w.pageFile(id);
    final page = readPage(file.readAsStringSync());
    file.writeAsStringSync(writePage(page.withMeta(page.meta.withOrder(7))));
    nb.syncHook = (point, path) => point == 'check-start' && samePath(path, file.path) ? returns.future : Future.value();
    store.stall = null;
    gate.complete();
    await realIoUntil(() => kept('First words') && nb.trouble.isTrouble, 'the edits to be kept');
    nb.syncHook = null;
    returns.complete();
    await realIoUntil(() => !nb.trouble.isTrouble && nb.inFlightForTest == null, 'the save');
    expect((titleInFile(), readPage(file.readAsStringSync()).meta.order), ('First words', 7));
    expect(w.recFiles(), isEmpty);
  });

  test('recovery can not be written either: the page says so', () async {
    nb.recoveryStoreForTest!.hook = (point) async {
      if (point == 'write') throw accessDenied();
    };
    unawaited(nb.runOnChainForTest(() => returns.future));
    type('First words');
    await realIoUntil(() => nb.trouble.kind == TroubleKind.recoveryFailing, 'the bar');
    returns.complete();
    await realIoUntil(() => !nb.trouble.isTrouble, 'the save');
    expect(titleInFile(), 'First words');
  });
}
