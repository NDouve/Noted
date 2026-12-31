// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/alias_world.dart';
import 'support/busy_retry.dart';

// Every AI action against every state, as Noted decides it while it runs (finish
// line, check 6). The table is what the decisions say; where the code differs the
// cell carries the finding and is skipped. The local server's table, with Noted
// closed, is `packages/noted_mcp/test/access_table_local_test.dart`.
//
// The page is Privileged, in an Open binder, with a note and an AI box that the
// binder's steward made. Each cell is asked with the page open and with it closed.
//
// For a read the app answers which pages, or which box, a code may read; what is in
// them the server takes from the saved files (invariant 4).

enum Act {
  list,
  readPage,
  readBox, // the AI box
  search,
  append, // to the AI box, or with an Organize code to the steward's note
  replace,
  createPage, // under the page
  createBox, // an AI box on the page
  movePage,
  moveBox, // the AI box
  file,
  describe,
}

/// The code a request brings.
enum Right { unknown, binderReader, boxReader, writer, organize }

enum State {
  noGrant, // and no code that was ever issued
  readGrant, // the reads by the Reader that setup made, a change by a saved code on the grants
  fileGrant,
  binderReader,
  boxReader,
  writer, // may replace the whole box
  organize,
  revoked,
  expired,
  guarded, // the page
  guardedOwnCode, // the page, with the AI box's own Writer code
  disallowed, // the page doesn't allow AI boxes
  disallowedOwnCode,
  encrypted, // the AI box is marked encrypted
  encryptedOwnCode,
  encryptedVersion, // a version the AI box records is
  // The same with an Organize code for every action.
  guardedOrganize,
  disallowedOrganize, // the page doesn't allow flow boxes either, and a flow box is what `append` and `replace` go to
  encryptedOrganize,
  encryptedVersionOrganize,
  expiredOrganize,
}

/// The right that would do the action were it not for the state.
const usual = {
  Act.list: Right.binderReader,
  Act.readPage: Right.binderReader,
  Act.readBox: Right.binderReader,
  Act.search: Right.binderReader,
  Act.append: Right.writer,
  Act.replace: Right.writer,
  Act.createPage: Right.organize,
  Act.createBox: Right.organize,
  Act.movePage: Right.organize,
  Act.moveBox: Right.organize,
  Act.describe: Right.binderReader,
};

Right rightOf(State s, Act a) => switch (s) {
  State.noGrant => Right.unknown,
  State.binderReader => Right.binderReader,
  State.boxReader => Right.boxReader,
  State.writer || State.guardedOwnCode || State.disallowedOwnCode || State.encryptedOwnCode => Right.writer,
  State.organize ||
  State.guardedOrganize ||
  State.disallowedOrganize ||
  State.encryptedOrganize ||
  State.encryptedVersionOrganize ||
  State.expiredOrganize => Right.organize,
  _ => usual[a]!,
};

sealed class Cell {
  const Cell([this.finding]);

  /// Why the cell is skipped: what the code does instead.
  final String? finding;
}

/// Granted, or done.
final class Allowed extends Cell {
  const Allowed([super.finding]);
}

/// Answers [code] with [text] (null: the code's own), and changes nothing.
final class Refused extends Cell {
  const Refused(this.code, {this.text, String? finding}) : super(finding);

  final AiLinkCode code;
  final String? text;
}

/// The page isn't among the pages the code may read.
final class Unseen extends Cell {
  const Unseen();
}

final class NotOffered extends Cell {
  const NotOffered(this.why);

  final String why;
}

const yes = Allowed(), unseen = Unseen();
const badCode = Refused(AiLinkCode.badCode);
const wrongRole = Refused(AiLinkCode.wrongRole);
const expired = Refused(AiLinkCode.expired);
const notWritable = Refused(AiLinkCode.notWritable);
const typeOff = Refused(AiLinkCode.notWritable, finding: _typeOff);
const notReached = Refused(AiLinkCode.noBox, text: 'No such page, or this steward does not reach it.');
const withdrawn = Refused(AiLinkCode.busy, text: localGrantsChangedText);
const filing = NotOffered('the server files to Inbox.md itself, also while Noted runs (0339)');

