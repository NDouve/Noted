// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show codeOf, token;
import 'fixture.dart';
import 'local_bench.dart';
import 'running_lock.dart';
import 'support/access_table.dart';

// Every AI action against every state, as the local server answers it with Noted
// closed (finish line, check 6). The table is what the decisions say; where the
// code differs the cell carries the finding and is skipped. `app/test/
// ai_access_table_test.dart` has the running app, which decides instead then, and
// `access_table_remote_test.dart` the remote connector.
//
// The page is Privileged, in the binder Trips, with a note and an AI box. The AI
// box is what `readBox`, `search`, `append`, `replace` and `moveBox` go to, but for
// an Organize code, which appends to and replaces the note it wrote.

enum Act {
  list, // list_pages
  readPage,
  readBox,
  search,
  append, // write_box, or edit_box with an Organize code
  replace,
  createPage, // create_page, under the page
  createBox, // create_box, an AI box on the page
  movePage,
  moveBox,
  file, // file_to_inbox
  describe, // describe_code
}

/// What a call brings.
enum Right { none, grant, fileGrant, binderReader, boxReader, writer, organize }

enum State {
  noGrant,
  readGrant,
  fileGrant,
  binderReader, // a Reader code of the binder
  boxReader, // a Reader code of the AI box
  writer, // its Writer code, that may replace the whole box
  organize,
  revoked,
  expired,
  guarded, // the page
  guardedOwnCode, // the page, with the AI box's own Writer code
  disallowed, // the page doesn't allow AI boxes
  disallowedOwnCode, // the same, with the box's own Writer code
  encrypted, // the AI box is marked encrypted
  encryptedOwnCode, // the same, with the box's own Writer code
  encryptedVersion, // a version the AI box records is
  // The same with a code that isn't the action's usual one.
  guardedReader,
  guardedOrganize,
  disallowedReader,
  disallowedBoxReader,
  disallowedOrganize, // the page doesn't allow flow boxes either, and a flow box is what `edit_box` goes to
  encryptedReader,
  encryptedBoxReader,
  encryptedOrganize,
  encryptedVersionReader,
  encryptedVersionOrganize,
  expiredOrganize,
}

/// From [State.revoked] on: the right that would do the action were it not for the state.
const usual = {
  Act.list: Right.grant,
  Act.readPage: Right.grant,
  Act.readBox: Right.grant,
  Act.search: Right.grant,
  Act.append: Right.writer,
  Act.replace: Right.writer,
  Act.createPage: Right.organize,
  Act.createBox: Right.organize,
  Act.movePage: Right.organize,
  Act.moveBox: Right.organize,
  Act.file: Right.fileGrant,
  Act.describe: Right.writer,
};

/// A grant can't be told as revoked, nor expire: there the reads bring a code.
final usualCode = {...usual, Act.list: Right.binderReader, Act.readPage: Right.binderReader, Act.readBox: Right.boxReader, Act.search: Right.binderReader};

Right rightOf(State s, Act a) => switch (s) {
  State.noGrant => Right.none,
  State.readGrant => Right.grant,
  State.fileGrant => Right.fileGrant,
  State.binderReader || State.guardedReader || State.disallowedReader || State.encryptedReader || State.encryptedVersionReader => Right.binderReader,
  State.boxReader || State.disallowedBoxReader || State.encryptedBoxReader => Right.boxReader,
  State.writer || State.guardedOwnCode || State.disallowedOwnCode || State.encryptedOwnCode => Right.writer,
  State.organize ||
  State.guardedOrganize ||
  State.disallowedOrganize ||
  State.encryptedOrganize ||
  State.encryptedVersionOrganize ||
  State.expiredOrganize => Right.organize,
  State.revoked || State.expired => usualCode[a]!,
  State.guarded || State.disallowed || State.encrypted || State.encryptedVersion => usual[a]!,
};

const yes = Allowed(), placeholder = Allowed.placeholder(), unseen = Unseen();

const noPage = Refused('No page with id "$_page".');
const noBox = Refused('No box with id "$_ai".');
const noBoxCode = Refused('No such box, or this code does not reach it.');
const noCode = Refused(
  'write_box needs code_alias: the name the user saved a code under in Noted. Ask the user to save it there. '
  "Don't ask for a code in the chat.",
);
const noOrganize = Refused(
  'The steward tools needs code_alias: the name the user saved a code under in Noted. Ask the user to save it there. '
  "Don't ask for a code in the chat.",
);
const badCode = Refused(badCodeText);
const wrongRole = Refused(
  'This code does not allow that. A Reader code cannot write, and a box code reads only its own box (with read_box), not pages.',
);
const expired = Refused("The code has expired. Ask the user to extend it or issue a new one in Noted. Don't ask for a code in the chat.");
const notReached = Refused(stewardNotReachableText);
const conflicted = Refused('The box has a sync conflict in Noted and cannot be written to. Nothing was changed.');
const notWritable = Refused('This box does not take writes from an AI right now. Nothing was changed.');
const needsNoted = Refused('This needs Noted running: codes are checked by the app. Open Noted and try again.');
const notChosen = Refused('{"status":"no_such_binder"}');
const readOnly = Refused('{"status":"read_only"}');
const noCodeHere = Refused(
  '{"status":"invalid_arguments","data":"file_to_inbox takes no code and no alias: it files to the binders the user chose in Noted."}',
);

