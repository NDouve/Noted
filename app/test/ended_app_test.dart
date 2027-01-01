// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// A test that ends Noted and puts the disk back: what the ended Noted still does comes
// first, or the test fails and says what it was.

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/recovery_store.dart';
import 'package:noted_core/noted_core.dart';

import 'support/ended_app.dart';
import 'support/io_trace.dart';
import 'support/same_path.dart';
import 'support/trouble_world.dart';

// The file being written, which Windows doesn't let anyone delete meanwhile.
base class _Open extends IOOverrides {
  String? path;

  @override
  File createFile(String path) => _OpenFile(super.createFile(path), this);
}

class _OpenFile extends TracingFile {
  _OpenFile(File real, this._of) : super(real, IoTrace());
  final _Open _of;

  @override
  void deleteSync({bool recursive = false}) {
    if (_of.path case final open? when samePath(path, open)) {
      throw PathAccessException(
        path,
        const OSError('The process cannot access the file', 32),
        'Cannot delete file',
      );
    }
    super.deleteSync(recursive: recursive);
  }
}

void main() {
  late TroubleWorld w;
  late Notebook nb;
  late Completer<void> gate;

  setUp(() async {
    w = TroubleWorld();
    await w.init();
    nb = w.make();
    await nb.load();
    await nb.flush();
    await until(() => nb.inFlightForTest == null, what: 'the start to end');
    gate = Completer<void>();
  });
  tearDown(() async {
    if (!gate.isCompleted) gate.complete();
    await endedWork(nb);
    await w.dispose();
  });

  Map<String, List<int>> disk() => {
    for (final f in w.rec.listSync().whereType<File>())
      f.path: f.readAsBytesSync(),
  };

  // Noted ends in the middle of a job on its recovery folder, which goes on at [gate].
  Future<Map<String, List<int>>> endedInJob(_Open io) async {
    final entry = File('${w.rec.path}/kept.entry')
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('as it was');
    final files = disk();
    final tmp = File('${entry.path}.1-1.tmp');
    final begun = Completer<void>();
    unawaited(
      nb.recoveryStoreForTest!.transaction((_) async {
        tmp.writeAsStringSync('half');
        io.path = tmp.path;
        begun.complete();
        await gate.future;
        io.path = null;
        tmp.renameSync(entry.path);
        File('${w.rec.path}/new.entry').writeAsStringSync('new');
      }),
    );
    await begun.future;
    w.crash(nb);
    expect(
      nb.inFlightForTest,
      isNull,
      reason: 'set-up: only recovery knows of it',
    );
    return files;
  }

  test('the disk is put back after a job on the recovery folder that the ended Noted had begun', () async {
    final io = _Open();
    await IOOverrides.runWithIOOverrides(() async {
      final files = await endedInJob(io);
      Timer(const Duration(milliseconds: 50), gate.complete);
      await putDiskBack(files, [w.rec], nb: nb);
      expect(gate.isCompleted, isTrue);
      expect(disk(), files);
      await endedWork(nb);
      expect(disk(), files, reason: 'nothing comes after it');
    }, io);
  });

  test('a job that does not end fails, and is named', () async {
    final io = _Open();
    await IOOverrides.runWithIOOverrides(() async {
      final files = await endedInJob(io);
      await expectLater(
        endedWork(nb, limit: const Duration(milliseconds: 50)),
        throwsA(
          isA<TestFailure>().having(
            (e) => e.message,
            'message',
            contains('a job on the recovery folder'),
          ),
        ),
      );
      expect(disk(), isNot(files));
    }, io);
  });

  test(
    'a save that the ended Noted had begun is waited for, and named',
    () async {
      final store = w.storeFor(w.pages);
      final page = w.pageFile(nb.currentId!);
      nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));
      store.stall = gate;
      unawaited(nb.flush().then<void>((_) {}, onError: (Object _) {}));
      final before = page.readAsBytesSync();
      w.crash(nb);
      await expectLater(
        endedWork(nb, limit: const Duration(milliseconds: 50)),
        throwsA(
          isA<TestFailure>().having(
            (e) => e.message,
            'message',
            contains('save of page'),
          ),
        ),
      );
      Timer(const Duration(milliseconds: 50), gate.complete);
      await putDiskBack({page.path: before}, [w.pages], nb: nb);
      await endedWork(nb);
      expect(page.readAsBytesSync(), before);
    },
  );

  test('an entry that is set aside while a mark is written into it is still there', () async {
    final rec = nb.recoveryStoreForTest!;
    final page = NotedPage.create(PageMeta.create(id: 'eeeeeeeeeeeeeeee', title: 'Kept words', order: 0));
    final entry = await rec.write(folder: w.other.path, page: page, baseText: null, time: DateTime.now());
    final seen = <(bool, List<String>)>[];
    debugAfterMoveAside = (_) async => seen.add((entry.file.existsSync(), w.keptTexts()));
    addTearDown(() => debugAfterMoveAside = null);
    await rec.transaction((tx) => tx.mark(entry, const RecoveryLanded.done()));
    expect(seen, hasLength(1), reason: 'set-up');
    expect(seen.single.$1, isFalse, reason: 'set-up');
    expect(seen.single.$2.single, contains('Kept words'));
    expect(w.keptTexts(), hasLength(1));
  });

  test('a replay by the open of its page that the ended Noted had begun is waited for, and named', () async {
    final id = nb.currentId!, page = w.pageFile(id);
    await nb.createPage();
    await until(() => nb.inFlightForTest == null, what: 'the new page to be saved');
    final before = page.readAsStringSync(), base = readPage(before);
    await nb.recoveryStoreForTest!.write(folder: w.pages.path, page: base.withMeta(base.meta.withTitle('Kept')), baseText: before, time: DateTime.now());
    final begun = Completer<void>();
    nb.syncHook = (point, path) async {
      if (point != 'recover-reread' || !samePath(path, page.path)) return;
      if (!begun.isCompleted) begun.complete();
      await gate.future;
    };
    unawaited(nb.open(id).then<void>((_) {}, onError: (Object _) {}));
    await begun.future.timeout(const Duration(seconds: 10));
    w.crash(nb);
    await expectLater(
      endedWork(nb, limit: const Duration(milliseconds: 50)),
      throwsA(isA<TestFailure>().having((e) => e.message, 'message', contains('replayPage'))),
    );
  });
}