/// 0109, 0338: page access and grants. 0108, 0117: box codes. 0239, 0244:
/// Organize. 0111, 0166: types. 0345: encrypted marks.
const Map<State, Map<Act, Cell>> _table = {
  State.noGrant: {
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
    Act.file: filing,
    Act.describe: badCode,
  },
  State.readGrant: _everything,
  State.fileGrant: _everything,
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
    Act.file: filing,
    Act.describe: yes,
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
    Act.file: filing,
    Act.describe: yes,
  },
  State.writer: _ownBox,
  State.organize: _everything,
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
    Act.file: filing,
    Act.describe: badCode,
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
    Act.file: filing,
    Act.describe: expired,
  },
  State.guarded: {
    Act.list: unseen,
    Act.readPage: unseen,
    Act.readBox: unseen,
    Act.search: unseen,
    Act.append: yes, // 0108: a box's codes don't ask what its page is
    Act.replace: yes,
    Act.createPage: notReached,
    Act.createBox: notReached,
    Act.movePage: notReached,
    Act.moveBox: notReached,
    Act.file: filing,
    Act.describe: yes,
  },
  State.guardedOwnCode: _ownBox,
  State.disallowed: {
    Act.list: yes,
    Act.readPage: yes,
    Act.readBox: yes,
    Act.search: yes,
    Act.append: typeOff,
    Act.replace: typeOff,
    Act.createPage: yes,
    Act.createBox: notWritable,
    Act.movePage: yes,
    Act.moveBox: notWritable,
    Act.file: filing,
    Act.describe: yes,
  },
  State.disallowedOwnCode: {
    Act.list: Refused(AiLinkCode.wrongRole, finding: _typeOff),
    Act.readPage: Refused(AiLinkCode.wrongRole, finding: _typeOff),
    Act.readBox: Allowed(_typeOff), // 0111: the server still reads such a box
    Act.search: Refused(AiLinkCode.wrongRole, finding: _typeOff),
    Act.append: typeOff,
    Act.replace: typeOff,
    Act.createPage: badCode,
    Act.createBox: badCode,
    Act.movePage: badCode,
    Act.moveBox: badCode,
    Act.file: filing,
    Act.describe: Allowed(_typeOff),
  },
  // What the server shows of the page then is a placeholder for the box.
  State.encrypted: {
    Act.list: yes,
    Act.readPage: yes,
    Act.readBox: yes,
    Act.search: yes,
    Act.append: badCode, // 0345: a code in its settings isn't read
    Act.replace: badCode,
    Act.createPage: yes,
    Act.createBox: yes,
    Act.movePage: yes,
    Act.moveBox: notWritable,
    Act.file: filing,
    Act.describe: yes,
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
    Act.file: filing,
    Act.describe: badCode,
  },
  State.encryptedVersion: {
    Act.list: yes,
    Act.readPage: yes,
    Act.readBox: yes,
    Act.search: yes,
    Act.append: badCode,
    Act.replace: badCode,
    Act.createPage: yes,
    Act.createBox: yes,
    Act.movePage: yes,
    Act.moveBox: notWritable,
    Act.file: filing,
    Act.describe: yes,
  },
};

/// Every state.
final Map<State, Map<Act, Cell>> table = {
  ..._table,
  State.guardedOrganize: {
    ..._table[State.guarded]!,
    Act.append: notReached,
    Act.replace: notReached,
  },
  // 0111: read as ever, and the type's boxes take no change.
  State.disallowedOrganize: {
    ..._everything,
    for (final a in const [Act.append, Act.replace, Act.createBox, Act.moveBox]) a: notWritable,
  },
  // 0239, 0345: the rest of the page is read and changed.
  State.encryptedOrganize: {..._everything, Act.moveBox: notWritable},
  State.encryptedVersionOrganize: {..._everything, Act.moveBox: notWritable},
  State.expiredOrganize: {
    ..._table[State.expired]!,
    for (final a in const [Act.list, Act.readPage, Act.readBox, Act.search, Act.describe]) a: const Refused(AiLinkCode.expired, finding: _organizeExpired),
  },
};

const _typeOff =
    'Parked for the maintainer. 0111: a page that does not allow AI boxes stops writes (not_writable), not reads. '
    'While Noted runs, every use of a code '
    "in the box's settings answers bad_code, reads too; with Noted closed the server reads the box with it.";