/// What the server answers with Noted closed. 0109 and 0338: page access and
/// grants. 0108, 0117: box codes. 0239, 0244: Organize. 0339: filing. 0111, 0166:
/// types. 0345: encrypted marks. A code is described by a running Noted only.
const Map<State, Map<Act, Cell>> _table = {
  State.noGrant: {
    Act.list: unseen,
    Act.readPage: noPage,
    Act.readBox: noBox,
    Act.search: unseen,
    Act.append: noCode,
    Act.replace: noCode,
    Act.createPage: noOrganize,
    Act.createBox: noOrganize,
    Act.movePage: noOrganize,
    Act.moveBox: noOrganize,
    Act.file: notChosen,
    Act.describe: badCode,
  },
  State.readGrant: {
    Act.list: yes,
    Act.readPage: yes,
    Act.readBox: yes,
    Act.search: yes,
    Act.append: noCode,
    Act.replace: noCode,
    Act.createPage: noOrganize,
    Act.createBox: noOrganize,
    Act.movePage: noOrganize,
    Act.moveBox: noOrganize,
    Act.file: readOnly,
    Act.describe: badCode,
  },
  State.fileGrant: {
    Act.list: yes,
    Act.readPage: yes,
    Act.readBox: yes,
    Act.search: yes,
    Act.append: noCode,
    Act.replace: noCode,
    Act.createPage: noOrganize,
    Act.createBox: noOrganize,
    Act.movePage: noOrganize,
    Act.moveBox: noOrganize,
    Act.file: yes,
    Act.describe: badCode,
  },
  State.binderReader: {
    Act.list: yes,
    Act.readPage: yes,
    Act.readBox: yes,
    Act.search: yes,
    Act.append: wrongRole,
    Act.replace: wrongRole,
    Act.createPage: badCode,
    Act.createBox: badCode,
    Act.movePage: badCode,
    Act.moveBox: badCode,
    Act.file: noCodeHere,
    Act.describe: needsNoted,
  },
  State.boxReader: {
    Act.list: wrongRole,
    Act.readPage: wrongRole,
    Act.readBox: yes,
    Act.search: wrongRole,
    Act.append: wrongRole,
    Act.replace: wrongRole,
    Act.createPage: badCode,
    Act.createBox: badCode,
    Act.movePage: badCode,
    Act.moveBox: badCode,
    Act.file: noCodeHere,
    Act.describe: needsNoted,
  },
  State.writer: {
    Act.list: wrongRole,
    Act.readPage: wrongRole,
    Act.readBox: yes,
    Act.search: wrongRole,
    Act.append: yes,
    Act.replace: yes,
    Act.createPage: badCode,
    Act.createBox: badCode,
    Act.movePage: badCode,
    Act.moveBox: badCode,
    Act.file: noCodeHere,
    Act.describe: needsNoted,
  },
  State.organize: {
    Act.list: yes,
    Act.readPage: yes,
    Act.readBox: yes,
    Act.search: yes,
    Act.append: yes,
    Act.replace: yes,
    Act.createPage: yes,
    Act.createBox: yes,
    Act.movePage: yes,
    Act.moveBox: yes,
    Act.file: noCodeHere,
    Act.describe: needsNoted,
  },
  State.revoked: {
    Act.list: badCode,
    Act.readPage: badCode,
    Act.readBox: badCode,
    Act.search: badCode,
    Act.append: badCode,
    Act.replace: badCode,
    Act.createPage: badCode,
    Act.createBox: badCode,
    Act.movePage: badCode,
    Act.moveBox: badCode,
    Act.file: notChosen,
    Act.describe: needsNoted,
  },
  State.expired: {
    Act.list: expired,
    Act.readPage: expired,
    Act.readBox: expired,
    Act.search: expired,
    Act.append: expired,
    Act.replace: expired,
    Act.createPage: expired,
    Act.createBox: expired,
    Act.movePage: expired,
    Act.moveBox: expired,
    Act.file: NotOffered('a grant has no expiry, and file_to_inbox takes no code'),
    Act.describe: needsNoted,
  },
  State.guarded: {
    Act.list: unseen,
    Act.readPage: noPage,
    Act.readBox: noBox,
    Act.search: unseen,
    Act.append: yes, // 0108: a box's codes don't ask what its page is
    Act.replace: yes,
    Act.createPage: notReached,
    Act.createBox: notReached,
    Act.movePage: notReached,
    Act.moveBox: notReached,
    Act.file: yes, // 0339: the inbox is the binder's, and nothing is read
    Act.describe: needsNoted,
  },
  State.guardedOwnCode: {
    Act.list: wrongRole,
    Act.readPage: wrongRole,
    Act.readBox: yes,
    Act.search: wrongRole,
    Act.append: yes,
    Act.replace: yes,
    Act.createPage: badCode,
    Act.createBox: badCode,
    Act.movePage: badCode,
    Act.moveBox: badCode,
    Act.file: noCodeHere,
    Act.describe: needsNoted,
  },
  State.disallowed: {
    Act.list: yes,
    Act.readPage: yes, // 0111: the server still reads such boxes
    Act.readBox: yes,
    Act.search: yes,
    Act.append: notWritable,
    Act.replace: notWritable,
    Act.createPage: yes,
    Act.createBox: notWritable,
    Act.movePage: yes,
    Act.moveBox: notWritable,
    Act.file: yes,
    Act.describe: needsNoted,
  },
  State.disallowedOwnCode: {
    Act.list: wrongRole,
    Act.readPage: wrongRole,
    Act.readBox: yes,
    Act.search: wrongRole,
    Act.append: notWritable,
    Act.replace: notWritable,
    Act.createPage: badCode,
    Act.createBox: badCode,
    Act.movePage: badCode,
    Act.moveBox: badCode,
    Act.file: noCodeHere,
    Act.describe: needsNoted,
  },
  State.encrypted: {
    Act.list: yes,
    Act.readPage: placeholder,
    Act.readBox: placeholder,
    Act.search: unseen,
    Act.append: badCode, // 0345: a code in its settings isn't read
    Act.replace: badCode,
    Act.createPage: yes,
    Act.createBox: yes,
    Act.movePage: yes,
    Act.moveBox: notWritable,
    Act.file: yes,
    Act.describe: needsNoted,
  },
  State.encryptedOwnCode: {
    Act.list: badCode,
    Act.readPage: badCode,
    Act.readBox: badCode,
    Act.search: badCode,
    Act.append: badCode,
    Act.replace: badCode,
    Act.createPage: badCode,
    Act.createBox: badCode,
    Act.movePage: badCode,
    Act.moveBox: badCode,
    Act.file: noCodeHere,
    Act.describe: needsNoted,
  },
  State.encryptedVersion: {
    Act.list: yes,
    Act.readPage: placeholder,
    Act.readBox: placeholder,
    Act.search: unseen,
    Act.append: badCode,
    Act.replace: badCode,
    Act.createPage: yes,
    Act.createBox: yes,
    Act.movePage: yes,
    Act.moveBox: conflicted,
    Act.file: yes,
    Act.describe: needsNoted,
  },
};

