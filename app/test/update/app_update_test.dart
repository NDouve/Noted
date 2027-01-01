// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The click's order, every step that can fail, the hand-over around the exit,
// and the start afterwards.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/app_version.dart';
import 'package:noted/src/update/app_update.dart';
import 'package:noted/src/update/update_feed.dart';
import 'package:noted/src/update/update_file.dart';
import 'package:noted/src/update/update_run.dart';
import 'package:noted/src/update/update_test_hook.dart';

import '../support/real_io.dart';
import 'update_world.dart';

const String unsaved = "Not updated: some of your changes aren't saved yet.";

// Counts the times the switch is asked for.
class _AskedSettings extends AppSettings {
  _AskedSettings(super.file);

  int asked = 0;

  @override
  bool get checkForUpdates {
    asked++;
    return super.checkForUpdates;
  }
}

class _CountingFeed extends FakeFeed {
  int finds = 0;

  @override
  Future<UpdateOffer?> find(UpdateVersion installed) {
    finds++;
    return super.find(installed);
  }
}

void main() {
  late UpdateWorld w;
  setUp(() async => w = await UpdateWorld.create());
  tearDown(() => w.dispose());

  AppUpdate update() => w.update;

  // Nothing changed: still open, no close asked for, no return.json.
  void stayed(String message) {
    expect((update().state, update().message), (UpdateState.failed, message));
    expect(update().takeNotice(), message);
    expect(update().takeNotice(), isNull, reason: 'shown once');
    expect(update().offered, isNotNull, reason: 'the button is back');
    expect(w.closes, 0);
    expect(w.inR('return.json').existsSync(), isFalse);
  }

  // The exit as main.dart runs it.
  Future<void> exit() async {
    update().exitStarted();
    expect(update().mayExit(), isTrue);
    await update().beforeExit();
  }

  test('a copy the installer did not make offers nothing and does not look', () async {
    w.inA('.setup-complete').deleteSync();
    await w.github.publish(2);
    await update().start(afterUpdate: false);
    expect(update().canUpdate, isFalse);
    expect(await update().checkNow(), UpdateAnswer.cannot);
    expect(w.github.requests, isEmpty);
  });

  test('the click saves, writes return.json, starts the setup and asks to close', () async {
    await w.offer();
    w.onClose = exit;
    await update().update();
    expect(w.document.calls, ['commitAndFlush', 'allSaved', 'allSaved']);
    expect(w.closes, 1);
    expect(update().state, UpdateState.restarting);
    expect(jsonDecode(w.inR('return.json').readAsStringSync()), {
      'page': 'page-1',
      'from': '0.1.0-build1',
      'to': '0.1.0-build2',
    });
    expect(w.inU('closing'), 'install');
    expect(w.inU('cancel'), isNull);
    expect(File(joinPath(w.u, 'setup.exe')).readAsBytesSync(), w.github.setup);
    expect(w.system.starts.single.line, contains('/NOTEDPID=4242'));
  });

  test('a shown cover is written in place of the page', () async {
    await w.offer();
    w.document.coverPath = r'C:\binders\Work';
    await update().update();
    expect(jsonDecode(w.inR('return.json').readAsStringSync())['cover'], r'C:\binders\Work');
  });

  test('the update file that no longer passes its check stops the click', () async {
    await w.offer();
    w.github.files['/d/v0.1.0-build2/$updateFileName'] = [...w.github.files['/d/v0.1.0-build2/$updateFileName']!, 32];
    await update().update();
    stayed("Not updated: the download didn't pass its check.");
    expect(w.system.starts, isEmpty);
  });

  test('offline at the click stops it', () async {
    await w.offer();
    await w.github.stop();
    await update().update();
    stayed("Not updated: the update couldn't be downloaded.");
  });

  test('a folder that cannot be made stops it', () async {
    await w.offer();
    Directory(w.r).deleteSync(recursive: true);
    File(w.r).writeAsStringSync('');
    await update().update();
    expect(update().message, "Not updated: Noted couldn't prepare the update.");
    expect(w.closes, 0);
  });

  test('a download that fails stops it and leaves no setup', () async {
    await w.offer();
    w.github.files['/d/v0.1.0-build2/Noted-setup-0.1.0-build2.exe'] = [1, 2, 3];
    await update().update();
    stayed("Not updated: the update couldn't be downloaded.");
    expect(Directory(w.r).listSync(recursive: true).whereType<File>(), isEmpty);
  });

  test('something unsaved stops it before anything is started', () async {
    await w.offer();
    w.document.saved = false;
    await update().update();
    stayed(unsaved);
    expect(w.system.starts, isEmpty);
  });

  test('a save that throws stops it', () async {
    await w.offer();
    w.document.flushError = const FileSystemException('disk');
    await update().update();
    stayed("Not updated: Noted couldn't prepare the update.");
  });

  test('a setup changed on disk is not started', () async {
    await w.offer();
    w.system.beforeHold = (path) => File(path).writeAsStringSync('other');
    await update().update();
    stayed("Not updated: the download didn't pass its check.");
    expect(w.system.starts, isEmpty);
  });

  test('a setup Windows refuses to start stops it', () async {
    await w.offer();
    w.system.refuseStart = true;
    await update().update();
    stayed("Not updated: Windows didn't let the new version's setup run.");
  });

  group('the checked setup is held while it runs, and let go once', () {
    (int, int) releases() => (w.system.held.last.releases, w.system.processes.last.releases);

    test('after it ended by itself', () async {
      await w.offer();
      await update().update();
      expect(update().state, UpdateState.restarting);
      expect(releases(), (0, 0));
      w.system.processes.last.ended = true;
      await realIoUntil(() => w.system.held.last.released, 'the hold is let go');
      update().exitStarted();
      update().exitCancelled();
      expect(releases(), (1, 1));
    });

    test('after a cancel, not before it has ended', () async {
      await w.offer();
      w.onClose = () async {
        update().exitStarted();
        update().exitCancelled();
      };
      await update().update();
      expect(w.inU('cancel'), '');
      final (held, process) = (w.system.held.last, w.system.processes.last);
      expect(releases(), (0, 0));
      // Another attempt runs while the first setup still does.
      await update().update();
      w.system.processes.last.ended = true;
      await realIoUntil(() => w.system.held.last.released, 'the second hold is let go');
      expect((held.releases, process.releases), (0, 0), reason: 'the first still runs');
      process.ended = true;
      await realIoUntil(() => held.released, 'the first hold is let go');
      expect((held.releases, process.releases), (1, 1));
      expect(releases(), (1, 1));
    });

    test('after a failed start', () async {
      await w.offer();
      w.system.refuseStart = true;
      await update().update();
      expect(w.system.held.single.releases, 1);
      expect(w.system.processes, isEmpty);
    });
  });

  test('a setup that ends without ready stops it and is told to cancel', () async {
    await w.offer();
    w.system.setup = (_, process) => process.ended = true;
    await update().update();
    stayed("Not updated: Windows didn't let the new version's setup run.");
    expect(w.inU('cancel'), '');
  });

  test('each refusal in ready is one sentence, and cancel is written', () async {
    await w.offer();
    for (final (code, message) in [
      ('busy-window', 'Not updated: another Noted window is open.'),
      ('busy-server', "Not updated: the AI server is using Noted's files."),
      ('busy-setup', 'Not updated: another Noted setup is running.'),
      ('refused', "Not updated: Noted couldn't prepare the update."),
    ]) {
      w.system.setup = (folder, _) => writeWhole(joinPath(folder, 'ready'), code);
      await update().update();
      stayed(message);
      expect(w.inU('cancel'), '', reason: code);
    }
  });

  test('a setup that says nothing is given up after the time limit', () async {
    final slow = await UpdateWorld.create(
      times: const UpdateTimes(
        firstCheck: Duration(days: 1),
        ready: Duration(milliseconds: 5),
        readyPoll: Duration(milliseconds: 1),
      ),
    );
    addTearDown(slow.dispose);
    await slow.offer();
    slow.system.setup = null;
    await slow.update.update();
    expect(slow.update.message, "Not updated: Windows didn't let the new version's setup run.");
    expect(slow.inU('cancel'), '');
  });

  test('a close request that throws cancels the setup', () async {
    await w.offer();
    w.onClose = () async => throw StateError('no window');
    await update().update();
    expect(update().state, UpdateState.failed);
    expect(w.inU('cancel'), '');
  });

  test('a close that never reaches the app cancels the setup', () async {
    final stuck = await UpdateWorld.create(
      times: const UpdateTimes(
        firstCheck: Duration(days: 1),
        readyPoll: Duration(milliseconds: 1),
        close: Duration(milliseconds: 1),
      ),
    );
    addTearDown(stuck.dispose);
    await stuck.offer();
    await stuck.update.update();
    await realIoUntil(() => stuck.update.state == UpdateState.failed, 'the watch gives up');
    expect(stuck.update.message, "Not updated: Noted didn't close.");
    expect(stuck.inU('cancel'), '');
  });

  test('choosing to stay cancels the setup', () async {
    await w.offer();
    w.onClose = () async {
      update().exitStarted();
      update().exitCancelled();
    };
    await update().update();
    expect((update().state, update().message), (UpdateState.failed, unsaved));
    expect(w.inU('cancel'), '');
    expect(w.inU('closing'), isNull);
    expect(w.inR('return.json').existsSync(), isFalse);
  });

  test('of two exits, one that is cancelled leaves the hand-over to the other', () async {
    await w.offer();
    w.onClose = () async {
      update().exitStarted();
      update().exitStarted(); // a second close while the question is open
      update().exitCancelled();
      expect(w.inU('cancel'), isNull);
      expect(update().state, UpdateState.restarting);
      await update().beforeExit();
    };
    await update().update();
    expect(w.inU('closing'), 'install');
    expect(w.inU('cancel'), isNull);
  });

  test('two exits that are both cancelled call the update off', () async {
    await w.offer();
    w.onClose = () async {
      update().exitStarted();
      update().exitStarted();
      update().exitCancelled();
      update().exitCancelled();
    };
    await update().update();
    expect((update().state, update().message), (UpdateState.failed, unsaved));
    expect(w.inU('cancel'), '');
  });

  test('an exit with no setup waiting is never refused', () async {
    expect(update().mayExit(), isTrue);
    await w.offer();
    expect(update().mayExit(), isTrue);
    w.document.saved = false;
    await update().update();
    expect(update().mayExit(), isTrue);
  });

  test('when only the last write fails, abort stands', () async {
    await w.offer();
    w.onClose = () async {
      update().exitStarted();
      expect(update().mayExit(), isTrue);
      expect(w.inU('closing'), 'abort');
      Directory(joinPath(w.u, 'closing.tmp')).createSync();
      await update().beforeExit();
    };
    await update().update();
    expect(w.inU('closing'), 'abort');
    expect(w.inU('cancel'), isNull);
  });

  test('a download that takes longer than its limit in all is not downloaded', () async {
    for (final path in ['/d/v0.1.0-build2/$updateFileName', '/d/v0.1.0-build2/Noted-setup-0.1.0-build2.exe']) {
      final slow = await UpdateWorld.create(
        deadline: const Duration(seconds: 1),
        setupDeadline: const Duration(seconds: 1),
      );
      addTearDown(slow.dispose);
      await slow.offer();
      slow.github.trickle(path);
      await slow.update.update();
      expect(slow.update.message, "Not updated: the update couldn't be downloaded.", reason: path);
    }
  });

  test('something typed since the look tells the setup to abort', () async {
    await w.offer();
    w.onClose = () async {
      w.document.saved = false;
      await exit();
    };
    await update().update();
    expect(w.inU('closing'), 'abort');
    expect(w.inR('return.json').existsSync(), isTrue, reason: 'the old Noted reopens the page');
  });

  test('closing the window while the setup is awaited cancels it', () async {
    await w.offer();
    // The request arrives while `ready` is awaited.
    w.system.setup = (_, _) => Future<void>(exit);
    await update().update();
    await realIoUntil(() => w.inU('cancel') == '', 'cancel is written');
    expect(w.inU('closing'), isNull);
    expect(w.closes, 0);
  });

  test('a window being closed during the download starts no setup', () async {
    await w.offer();
    update().addListener(() {
      if (update().percent == 100) update().exitStarted();
    });
    await update().update();
    expect(w.system.starts, isEmpty);
    expect(w.closes, 0);
  });

  test('after an update the page or cover is shown, then the trial and return.json go', () async {
    for (final (json, shown) in [
      ('{"page":"p9"}', 'show page=p9 cover=null'),
      ('{"cover":"/b"}', 'show page=null cover=/b'),
    ]) {
      final after = await UpdateWorld.create();
      addTearDown(after.dispose);
      after.inR('return.json').writeAsStringSync(json);
      after.inA('.update-trial').writeAsStringSync('0.1.0.1');
      expect(after.update.started, isFalse);
      await after.update.start(afterUpdate: true);
      expect(after.document.calls, [shown]);
      expect(after.update.started, isTrue);
      expect(after.inA('.update-trial').existsSync(), isFalse);
      expect(after.inR('return.json').existsSync(), isFalse);
    }
  });

  test('a normal start deletes the trial and leaves return.json', () async {
    w.inR('return.json').writeAsStringSync('{"page":"p9"}');
    w.inA('.update-trial').writeAsStringSync('');
    await update().start(afterUpdate: false);
    expect(w.document.calls, isEmpty);
    expect(w.inA('.update-trial').existsSync(), isFalse);
    expect(w.inR('return.json').existsSync(), isTrue);
  });

  test('a load that failed still counts as started', () async {
    w.document.loadError = StateError('no list');
    w.inA('.update-trial').writeAsStringSync('');
    await update().start(afterUpdate: true);
    expect(update().started, isTrue);
    expect(w.inA('.update-trial').existsSync(), isFalse);
  });

  test('a normal exit deletes the trial', () async {
    w.inA('.update-trial').writeAsStringSync('');
    await exit();
    expect(w.inA('.update-trial').existsSync(), isFalse);
  });

  test('a result is shown once and removed, updated is silent', () async {
    for (final (result, message) in [
      ('updated', ''),
      ('not-started', "Not updated: the new version didn't start, so you have the old one back."),
      ('not-installed', "Not updated: the new version couldn't be installed."),
      ('busy-window', 'Not updated: another Noted window is open.'),
      ('unsaved', unsaved),
    ]) {
      final after = await UpdateWorld.create();
      addTearDown(after.dispose);
      after.inR('result.json').writeAsStringSync('{"result":"$result","build":2}\n');
      await after.update.start(afterUpdate: false);
      expect(after.update.message, message, reason: result);
      expect(after.update.takeNotice(), message.isEmpty ? null : message);
      expect(after.inR('result.json').existsSync(), isFalse);
      expect(after.settings.notStartedUpdateBuild, result == 'not-started' ? 2 : null);
    }
  });

  test('a build that did not start is offered by Help only', () async {
    final w2 = await UpdateWorld.create(
      times: const UpdateTimes(firstCheck: Duration.zero, every: Duration(days: 1)),
    );
    addTearDown(w2.dispose);
    w2.settings.notStartedUpdateBuild = 2;
    await w2.github.publish(2);
    await w2.update.start(afterUpdate: false);
    var told = false;
    w2.update.addListener(() => told = true);
    await realIoUntil(() => told, 'the automatic check ended');
    expect(w2.github.requests, isNotEmpty);
    expect(w2.update.offered, isNull);
    expect(await w2.update.checkNow(), UpdateAnswer.found);
    expect(w2.update.offered!.build, 2);
  });

  test('the automatic check runs by itself unless switched off', () async {
    for (final on in [true, false]) {
      final auto = await UpdateWorld.create(
        times: const UpdateTimes(firstCheck: Duration.zero, every: Duration(milliseconds: 5)),
      );
      addTearDown(auto.dispose);
      auto.settings.checkForUpdates = on;
      await auto.github.publish(2);
      await auto.update.start(afterUpdate: false);
      if (on) {
        await realIoUntil(() => auto.update.offered != null, 'offered');
      } else {
        // no-fixed-wait: a negative check, over several check intervals.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(auto.github.requests, isEmpty);
      }
    }
  });

  test('no automatic check while the settings could not be read, until the switch is set again', () async {
    final file = File(joinPath(w.dir.path, 'damaged.json'))..writeAsStringSync('{damaged');
    final settings = _AskedSettings(file);
    final feed = _CountingFeed();
    final auto = AppUpdate(
      document: FakeDocument(),
      settings: settings,
      system: w.system,
      feed: feed,
      close: () async {},
      times: const UpdateTimes(firstCheck: Duration.zero, every: Duration(milliseconds: 5)),
      version: () async => const AppVersion('0.1.0', '1'),
      firstFrame: () async {},
    );
    addTearDown(auto.dispose);
    await auto.start(afterUpdate: false);
    await realIoUntil(() => settings.asked > 1, 'the automatic checks');
    expect(feed.finds, 0);
    expect(settings.checkForUpdates, isFalse);
    expect(file.readAsStringSync(), '{damaged');
    settings.checkForUpdates = true;
    expect(settings.checkForUpdates, isTrue);
    expect(AppSettings(file).checkForUpdates, isTrue);
    await realIoUntil(() => feed.finds > 0, 'a check');
  });

  test('a build that did not start and could not be remembered may be offered again, and that is said', () async {
    Directory(joinPath(w.dir.path, 'settings.json.tmp')).createSync();
    w.inR('result.json').writeAsStringSync('{"result":"not-started","build":2}\n');
    await update().start(afterUpdate: false);
    expect(
      update().takeNotice(),
      "Not updated: the new version didn't start, so you have the old one back. Noted may offer it again.",
    );
    expect(w.settings.notStartedUpdateBuild, 2, reason: 'not offered again before the next start');
  });

  test('Help says when nothing newer is found and when it cannot look', () async {
    await update().start(afterUpdate: false);
    expect(await update().checkNow(), UpdateAnswer.none);
    await w.github.stop();
    expect(await update().checkNow(), UpdateAnswer.failed);
  });

  test('the test hook writes the state and clicks the button for R\\click', () async {
    await w.offer();
    final hook = UpdateTestHook(update(), w.r, poll: const Duration(milliseconds: 5));
    addTearDown(hook.dispose);
    w.system.setup = (folder, _) => writeWhole(joinPath(folder, 'ready'), 'busy-window');
    Map<String, Object?>? state() {
      final text = readSmall(joinPath(w.r, 'test-state.json'));
      return text == null ? null : jsonDecode(text) as Map<String, Object?>;
    }

    hook.start();
    await realIoUntil(() => state()?['state'] == 'offered', 'offered');
    expect(state(), {
      'state': 'offered',
      'message': '',
      'version': '0.1.0-build1',
      'page': 'page-1',
      'started': true,
      'pid': 4242,
      'refresh': '',
    });
    w.inR('click').writeAsStringSync('');
    await realIoUntil(() => state()?['state'] == 'failed', 'clicked');
    expect(state()!['message'], 'Not updated: another Noted window is open.');
    expect(w.inR('click').existsSync(), isFalse);
  });
}