const _organizeExpired =
    '0108: an expired code is answered expired. While Noted runs, a read or describe_code with an expired Organize code answers bad_code; '
    'its changes, and with Noted closed its reads, answer expired.';
const _noRevoke =
    "Parked for the maintainer. Noted can't revoke a code of an AI box on a page that does not allow AI boxes, though its page is open.";

const Map<Act, Cell> _everything = {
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
  Act.file: filing,
  Act.describe: yes,
};

const Map<Act, Cell> _ownBox = {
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
  Act.file: filing,
  Act.describe: yes,
};

/// How a right goes: by the user in Noted, or with a file another computer changed.
enum Away { here, bySync }

bool _onGrants(State s, Act a) => (s == State.readGrant || s == State.fileGrant) && usual[a] != Right.binderReader;

/// The cell that holds once the right of [s] and [a] is taken [away].
Cell afterwards(State s, Act a, Away away) {
  if (away == Away.here && _onGrants(s, a)) return withdrawn;
  // Its own page or binder code is on this computer only: what comes from another is
  // the page as Guarded, and the code is still described.
  if (away == Away.bySync && rightOf(s, a) == Right.binderReader) return table[State.guarded]![a]!;
  return table[State.revoked]![a]!;
}

const _title = 'Kittiwake ledger', _aiWord = 'merganser', _noteWord = 'dunlin', _sent = 'curlew';
const _address = 'https://sandpiper.example/plan';

Map<String, Object?> _addItem(String id, String title) => {'op': 'addItem', 'id': id, 'title': title};

final class _World {
  _World._(this.state, this.isOpen, this.w);

  final State state;

  /// Whether the page is the one on screen.
  final bool isOpen;
  final AliasWorld w;
  late final LocalGrantStore grants = LocalGrantStore(w.aliasDir, restrict: (_) => true, restrictFolder: (_) => true);
  late final String ai, note, flow, away, revision;
  final Map<Right, String> codes = {};

  String get p => w.p1;
  File get file => File('${w.binderPath}/$p.canvas');
  NotedPage get saved => readPage(file.readAsStringSync());

  static Future<_World> boot(State state, {required bool isOpen, bool shared = false}) async {
    final t = _World._(state, isOpen, await AliasWorld.boot());
    if (!shared) addTearDown(t.w.close);
    await t._set();
    return t;
  }

  Future<void> _set() async {
    final nb = w.nb, service = w.service;
    await nb.rename(p, _title);
    await nb.setAiAccess(p, AiAccess.privileged);
    away = await nb.createPage(binderPath: w.binderPath);
    await nb.open(p);
    final organize = codes[Right.organize] = await nb.connectBinderSteward(w.binderPath, 'Steward');
    Future<String> made(String op, Map<String, Object?> args) async {
      final r = await nb.handleAiLink(AiLinkSteward(code: organize, session: 's', app: 'Chat', stewardOp: op, args: {'page_id': p, ...args}));
      expect(r.ok, isTrue, reason: r.encode());
      return (r as AiLinkStewardDone).result['box']! as String;
    }

    note = await made('create_box', {'content': '$_noteWord [there]($_address)'});
    ai = await made('create_ai_box', const {});
    codes[Right.unknown] = newAiToken().token;
    codes[Right.binderReader] = await service.issue(
      AiCodeTarget.binder(nb.binders.single.binder!.id),
      role: AiCodeRole.reader,
      label: 'A chat',
    );
    codes[Right.boxReader] = await service.connect(ai, role: AiCodeRole.reader, label: 'A chat');
    codes[Right.writer] = await service.connect(ai, role: AiCodeRole.writer, label: 'A chat');
    await service.setWriterPermission(ai, AiWriterPermission.full);
    final first = await nb.handleAiLink(
      AiLinkWriteBox(code: codes[Right.writer]!, session: 's', app: 'Chat', box: ai, mode: AiLinkMode.append, content: '$_aiWord [there]($_address)'),
    );
    expect(first.ok, isTrue, reason: first.encode());
    await nb.flush();
    expect(
      grants.publish(
        [
          LocalGrant(
            binderId: nb.binders.single.binder!.id,
            folderId: w.binderPath,
            identity: folderIdentity(w.binderPath)!,
            permission: state == State.fileGrant ? LocalGrantPermission.readAndFile : LocalGrantPermission.read,
            readerAlias: localReaderAlias('33000000000000a1'),
          ),
        ],
        salt: newProjectSalt(),
        replaces: null,
      ),
      LocalGrantSave.saved,
    );
    revision = grants.read().grants!.revision;

    switch (state) {
      case State.revoked:
        for (final r in Right.values) {
          if (r != Right.unknown) await _revoke(r);
        }
      case State.expired || State.expiredOrganize:
        await _expire();
      case State.guarded || State.guardedOwnCode || State.guardedOrganize:
        await nb.setAiAccess(p, AiAccess.guarded);
      case State.disallowed || State.disallowedOwnCode:
        await nb.setBoxType(p, aiBoxTypeId, false);
      case State.disallowedOrganize:
        flow = await made('create_flow_box', {
          'ops': [_addItem('i1', _noteWord)],
        });
        await nb.flush();
        await nb.setBoxType(p, aiBoxTypeId, false);
        await nb.setBoxType(p, flowTypeId, false);
      case State.encrypted || State.encryptedOwnCode || State.encryptedOrganize:
        await _synced((page) => page.replaceNode(_marked(page.node(ai)! as BoxRecord, 'encrypted')));
      case State.encryptedVersion || State.encryptedVersionOrganize:
        await _synced((page) {
          final b = page.node(ai)! as BoxRecord;
          return page.replaceNode(b.withConflicts([BoxConflict.other(node: _marked(b, 'cipher').toRaw(), at: 1)]));
        });
      default:
    }
    await nb.flush();
    await _look();
  }