/// Every state.
final Map<State, Map<Act, Cell>> table = {
  ..._table,
  State.guardedReader: {..._table[State.binderReader]!, ..._hiddenPage},
  State.guardedOrganize: {
    ..._table[State.organize]!,
    ..._hiddenPage,
    for (final a in const [Act.append, Act.replace, Act.createPage, Act.createBox, Act.movePage, Act.moveBox]) a: notReached,
  },
  // 0111: read as ever, and the type's boxes take no change.
  State.disallowedReader: _table[State.binderReader]!,
  State.disallowedBoxReader: _table[State.boxReader]!,
  State.disallowedOrganize: {
    ..._table[State.organize]!,
    for (final a in const [Act.append, Act.replace, Act.createBox, Act.moveBox]) a: notWritable,
  },
  // 0239, 0345: the box is never read, nor a code in it; the rest of the page is.
  State.encryptedReader: {..._table[State.binderReader]!, ..._sealedBox},
  State.encryptedBoxReader: _table[State.encryptedOwnCode]!,
  State.encryptedOrganize: {..._table[State.organize]!, ..._sealedBox, Act.moveBox: notWritable},
  State.encryptedVersionReader: {..._table[State.binderReader]!, ..._sealedBox},
  State.encryptedVersionOrganize: {..._table[State.organize]!, ..._sealedBox, Act.moveBox: conflicted},
  State.expiredOrganize: {..._table[State.expired]!, Act.file: noCodeHere},
};

const _hiddenPage = {Act.list: unseen, Act.readPage: noPage, Act.readBox: noBox, Act.search: unseen};
const _sealedBox = {Act.list: yes, Act.readPage: placeholder, Act.readBox: placeholder, Act.search: unseen};

