// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Old copies and the server's refresh without PowerShell: how the script is
// started, which answers count, and what the app does with them. No process is
// started.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/app_settings.dart';
import 'package:noted/src/update/old_copies.dart';
import 'package:noted/src/update/old_copies_run.dart';
import 'package:noted/src/update/update_run.dart';
import 'package:noted/src/update/update_test_hook.dart';

import '../support/real_io.dart';
import 'update_world.dart';

class _Process implements Process {
  _Process({List<int> out = const [], int? code = 0}) {
    stdoutController.add(out);
    if (code != null) finish(code);
  }

  final stdoutController = StreamController<List<int>>();
  final _code = Completer<int>();
  bool killed = false;

  void finish(int code) {
    unawaited(stdoutController.close());
    _code.complete(code);
  }

  @override
  Stream<List<int>> get stdout => stdoutController.stream;
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  IOSink get stdin => IOSink(StreamController<List<int>>()..stream.drain<void>());
  @override
  Future<int> get exitCode => _code.future;
  @override
  int get pid => 1;
  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => killed = true;
}

PowerShellScript _script(ProcessStarter start) => PowerShellScript(
  systemDirectory: () => r'C:\Windows\System32',
  programDirectory: () => r'C:\A',
  start: start,
);

const _limit = Duration(seconds: 30);