  static BoxRecord _marked(BoxRecord b, String key) {
    final fields = b.fields.set('noted', b.noted.set(key, RawJson.encode(true)).toRaw());
    return BoxRecord.tryRead(fields, fields.toRaw())!;
  }

  // The page on screen, or another one.
  Future<void> _look() => w.nb.open(isOpen ? p : away);

  // The same codes, issued with a date that has passed.
  Future<void> _expire() async {
    final past = DateTime.now().subtract(const Duration(minutes: 1));
    codes[Right.binderReader] = await w.service.issue(
      AiCodeTarget.binder(w.nb.binders.single.binder!.id),
      role: AiCodeRole.reader,
      label: 'A chat',
      expires: past,
    );
    codes[Right.boxReader] = await w.service.connect(ai, role: AiCodeRole.reader, label: 'A chat', expires: past);
    codes[Right.writer] = await w.service.connect(ai, role: AiCodeRole.writer, label: 'A chat', expires: past);
    codes[Right.organize] = await w.nb.connectBinderSteward(w.binderPath, 'Steward', expires: past);
  }

  // As a sync client brings a file: written elsewhere, then renamed into place.
  // Windows refuses that while the watching notebook reads the file, so it is tried again.
  Future<void> _arrive(File to, String text) async {
    final from = File('${w.root.path}/arriving')..writeAsStringSync(text);
    await busyRetry(() => from.rename(to.path));
  }

  // Another computer's version of the page comes with a sync.
  Future<void> _synced(NotedPage Function(NotedPage p) change) async {
    await w.nb.flush();
    await _arrive(file, writePage(change(saved)));
    await w.nb.checkFile('${w.binderPath}${Platform.pathSeparator}$p.canvas');
    await w.nb.flush();
  }

  Future<void> _revoke(Right r) async {
    final id = parseAiToken(codes[r]!)!.id;
    if (r == Right.organize) return w.nb.revokeBinderSteward(w.binderPath, id);
    // A box's codes are taken back in the box, on its page.
    final shown = w.nb.currentId!;
    if (r != Right.binderReader) await w.nb.open(p);
    await w.service.revoke(id);
    await w.nb.flush();
    await w.nb.open(shown);
  }