const _guardedPage = {State.guarded, State.guardedOwnCode, State.guardedReader, State.guardedOrganize};
const _typesOff = {State.disallowed, State.disallowedOwnCode, State.disallowedReader, State.disallowedBoxReader, State.disallowedOrganize};
const _markedBox = {State.encrypted, State.encryptedOwnCode, State.encryptedReader, State.encryptedBoxReader, State.encryptedOrganize};
const _markedVersion = {State.encryptedVersion, State.encryptedVersionReader, State.encryptedVersionOrganize};

/// The cell that holds once the right of [s] and [a] is taken [away].
Cell afterwards(State s, Act a, Away away) => switch (rightOf(s, a)) {
  Right.grant || Right.fileGrant => table[a != Act.file && away == Away.bySync ? State.guarded : State.noGrant]![a]!,
  Right.binderReader when away == Away.bySync => table[State.guarded]![a]!,
  _ => table[State.revoked]![a]!,
};

/// How a right goes: by the user on this computer, or with a file that another
/// computer changed.
enum Away { here, bySync }

const _page = 'd3000000000000a1', _other = 'd3000000000000a2';
const _ai = 'aiq', _note = 'ntq', _flow = 'flq';
const _title = 'Kittiwake ledger', _aiWord = 'merganser', _noteWord = 'dunlin';
const _address = 'https://sandpiper.example/plan', _linked = 'd3000000000000ff';
const _sent = 'curlew';
const _steward = '51e0a4d000000001';

const _idBinderReader = '3400000000000001', _idBoxReader = '3400000000000002', _idWriter = '3400000000000003', _idOrganize = '3400000000000004';

Map<String, Object?> _addItem(String id, String title) => {'op': 'addItem', 'id': id, 'title': title};

final class _World {
  _World(this.state) {
    final trips = File('${b.folder('Trips')}/$binderFileName');
    _saveBinder(trips.path);
    final note = stewardNewNoteData(
      '$_noteWord [there]($_address)',
      code: _idOrganize,
      stewardId: _steward,
    );
    var p = page(
      _page,
      _title,
      ai: _guardedPage.contains(state) ? 'guarded' : 'privileged',
      nodes: [box(_note, 'noted.note', note, const Bounds(0, 0, 200, 40)), _aiBox()],
    );
    if (_typesOff.contains(state)) p = p.withMeta(p.meta.withBoxType(aiBoxTypeId, false));
    if (state == State.disallowedOrganize) {
      final flow = stewardNewFlowData([_addItem('i1', _noteWord)], code: _idOrganize, stewardId: _steward) as FlowOpsApplied;
      p = p.withMeta(p.meta.withBoxType(flowTypeId, false)).insertNode(box(_flow, flowTypeId, flow.data.toJson(), const Bounds(0, 200, 200, 40)));
    }
    if (_markedBox.contains(state)) p = p.replaceNode(_marked(p.node(_ai)! as BoxRecord));
    if (_markedVersion.contains(state)) p = p.replaceNode(withMarkedVersion(p.node(_ai)! as BoxRecord, 'cipher'));
    save(p);
    File('${b.folder('Trips')}/$_other.canvas').writeAsStringSync(writePage(page(_other, 'Harbour', ai: 'privileged')));
    _saveCodes();
  }

  final State state;
  final LocalBench b = LocalBench();
  int _entries = 0;

  DateTime? get _expires => state == State.expired || state == State.expiredOrganize ? DateTime.utc(2026, 2) : null;

  static BoxRecord _marked(BoxRecord b) {
    final fields = b.fields.set('noted', b.noted.set('encrypted', RawJson.encode(true)).toRaw());
    return BoxRecord.tryRead(fields, fields.toRaw())!;
  }

  String get pagePath => 'Trips/$_page.canvas';
  File get _file => File('${b.folder('Trips')}/$_page.canvas');
  NotedPage get saved => readPage(_file.readAsStringSync());
  void save(NotedPage p) => _file.writeAsStringSync(writePage(p));

  // As a sync client brings a file: written elsewhere, then renamed into place.
  void _arrive(File to, String text) => (File('${b.root.path}/arriving')..writeAsStringSync(text)).renameSync(to.path);

