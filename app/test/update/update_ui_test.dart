// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The Update button, Help's answers, the Settings row, the failure's snack
// bar and the normal exit, in the app window.
import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show NotedApp;
import 'package:noted/src/ai/ai_running_lock.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/app_version.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted/src/update/app_update.dart';
import 'package:noted/src/update/old_copies_run.dart';
import 'package:noted/src/update/update_run.dart';
import 'package:noted/src/update/update_ui.dart';
import 'package:noted_core/noted_core.dart' show Bounds;

import '../support/shell_world.dart';
import '../support/trouble_world.dart';
import 'update_world.dart';

const button = ValueKey('update-button');

class Fixture {
  late final Directory dir;
  late final FakeSystem system;
  final feed = FakeFeed();
  final document = FakeDocument();
  late AppUpdate update;
  late ShellWorld shell;
  Future<void> Function()? onClose;
  int closes = 0;

  String? inU(String name) => readSmall(joinPath(system.starts.last.folder, name));

  /// The app with its updater started; [offered] after "a check found build 2".
  static Future<Fixture> open(
    WidgetTester t, {
    bool installed = true,
    bool offered = true,
    Size size = const Size(1280, 800),
    OldCopiesScript? script,
  }) async {
    final f = Fixture();
    f.dir = Directory.systemTemp.createTempSync('noted_update_ui');
    f.system = FakeSystem(f.dir.path);
    Directory(f.system.programDirectory!).createSync(recursive: true);
    if (installed) File(joinPath(f.system.programDirectory!, '.setup-complete')).writeAsStringSync('');
    f.shell = await ShellWorld.open(
      t,
      size: size,
      update: (nb, settings) => f.update = AppUpdate(
        oldCopiesScript: script,
        document: f.document,
        settings: settings,
        system: f.system,
        feed: f.feed,
        close: () async {
          f.closes++;
          await f.onClose?.call();
        },
        times: const UpdateTimes(firstCheck: Duration(days: 1), every: Duration(days: 2)),
        version: () async => const AppVersion('0.1.0', '1'),
        firstFrame: () async {},
      ),
    );
    await f.update.start(afterUpdate: false);
    if (offered) await f.update.checkNow();
    await t.pump();
    return f;
  }

  /// Pumps until [done].
  Future<void> until(WidgetTester t, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      // no-fixed-wait: one step of the poll, in the real time files need; the expect comes after the loop.
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 5)));
      await t.pump(const Duration(milliseconds: 100));
    }
    expect(done(), isTrue);
  }

  Future<void> close(WidgetTester t) async {
    await shell.close(t);
    update.dispose();
    dir.deleteSync(recursive: true);
  }
}

