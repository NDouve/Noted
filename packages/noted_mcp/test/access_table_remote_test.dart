// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'fixture.dart';
import 'support/access_table.dart';
import 'support/memory_inbox_store.dart';

// Every AI action against every state, as a remote connection's tools answer it
// (finish line, check 6). A connection has a grant for each binder instead of a
// code, and takes no code (0309). The table is what the decisions say; where the
// code differs the cell carries the finding and is skipped.
//
// The page is Privileged, in the binder Trips, with a note and an AI box.

enum Act {
  list('list_pages'),
  readPage('read_page'),
  readBox('read_box'), // the AI box
  search('search'), // for a word of the AI box
  append('write_box'),
  replace('write_box'),
  createPage('create_page'),
  createBox('create_box'),
  movePage('move_page'),
  moveBox('move_box'),
  file('file_to_inbox'),
  describe('describe_code');

  const Act(this.tool);

  final String tool;
}

enum State {
  noGrant,
  readGrant,
  fileGrant, // and every state below it, but for what it says
  readerCode, // a Reader code comes with the call
  writerCode,
  organizeCode,
  revokedGrant,
  revokedConnection,
  expired,
  guarded, // the page
  disallowed, // the page doesn't allow AI boxes
  encrypted, // the AI box is marked encrypted
  encryptedVersion, // a version the AI box records is
}

const yes = Allowed(), placeholder = Allowed.placeholder(), unseen = Unseen();
const noPage = Refused('{"status":"no_such_page"}');
const noBox = Refused('{"status":"no_such_box"}');
const noBinder = Refused('{"status":"no_such_binder"}');
const readOnly = Refused('{"status":"read_only"}');
const notConnected = Refused('{"status":"not_connected"}');
const noCodes = Refused('{"status":"invalid_arguments","data":"The arguments don\'t fit the tool. See its schema."}');

/// The changes a connection has no tool for (0278, 0283: nothing but an inbox
/// entry is written remotely).
const _noTools = {
  Act.append: NotOffered('no tool writes to a box'),
  Act.replace: NotOffered('no tool writes to a box'),
  Act.createPage: NotOffered('no tool makes a page'),
  Act.createBox: NotOffered('no tool makes a box'),
  Act.movePage: NotOffered('no tool moves a page'),
  Act.moveBox: NotOffered('no tool moves a box'),
  Act.describe: NotOffered('a connection has no code to describe'),
};

const _noExpiry = NotOffered('a grant has no expiry: a connection ends with its tokens, in the connector');

const Map<State, Map<Act, Cell>> table = {
  State.noGrant: {Act.list: unseen, Act.readPage: noPage, Act.readBox: noBox, Act.search: unseen, Act.file: noBinder, ..._noTools},
  State.readGrant: {Act.list: yes, Act.readPage: yes, Act.readBox: yes, Act.search: yes, Act.file: readOnly, ..._noTools},
  State.fileGrant: {Act.list: yes, Act.readPage: yes, Act.readBox: yes, Act.search: yes, Act.file: yes, ..._noTools},
  State.readerCode: {Act.list: noCodes, Act.readPage: noCodes, Act.readBox: noCodes, Act.search: noCodes, Act.file: noCodes, ..._noTools},
  State.writerCode: {Act.list: noCodes, Act.readPage: noCodes, Act.readBox: noCodes, Act.search: noCodes, Act.file: noCodes, ..._noTools},
  State.organizeCode: {Act.list: noCodes, Act.readPage: noCodes, Act.readBox: noCodes, Act.search: noCodes, Act.file: noCodes, ..._noTools},
  State.revokedGrant: {Act.list: unseen, Act.readPage: noPage, Act.readBox: noBox, Act.search: unseen, Act.file: noBinder, ..._noTools},
  State.revokedConnection: {
    Act.list: notConnected,
    Act.readPage: notConnected,
    Act.readBox: notConnected,
    Act.search: notConnected,
    Act.file: notConnected,
    ..._noTools,
  },
  State.expired: {
    Act.list: _noExpiry,
    Act.readPage: _noExpiry,
    Act.readBox: _noExpiry,
    Act.search: _noExpiry,
    Act.file: _noExpiry,
    ..._noTools,
  },
  // 0339 (as 0310): the inbox is the binder's, and nothing is read.
  State.guarded: {Act.list: unseen, Act.readPage: noPage, Act.readBox: noBox, Act.search: unseen, Act.file: yes, ..._noTools},
  // 0111: such a box is still read.
  State.disallowed: {Act.list: yes, Act.readPage: yes, Act.readBox: yes, Act.search: yes, Act.file: yes, ..._noTools},
  // 0345.
  State.encrypted: {
    Act.list: yes,
    Act.readPage: placeholder,
    Act.readBox: placeholder,
    Act.search: unseen,
    Act.file: yes,
    ..._noTools,
  },
  State.encryptedVersion: {
    Act.list: yes,
    Act.readPage: placeholder,
    Act.readBox: placeholder,
    Act.search: unseen,
    Act.file: yes,
    ..._noTools,
  },
};