  BoxRecord _aiBox({List<String>? revoked}) {
    Map<String, Object?> code(String id, AiCodeRole role) => BoxSettingsCode.entry(
      id: id,
      role: role,
      label: 'A chat',
      hash: aiKeyHash(token(id).split('_').last),
      created: DateTime.utc(2026),
      expires: _expires,
      box: _ai,
      page: _page,
    );
    final gone = revoked ?? (state == State.revoked ? const [_idBoxReader, _idWriter] : const <String>[]);
    return box(_ai, aiBoxTypeId, {
      ...aiBoxData('$_aiWord $_address'),
      boxSettingsKey: {
        'v': boxSettingsVersion,
        'owner': stewardOwnerOf(_idOrganize, _steward),
        'access': {
          'codes': [code(_idBoxReader, AiCodeRole.reader), code(_idWriter, AiCodeRole.writer)],
          if (gone.isNotEmpty) 'revoked': gone,
          'closedWrites': true,
          'writerPermission': 'full',
        },
      },
    }, const Bounds(0, 100, 200, 40));
  }

  void _saveBinder(String path, {bool revoked = false}) {
    final b = Binder.parse(File('${this.b.folder('Trips')}/$binderFileName').readAsStringSync());
    var s = StewardSettings.fresh(_steward)
        .withCode(
          StewardCode.entry(
            id: _idOrganize,
            label: 'Steward',
            hash: aiKeyHash(token(_idOrganize).split('_').last),
            created: DateTime.utc(2026),
            expires: _expires,
            binder: b.id,
            box: _steward,
          ),
        )
        .withClosedWrites(true);
    if (revoked || state == State.revoked) s = s.withRevoked([_idOrganize]);
    File(path).writeAsStringSync(b.withSteward(s.json).write());
  }

  // This computer's store: the page codes, and what the user allowed here.
  void _saveCodes({bool revoked = false}) {
    final binder = AiCodeTarget.binder(b.idOf('Trips'));
    File('${b.data.path}/$aiAccessFileName').writeAsStringSync(
      jsonEncode({
        'format': 1,
        'codes': [
          codeOf(idTrips, binder).toJson(),
          codeOf(_idBinderReader, binder, expires: _expires, revoked: revoked || state == State.revoked ? DateTime.utc(2026, 2) : null).toJson(),
          for (final id in [_idBoxReader, _idWriter])
            {
              'id': id,
              'local': true,
              'approved': '2026-01-02T00:00:00.000Z',
              'grantedUnder': const AiGrantedUnder(writerPermission: AiWriterPermission.full, closedWrites: true, askBeforeWrite: false).toJson(),
            },
        ],
        'stewardApprovals': [
          {
            'code': _idOrganize,
            'binder': b.idOf('Trips'),
            'box': _steward,
            'approved': '2026-01-02T00:00:00.000Z',
            'grantedUnder': {'closedWrites': true},
          },
        ],
      }),
    );
  }

  void _choose(Right by) => b.choose([
    if (by == Right.grant) b.grant('Trips'),
    if (by == Right.fileGrant && state != State.revoked) b.grant('Trips', file: true),
  ]);

  /// The tool of [a] with [by], and its arguments.
  (String, Map<String, Object?>) _callOf(Act a, Right by) {
    final code = switch (by) {
      Right.binderReader => _idBinderReader,
      Right.boxReader => _idBoxReader,
      Right.writer => _idWriter,
      Right.organize => _idOrganize,
      _ => null,
    };
    final (tool, args) = switch (a) {
      Act.list => ('list_pages', const <String, Object?>{}),
      Act.readPage => ('read_page', {'page_id': _page}),
      Act.readBox => ('read_box', {'box_id': _ai}),
      Act.search => ('search', {'query': _aiWord}),
      Act.append || Act.replace when state == State.disallowedOrganize => (
        'edit_box',
        {
          'page_id': _page,
          'box_id': _flow,
          'ops': [
            if (a == Act.append)
              _addItem('i2', _sent)
            else
              {
                'op': 'updateItem',
                'id': 'i1',
                'fields': {'title': _sent},
                'expect': {'title': _noteWord},
              },
          ],
        },
      ),
      Act.append || Act.replace when by == Right.organize => (
        'edit_box',
        {'page_id': _page, 'box_id': _note, 'mode': a.name, 'content': _sent},
      ),
      Act.append || Act.replace => ('write_box', {'box_id': _ai, 'mode': a.name, 'content': _sent}),
      Act.createPage => ('create_page', {'title': _sent, 'parent_id': _page}),
      Act.createBox => ('create_box', {'page_id': _page, 'type': 'ai'}),
      Act.movePage => ('move_page', {'page_id': _page, 'parent_id': _other}),
      Act.moveBox => ('move_box', {'page_id': _page, 'box_id': _ai, 'x': '40', 'y': '300'}),
      Act.file => ('file_to_inbox', {'binder': 'Trips', 'entry_id': 'e${_entries++}', 'text': _sent}),
      Act.describe => ('describe_code', const <String, Object?>{}),
    };
    return (tool, {...args, if (code != null) 'code': token(code)});
  }

  /// Whether the test holds Noted's running lock.
  bool locked = false;

