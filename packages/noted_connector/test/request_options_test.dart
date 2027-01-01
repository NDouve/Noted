// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// `--change-requests` on the command line, and the storage it is refused for.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/access_log.dart';
import 'package:noted_connector/src/change_requests.dart';
import 'package:noted_connector/src/command_line.dart';
import 'package:noted_connector/src/derivations.dart';
import 'package:noted_connector/src/request_writer.dart';
import 'package:noted_connector/src/state.dart';
import 'package:noted_connector/src/storage.dart';
import 'package:noted_connector/src/store.dart';
import 'package:noted_core/noted_core_read.dart';

import 'support/bench.dart';
import 'support/test_storage.dart';

void main() {
  late Directory temp;
  late String data, binders, home;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('noted_connector_requests');
    data = '${temp.path}/data';
    binders = (Directory('${temp.path}/binders')..createSync()).path;
    home = (Directory('${temp.path}/home')..createSync()).path;
  });
  tearDown(() => temp.deleteSync(recursive: true));

  // Noted's usual data folder in [home], with the lock file it leaves.
  void installNoted() {
    final folder = Directory('$home/${Platform.isWindows ? 'Noted' : '.noted'}')..createSync();
    File('${folder.path}/noted-running.lock').createSync();
  }

  Future<(int, String)> run(List<String> arguments, {Future<void>? stop}) async {
    final out = StringBuffer(), err = StringBuffer();
    final code = await runConnector(
      arguments,
      out: out,
      err: err,
      stop: stop ?? Future.value(),
      environment: {'HOME': home, 'APPDATA': home},
      isLockHeld: (_) async => true,
    );
    return (code, '$err');
  }

  List<String> serve([List<String> more = const []]) => [
    '--data-dir', data, '--binder-root', binders, '--public-origin', 'https://connector.example', '--port', '0', //
    ...more,
  ];

  test('the option is said at the start, in both spellings, and nothing of it without', () async {
    await run(['init', '--data-dir', data]);
    expect((await run(serve())).$2, isNot(contains('Change requests')));
    final (code, said) = await run(serve(['--change-requests=${temp.path}/noted']));
    expect(code, 0);
    expect(said, contains('Change requests: on, never while Noted runs'));
    expect((await run(serve(['--change-requests', 'no-noted-here']))).$2, contains('on, with no Noted on this computer'));
    expect(usage, contains('--change-requests'));
  });

  test('no-noted-here is refused where Noted\'s data folder has a lock file', () async {
    await run(['init', '--data-dir', data]);
    installNoted();
    final (code, said) = await run(serve(['--change-requests=no-noted-here']));
    expect(code, 1);
    expect(said, contains('Noted\'s data folder is on this computer'));
    expect(said, isNot(contains('Listening')));
    expect((await run(serve(['--change-requests=$home']))).$1, 0);
  });

  test('not for OneDrive, and not without a value', () async {
    await run(['init', '--data-dir', data]);
    final (code, said) = await run(['--data-dir', data, '--storage', 'onedrive', '--public-origin', 'https://connector.example', '--change-requests=no-noted-here']);
    expect(code, 1);
    expect(said, contains('not for OneDrive'));
    expect((await run(serve(['--change-requests=']))).$1, 64);
    expect((await run(serve(['--change-requests']))).$1, 64);
  });

  test('on OneDrive nothing is sent, whatever the store holds', () async {
    final bench = await Bench.start();
    addTearDown(bench.dispose);
    bench.store.change('storage', {'kind': 'local'});
    final client = Client(bench);
    bench.store.change('default', {'binder': 'b1', 'folder': 'b1/Trips', 'permission': 'read'});
    await client.connect(Browser(bench));
    final connection = client.connectionId;
    bench.store.change('requests', {'connection': connection, 'binder': 'b1', 'level': 'change', 'folder': 'b1/Trips', 'identity': 'i'});
    final requests = ChangeRequests(
      ChangeSwitch(binderRoot: bench.root),
      store: bench.store,
      grants: ConnectionGrants(bench.store, 'local'),
      storage: _OneDrive(bench.storage),
      derivations: Derivations(),
      log: AccessLog(bench.files, () => bench.now, requests: ChangeRequests.names),
      clock: () => bench.now,
      isStopping: () => false,
    );
    final before = [for (final f in bench.binderFiles()) (f.path, f.readAsBytesSync().length)];
    final revision = ConnectionGrants(bench.store, 'local').revisionOf(connection)!;
    final sent = await requests.call(connection, 'request_change', {
      'page_id': lisbon,
      'box_id': 'x',
      'mode': 'append',
      'content': 'Hello',
      'entry_id': 'e1',
    }, revision: revision);
    expect(jsonDecode(sent.text), {'status': 'not_queued', 'data': ChangeRequests.onOneDrive});
    final asked = await requests.call(connection, 'request_status', {'entry_id': 'e1'}, revision: revision);
    expect(jsonDecode(asked.text), {'status': 'unknown'});
    expect([for (final f in bench.binderFiles()) (f.path, f.readAsBytesSync().length)], before);
    await requests.writer.idle;
    expect(bench.store.state.asked, isEmpty);
    // A request that was sent before the settings changed, or may have been.
    for (final (entry, landed) in [('e2', true), ('e3', false), ('e4', false)]) {
      var receipt = RequestReceipt(
        binderId: 'b1',
        folderId: 'b1/Trips',
        page: lisbon,
        box: 'x',
        hash: requestHash(page: lisbon, box: 'x', mode: 'append', content: 'Hello'),
        at: '2026-12-24T09:00:00Z',
        label: 'AI',
      );
      if (landed) receipt = receipt.landed();
      if (entry == 'e3') receipt = receipt.replacing('noted-requests-2026-12.jsonl', 'b');
      bench.store.change('asked', {...ConnectorState.requestJson(connection, requestId(connection, entry), receipt), 'now': bench.now.millisecondsSinceEpoch});
      final answer = await requests.call(connection, 'request_change', {'page_id': lisbon, 'box_id': 'x', 'mode': 'append', 'content': 'Hello', 'entry_id': entry}, revision: revision);
      expect((jsonDecode(answer.text) as Map)['status'], entry == 'e4' ? 'not_queued' : 'unknown', reason: entry);
    }
  });
}

// The same folders, as a storage on OneDrive.
final class _OneDrive implements ConnectorStorage {
  _OneDrive(this.inner);

  final TestStorage inner;

  @override
  String get kind => 'onedrive';

  @override
  dynamic noSuchMethod(Invocation i) => throw StateError('Nothing of the storage is used.');
}
