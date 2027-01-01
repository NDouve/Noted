// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/data_folder.dart';
import 'package:noted_connector/src/store.dart';

import 'headless_client.dart';
import 'support/drive_bench.dart';

/// A headless client, from its first connection on, and what it
/// can and can't do. The owner is there once.
void main() {
  late File state;
  late Directory kept;
  setUp(() {
    kept = Directory.systemTemp.createTempSync('noted_headless_client');
    state = File('${kept.path}/client.json');
  });
  tearDown(() => kept.deleteSync(recursive: true));

  const tools = ['list_pages', 'read_page', 'read_box', 'search', 'file_to_inbox'];
  const page = {'page_id': lisbon};
  const box = {'box_id': 'b000000000000001'};
  const entry = {'text': 'Book the tram.', 'entry_id': 'e1'};

  Map<String, Object?> json(String answer) => jsonDecode(answer) as Map<String, Object?>;

  test('lists, reads, searches and files, and after the first connection never needs the owner again: '
      'an ended access token, a new client process, a new connector', () async {
    final d = await DriveBench.start();
    addTearDown(d.close);
    final bench = d.bench;
    var client = await HeadlessClient.connect(bench, state, d.owner.browser);
    final connections = bench.store.state.connections.length;
    // From here on nothing can pass for the owner.
    bench.ownerKey = 'gone';

    expect(await client.tools(), tools);
    expect(json(await client.answer('list_pages')), {
      'status': 'ok',
      'data': [
        {'id': lisbon, 'title': 'Lisbon', 'parent': null, 'access': 'open', 'location': 'Trips'},
      ],
    });
    expect(json(await client.answer('read_page', page))['data'], allOf(startsWith('# Lisbon'), contains('The tram is yellow.')));
    expect(json(await client.answer('read_box', box))['data'], contains('The tram is yellow.'));
    expect('${json(await client.answer('search', {'query': 'tram'}))['data']}', contains('The tram is yellow.'));
    expect(json(await client.answer('file_to_inbox', entry)), {'status': 'filed'});
    expect(d.texts, ['Book the tram.']);
    expect(d.entries.single.writer, headlessName);

    // The access token ends: the client renews it by itself.
    final first = client.ai.access;
    bench.now = bench.now.add(const Duration(hours: 2));
    expect((await client.ai.call('list_pages')).$1, '401');
    expect(json(await client.answer('list_pages'))['status'], 'ok');
    expect(client.ai.access, isNot(first));

    // A new client process, with its file alone, and then a new connector too.
    client = await HeadlessClient.resume(bench, state);
    expect(json(await client.answer('file_to_inbox', entry)), {'status': 'already_filed'});
    await bench.restart();
    expect(json(await client.answer('read_page', page))['status'], 'ok');
    client = await HeadlessClient.resume(bench, state);

    // A refresh token has no end: over a year without a call.
    bench.now = bench.now.add(const Duration(days: 400));
    await bench.restart();
    client = await HeadlessClient.resume(bench, state);
    expect(await client.tools(), tools);
    expect(json(await client.answer('file_to_inbox', {'text': 'A year on.', 'entry_id': 'e2'})), {'status': 'filed'});
    expect(d.texts, ['Book the tram.', 'A year on.']);
    expect(bench.store.state.connections, hasLength(connections));
  });

  test('over folders of the server\'s computer: reads work, filing and every other tool are refused by name, '
      'and no binder file changes', () async {
    final bench = await Bench.start();
    addTearDown(bench.dispose);
    const guarded = 'a000000000000003';
    bench.putBinder('b1', 'Trips', pages: [note(guarded, 'Private', 'The tram key.', ai: 'guarded')]);
    final owner = Owner(bench);
    await owner.signIn();
    expect((await owner.act('storage', {'kind': 'local'})).status, 303);
    expect((await owner.act('default', {'binder': 'b1', 'permission': 'readAndFile'})).status, 303);
    Map<String, String> files() => {for (final f in bench.binderFiles()) f.path: base64.encode(f.readAsBytesSync())};
    final before = files();
    // As shipped: no inbox of the test's own behind the folders.
    bench.shipped = true;
    await bench.restart();
    final client = await HeadlessClient.connect(bench, state, Owner(bench).browser);

    expect(
      '${json(await client.answer('list_pages'))['data']}',
      allOf(contains('Lisbon'), isNot(contains('Private')), isNot(contains('Form 12'))),
    );
    expect(json(await client.answer('read_page', page))['status'], 'ok');
    expect('${json(await client.answer('search', {'query': 'tram'}))['data']}', allOf(contains('Lisbon'), isNot(contains('Private'))));
    // Guarded, a binder that wasn't given, and no page at all: the same words.
    for (final id in [guarded, form, 'a0000000000000ff']) {
      expect(await client.answer('read_page', {'page_id': id}), '{"status":"no_such_page"}');
    }
    expect(await client.answer('read_box', {'box_id': 'nothing'}), '{"status":"no_such_box"}');
    expect(
      await client.answer('file_to_inbox', entry),
      '{"status":"not_filed","data":"This server can\'t file to an inbox in a folder of its computer."}',
    );
    for (final other in ['write_box', 'add_inbox_entry', 'create_page', 'edit_box', 'describe_code', 'merge_requests', 'propose_merge']) {
      expect(await client.answer(other), '-32602 Unknown tool or invalid arguments', reason: other);
    }
    expect(files(), before);
  });

  group('what filing on OneDrive answers when it may not:', () {
    Future<String> filed({bool isFilingOn = true, bool isPersonal = true, String? permission}) async {
      final d = await DriveBench.start(isFilingOn: isFilingOn, isPersonal: isPersonal);
      addTearDown(d.close);
      if (permission != null) await d.press('default', {'binder': 'b1', 'permission': permission});
      final client = await HeadlessClient.connect(d.bench, state, d.owner.browser);
      final said = await client.answer('file_to_inbox', entry);
      expect(d.bytes, isNull, reason: 'no inbox was made');
      return said;
    }

    test('a connection that may only read', () async {
      expect(await filed(permission: 'read'), '{"status":"no_filing_access"}');
    });

    test('filing switched off', () async {
      expect(await filed(isFilingOn: false), '{"status":"not_filed","data":"Filing is switched off on this server."}');
    });

    test('a work or school account', () async {
      expect(
        await filed(isPersonal: false),
        '{"status":"not_filed","data":"This server can\'t file with a work or school account. Its owner knows from the setup page."}',
      );
    });
  });

  test('only the owner can bring a client back after its connection was revoked, or a refresh token was used twice', () async {
    final bench = await Bench.start();
    addTearDown(bench.dispose);
    final owner = Owner(bench);
    await owner.signIn();
    await owner.act('storage', {'kind': 'local'});
    await owner.act('default', {'binder': 'b1', 'permission': 'read'});
    var client = await HeadlessClient.connect(bench, state, owner.browser);

    // A new owner key ends no connection.
    bench.ownerKey = await _newKey(bench);
    client = await HeadlessClient.resume(bench, state);
    expect((await client.ai.call('list_pages')).$1, 'ok');

    // A copy of the file, as a restored backup has it, that is two tokens behind.
    final old = state.readAsStringSync();
    await client.renew();
    await client.renew();
    final current = state.readAsStringSync();
    state.writeAsStringSync(old);
    await expectLater(HeadlessClient.resume(bench, state), throwsA(isA<NeedsOwner>()));
    // Which ended the other one's tokens too.
    state.writeAsStringSync(current);
    await expectLater(HeadlessClient.resume(bench, state), throwsA(isA<NeedsOwner>()));
    expect((await client.ai.call('list_pages')).$1, '401');

    final again = Owner(bench);
    await again.signIn();
    client = await HeadlessClient.connect(bench, state, again.browser);
    final id = bench.store.state.connections.values.singleWhere((c) => c.isSignedIn).id;
    expect((await again.act('revoke', {'connection': id})).status, 303);
    await expectLater(
      client.answer('list_pages'),
      throwsA(isA<NeedsOwner>().having((e) => '${e.status} ${e.body}', 'answer', '400 {"error":"invalid_grant"}')),
    );
  });
}

Future<String> _newKey(Bench bench) async {
  await bench.stop();
  final folder = DataFolder.open(bench.dataPath);
  final key = ConnectorStore.open(StoreFiles(folder)).replaceOwner();
  folder.close();
  await bench.restart();
  return key;
}