  Map<String, List<int>> files() => filesUnder(b.root, but: const {aiMcpLogFileName}, held: locked ? '${b.data.path}/$aiRunningLockFileName' : null);

  /// Does [a] as [state] has it and checks it against [cell].
  Future<void> check(Act a, Cell cell, {bool choose = true}) async {
    printOnFailure('asked: ${a.name}');
    final by = rightOf(state, a);
    if (choose) _choose(by);
    final before = files();
    final was = saved;
    final (tool, args) = _callOf(a, by);
    final r = await b.call(tool, args);
    final now = files();
    final changed = changedBetween(before, now);
    final asked = args.values.join('\n');
    // What the page and its boxes are must never be told by one that is not allowed.
    void silent(String text, {bool titled = false}) {
      for (final s in [if (!titled) _title, _aiWord, if (!titled) _noteWord, if (!titled) _address, _linked, if (!asked.contains(_page) && !titled) _page]) {
        if (!asked.contains(s)) expect(text, isNot(contains(s)), reason: '$tool tells $s');
      }
    }

    expect([_title, _aiWord, _noteWord, _address, _sent].where(b.rawLog.contains), isEmpty, reason: 'the log holds ids only');
    switch (cell) {
      case NotOffered():
        fail('nothing to do');
      case Refused(:final text):
        expect((r.text, r.error), (text, true));
        silent(r.text);
        expect(changed, isEmpty);
      case Unseen():
        expect(r.error, isFalse, reason: r.text);
        silent(r.text.replaceFirst('"query": "$_aiWord"', ''));
        if (a == Act.search) expect((jsonDecode(r.text) as Map)['results'], isEmpty);
        expect(changed, isEmpty);
      case Allowed(:final placeholder):
        expect(r.error, isFalse, reason: r.text);
        final box = !changed.contains(pagePath) ? null : saved.node(_ai)! as BoxRecord;
        final rest = {
          for (final n in was.nodes) n.id: n.toRaw().text,
        };
        void others(Set<String> but) => expect(
          {for (final n in saved.nodes) n.id: n.toRaw().text}..removeWhere((k, _) => but.contains(k)),
          {...rest}..removeWhere((k, _) => but.contains(k)),
          reason: 'the other boxes stay byte for byte',
        );
        switch (a) {
          case Act.list:
            final pages = ((jsonDecode(r.text) as Map)['pages'] as List).cast<Map<String, Object?>>();
            expect(pages.singleWhere((p) => p['id'] == _page)['title'], _title);
            expect(changed, isEmpty);
          case Act.readPage || Act.readBox when placeholder:
            expect(r.text, contains('[encrypted box]'));
            silent(r.text, titled: true);
            expect(changed, isEmpty);
          case Act.readPage:
            expect(r.text, allOf(contains(_title), contains(_aiWord), contains(_noteWord)));
            expect(changed, isEmpty);
          case Act.readBox:
            expect(r.text, contains(_aiWord));
            expect(r.text, isNot(contains(_noteWord)));
            expect(r.text, isNot(contains(_title)));
            expect(changed, isEmpty);
          case Act.search:
            final found = ((jsonDecode(r.text) as Map)['results'] as List).cast<Map<String, Object?>>();
            expect(found.single['id'], _page);
            expect(changed, isEmpty);
          case Act.append || Act.replace when rightOf(state, a) == Right.organize:
            expect(changed, {pagePath});
            final text = (saved.node(_note)! as BoxRecord).snapshotText;
            expect(text, contains(_sent));
            expect(text.contains(_noteWord), a == Act.append);
            others({_note});
          case Act.append || Act.replace:
            expect(changed, {pagePath});
            expect(box!.snapshotText, contains(_sent));
            expect(box.snapshotText.contains(_aiWord), a == Act.append);
            others({_ai});
          case Act.createPage:
            final made = readPage(utf8.decode(now[changed.single]!));
            expect((made.meta.parentId, made.meta.title), (_page, _sent));
          case Act.createBox:
            expect(changed, {pagePath});
            final made = saved.nodes.singleWhere((n) => !rest.containsKey(n.id)) as BoxRecord;
            expect((made.typeId, made.snapshotText), (aiBoxTypeId, ''));
            others({made.id});
          case Act.movePage:
            expect(changed, {pagePath});
            expect(saved.meta.parentId, _other);
            others({});
          case Act.moveBox:
            expect(changed, {pagePath});
            expect((box!.bounds.x, box.bounds.y), (40, 300));
            others({_ai});
          case Act.file:
            expect(changed, {'Trips/$inboxFileName'});
            expect(utf8.decode(now['Trips/$inboxFileName']!), contains(_sent));
            expect(r.text, '{"status":"filed"}');
          case Act.describe:
            fail('it needs a running Noted');
        }
    }
  }