  /// Takes the right [a] needs away, as [away] says.
  Future<void> take(Act a, Away away) async {
    final r = rightOf(state, a);
    final id = parseAiToken(codes[r]!)!.id;
    switch (r) {
      case _ when away == Away.here && _onGrants(state, a):
        expect(grants.removeAll(), LocalGrantSave.saved);
      case _ when away == Away.here:
        await _revoke(r);
      case Right.binderReader:
        await _synced((page) => page.withMeta(page.meta.withAiAccess(AiAccess.guarded)));
      case Right.organize:
        final f = File('${w.binderPath}${Platform.pathSeparator}$binderFileName');
        final b = Binder.parse(f.readAsStringSync());
        await _arrive(f, b.withSteward(b.steward!.withRevoked([id]).json).write());
        await w.nb.checkBinderFile(f.path);
      default:
        await _synced((page) {
          final b = page.node(ai)! as BoxRecord;
          final data = (b.data!.decode()! as Map).cast<String, Object?>();
          return page.replaceNode(
            b.withContent(
              data: RawJson.encode(dataWithSettings(data, boxSettingsRevoke(settingsOfData(data), [id]))),
              dataVersion: b.dataVersion,
              snapshotText: b.snapshotText,
              newRev: 'r-synced',
            ),
          );
        });
    }
  }

  Future<void> restart() async {
    await w.restart();
    await _look();
  }

  AiLinkRequest request(Act a) {
    final r = rightOf(state, a);
    final code = codes[r]!;
    final on = _onGrants(state, a) ? revision : null;
    AiLinkRequest access(AiLinkAction action, [String? target]) =>
        AiLinkAccess(code: code, session: 's', app: 'Chat', action: action, target: target);
    AiLinkRequest steward(String op, Map<String, Object?> args) =>
        AiLinkSteward(code: code, session: 's', app: 'Chat', stewardOp: op, args: args, grants: on);
    return switch (a) {
      Act.list => access(AiLinkAction.listPages),
      Act.readPage => access(AiLinkAction.readPage, p),
      Act.readBox => access(AiLinkAction.readBox, ai),
      Act.search => access(AiLinkAction.search, _aiWord),
      Act.append || Act.replace when state == State.disallowedOrganize => steward('edit_flow_box', {
        'page_id': p,
        'box_id': flow,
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
      }),
      Act.append || Act.replace when r == Right.organize => steward('edit_box', {'page_id': p, 'box_id': note, 'mode': a.name, 'content': _sent}),
      Act.append || Act.replace => AiLinkWriteBox(
        code: code,
        session: 's',
        app: 'Chat',
        box: ai,
        mode: a == Act.append ? AiLinkMode.append : AiLinkMode.replace,
        content: _sent,
        grants: on,
      ),
      Act.createPage => steward('create_page', {'title': _sent, 'parent_id': p}),
      Act.createBox => steward('create_ai_box', {'page_id': p}),
      Act.movePage => steward('move_page', {'page_id': p, 'parent_id': w.p2}),
      Act.moveBox => steward('move_box', {'page_id': p, 'box_id': ai, 'x': 640, 'y': 900}),
      Act.describe => AiLinkDescribeCode(code: code, session: 's', app: 'Chat'),
      Act.file => throw StateError('the server files'),
    };
  }

  // The binder's files, which a refusal leaves as they are.
  Map<String, String> files() => {
    for (final f in Directory(w.binderPath).listSync(recursive: true).whereType<File>())
      f.path.substring(w.binderPath.length + 1): latin1.decode(f.readAsBytesSync()),
  };

