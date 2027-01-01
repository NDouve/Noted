// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The grant to ask for changes: given on the setup page, nothing by default, and
// only beside a permission to read.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/local_storage.dart';
import 'package:noted_connector/src/state.dart';
import 'package:noted_connector/src/storage.dart';
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugFileIdError, folderIdentity;
import 'package:noted_mcp/noted_mcp.dart';

import 'support/bench.dart';

void main() {
  late Bench bench;
  late Owner owner;
  late Client client;
  late String connection;

  setUp(() async {
    bench = await Bench.start();
    bench.changes = ChangeSwitch(binderRoot: bench.root);
    await bench.restart();
    bench.store.change('storage', {'kind': 'local'});
    bench.store.change('default', {'binder': 'b1', 'folder': 'b1/Trips', 'permission': 'read'});
    owner = Owner(bench);
    await owner.signIn();
    client = Client(bench);
    await client.connect(Browser(bench));
    connection = client.connectionId;
  });
  tearDown(() => bench.dispose());

  ConnectionRecord record() => bench.store.state.connections[connection]!;

  Future<Answer> ask(String level, {String? how, String binder = 'b1', String folder = 'b1/Trips'}) async {
    final page = await owner.page();
    return owner.browser.post('/setup', {
      'csrf': page.field('csrf'),
      'revision': page.field('revision'),
      'action': 'requests',
      'connection': connection,
      'binder': binder,
      'folder': folder,
      'level': level,
      'ask': ?how,
    });
  }

  // The choices of the form for requests, as the page has them selected.
  Future<List<String>> chosen() async {
    final form = RegExp('<form [^>]*>(?:(?!</form>).)*name="action" value="requests".*?</form>', dotAll: true).firstMatch((await owner.page()).body)![0]!;
    return [for (final m in RegExp('<option value="([^"]*)" selected>').allMatches(form)) m[1]!];
  }

  test('a new connection may ask for nothing, and the page has nothing chosen but to be asked', () async {
    expect(record().requests, isEmpty);
    expect(await chosen(), ['none', 'yes']);
    final consent = await Browser(bench).get(Client(bench).target());
    final browser = Browser(bench);
    final page = await browser.get(Client(bench).target());
    final asked = await browser.post('/authorize', {
      'transaction': page.field('transaction'),
      'csrf': page.field('csrf'),
      'action': 'sign_in',
      'owner_key': bench.ownerKey,
    });
    expect(consent.status, 200);
    expect(asked.body, contains('It can&#39;t ask for changes to your AI boxes.'));
  });

  test('the grant keeps the level, whether to ask, and which folder it was, and ends what is under way', () async {
    final before = record().revision;
    expect((await ask('append')).status, 303);
    var granted = record().requests['b1']!;
    expect(
      (granted.level, granted.ask, granted.folderId, granted.identity),
      (RequestLevel.append, true, 'b1/Trips', folderIdentity(bench.binderFolder('Trips').path)),
    );
    expect(record().revision, greaterThan(before));
    expect(await chosen(), ['append', 'yes']);
    await ask('change', how: 'no');
    granted = record().requests['b1']!;
    expect((granted.level, granted.ask), (RequestLevel.change, false));
    expect(await chosen(), ['change', 'no']);
    // Over a restart, and over the compaction that it does.
    await bench.restart();
    await bench.restart();
    expect(record().requests['b1'], granted);
  });

  test('it is taken back alone, and goes with the read grant it stands beside', () async {
    await ask('change');
    final before = record().revision;
    await ask('none');
    expect(record().requests, isEmpty);
    expect(record().grants, {'b1': (permission: Permission.read, folderId: 'b1/Trips')});
    expect(record().revision, greaterThan(before));

    await ask('change');
    bench.store.change('grant', {'connection': connection, 'binder': 'b1', 'folder': 'b1/Trips', 'permission': 'readAndFile'});
    expect(record().requests, hasLength(1), reason: 'another permission in the same folder');
    bench.store.change('grant', {'connection': connection, 'binder': 'b1', 'folder': 'b1/Copy', 'permission': 'read'});
    expect(record().requests, isEmpty, reason: 'read is allowed in another folder now');

    for (final (event, data) in [
      ('grant', {'connection': connection, 'binder': 'b1', 'permission': null}),
      ('remove', {'binder': 'b1'}),
      ('account', {'account': 'a', 'drive': 'd', 'personal': true}),
    ]) {
      bench.store.change('grant', {'connection': connection, 'binder': 'b1', 'folder': 'b1/Trips', 'permission': 'read'});
      await ask('change');
      expect(record().requests, hasLength(1), reason: event);
      if (event == 'account') {
        bench.store.change('account', {'account': 'z', 'drive': 'd', 'personal': true});
        bench.store.change(event, data);
      } else {
        bench.store.change(event, data);
      }
      expect(record().requests, isEmpty, reason: event);
    }
  });

  test('only with a permission to read, in the folder it was allowed in', () async {
    expect((await ask('append', binder: 'b2', folder: 'b2/Taxes')).status, 400);
    // Another folder holds the binder now.
    bench.binderFolder('Trips').renameSync('${bench.root}/Travels');
    expect((await ask('append', folder: 'b1/Travels')).status, 400);
    expect((await ask('append')).status, 409, reason: 'not the folder the binder is in');
    expect(record().requests, isEmpty);
    expect(
      () => bench.store.change('requests', {'connection': connection, 'binder': 'b1', 'level': 'append', 'folder': 'b1/Travels', 'identity': '0'}),
      throwsFormatException,
    );
  });

  test('a change that says nothing of asking asks', () {
    bench.store.change('requests', {'connection': connection, 'binder': 'b1', 'level': 'append', 'folder': 'b1/Trips', 'identity': '0'});
    expect(record().requests['b1']!.ask, isTrue);
  });

  test('a level that is none is not taken, and one on a drive without folder ids isn\'t either', () async {
    expect((await ask('everything')).status, 400);
    debugFileIdError = 1;
    addTearDown(() => debugFileIdError = null);
    final refused = await ask('append');
    expect(refused.status, 400);
    expect(refused.body, contains('can&#39;t tell one folder from another'));
    expect(record().requests, isEmpty);
  });

  test('a store from before reads as nothing, and a store without a grant is written as before', () async {
    await bench.restart();
    final before = File('${bench.dataPath}/state.v1.jsonl').readAsStringSync();
    expect(before, isNot(contains('"requests"')));
    final saved = record().toJson();
    expect(saved.containsKey('requests'), isFalse);
    expect(ConnectionRecord.fromJson(saved).requests, isEmpty);
  });

  test('without the option the setup and consent pages are as without any grant, and the form is refused', () async {
    await ask('change');
    bench.changes = null;
    await bench.restart();
    await owner.signIn();
    final page = await owner.page();
    expect(page.body, isNot(contains('value="requests"')));
    expect(page.body, isNot(contains('ask for changes')));
    expect((await ask('append')).status, 400);
    expect(record().requests['b1']!.level, RequestLevel.change);
    final browser = Browser(bench);
    final signIn = await browser.get(Client(bench).target());
    final consent = await browser.post('/authorize', {
      'transaction': signIn.field('transaction'),
      'csrf': signIn.field('csrf'),
      'action': 'sign_in',
      'owner_key': bench.ownerKey,
    });
    expect(consent.body, isNot(contains('ask for changes')));
  });

  test('on OneDrive the page offers no requests', () async {
    // The same folders as a storage on OneDrive, so that the page lists the connection.
    bench.onDrive = (_, _) => _OneDriveFolders(LocalStorage(bench.root));
    bench.store.change('storage', {'kind': 'onedrive'});
    await bench.restart();
    bench.store.change('default', {'binder': 'b1', 'folder': 'b1/Trips', 'permission': 'read'});
    await owner.signIn();
    client = Client(bench);
    await client.connect(Browser(bench));
    connection = client.connectionId;
    final page = await owner.page();
    expect(page.body, contains('value="grant"'));
    expect(page.body, isNot(contains('value="requests"')));
    expect((await ask('append')).status, 400);
    expect(record().requests, isEmpty);
  });
}

// The folders of the disk, as a storage on OneDrive.
final class _OneDriveFolders implements ConnectorStorage {
  _OneDriveFolders(this.inner);

  final ConnectorStorage inner;

  @override
  String get kind => 'onedrive';

  @override
  String? get whyNoFiling => inner.whyNoFiling;

  @override
  bool get canFile => inner.canFile;

  @override
  int get refusals => inner.refusals;

  @override
  InboxStore inbox(bool Function(InboxRequest request) stillGranted) => inner.inbox(stillGranted);

  @override
  Future<void> close() => inner.close();

  @override
  Future<FoundBinders> discover() => inner.discover();

  @override
  Future<List<BinderFolder>> read(List<Grant> grants) => inner.read(grants);
}