  /// Takes the right [a] needs away, as [away] says.
  void take(Act a, Away away) {
    final synced = away == Away.bySync;
    switch (rightOf(state, a)) {
      case Right.none:
        fail('there is no right');
      case Right.grant || Right.fileGrant when !synced:
        b.choose([]);
      case Right.fileGrant when a == Act.file:
        b.replaceFolder('Trips');
      case Right.binderReader when !synced:
        _saveCodes(revoked: true);
      case Right.grant || Right.fileGrant || Right.binderReader:
        _arrive(_file, writePage(saved.withMeta(PageMeta.tryRead(saved.meta.fields.set(aiAccessKey, RawJson.encode('guarded')))!)));
      case Right.boxReader || Right.writer:
        final gone = _aiBox(revoked: const [_idBoxReader, _idWriter]);
        // From another computer, as the other side of a conflict.
        if (!synced) return save(saved.replaceNode(gone));
        final theirs = (saved.node(_ai)! as BoxRecord).withConflicts([BoxConflict.other(node: gone.toRaw(), at: 1)]);
        _arrive(_file, writePage(saved.replaceNode(theirs)));
      case Right.organize when synced:
        // The cloud's copy of the binder file, beside it.
        _saveBinder('${b.root.path}/arriving', revoked: true);
        File('${b.root.path}/arriving').renameSync('${b.folder('Trips')}/noted-binder-PC.json');
      case Right.organize:
        _saveBinder('${b.folder('Trips')}/$binderFileName', revoked: true);
    }
  }
}