/// How a right goes: the owner takes the grant or the whole connection back, or a
/// file comes changed from another computer.
enum Away { grant, connection, bySync }

/// The cell that holds once the right to [a] went [away]. A filing asks no page,
/// so there the binder is what comes changed: locked, it is as none (0309).
Cell afterwards(Act a, Away away) => switch (away) {
  Away.grant => table[State.noGrant]![a]!,
  Away.connection => table[State.revokedConnection]![a]!,
  Away.bySync => a == Act.file ? noBinder : table[State.guarded]![a]!,
};

const _page = 'd3000000000000a1', _other = 'd3000000000000a2';
const _ai = 'aiq', _note = 'ntq';
const _title = 'Kittiwake ledger', _aiWord = 'merganser', _noteWord = 'dunlin';
const _address = 'https://sandpiper.example/plan';
const _sent = 'curlew';
const _folder = 'f-trips';

/// The storage, the connector's grants and its log, which outlive a server.
final class _World implements AuditSink {
  _World(this.state) {
    var p = page(
      _page,
      _title,
      ai: state == State.guarded ? 'guarded' : 'privileged',
      nodes: [
        box(_note, 'noted.note', simpleNote('$_noteWord $_address'), const Bounds(0, 0, 200, 40)),
        box(_ai, aiBoxTypeId, aiBoxData('$_aiWord $_address'), const Bounds(0, 100, 200, 40)),
      ],
    );
    if (state == State.disallowed) p = p.withMeta(p.meta.withBoxType(aiBoxTypeId, false));
    final b = p.node(_ai)! as BoxRecord;
    if (state == State.encrypted) {
      final fields = b.fields.set('noted', b.noted.set('encrypted', RawJson.encode(true)).toRaw());
      p = p.replaceNode(BoxRecord.tryRead(fields, fields.toRaw())!);
    }
    if (state == State.encryptedVersion) p = p.replaceNode(withMarkedVersion(b, 'cipher'));
    files = {
      binderFileName: utf8.encode(binder.write()),
      '$_page.canvas': utf8.encode(writePage(p)),
      '$_other.canvas': utf8.encode(writePage(page(_other, 'Harbour'))),
    };
    inbox.put(_folder, inboxNewFileBytes());
    grants = [
      if (state != State.noGrant && state != State.revokedGrant)
        Grant(binder.id, _folder, state == State.readGrant ? Permission.read : Permission.readAndFile),
    ];
    revoked = state == State.revokedConnection;
  }

  final State state;
  final Binder binder = Binder.create(title: 'Trips', color: binderPalette.first).withAiAccess(AiAccess.open);
  final String salt = newProjectSalt();
  late final Map<String, List<int>> files;
  late List<Grant> grants;
  late bool revoked;
  int revision = 1;
  MemoryInboxStore inbox = MemoryInboxStore();
  final List<String> log = [];
  int _entries = 0;

  late RemoteTools tools = _server();

  RemoteTools _server() => RemoteTools(_Grants(this), _Folders(this), inbox, this, deriveKey: (phrase, s) async => deriveProjectKey(phrase, s, iterations: 1));

  /// A new server over what the last one left.
  void restart() {
    inbox = inbox.restarted();
    tools = _server();
  }

  @override
  Future<void> record(AiMcpLogEntry entry, {String? binderId}) async => log.add(entry.encode());

  /// Takes the right to [a] away, as [away] says.
  void take(Act a, Away away) {
    revision++;
    switch (away) {
      case Away.grant:
        grants = [];
      case Away.connection:
        revoked = true;
      case Away.bySync when a == Act.file:
        final locked = (jsonDecode(binder.write()) as Map<String, Object?>)..['encryption'] = {'scheme': 'later'};
        files[binderFileName] = utf8.encode(jsonEncode(locked));
      case Away.bySync:
        final p = readPage(utf8.decode(files['$_page.canvas']!));
        files['$_page.canvas'] = utf8.encode(
          writePage(p.withMeta(PageMeta.tryRead(p.meta.fields.set(aiAccessKey, RawJson.encode('guarded')))!)),
        );
    }
  }

  Map<String, List<int>> get _stored => {...files, inboxFileName: inbox.files[_folder]!.bytes};