  Future<void> check(Act a, Cell cell) async {
    printOnFailure('asked: ${a.name}');
    await w.nb.flush();
    final before = files();
    final was = {for (final n in saved.nodes) n.id: n.toRaw().text};
    final r = await w.nb.handleAiLink(request(a));
    await w.nb.flush();
    final now = files();
    final changed = {
      for (final k in {...before.keys, ...now.keys})
        if (before[k] != now[k]) k,
    };
    final said = r.encode();
    for (final s in [_title, _aiWord, _noteWord, _address]) {
      expect(said, isNot(contains(s)));
    }
    if (cell is! Allowed) {
      expect(changed, isEmpty);
      expect(said, isNot(contains(p)));
    }
    switch (cell) {
      case NotOffered():
        fail('nothing to ask');
      case Refused(:final code, :final text):
        expect(r, isA<AiLinkError>(), reason: said);
        expect(((r as AiLinkError).code, r.message), (code, text ?? code.defaultMessage));
      case Unseen():
        expect(((r as AiLinkGranted).grant as AiLinkPagesGrant).pages, isNot(contains(p)));
      case Allowed():
        expect(r.ok, isTrue, reason: said);
        final id = switch (r) {
          AiLinkStewardDone(:final result) => '${result['box'] ?? result['page']}',
          _ => '',
        };
        void others(Set<String> but) => expect(
          {for (final n in saved.nodes) n.id: n.toRaw().text}..removeWhere((k, _) => but.contains(k)),
          {...was}..removeWhere((k, _) => but.contains(k)),
          reason: 'the other boxes stay byte for byte',
        );
        String textOf(String box) => (saved.node(box)! as BoxRecord).snapshotText;
        switch (a) {
          case Act.list || Act.readPage || Act.search || Act.readBox:
            final grant = (r as AiLinkGranted).grant;
            if (const [Right.boxReader, Right.writer].contains(rightOf(state, a))) {
              expect(((grant as AiLinkBoxGrant).page, grant.box), (p, ai));
            } else {
              expect((grant as AiLinkPagesGrant).pages, contains(p));
            }
            expect(changed, isEmpty);
          case Act.describe:
            expect((r as AiLinkDescribed).role, switch (rightOf(state, a)) {
              Right.writer => 'writer',
              Right.organize => 'organize',
              _ => 'reader',
            });
            expect(changed, isEmpty);
          case Act.append || Act.replace:
            final box = rightOf(state, a) == Right.organize ? note : ai;
            expect(changed, {'$p.canvas'});
            expect(textOf(box), contains(_sent));
            expect(textOf(box).contains(box == ai ? _aiWord : _noteWord), a == Act.append);
            others({box});
          case Act.createPage:
            expect(changed, {'$id.canvas'});
            final made = readPage(File('${w.binderPath}/$id.canvas').readAsStringSync());
            expect((made.meta.parentId, made.meta.title), (p, _sent));
          case Act.createBox:
            expect(changed, {'$p.canvas'});
            expect((saved.node(id)! as BoxRecord).typeId, aiBoxTypeId);
            others({id});
          case Act.movePage:
            expect(changed, {'$p.canvas'});
            expect(saved.meta.parentId, w.p2);
            others({});
          case Act.moveBox:
            expect(changed, {'$p.canvas'});
            final b = (saved.node(ai)! as BoxRecord).bounds;
            expect((b.x, b.y), (640, 900));
            others({ai});
          case Act.file:
            fail('the server files');
        }
    }
  }
}

void main() {
  test('the table has every action in every state', () {
    expect([
      for (final s in State.values)
        for (final a in Act.values)
          if (table[s]?[a] == null) '${s.name} x ${a.name}',
    ], isEmpty);
  });

  for (final isOpen in [true, false]) {
    for (final s in State.values) {
      group('${isOpen ? 'open' : 'closed'} page, ${s.name}:', () {
        // What changes nothing is asked of one Noted; [check] shows that it did not.
        _World? shared;
        tearDownAll(() async => shared?.w.close());

        for (final a in Act.values) {
          final cell = table[s]?[a];
          if (cell == null || cell is NotOffered) continue;
          final changes = cell is Allowed && a.index >= Act.append.index && a != Act.describe;
          test('${a.name} is ${cell.runtimeType}', () async {
            final t = changes ? await _World.boot(s, isOpen: isOpen) : shared ??= await _World.boot(s, isOpen: isOpen, shared: true);
            await t.check(a, cell);
          }, skip: cell.finding);
        }

        for (final away in Away.values) {
          // The actions that rest on the same right lose it together.
          final sets = <(Right, bool), List<Act>>{};
          for (final a in Act.values) {
            if (table[s]?[a] is! Allowed || afterwards(s, a, away) is Allowed) continue;
            (sets[(rightOf(s, a), _onGrants(s, a))] ??= []).add(a);
          }
          for (final MapEntry(key: (right, grants), value: acts) in sets.entries) {
            final what = grants ? 'the grants behind the ${right.name} code' : 'the ${right.name} code';
            test('$what taken away ${away.name}: ${acts.map((a) => a.name).join(', ')} refused, after a restart too', () async {
              final t = await _World.boot(s, isOpen: isOpen);
              await t.take(acts.first, away);
              for (final a in acts) {
                await t.check(a, afterwards(s, a, away));
              }
              await t.restart();
              for (final a in acts) {
                await t.check(a, afterwards(s, a, away));
              }
            }, skip: s == State.disallowedOwnCode && away == Away.here ? _noRevoke : null);
          }
        }
      });
    }
  }
}