void main() {
  test('the table has every action in every state', () {
    expect(tableGaps(table, State.values, Act.values), isEmpty);
  });

  test('a held running lock hides no change', () async {
    final b = LocalBench();
    final path = '${b.data.path}/$aiRunningLockFileName';
    final lock = await RunningLock.hold(b.data);
    Map<String, List<int>> now() => filesUnder(b.root, held: path);
    final before = now();
    final store = File('${b.data.path}/$aiAccessFileName');
    final bytes = store.readAsBytesSync();
    expect(changedBetween(before, now()), isEmpty);

    store.writeAsBytesSync([...bytes]..[bytes.length ~/ 2] ^= 1);
    expect(changedBetween(before, now()), {'data/$aiAccessFileName'}, reason: 'one byte');
    store.writeAsBytesSync(bytes);
    final made = File('${b.data.path}/made')..writeAsStringSync('');
    expect(changedBetween(before, now()), {'data/made'});
    made.deleteSync();
    // The lock file of another folder is a file like any other.
    final other = File('${b.folder('Trips')}/$aiRunningLockFileName')..writeAsStringSync('a');
    final then = now();
    other.writeAsStringSync('b');
    expect(changedBetween(then, now()), {'Trips/$aiRunningLockFileName'});
    other.deleteSync();

    await lock.release();
    File(path).writeAsStringSync('a');
    expect(changedBetween(before, now()), {'data/$aiRunningLockFileName'}, reason: 'its size');
    final free = filesUnder(b.root);
    File(path).writeAsStringSync('b');
    expect(changedBetween(free, filesUnder(b.root)), {'data/$aiRunningLockFileName'}, reason: 'its bytes, when it is not held');
    File(path).deleteSync();
    expect(now, throwsStateError);
  });

  test('another file that can not be read fails the comparison', () async {
    final b = LocalBench();
    await RunningLock.holdFile('${b.data.path}/$aiAccessFileName');
    expect(() => filesUnder(b.root, held: '${b.data.path}/$aiRunningLockFileName'), throwsA(isA<FileSystemException>()));
  }, skip: Platform.isWindows ? null : 'a locked file is still read here');

  for (final s in State.values) {
    group('${s.name}:', () {
      // What changes nothing is asked of one server; [check] shows that it did not.
      late _World shared;
      setUpAll(() => shared = _World(s));

      for (final a in Act.values) {
        final cell = table[s]?[a];
        if (cell == null || cell is NotOffered) continue;
        final changes = cell is Allowed && a.index >= Act.append.index;
        test('${a.name} is ${cell.runtimeType}', () => (changes ? _World(s) : (shared..b.restart())).check(a, cell), skip: cell.finding);
      }

      for (final away in Away.values) {
        // The actions that rest on the same right lose it together; but what takes
        // a filing away by a sync is another folder, not the page.
        final sets = <(Right, bool), List<Act>>{};
        for (final a in Act.values) {
          if (table[s]?[a] is! Allowed) continue;
          (sets[(rightOf(s, a), a == Act.file && away == Away.bySync)] ??= []).add(a);
        }
        for (final MapEntry(key: (right, _), value: acts) in sets.entries) {
          test('the ${right.name} taken away ${away.name}: ${acts.map((a) => a.name).join(', ')} refused, after a restart too', () async {
            final w = _World(s);
            // Used once, so nothing that a server keeps is asked for the first time after.
            w._choose(right);
            for (final a in acts) {
              final (tool, args) = w._callOf(a, right);
              final first = await w.b.call(tool, args);
              expect(first.error, isFalse, reason: '$tool: ${first.text}');
            }
            w.take(acts.first, away);
            for (final a in acts) {
              await w.check(a, afterwards(s, a, away), choose: false);
            }
            w.b.restart();
            for (final a in acts) {
              await w.check(a, afterwards(s, a, away), choose: false);
            }
          });
        }
      }
    });
  }

  // With Noted running the app decides (`app/test/ai_access_table_test.dart`);
  // these say that the server asks it, does nothing by itself and gives no more
  // than a yes covers.
  group('Noted runs', () {
    const holders = [State.readGrant, State.fileGrant, State.binderReader, State.boxReader, State.writer, State.organize];
    final allowed = [
      for (final s in holders)
        for (final a in Act.values)
          if (table[s]![a] is Allowed && a != Act.file) (s, a),
    ];

    for (final s in holders) {
      test('and only its lock answers, ${s.name}: busy, and nothing is written', () async {
        final w = _World(s);
        w._choose(rightOf(s, Act.list));
        final lock = await RunningLock.hold(w.b.data);
        w.locked = true;
        for (final a in Act.values) {
          if (allowed.contains((s, a))) await w.check(a, const Refused(notedBusyText), choose: false);
        }
        if (s == State.fileGrant) await w.check(Act.file, yes, choose: false);
        await lock.release();
      });

      test('and refuses, ${s.name}: refused, and nothing is written', () async {
        final w = _World(s);
        w._choose(rightOf(s, Act.list));
        // As new as the server: an older Noted gets other words (older_than_binder_test.dart).
        await w.b.run((_) => AiLinkResponse.error(AiLinkCode.badCode).encode(), features: aiLinkFeatures);
        w.locked = true;
        for (final a in Act.values) {
          if (!allowed.contains((s, a))) continue;
          final granted = const [Right.grant, Right.fileGrant].contains(rightOf(s, a));
          await w.check(a, granted ? table[State.noGrant]![a]! : badCode, choose: false);
        }
        if (s == State.fileGrant) await w.check(Act.file, yes, choose: false);
      });
    }

    // It says yes to everything, also where it should not. A code it can't read
    // (revoked, expired, in an encrypted box) is for it to refuse.
    for (final s in State.values) {
      if (const [State.noGrant, State.revoked, State.expired, State.encryptedOwnCode, State.encryptedBoxReader, State.expiredOrganize].contains(s)) continue;
      test('and grants, ${s.name}: a read gives what the table says, no more', () async {
        final w = _World(s);
        await w.b.run(
          (r) => AiLinkResponse.granted(
            const [_idBoxReader, _idWriter].contains(parseAiToken(r.code)!.id)
                ? const AiLinkBoxGrant(page: _page, box: _ai)
                : const AiLinkPagesGrant(pages: [_page, _other]),
          ).encode(),
        );
        w.locked = true;
        for (final a in const [Act.list, Act.readPage, Act.readBox, Act.search]) {
          await w.check(a, table[s]![a]!);
        }
      });
    }

    test('a change and describe_code go to it, and the server writes nothing', () async {
      final w = _World(State.organize);
      final noted = await w.b.run(
        (r) => switch (r) {
          AiLinkWriteBox(:final box) => AiLinkResponse.written(box: box),
          AiLinkDescribeCode() => AiLinkResponse.described(kind: 'box', id: _ai, role: 'writer'),
          _ => const AiLinkStewardDone({'page': _page}),
        }.encode(),
      );
      w.locked = true;
      final before = w.files();
      for (final (a, by) in [
        for (final a in const [Act.append, Act.replace, Act.describe]) (a, Right.writer),
        for (final a in const [Act.append, Act.replace, Act.createPage, Act.createBox, Act.movePage, Act.moveBox]) (a, Right.organize),
      ]) {
        final (tool, args) = w._callOf(a, by);
        final sent = noted.requests.length;
        final r = await w.b.call(tool, args);
        expect(r.error, isFalse, reason: r.text);
        final request = noted.requests.last;
        expect(noted.requests, hasLength(sent + 1));
        expect(request, switch (a) {
          Act.describe => isA<AiLinkDescribeCode>(),
          Act.append || Act.replace when by == Right.writer => isA<AiLinkWriteBox>(),
          _ => isA<AiLinkSteward>(),
        });
        expect(w.files(), before);
      }
    });
  });
}