  Map<String, Object?> argsOf(Act a) => {
    ...switch (a) {
      Act.list || Act.describe => const <String, Object?>{},
      Act.readPage => {'page_id': _page},
      Act.readBox => {'box_id': _ai},
      Act.search => {'query': _aiWord},
      Act.append || Act.replace => {'box_id': _ai, 'mode': a.name, 'content': _sent},
      Act.createPage => {'title': _sent, 'parent_id': _page},
      Act.createBox => {'page_id': _page, 'content': _sent},
      Act.movePage => {'page_id': _page, 'parent_id': _other},
      Act.moveBox => {'page_id': _page, 'box_id': _ai, 'x': '1', 'y': '1'},
      Act.file => {'binder': 'Trips', 'entry_id': 'e${_entries++}', 'text': _sent},
    },
    if (const [State.readerCode, State.writerCode, State.organizeCode].contains(state)) 'code': 'noted_34${'0' * 13}1_${'z' * 43}',
  };

  Future<void> check(Act a, Cell cell) async {
    final before = _stored;
    final r = await tools.call('c1', a.tool, argsOf(a));
    final changed = changedBetween(before, _stored);
    void silent({bool titled = false}) {
      for (final s in [_aiWord, if (!titled) ...[_title, _noteWord, _address, _page]]) {
        expect(r.text, isNot(contains(s)), reason: '${a.tool} tells $s');
      }
    }

    expect([_title, _aiWord, _noteWord, _address, _sent, 'Trips'].where(log.join('\n').contains), isEmpty, reason: 'the log holds ids only');
    switch (cell) {
      case NotOffered():
        expect(r.text, '{"status":"no_such_tool"}');
        expect(changed, isEmpty);
      case Refused(:final text):
        expect((r.text, r.isError), (text, true));
        silent();
        expect(changed, isEmpty);
      case Unseen():
        expect(r.isError, isFalse, reason: r.text);
        silent();
        if (a == Act.search) expect((jsonDecode(r.text) as Map)['data'], isEmpty);
        expect(changed, isEmpty);
      case Allowed(:final placeholder):
        final json = jsonDecode(r.text) as Map<String, Object?>;
        expect(r.isError, isFalse, reason: r.text);
        expect(changed, a == Act.file ? {inboxFileName} : isEmpty);
        final data = json['data'];
        switch (a) {
          case Act.list:
            expect((data! as List).cast<Map<String, Object?>>().singleWhere((p) => p['id'] == _page)['title'], _title);
          case Act.search:
            expect(((data! as List).single as Map)['id'], _page);
          case Act.readPage || Act.readBox when placeholder:
            expect(data, contains('[encrypted box]'));
            silent(titled: true);
          case Act.readPage:
            expect(data, allOf(contains(_title), contains(_aiWord), contains(_noteWord)));
          case Act.readBox:
            expect(data, allOf(contains(_aiWord), isNot(contains(_noteWord)), isNot(contains(_title))));
          case Act.file:
            expect(json, {'status': 'filed'});
            expect(utf8.decode(inbox.files[_folder]!.bytes), allOf(startsWith(utf8.decode(before[inboxFileName]!)), contains(_sent)));
          default:
            fail('there is no such tool');
        }
    }
  }
}

final class _Grants implements GrantStore {
  _Grants(this.world);
  final _World world;

  @override
  Future<GrantSnapshot?> read(String connectionId) async => world.revoked || connectionId != 'c1'
      ? null
      : GrantSnapshot(const Connection('c1', 'Claude'), '${world.revision}', world.salt, world.grants);
}

final class _Folders implements FolderSource {
  _Folders(this.world);
  final _World world;

  @override
  Future<List<BinderFolder>> read(List<Grant> grants) async => [
    BinderFolder(world.binder.id, _folder, FolderState.listed, world.files, granted: grants.isNotEmpty),
  ];
}

void main() {
  test('the table has every action in every state', () {
    expect(tableGaps(table, State.values, Act.values), isEmpty);
  });

  test('the tools offered are those the table has a cell for', () {
    final offered = {
      for (final a in Act.values)
        if (table[State.fileGrant]![a] is! NotOffered) a.tool,
    };
    expect({for (final t in RemoteTools.tools) t.name}, offered);
  });

  for (final s in State.values) {
    group('${s.name}:', () {
      for (final a in Act.values) {
        final cell = table[s]?[a];
        if (cell == null || identical(cell, _noExpiry)) continue;
        // One that isn't offered is called all the same: there is no such tool.
        final noTool = s == State.revokedConnection && cell is NotOffered ? notConnected : cell;
        test('${a.name} is ${cell.runtimeType}', () => _World(s).check(a, noTool), skip: cell.finding);
        if (cell is! Allowed) continue;
        for (final away in Away.values) {
          final after = afterwards(a, away);
          test('${a.name}, its right taken away by ${away.name}: refused, after a restart too', () async {
            final w = _World(s);
            await w.check(a, cell);
            w.take(a, away);
            await w.check(a, after);
            w.restart();
            await w.check(a, after);
          }, skip: after.finding ?? cell.finding);
        }
      }
    });
  }
}