void main() {
  testWidgets('no button without a newer version, nor in a copy that cannot update', (t) async {
    for (final installed in [true, false]) {
      final f = await Fixture.open(t, installed: installed, offered: false);
      f.feed.nothing = true;
      await f.update.checkNow();
      await t.pump();
      expect(find.byKey(button), findsNothing);
      await f.close(t);
    }
  });

  testWidgets('the button is left of Details, in both themes, at 200% text, without taking focus', (t) async {
    for (final (theme, size, scale) in [
      (ThemeSetting.light, const Size(1280, 800), 2.0),
      (ThemeSetting.dark, const Size(1280, 800), 2.0),
      // At 200% a narrow bar is full before the button: not checked there.
      (ThemeSetting.dark, const Size(640, 800), 1.0),
    ]) {
      t.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
      final f = await Fixture.open(t, offered: false, size: size);
      f.shell.settings.theme = theme;
      await t.pumpAndSettle();
      final focus = FocusManager.instance.primaryFocus;
      await f.update.checkNow();
      await t.pump();
      expect(FocusManager.instance.primaryFocus, focus);
      expect(find.byType(Dialog), findsNothing);
      expect(find.text('Update'), findsOneWidget);
      final box = t.getRect(find.byKey(button));
      expect(box.right, lessThanOrEqualTo(size.width));
      final details = find.byKey(const ValueKey('details-toggle'));
      if (details.evaluate().isNotEmpty) expect(box.right, lessThanOrEqualTo(t.getRect(details).left));
      expect(t.takeException(), isNull);
      await f.close(t);
    }
  });

  testWidgets('the keyboard reaches the button, and it reads the progress and is off', (t) async {
    final f = await Fixture.open(t);
    f.feed.hold = Completer<void>();
    f.system.setup = (folder, _) => writeWhole(joinPath(folder, 'ready'), 'ok');
    await t.sendKeyEvent(LogicalKeyboardKey.f10);
    await t.pumpAndSettle();
    bool onButton() {
      final context = FocusManager.instance.primaryFocus?.context;
      return context != null && context.findAncestorWidgetOfExactType<TextButton>()?.key == button;
    }

    for (var i = 0; i < 8 && !onButton(); i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
    }
    expect(onButton(), isTrue);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pump();
    await t.pump();
    expect(find.text('Downloading 40%'), findsOneWidget);
    expect(t.widget<TextButton>(find.byKey(button)).onPressed, isNull);
    f.feed.hold!.complete();
    await f.until(t, () => f.update.state == UpdateState.restarting);
    await t.pump();
    expect(find.text('Restarting'), findsOneWidget);
    expect(t.widget<TextButton>(find.byKey(button)).onPressed, isNull);
    expect(f.closes, 1);
    // Ends the watch on the close request.
    f.update.exitStarted();
    await f.close(t);
  });

  testWidgets('a failure is one sentence in a snack bar, and the button is back', (t) async {
    final f = await Fixture.open(t);
    f.document.saved = false;
    await t.tap(find.byKey(button));
    await f.until(t, () => f.update.state == UpdateState.failed);
    await t.pump();
    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.text("Not updated: some of your changes aren't saved yet."),
      ),
      findsOneWidget,
    );
    expect(t.widget<TextButton>(find.byKey(button)).onPressed, isNotNull);
    await f.close(t);
  });

  testWidgets('the window close that follows tells the setup to install', (t) async {
    final f = await Fixture.open(t);
    AppExitResponse? response;
    f.onClose = () async {
      response = await t.binding.handleRequestAppExit();
    };
    await t.tap(find.byKey(button));
    await f.until(t, () => response != null);
    expect(response, AppExitResponse.exit);
    expect(f.inU('closing'), 'install');
    expect(f.inU('cancel'), isNull);
    await f.close(t);
  });

  testWidgets('a quit the user cancels leaves Noted open and tells the setup to stop', (t) async {
    final dir = Directory.systemTemp.createTempSync('noted_update_cancel');
    final system = FakeSystem(dir.path);
    Directory(system.programDirectory!).createSync(recursive: true);
    File(joinPath(system.programDirectory!, '.setup-complete')).writeAsStringSync('');
    final w = TroubleWorld();
    late Notebook nb;
    await t.runAsync(() async {
      await w.init();
      nb = w.make();
      await w.editedPage(nb);
      await nb.flush();
    });
    late AppUpdate update;
    var asked = false;
    update = AppUpdate(
      document: FakeDocument(),
      settings: AppSettings(null),
      system: system,
      feed: FakeFeed(),
      close: () async => asked = true,
      times: const UpdateTimes(firstCheck: Duration(days: 1), every: Duration(days: 2)),
      version: () async => const AppVersion('0.1.0', '1'),
      firstFrame: () async {},
    );
    await t.pumpWidget(NotedApp(notebook: nb, update: update));
    await update.start(afterUpdate: false);
    await update.checkNow();
    unawaited(update.update());
    for (var i = 0; i < 100 && !asked; i++) {
      await t.pump(const Duration(milliseconds: 50));
    }
    expect(asked, isTrue);
    // By the time of the close, a change can no longer be saved anywhere.
    await t.runAsync(() async {
      if (w.rec.existsSync()) w.rec.deleteSync(recursive: true);
      await w.rec.parent.create(recursive: true);
      File(w.rec.path).writeAsStringSync('in the way');
      w.storeFor(w.pages).failWith = accessDenied();
      nb.current!.createBoxAt(const Bounds(90, 90, 0, 0));
      await nb.flush();
    });
    nb.questioner = (_, _) async => false;
    var response = AppExitResponse.exit;
    await t.runAsync(() async => response = await t.binding.handleRequestAppExit());
    expect(response, AppExitResponse.cancel);
    final u = system.starts.single.folder;
    expect(readSmall(joinPath(u, 'cancel')), '');
    expect(readSmall(joinPath(u, 'closing')), 'abort', reason: 'said before the save, and cancel goes first');
    expect(update.state, UpdateState.failed);
    await t.pumpWidget(const SizedBox());
    update.dispose();
    await t.runAsync(w.dispose);
    dir.deleteSync(recursive: true);
  });

  testWidgets('a setup that cannot be told keeps Noted open, with nothing ended yet', (t) async {
    final f = await Fixture.open(t);
    final lock = AiRunningLock(f.dir);
    expect(lock.acquire(tries: 1), isTrue);
    await t.pumpWidget(NotedApp(notebook: f.shell.nb, settings: f.shell.settings, update: f.update, runningLock: lock));
    await t.pump();
    AppExitResponse? response;
    f.onClose = () async {
      // Nothing can be written as U\closing, as on a full disk.
      Directory(joinPath(f.system.starts.last.folder, 'closing.tmp')).createSync();
      response = await t.binding.handleRequestAppExit();
    };
    await t.tap(find.byKey(button));
    await f.until(t, () => response != null);
    expect(response, AppExitResponse.cancel);
    expect(lock.held, isTrue);
    expect(f.inU('cancel'), '');
    expect((f.update.state, f.update.message), (UpdateState.failed, "Not updated: Noted couldn't write to the disk."));
    lock.release();
    await f.close(t);
  });

  testWidgets('a second close request during the exit does not call the update off', (t) async {
    final f = await Fixture.open(t);
    final answers = <(int, AppExitResponse)>[];
    f.onClose = () async {
      unawaited(t.binding.handleRequestAppExit().then((r) => answers.add((1, r))));
      unawaited(t.binding.handleRequestAppExit().then((r) => answers.add((2, r))));
    };
    await t.tap(find.byKey(button));
    await f.until(t, () => answers.length == 2);
    expect(answers, [(2, AppExitResponse.cancel), (1, AppExitResponse.exit)]);
    expect(f.inU('closing'), 'install');
    expect(f.inU('cancel'), isNull);
    expect(f.update.state, UpdateState.restarting);
    await f.close(t);
  });

  testWidgets('an exit question that stays open does not call the update off', (t) async {
    final f = await Fixture.open(t);
    // The close request arrives, and the app's question is left open.
    f.onClose = () async => f.update.exitStarted();
    await t.tap(find.byKey(button));
    await f.until(t, () => f.closes == 1);
    // Past the 10 s watch on the close request, by the test's clock.
    await t.pump(const Duration(seconds: 11));
    expect(f.update.state, UpdateState.restarting);
    expect(f.inU('cancel'), isNull);
    await f.close(t);
  });

  Future<void> help(WidgetTester t) async {
    await t.tap(find.byKey(const ValueKey('menu-top-Help')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('menu-app.help.checkForUpdates')));
    await t.pumpAndSettle();
  }

  String answer(WidgetTester t) => t.widget<Text>(find.byKey(const ValueKey('update-check-answer'))).data!;

  testWidgets('Help answers: newer found, none newer, could not check', (t) async {
    final f = await Fixture.open(t, offered: false);
    await help(t);
    expect(answer(t), 'Version 0.1.0 (build 2) is available. Use the Update button at the top of the window.');
    await t.tap(find.byKey(const ValueKey('update-check-close')));
    await t.pumpAndSettle();
    f.feed.nothing = true;
    await help(t);
    expect(answer(t), 'You have version 0.1.0 (build 1). No newer version was found on GitHub.');
    await t.tap(find.byKey(const ValueKey('update-check-close')));
    await t.pumpAndSettle();
    f.feed.error = const FileSystemException('offline');
    await help(t);
    expect(answer(t), "Couldn't check for updates. Try again later.");
    await f.close(t);
  });

  testWidgets('Help in a copy that cannot update links to the releases page', (t) async {
    final f = await Fixture.open(t, installed: false, offered: false);
    await help(t);
    expect(answer(t), "This copy of Noted can't update itself. Get the installer from the releases page.");
    expect(find.text('https://github.com/NDouve/noted/releases'), findsOneWidget);
    expect(find.byKey(const ValueKey('update-check-releases')), findsOneWidget);
    await f.close(t);
  });

  testWidgets('the releases button opens the page', (t) async {
    final f = await Fixture.open(t, installed: false, offered: false);
    final opened = <Uri>[];
    unawaited(
      showUpdateCheck(
        t.element(find.byKey(const ValueKey('menu-top-Help'))),
        f.update,
        launch: (u) async {
          opened.add(u);
          return true;
        },
      ),
    );
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('update-check-releases')));
    expect(opened, [Uri.parse('https://github.com/NDouve/noted/releases')]);
    await f.close(t);
  });

  testWidgets('a copy that cannot update has no update row', (t) async {
    final f = await Fixture.open(t, installed: false, offered: false);
    await t.tap(find.byKey(const ValueKey('settings-menu')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('settings-check-updates')), findsNothing);
    await f.close(t);
  });
}
