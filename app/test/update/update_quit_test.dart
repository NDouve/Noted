// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The window's close request while a setup waits, over a real notebook: what is
// left when the app stays open.
import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show NotedApp;
import 'package:noted/src/ai/ai_link_server.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/app_version.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/update/app_update.dart';
import 'package:noted/src/update/update_run.dart';
import 'package:noted_core/noted_core.dart';

import '../support/notebook_folder.dart';
import '../support/real_io.dart';
import '../support/trouble_world.dart';
import 'update_world.dart';

/// A link whose end fails, after the notebook was made ready to close.
class _FailingLink implements AiLinkServer {
  bool fails = true;

  @override
  Future<void> dispose() async {
    if (fails) throw StateError('the link');
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The app with a binder, a page to delete and an open page; a started setup
/// waits for the close.
class _Quit {
  final w = TroubleWorld();
  late final Directory dir;
  late final FakeSystem system;
  late final Notebook nb;
  late final AppUpdate update;
  late final String binder;
  late final String gone;
  late final String open;
  var asked = false;

  String get u => system.starts.single.folder;
  String? inU(String name) => readSmall(joinPath(u, name));

  static Future<_Quit> start(WidgetTester t, {AiLinkServer? link, bool ready = true}) async {
    final q = _Quit();
    q.dir = Directory.systemTemp.createTempSync('noted_update_quit');
    q.system = FakeSystem(q.dir.path);
    if (!ready) q.system.setup = null;
    Directory(q.system.programDirectory!).createSync(recursive: true);
    File(joinPath(q.system.programDirectory!, '.setup-complete')).writeAsStringSync('');
    await t.runAsync(() async {
      await q.w.init();
      q.nb = q.w.make(leaveLimit: const Duration(minutes: 10));
      await q.nb.load();
      q.gone = q.nb.currentId!;
      q.open = await q.nb.createPage();
      q.binder = (await q.nb.addBinder(q.w.other.path)).path;
      await q.nb.open(q.open);
      await q.nb.flush();
    });
    q.update = AppUpdate(
      document: FakeDocument(),
      settings: AppSettings(null),
      system: q.system,
      feed: FakeFeed(),
      close: () async => q.asked = true,
      times: const UpdateTimes(firstCheck: Duration(days: 1), every: Duration(days: 2)),
      version: () async => const AppVersion('0.1.0', '1'),
      firstFrame: () async {},
    );
    await t.pumpWidget(NotedApp(notebook: q.nb, update: q.update, aiLink: link));
    await q.update.start(afterUpdate: false);
    await q.update.checkNow();
    unawaited(q.update.update());
    await q.until(t, () => ready ? q.asked : q.system.starts.isNotEmpty);
    return q;
  }

  /// Pumps until [done]. The test clock goes far slower than real time: the exit
  /// gives a kept copy 3 seconds to go, and on the test clock a slow disk must not
  /// use them up, or a notice waits that nobody answers.
  Future<void> until(WidgetTester t, bool Function() done) async {
    final inTime = inRealTime();
    while (!done() && inTime()) {
      await pumpIoRound(t);
    }
    expect(done(), isTrue);
  }

  void draw() => nb.current!.createBoxAt(const Bounds(40, 40, 0, 0));

  int saved() => boxCount(readPage(w.pageFile(open).readAsStringSync()));

  Future<AppExitResponse> close(WidgetTester t) async =>
      (await t.runAsync<AppExitResponse>(() => t.binding.handleRequestAppExit()))!;

  /// Typing, saving and deleting work, and nothing thinks Noted is closing.
  Future<void> expectOpen(WidgetTester t) async {
    await t.runAsync(() async {
      expect(nb.binderFolderRenameReason(binder)?.text, isNot('Noted is closing.'));
      expect(nb.currentId, open);
      await nb.flush();
      final before = saved();
      draw();
      await nb.flush();
      expect(saved(), before + 1);
      final deleted = await nb.delete(gone);
      await nb.undoDelete(deleted);
      expect(w.pageFile(gone).existsSync(), isTrue);
    });
  }

  Future<void> end(WidgetTester t) async {
    // The copy kept while a save hung can still be on its way.
    await settleNotebooks(tester: t, notebooks: [nb]);
    await t.pumpWidget(const SizedBox());
    update.dispose();
    await t.runAsync(w.dispose);
    dir.deleteSync(recursive: true);
  }
}

void main() {
  testWidgets('an update that cannot go on is asked first: the delete can still be undone, and edits are saved', (t) async {
    final q = await _Quit.start(t);
    late DeletedPages deleted;
    await t.runAsync(() async {
      deleted = await q.nb.delete(q.gone);
      q.draw();
    });
    // Nothing can be written as U\closing, as on a full disk.
    Directory(joinPath(q.u, 'closing.tmp')).createSync();
    expect(await q.close(t), AppExitResponse.cancel);
    expect(q.inU('cancel'), '');
    expect(q.saved(), 0, reason: 'the notebook was not asked to close');
    expect(q.nb.isPendingDelete(deleted), isTrue);
    await t.runAsync(() => q.nb.undoDelete(deleted));
    expect(q.w.pageFile(q.gone).existsSync(), isTrue);
    await q.expectOpen(t);
    await q.end(t);
  });

  testWidgets('an update that can no longer go on after the save leaves Noted open and working', (t) async {
    final q = await _Quit.start(t);
    final attachment = File('${q.w.pages.path}/${q.gone}.assets/a.txt');
    late DeletedPages deleted;
    await t.runAsync(() async {
      attachment.createSync(recursive: true);
      deleted = await q.nb.delete(q.gone);
    });
    expect(attachment.existsSync(), isFalse);
    q.draw();
    q.w.storeFor(q.w.pages).onAttempt = () => Directory(joinPath(q.u, 'closing.tmp')).createSync();
    expect(await q.close(t), AppExitResponse.cancel);
    q.w.storeFor(q.w.pages).onAttempt = null;
    expect(q.inU('closing'), 'abort', reason: 'the first question was answered with yes');
    expect(q.inU('cancel'), '');
    expect(q.nb.isPendingDelete(deleted), isTrue);
    await t.runAsync(() => q.nb.undoDelete(deleted));
    expect(q.w.pageFile(q.gone).existsSync(), isTrue);
    expect(attachment.existsSync(), isTrue);
    await q.expectOpen(t);
    await q.end(t);
  });

  testWidgets('an exit that fails leaves Noted open and working, and the next one closes it', (t) async {
    final link = _FailingLink();
    final q = await _Quit.start(t, link: link);
    q.draw();
    expect(await q.close(t), AppExitResponse.cancel);
    expect(q.inU('cancel'), '');
    expect(q.update.state, UpdateState.failed);
    await q.expectOpen(t);
    link.fails = false;
    expect(await q.close(t), AppExitResponse.exit);
    await q.end(t);
  });

  testWidgets('a setup that gets ready while the exit saves still installs', (t) async {
    final q = await _Quit.start(t, ready: false);
    q.draw();
    final store = q.w.storeFor(q.w.pages)..stall = Completer<void>();
    AppExitResponse? response;
    unawaited(t.binding.handleRequestAppExit().then((r) => response = r));
    await q.until(t, () => store.attempts > 0);
    writeWhole(joinPath(q.u, 'ready'), 'ok');
    await q.until(t, () => q.update.state == UpdateState.restarting);
    store.stall!.complete();
    await q.until(t, () => response != null);
    expect(response, AppExitResponse.exit);
    expect(q.inU('closing'), 'install');
    expect(q.inU('cancel'), isNull);
    await q.end(t);
  });
}