void main() {
  test('the script is run by Windows PowerShell from the system folder, which is also its current folder', () async {
    late (String, List<String>, String?) started;
    Map<String, String>? changed;
    final script = _script((program, arguments, {workingDirectory, environment}) async {
      started = (program, arguments, workingDirectory);
      changed = environment;
      return _Process(out: utf8.encode('{}'));
    });
    expect(await script.run(['-Move', '-Token', oldToken], _limit), utf8.encode('{}'));
    expect(started.$1, r'C:\Windows\System32\WindowsPowerShell\v1.0\powershell.exe');
    expect(started.$2, [
      '-NoProfile',
      '-NonInteractive',
      '-ExecutionPolicy',
      'Bypass',
      '-File',
      r'C:\A\old-copies.ps1',
      '-Move',
      '-Token',
      oldToken,
    ]);
    expect(started.$3, r'C:\Windows\System32');
    // PowerShell 7's modules, when Noted was started from it, don't load there.
    // In capitals, as Dart lists the inherited ones on Windows: in another case
    // the script gets both, and can then start no program itself.
    expect(changed, {'PSMODULEPATH': r'C:\Windows\System32\WindowsPowerShell\v1.0\Modules'});
  });

  test('anything but exit 0 with a short answer is none', () async {
    for (final start in <ProcessStarter>[
      (p, a, {workingDirectory, environment}) async => _Process(out: utf8.encode('{}'), code: 1),
      (p, a, {workingDirectory, environment}) async => _Process(out: List.filled((1 << 20) + 1, 32)),
      (p, a, {workingDirectory, environment}) async => throw const ProcessException('powershell.exe', []),
    ]) {
      expect(await _script(start).run(['-List'], _limit), isNull);
    }
  });

  test('past the limit the wait ends, and the script is not killed and still read', () async {
    final process = _Process(code: null);
    final script = _script((p, a, {workingDirectory, environment}) async => process);
    expect(await script.run(['-Move'], const Duration(milliseconds: 20)), isNull);
    expect(process.killed, isFalse);
    expect(process.stdoutController.hasListener, isTrue);
    process.finish(0);
  });

  test('only an answer of the contract is read', () {
    List<int> bytes(Object? value) => utf8.encode(jsonEncode(value));
    expect(parseOldList(bytes(oldList()))!.opens.first.where, 'desktop');
    expect(parseOldMove(bytes(oldMove(left: [{'path': oldCopy, 'why': 'link'}])))!.left.single.why, 'link');
    expect(parseRefresh(bytes({'result': 'current'})), 'current');
    Map<String, Object?> list(String key, Object? value) => {...oldList(), key: value};
    Map<String, Object?> open(String key, Object? value) => list('opens', [
      {...oldShortcut(), key: value},
    ]);
    final noLists = <String, List<int>>{
      'a byte order mark': [0xEF, 0xBB, 0xBF, ...bytes(oldList())],
      'not UTF-8': [...bytes(oldList()), 0xFF],
      'text after it': [...bytes(oldList()), ...utf8.encode('x')],
      'no object': bytes([oldList()]),
      'a key more': bytes(list('message', 'hello')),
      'a key less': bytes({...oldList()}..remove('copies')),
      'a short token': bytes(list('token', 'ab')),
      'copies that are no list': bytes(list('copies', oldCopy)),
      'an empty path': bytes(list('copies', [{'path': ''}])),
      'a path with a line break': bytes(list('copies', [{'path': 'a\nb'}])),
      'another kind': bytes(open('kind', 'other')),
      'another place': bytes(open('where', 'elsewhere')),
      'a shortcut in no place': bytes(open('where', '')),
      'a number for a name': bytes(open('name', 1)),
    };
    for (final MapEntry(:key, :value) in noLists.entries) {
      expect(parseOldList(value), isNull, reason: key);
    }
    for (final bad in [
      {...oldMove(), 'result': 'maybe'},
      oldMove(left: [{'path': oldCopy, 'why': 'because'}]),
      {...oldMove(), 'removed': [1]},
    ]) {
      expect(parseOldMove(bytes(bad)), isNull, reason: '$bad');
    }
    expect(parseRefresh(bytes({'result': 'installed'})), isNull);
    expect(parseRefresh(null), isNull);
  });

  group('what is kept', () {
    late Directory dir;
    late AppSettings settings;
    late FakeScript script;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('noted_old_copies');
      settings = AppSettings(File(joinPath(dir.path, 'settings.json')));
      script = FakeScript();
    });
    tearDown(() => dir.delete(recursive: true));

    OldCopies copies({bool installed = true}) =>
        OldCopies(script: script, settings: settings, installed: () => installed);

    test('only an installed copy runs the script', () async {
      final c = copies(installed: false);
      await c.look();
      await c.move();
      await c.refresh();
      expect(script.calls, isEmpty);
      expect((c.available, c.offer, c.takeNotice()), (false, false, null));
    });

    test('a finished move is kept until the dialog is closed, and is remembered', () async {
      final c = copies();
      await c.look();
      expect(c.offer, isTrue);
      await c.move();
      expect(script.calls.last, ['-Move', '-Token', oldToken]);
      expect((c.outcome?.result, c.kept, c.offer), ('done', true, false));
      expect(jsonDecode(File(joinPath(dir.path, 'settings.json')).readAsStringSync())['oldCopiesAsked'], isTrue);
      c.answered();
      expect((c.outcome, c.kept), (null, false));
    });

    test('a move whose list changed lists again; busy, failed and no answer each leave their note', () async {
      for (final (answer, note) in <(Object?, OldCopiesNote)>[
        (oldMove(result: 'changed'), OldCopiesNote.changed),
        (oldMove(result: 'busy'), OldCopiesNote.busy),
        (oldMove(result: 'failed'), OldCopiesNote.failed),
        (null, OldCopiesNote.unfinished),
      ]) {
        script = FakeScript()..move = answer;
        final c = copies();
        await c.look();
        await c.move();
        expect((c.note, c.moving, c.outcome), (note, false, null));
        expect(script.modes, ['-List', '-Move', if (note == OldCopiesNote.changed) '-List']);
      }
    });

    test('closing the dialog during a move keeps its result for the next one', () async {
      final c = copies();
      await c.look();
      final hold = script.holds['-Move'] = Completer<void>();
      final move = c.move();
      await c.move(); // no second one
      c.answered();
      expect((c.moving, c.offer, c.kept), (true, false, true));
      hold.complete();
      await move;
      expect((c.outcome?.result, c.kept), ('done', true));
      expect(script.modes, ['-List', '-Move']);
    });

    test('once answered, the band has nothing to ask, though the settings could not keep it', () async {
      File(joinPath(dir.path, 'settings.json')).writeAsStringSync('not json');
      settings = AppSettings(File(joinPath(dir.path, 'settings.json')));
      final c = copies();
      await c.look();
      expect(c.offer, isTrue);
      c.answered();
      expect(c.offer, isFalse);
    });

    test('an answer that could not be saved is said, also after a move, and a later one is tried again', () async {
      final blocker = Directory(joinPath(dir.path, 'settings.json.tmp'))..createSync();
      for (final moved in [false, true]) {
        final c = copies();
        await c.look();
        if (moved) await c.move();
        expect(c.takeNotice(), isNull);
        c.answered();
        expect(c.takeNotice(), "Noted couldn't save your answer, so it may ask about the other copies again.");
        expect((c.offer, c.kept, settings.oldCopiesAsked), (false, false, false));
      }
      blocker.deleteSync();
      final c = copies();
      await c.look();
      expect(c.offer, isTrue, reason: 'asked again at the next start');
      c.answered();
      expect(c.takeNotice(), isNull);
      expect(settings.oldCopiesAsked, isTrue);
    });
  });

  group('at the app’s start', () {
    late UpdateWorld w;
    late FakeScript script;

    setUp(() async {
      script = FakeScript();
      w = await UpdateWorld.create(script: script);
    });
    tearDown(() => w.dispose());

    void leftByUpdate({String to = '0.1.0-build1'}) =>
        w.inR('return.json').writeAsStringSync(jsonEncode({'page': 'p', 'from': '0.1.0-build0', 'to': to}));

    test('the list is asked for once the page is loaded, and not once answered', () async {
      await w.update.start(afterUpdate: false);
      await realIoUntil(() => w.update.oldCopies.found != null, 'the list');
      expect(script.modes, ['-List']);
      expect(w.update.oldCopies.offer, isTrue);
      w.settings.oldCopiesAsked = true;
      script.calls.clear();
      await w.update.start(afterUpdate: false);
      await w.document.loadSucceeded;
      expect(script.calls, isEmpty);
    });

    test('after an update to this version the server is refreshed, once the trial file is gone', () async {
      w.settings.oldCopiesAsked = true;
      w.inA('.update-trial').writeAsStringSync('');
      leftByUpdate();
      bool? trial;
      script.onRefresh = () => trial = w.inA('.update-trial').existsSync();
      await w.update.start(afterUpdate: true);
      expect(script.modes, ['-RefreshServer']);
      expect(trial, isFalse);
    });

    test('no refresh without an update to the running version', () async {
      w.settings.oldCopiesAsked = true;
      for (final (after, to) in [(false, '0.1.0-build1'), (true, '0.1.0-build2')]) {
        leftByUpdate(to: to);
        await w.update.start(afterUpdate: after);
      }
      expect(script.calls, isEmpty);
    });

    test('only a failed refresh says so, and an answer that is none failed', () async {
      w.settings.oldCopiesAsked = true;
      for (final (answer, result) in <(Object?, String)>[
        ({'result': 'none'}, 'none'),
        ({'result': 'current'}, 'current'),
        ({'result': 'updated'}, 'updated'),
        ({'result': 'left'}, 'left'),
        ({'result': 'failed'}, 'failed'),
        (null, 'failed'),
      ]) {
        script.server = answer;
        leftByUpdate();
        await w.update.start(afterUpdate: true);
        await realIoUntil(() => w.update.oldCopies.refreshResult != null, 'the refresh');
        expect(w.update.oldCopies.refreshResult, result);
        expect(w.update.oldCopies.takeNotice(), result == 'failed' ? serverNotUpdated : null);
      }
    });

    test('a refresh that never ends holds up neither the start nor the exit', () async {
      w.settings.oldCopiesAsked = true;
      script.holds['-RefreshServer'] = Completer<void>();
      leftByUpdate();
      await w.update.start(afterUpdate: true).timeout(const Duration(seconds: 5));
      expect(w.update.started, isTrue);
      w.update.exitStarted();
      expect(w.update.mayExit(), isTrue);
      await w.update.beforeExit().timeout(const Duration(seconds: 5));
    });

    test('R\\oldcopies runs the list and the move, and the state holds the refresh', () async {
      w.settings.oldCopiesAsked = true;
      script.server = {'result': 'updated'};
      leftByUpdate();
      final hook = UpdateTestHook(w.update, w.r, poll: const Duration(milliseconds: 5))..start();
      addTearDown(hook.dispose);
      await w.update.start(afterUpdate: true);
      w.inR('oldcopies').writeAsStringSync('');
      final answers = w.inR('test-oldcopies.json');
      await realIoUntil(answers.existsSync, 'the answers');
      expect(jsonDecode(answers.readAsStringSync()), {'list': oldList(), 'move': oldMove()});
      expect(w.inR('oldcopies').existsSync(), isFalse);
      await realIoUntil(
        () => jsonDecode(w.inR('test-state.json').readAsStringSync())['refresh'] == 'updated',
        'the state',
      );
    });
  });
}
