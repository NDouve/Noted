// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/storage/dataless.dart' show debugMarkDataless, debugUnmarkDataless;
import 'package:noted_core/src/storage/drop_verified.dart' show noStampsHere;
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show codeOf, token;
import 'filing_bench.dart';
import 'fixture.dart' show Ids;
import 'local_bench.dart';
import 'running_lock.dart';

// `file_to_inbox` of the local server: who may file, what it answers, and that an
// entry is in the inbox once.

/// The file at [link] told as a link to a file.
final class _LinkAt extends IOOverrides {
  _LinkAt(this.link);

  final String link;

  bool _is(String path) => File(path).absolute.path.replaceAll(r'\', '/') == File(link).absolute.path.replaceAll(r'\', '/');

  @override
  Future<FileSystemEntityType> fseGetType(String path, bool followLinks) =>
      !followLinks && _is(path) ? Future.value(FileSystemEntityType.link) : super.fseGetType(path, followLinks);

  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) =>
      !followLinks && _is(path) ? FileSystemEntityType.link : super.fseGetTypeSync(path, followLinks);
}

void main() {
  late FilingBench f;
  LocalBench b() => f.bench;

  setUp(() => f = FilingBench());

  group('the first try, without a code or a name', () {
    for (final open in [false, true]) {
      test('files with Noted ${open ? 'open' : 'closed'}: the inbox is made, and the entry is in it once', () async {
        final noted = open ? await b().run((r) => null) : null;
        expect(await f.file('one'), ('filed', null));
        expect(f.inbox.readAsStringSync(), startsWith(inboxHeaderPrefix));
        expect(f.entries, ['text of one']);
        expect(f.names, ['Inbox.md']);
        // The app isn't asked: nothing in it writes this file.
        expect(noted?.requests ?? const [], isEmpty);
      });
    }

    test('under the app\'s own name, without its version', () async {
      await f.file('one');
      expect(f.headings.single, endsWith(' · test client'));
    });

    test('without the binder\'s name, when it may file to just one', () async {
      b().choose([b().grant('Trips', file: true), b().grant('Taxes')]);
      expect(await f.file('one', binder: null), ('filed', null));
      expect(f.entries, ['text of one']);
      b().choose([b().grant('Trips', file: true), b().grant('Taxes', file: true)]);
      final (status, data) = await f.file('two', binder: null);
      expect(status, 'choose_binder');
      expect(data, {'binders': ['Taxes', 'Trips']});
      b().choose([b().grant('Trips')]);
      expect((await f.file('three', binder: null)).$1, 'no_filing_access');
      expect(f.entries, ['text of one']);
    });

    test('the answers are errors, but for filed and already_filed', () async {
      Future<bool> isError(String id, [String binder = 'Trips']) async =>
          (await b().call('file_to_inbox', {'binder': binder, 'entry_id': id, 'text': 'x'})).error;
      expect([await isError('a'), await isError('a'), await isError('a', 'No such')], [false, false, true]);
    });
  });

  group('who may', () {
    test('a binder that may only be read answers read_only, and nothing is written', () async {
      b().choose([b().grant('Trips')]);
      expect(await f.file('one'), ('read_only', null));
      expect(f.names, isEmpty);
    });

    test('one that isn\'t chosen answers exactly as one that doesn\'t exist', () async {
      Future<({String text, bool error})> call(String id) =>
          b().call('file_to_inbox', {'binder': 'Taxes', 'entry_id': id, 'text': 'x'});
      final unchosen = await call('one');
      final said = f.lastLog('one');
      b().unlist('Taxes');
      expect(await call('two'), unchosen);
      expect(jsonDecode(unchosen.text), {'status': 'no_such_binder'});
      // The log tells them apart as little.
      expect(f.lastLog('two'), said);
      expect(Directory(b().folder('Taxes')).listSync().where((e) => e.path.endsWith('.md')), isEmpty);
    });

    test('without any grants file: no binder', () async {
      b().grantsFile.deleteSync();
      expect(await f.file('one'), ('no_such_binder', null));
      expect((await f.file('one', binder: null)).$1, 'no_filing_access');
    });

    test('a locked and a missing binder are the same', () async {
      b().choose([b().grant('Vault', file: true)]);
      expect(await f.file('one', binder: 'Vault'), ('no_such_binder', null));
    });

    test('a Reader that is gone or revoked is no grant', () async {
      b().names({});
      expect(await f.file('one'), ('no_such_binder', null));
      b().names({b().trips: idTrips});
      b().codes(readers: []);
      expect(await f.file('one'), ('no_such_binder', null));
      b().codes();
      expect(await f.file('one'), ('filed', null));
    });

    test('a Reader of another binder is no grant', () async {
      b().names({b().trips: idTaxes});
      expect(await f.file('one'), ('no_such_binder', null));
      expect(f.names, isEmpty);
    });

    test('a code store that can\'t be read now is no refusal of the binder', () async {
      File('${b().data.path}/ai-access.json').writeAsStringSync('{"broken');
      final (status, data) = await f.file('one');
      expect(status, 'not_filed');
      expect(data, storeUnreadableText);
    });

    test('a binder whose file can\'t be read now is not one that doesn\'t exist', () async {
      final file = File('${b().folder('Trips')}/$binderFileName');
      final whole = file.readAsStringSync();
      file.writeAsStringSync('{"half');
      expect(await f.file('one'), ('not_filed', LocalFiling.unreadable));
      expect(await f.file('one', binder: null), ('not_filed', LocalFiling.unreadableOther));
      file.writeAsStringSync(whole);
      expect(await f.file('one'), ('filed', null));
    });

    test('a list of binders another program holds isn\'t an empty one', () async {
      await b().connect();
      final lock = await RunningLock.holdFile('${b().data.path}${Platform.pathSeparator}binders.json');
      expect(await f.file('one'), ('not_filed', LocalFiling.unreadable));
      await lock.release();
      expect(await f.file('one'), ('filed', null));
    }, skip: Platform.isWindows ? false : 'locks are only advisory here');

    test('a damaged list of binders refuses the tools until it is repaired', () async {
      final list = File('${b().data.path}/binders.json');
      final whole = list.readAsBytesSync();
      const read = {'page_id': Ids.binderPage};
      final page = await b().call('read_page', read);
      expect(page.error, isFalse);
      list.writeAsStringSync('{"binders": [');
      expect(await f.file('one'), ('no_such_binder', null));
      expect((await b().call('read_page', read)).error, isTrue);
      list.writeAsBytesSync(whole);
      expect(await f.file('one'), ('filed', null));
      expect(await b().call('read_page', read), page);
    });

    test('a Guarded binder that may be filed to: nothing is read there, and entries go in', () async {
      final file = File('${b().folder('Trips')}/$binderFileName');
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      file.writeAsStringSync(jsonEncode({...json, aiAccessKey: AiAccess.guarded.value}));
      expect((await b().call('read_page', {'page_id': Ids.binderPriv})).error, isTrue);
      expect(await f.file('one'), ('filed', null));
    });

    test('a folder that was replaced is not the chosen one', () async {
      b().replaceFolder('Trips');
      expect(await f.file('one'), ('no_such_binder', null));
      expect(f.names, isEmpty);
    });

    test('a binder in two places is ambiguous; a folder listed twice is one', () async {
      b().listAlone(b().folder('Trips'));
      expect(await f.file('one'), ('filed', null));
      final copy = Directory('${b().root.path}${Platform.pathSeparator}Copy')..createSync();
      File('${b().folder('Trips')}/$binderFileName').copySync('${copy.path}/$binderFileName');
      b().list(copy.path);
      expect(await f.file('two'), ('ambiguous_binder', null));
      expect(f.entries, ['text of one']);
      expect(File('${copy.path}/Inbox.md').existsSync(), isFalse);
    });

    for (final fallback in LocalGrantFallback.values) {
      test('a binding that falls back to ${fallback.name}: only its phrase files', () async {
        b().choose([b().grant('Trips', fallback: fallback, file: true)]);
        final none = fallback == LocalGrantFallback.nothing ? 'no_such_binder' : 'read_only';
        expect(await f.file('one'), (none, null));
        expect(await f.file('one', phrase: 'some other phrase'), (none, null));
        expect((await f.file('one', binder: null)).$1, 'no_filing_access');
        expect(f.names, isEmpty);
        expect(await f.file('one', phrase: phrase), ('filed', null));
        expect(f.entries, ['text of one']);
      });
    }
  });

  group('the arguments', () {
    test('a code or a name isn\'t taken, nor repeated', () async {
      for (final (key, value) in [('code', token(idTrips)), ('code_alias', b().trips), ('alias', 'x')]) {
        final r = await b().call('file_to_inbox', {'binder': 'Trips', 'entry_id': 'one', 'text': 'x', key: value});
        expect((jsonDecode(r.text) as Map)['status'], 'invalid_arguments', reason: key);
        expect(r.text, contains('takes no code and no alias'), reason: key);
        expect(r.text, isNot(contains(value.length < 5 ? '#' : value)));
      }
      expect(f.names, isEmpty);
    });

    test('of a wrong type, unknown, or an id or text that can\'t be', () async {
      for (final args in <Map<String, Object?>>[
        {'entry_id': 'one'},
        {'entry_id': 7, 'text': 'x'},
        {'entry_id': 'secret id', 'text': 'x'},
        {'entry_id': 'one', 'text': 'x', 'secret': 1},
        {'entry_id': 'one', 'text': ' '},
        {'entry_id': 'one', 'text': 'x', 'project_key': 5},
      ]) {
        final r = await b().call('file_to_inbox', args);
        expect((jsonDecode(r.text) as Map)['status'], 'invalid_arguments', reason: '$args');
        expect(r.text, isNot(contains('secret')));
      }
      expect(b().log, isEmpty);
    });
  });

  group('once', () {
    test('a retry is already_filed, after a restart and after the user cleared the entry too', () async {
      expect(await f.file('one'), ('filed', null));
      expect(await f.file('one'), ('already_filed', null));
      expect(await f.elsewhere('one'), ('already_filed', null));
      f.inbox.writeAsBytesSync(inboxNewFileBytes());
      expect(await f.elsewhere('one'), ('already_filed', null));
      expect(f.entries, isEmpty);
    });

    test('for all apps: another app with the same id and text has it filed already', () async {
      await f.file('one');
      expect(await f.elsewhere('one', label: 'Another app'), ('already_filed', null));
      expect(f.entries, ['text of one']);
    });

    test('the same id with other text, a title or another binder files nothing', () async {
      b().choose([b().grant('Trips', file: true), b().grant('Taxes', file: true)]);
      await f.file('one');
      expect(await f.file('one', text: 'other'), ('not_filed', InboxFiler.usedId));
      expect(await f.file('one', title: 'T'), ('not_filed', InboxFiler.usedId));
      expect(await f.file('one', binder: 'Taxes'), ('not_filed', InboxFiler.usedId));
      expect(f.entries, ['text of one']);
    });

    test('an answer that was lost: the write landed and can\'t be confirmed', () async {
      // The answer to the write never comes: the server dies after it.
      expect(await f.crash('one', 'drop'), isNull);
      expect(await f.elsewhere('one', label: 'Another name'), ('already_filed', null));
      expect(f.entries, ['text of one']);
      expect(f.headings.single, endsWith(' · child'), reason: 'the entry is found by its first label');
    });

    test('unknown isn\'t guessed: sent, and the inbox replaced by one without it', () async {
      f.inbox.writeAsBytesSync(inboxNewFileBytes());
      await f.crash('one', 'drop');
      expect(f.entries, ['text of one']);
      f.inbox.writeAsStringSync('${utf8.decode(inboxNewFileBytes())}\nA line of the user\'s.\n');
      final now = f.inbox.readAsStringSync();
      expect(await f.elsewhere('one'), ('unknown', InboxFiler.notFound));
      expect(await f.elsewhere('one'), ('unknown', InboxFiler.notFound));
      expect(f.inbox.readAsStringSync(), now);
      // Its text again, as a sync brings it back: found.
      f.inbox.writeAsStringSync(f.lastCrash!);
      expect(await f.elsewhere('one'), ('already_filed', null));
    });
  });

  group('two filers at once', () {
    test('in one process: every entry once', () async {
      final others = [f.server(), f.server()];
      final all = await Future.wait([
        for (var i = 0; i < 6; i++) f.file('a$i'),
        for (var i = 0; i < 6; i++) f.elsewhere('b$i', of: others[i % 2]),
        // The same one from two servers.
        f.elsewhere('same', of: others[0]),
        f.elsewhere('same', of: others[1]),
      ]);
      expect([for (final (status, _) in all.take(12)) status], everyElement('filed'));
      expect({for (final (status, _) in all.skip(12)) status}, {'filed', 'already_filed'});
      expect(f.entries.toSet(), {for (var i = 0; i < 6; i++) ...{'text of a$i', 'text of b$i'}, 'text of same'});
      expect(f.entries, hasLength(13));
      expect(f.names, ['Inbox.md']);
    });

    test('in two processes: every entry once', () async {
      final one = await f.child('one', ['a1', 'same', 'a2', 'a3']);
      final two = await f.child('two', ['b1', 'same', 'b2', 'b3']);
      one.go();
      two.go();
      final said = [...await one.lines, ...await two.lines];
      expect(said.where((l) => l.startsWith('same ')).toSet(), {'same filed', 'same already_filed'});
      expect(said.where((l) => !l.startsWith('same ')), everyElement(endsWith(' filed')));
      expect(said, hasLength(8));
      expect(f.entries..sort(), [for (final id in ['a1', 'a2', 'a3', 'b1', 'b2', 'b3', 'same']) 'text of $id']);
      expect(f.names, ['Inbox.md']);
    });
  });

  group('a server that ends at a step', () {
    // What its next call answers, and what is left beside the inbox. Where there is
    // no inbox, it can't be told whether the entry was in the one that is gone.
    const steps = {
      'started': ('filed', 0),
      'aside': ('filed', 0),
      'publish': ('unknown', 0),
      'drop': ('already_filed', 1),
      'final': ('already_filed', 1),
      'landed': ('already_filed', 0),
    };
    for (final MapEntry(key: step, value: (then, copies)) in steps.entries) {
      test('$step: nothing is lost, and a retry never files it twice', () async {
        f.inbox.writeAsStringSync(before);
        expect(await f.crash('one', step), isNull);
        final unknown = then == 'unknown';
        expect(await f.elsewhere('one'), (then, unknown ? InboxFiler.notFound : null));
        final kept = ['kept', if (!unknown) 'text of one'];
        expect(f.entries, kept);
        expect(f.inbox.readAsStringSync(), startsWith(before));
        expect(f.copies, hasLength(copies), reason: 'the previous bytes, as a copy the app shows');
        for (final c in f.copies) {
          expect(c, before);
        }
        // And one filing more.
        expect(await f.elsewhere('two'), ('filed', null));
        expect(f.entries, [...kept, 'text of two']);
      });
    }

    test('between moving aside and publishing: another entry puts the inbox back first', () async {
      f.inbox.writeAsStringSync(before);
      await f.crash('one', 'publish');
      expect(f.inbox.existsSync(), isFalse);
      expect(f.copies, [before]);
      expect(await f.file('two'), ('filed', null));
      expect(f.entries, ['kept', 'text of two']);
      expect(f.copies, isEmpty);
      // The inbox has changed since the first was sent: whether it was in there
      // for a moment, and was cleared, can't be told.
      expect(await f.file('one'), ('unknown', InboxFiler.notFound));
      expect(f.entries, ['kept', 'text of two']);
    });

    test('more than one file moved aside: nothing is filed and nothing touched', () async {
      for (final (i, text) in [before, 'other'].indexed) {
        File('${b().folder('Trips')}/Inbox-NOTED-MCP-000000000000000$i.md').writeAsStringSync(text);
      }
      expect(await f.file('one'), ('not_filed', LocalFiling.asides));
      expect(f.copies, unorderedEquals([before, 'other']));
      expect(f.inbox.existsSync(), isFalse);
    });

    test('a file moved aside beside an Inbox.md is left alone', () async {
      f.inbox.writeAsStringSync(before);
      File('${b().folder('Trips')}/Inbox-NOTED-MCP-0000000000000000.md').writeAsStringSync('mine');
      expect(await f.file('one'), ('filed', null));
      expect(f.copies, ['mine']);
    });
  });

  group('the log', () {
    test('holds a line before sending and one with the outcome, and never the text, the title, the phrase or a name', () async {
      b().choose([b().grant('Trips', fallback: LocalGrantFallback.nothing, file: true)]);
      await f.file('one', text: 'zanzibar', title: 'Quokka', phrase: phrase);
      expect(
        [for (final e in b().log) (e.op, e.result, e.code, e.target.id)],
        [
          ('file_to_inbox', 'started', 'local', b().idOf('Trips')),
          ('file_to_inbox', 'filed', 'local', b().idOf('Trips')),
        ],
      );
      // A refusal is logged as sparely.
      b().choose([b().grant('Trips')]);
      expect(await f.file('two', text: 'zanzibar', title: 'Quokka'), ('read_only', null));
      expect((b().log.last.result, b().log.last.target.id), ('read_only', b().idOf('Trips')));
      final raw = b().rawLog;
      for (final hidden in ['zanzibar', 'Quokka', phrase, b().trips, 'Trips', b().root.path.split(RegExp(r'[\\/]')).last]) {
        expect(raw, isNot(contains(hidden)), reason: hidden);
      }
      expect([for (final r in f.receipts) r.state], [AiEntryState.started, AiEntryState.landed]);
    });

    test('a receipt that can\'t be written: nothing is sent', () async {
      // The log is a folder: it can't be opened, so nothing says an earlier try landed.
      f.inbox.writeAsStringSync(before);
      final log = Directory('${b().data.path}/$aiMcpLogFileName')..createSync();
      expect((await f.file('one')).$1, isNot('filed'));
      expect(f.inbox.readAsStringSync(), before);
      log.deleteSync();
      expect(await f.file('one'), ('filed', null));
    });

    test('a full disk at any of its lines: nothing is sent without its receipt', () async {
      f.inbox.writeAsStringSync(before);
      await b().connect();
      final made = f.now = DateTime.utc(2026, 12, 27, 10);
      for (var fails = 0; fails < 4; fails++) {
        f.now = made.add(Duration(minutes: fails));
        // The lines of one filing: before it, its receipt twice, its outcome.
        final id = 'line$fails';
        var line = 0;
        f.filing.writeLine = (hold, text) => line++ != fails && hold.append(text);
        final had = f.inbox.readAsStringSync();
        final answer = await f.file(id);
        f.filing.writeLine = (hold, text) => hold.append(text);
        if (fails < 2) {
          expect(answer, ('not_filed', LocalFiling.logFull), reason: 'line $fails');
          expect(f.inbox.readAsStringSync(), had, reason: 'line $fails');
        } else {
          expect(answer, ('filed', null), reason: 'line $fails');
        }
        expect((await f.elsewhere(id)).$1, fails < 2 ? 'filed' : 'already_filed', reason: 'line $fails');
        expect(RegExp('text of $id').allMatches(f.inbox.readAsStringSync()), hasLength(1), reason: 'line $fails');
      }
    });

    test('held by another process: not_filed for a new entry, and for one that may have landed unknown', () async {
      await f.crash('may', 'drop');
      await b().connect();
      f.filing.lockWait = const Duration(milliseconds: 300);
      final lock = await RunningLock.holdLog(b().data);
      final now = f.inbox.readAsStringSync();
      expect(await f.file('may'), ('unknown', LocalFiling.logBusy));
      // Where a held file can't be read either, it can't be told.
      expect((await f.file('new')).$1, Platform.isWindows ? 'unknown' : 'not_filed');
      expect(f.inbox.readAsStringSync(), now);
      await lock.release();
      expect(await f.file('may'), ('already_filed', null));
      expect(await f.file('new'), ('filed', null));
    });

    test('a receipt of a newer Noted is not guessed at', () async {
      await f.file('one');
      final log = File('${b().data.path}/$aiMcpLogFileName');
      final lines = log.readAsLinesSync();
      final at = lines.lastIndexWhere((l) => l.contains('"$inboxReceiptOp"'));
      final row = jsonDecode(lines[at]) as Map<String, Object?>;
      row['state'] = 'elsewhere';
      log.writeAsStringSync('${lines.join('\n')}\n${jsonEncode(row)}\n');
      expect(await f.file('one'), ('unknown', LocalFiling.receiptUnread));
      expect(f.entries, ['text of one']);
    });

    group('beside the log, where Noted keeps the receipts while it shortens it:', () {
      File log() => File('${b().data.path}/$aiMcpLogFileName');
      File beside() => File('${log().path}$inboxReceiptsFileSuffix');
      // The log as a stop in the middle of the overwrite leaves it: no receipt whole.
      void tear() => log().writeAsStringSync(log().readAsStringSync().replaceAll('"$inboxReceiptOp"', '"inbox_rec{'));

      test('an entry whose receipt is only there is not filed again', () async {
        expect(await f.file('one'), ('filed', null));
        beside().writeAsStringSync(b().rawLog);
        tear();
        f.inbox.writeAsStringSync(before);
        final kept = beside().readAsBytesSync();
        expect(await f.file('one'), ('already_filed', null));
        expect(f.entries, ['kept']);
        expect(beside().readAsBytesSync(), kept, reason: 'only Noted writes it');
      });

      test('an older row left in the log doesn\'t count over it', () async {
        expect(await f.file('one'), ('filed', null));
        beside().writeAsStringSync(b().rawLog);
        final row = f.receipts.last;
        final older = InboxReceiptRow(
          time: row.time.subtract(const Duration(seconds: 1)),
          connection: row.connection,
          binder: row.binder,
          folder: row.folder,
          entry: row.entry,
          content: row.content,
          made: row.made,
          label: row.label,
          eol: row.eol,
          version: row.version,
          state: AiEntryState.voided,
        );
        log().writeAsStringSync('${older.encode()}\n');
        f.inbox.writeAsStringSync(before);
        expect(await f.file('one'), ('already_filed', null));
        expect(f.entries, ['kept']);
      });

      test('that can\'t be read: unknown, and nothing is filed', () async {
        f.inbox.writeAsStringSync(before);
        Directory(beside().path).createSync();
        expect(await f.file('one'), ('unknown', LocalFiling.logBusy));
        expect(f.entries, ['kept']);
        Directory(beside().path).deleteSync();
        expect(await f.file('one'), ('filed', null));
      });

      test('with the log held by another process it is looked at too', () async {
        await f.crash('may', 'drop');
        await b().connect();
        f.filing.lockWait = Duration.zero;
        beside().writeAsStringSync(b().rawLog);
        tear();
        final lock = await RunningLock.holdLog(b().data);
        expect(await f.file('may'), ('unknown', LocalFiling.logBusy));
        expect((await f.file('new')).$1, Platform.isWindows ? 'unknown' : 'not_filed');
        await lock.release();
      });

      test('a log shortened while it is read without its lock: unknown', () async {
        await f.crash('may', 'drop');
        await b().connect();
        f.filing.lockWait = Duration.zero;
        final whole = b().rawLog;
        tear();
        f.filing.whileReading = () => log().writeAsStringSync(whole);
        final lock = await RunningLock.holdLog(b().data);
        expect(await f.file('new'), ('unknown', LocalFiling.logBusy));
        // Lines added meanwhile say no less.
        f.filing.whileReading = () => log().writeAsStringSync('{"other":1}\n', mode: FileMode.append);
        expect((await f.file('new')).$1, Platform.isWindows ? 'unknown' : 'not_filed');
        await lock.release();
      });
    });

    test('the clock set back between two rows: the later one still counts', () async {
      f.now = DateTime.now().add(const Duration(hours: 2));
      await f.file('one');
      await b().connect();
      f.now = DateTime.now().add(const Duration(hours: 2));
      f.filing.afterReceipt = (state) => f.now = DateTime.now();
      expect(await f.file('two'), ('filed', null));
      f.filing.afterReceipt = null;
      f.inbox.writeAsStringSync(before);
      expect(await f.file('two'), ('already_filed', null));
      expect(f.entries, ['kept']);
    });

    test('a receipt counts for 90 days once finished', () async {
      await f.file('one');
      f.now = DateTime.now().add(const Duration(days: 89));
      f.inbox.writeAsStringSync(before);
      expect(await f.file('one'), ('already_filed', null));
      expect(f.entries, ['kept']);
      // Then the id is as good as new.
      f.now = DateTime.now().add(const Duration(days: 91));
      expect(await f.file('one'), ('filed', null));
    });
  });

  group('an Inbox.md that can\'t take entries is left as it is', () {
    void unchanged(String name, String why, void Function() make, {String status = 'not_filed'}) => test(name, () async {
      make();
      Object? now() => switch (FileSystemEntity.typeSync(f.inbox.path)) {
        FileSystemEntityType.file => f.inbox.lengthSync() > inboxFileMaxBytes ? f.inbox.lengthSync() : f.inbox.readAsBytesSync(),
        final other => other,
      };
      final before = now();
      expect(await f.file('one'), (status, why));
      expect(now(), before);
      expect(f.copies, isEmpty);
    });

    unchanged('a folder', InboxFiler.notAFile, () => Directory(f.inbox.path).createSync());
    unchanged('bytes that aren\'t UTF-8', InboxFiler.notUtf8, () => f.inbox.writeAsBytesSync([...inboxNewFileBytes(), 0xFF, 0x0A]));
    unchanged(
      'of a newer Noted',
      InboxFiler.newer,
      () => f.inbox.writeAsStringSync(utf8.decode(inboxNewFileBytes()).replaceFirst('$inboxFormatVersion:', '${inboxFormatVersion + 1}:')),
    );
    unchanged(
      'too large',
      InboxFiler.tooLarge,
      () => f.inbox.writeAsBytesSync([...inboxNewFileBytes(), ...List.filled(inboxFileMaxBytes, 0x61)]),
    );
    unchanged('without a header and not chosen', InboxFiler.notChosen, () => f.inbox.writeAsStringSync('My own list\n'));
    unchanged('not downloaded', LocalFiling.notDownloaded, () => File('${b().folder('Trips')}/.Inbox.md.icloud').writeAsStringSync('stub'));

    test('there, but its text not downloaded', () async {
      f.inbox.writeAsStringSync(before);
      debugMarkDataless(f.inbox.path);
      addTearDown(() => debugUnmarkDataless(f.inbox.path));
      expect(await f.file('one'), ('not_filed', LocalFiling.notDownloaded));
      expect(f.inbox.readAsStringSync(), before);
    });

    test('too large: its text isn\'t read either', () async {
      f.inbox.writeAsBytesSync([...inboxNewFileBytes(), ...List.filled(inboxFileMaxBytes, 0x61)]);
      var looks = 0;
      // The stamp is taken right before the text is read.
      f.hook = (w) => w.stampOf = (_) {
        looks++;
        return noStampsHere;
      };
      expect(await f.file('one'), ('not_filed', InboxFiler.tooLarge));
      expect(looks, 0);
    });

    // The guard alone, on every platform: a link to a file as the system tells of one.
    test('what the system calls a link', () async {
      f.inbox.writeAsStringSync(before);
      final answer = await IOOverrides.runWithIOOverrides(() => f.file('one'), _LinkAt(f.inbox.path));
      expect(answer, ('not_filed', InboxFiler.notAFile));
      expect(f.inbox.readAsStringSync(), before);
    });

    test('a link, and what it points to', () async {
      final target = File('${b().root.path}/elsewhere.md')..writeAsStringSync(before);
      Link(f.inbox.path).createSync(target.path);
      expect(await f.file('one'), ('not_filed', InboxFiler.notAFile));
      expect(target.readAsStringSync(), before);
    }, skip: Platform.isWindows ? 'making a link needs a privilege on Windows' : false);

    test('a name in another case', () async {
      File('${b().folder('Trips')}/INBOX.md').writeAsStringSync(before);
      expect(await f.file('one'), ('not_filed', InboxFiler.otherCase));
      expect(f.names, ['INBOX.md']);
    });

    test('one the user chose needs no header', () async {
      final file = File('${b().folder('Trips')}/$binderFileName');
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      json[inboxStateKey] = {
        'format': 1,
        'identified': {'at': '2026-01-01T00:00:00.000Z', 'by': 'adopted'},
      };
      file.writeAsStringSync(jsonEncode(json));
      f.inbox.writeAsStringSync('My own list\n');
      expect(await f.file('one'), ('filed', null));
      expect(f.inbox.readAsStringSync(), startsWith('My own list\n'));
    });
  });

  group('someone else at each step of the write', () {
    // Each seam of the writer, and what another writer does there.
    final seams = <String, void Function(ClosedWriter w, Future<void> Function() act)>{
      'before the file is moved aside': (w, act) => w.beforeAside = act,
      'while it is moved aside': (w, act) => w.beforePublish = act,
      'after the new one is there': (w, act) => w.beforeAsideDelete = (_) => act(),
      'before the old one is let go': (w, act) => w.beforeFinalCheck = (_) => act(),
      'right after the last look at it': (w, act) => w.afterFinalRead = (_) => act(),
    };
    const theirs = 'line of theirs';
    void put(String text) => f.inbox.writeAsStringSync(text);
    final others = <String, void Function()>{
      'an editor saves its text over the file': () => put('$before\n$theirs\n'),
      'a sync client replaces the file': () {
        final tmp = File('${b().root.path}/download')..writeAsStringSync('$before\n$theirs\n');
        if (f.inbox.existsSync()) f.inbox.deleteSync();
        tmp.renameSync(f.inbox.path);
      },
      'Create Inbox.md in Noted': () {
        if (!f.inbox.existsSync()) f.inbox.writeAsBytesSync(utf8.encode('${utf8.decode(inboxNewFileBytes())}\n$theirs\n'));
      },
    };
    for (final seam in seams.entries) {
      for (final other in others.entries) {
        test('${seam.key}: ${other.key}', () async {
          put(before);
          var acted = 0;
          var theirBytes = '';
          f.hook = (w) => seam.value(w, () async {
            if (acted++ > 0) return;
            final had = f.inbox.existsSync() ? f.inbox.readAsStringSync() : null;
            other.value();
            final has = f.inbox.readAsStringSync();
            theirBytes = has == had ? '' : theirs;
          });
          final (status, _) = await f.file('one');
          expect(acted, greaterThan(0));
          expect(status, anyOf('filed', 'already_filed', 'unknown', 'not_filed'));
          final everywhere = [f.inbox.readAsStringSync(), ...f.copies].join('\n');
          expect(everywhere, contains(theirBytes), reason: 'no byte of theirs lost');
          expect(everywhere, contains('kept'), reason: 'nor what was there');
          // What was saved before the write is not written over: it stays in the inbox.
          if (seam.key.startsWith('before the file')) expect(f.inbox.readAsStringSync(), contains(theirBytes));
          int times() => RegExp('^text of one\$', multiLine: true).allMatches(f.inbox.readAsStringSync()).length;
          if (status == 'filed') expect(times(), 1);
          if (status == 'not_filed') expect(times(), 0);
          // A retry never makes it two, in the inbox or in a copy beside it.
          f.hook = null;
          final (again, _) = await f.elsewhere('one');
          expect(times(), again == 'unknown' ? 0 : 1);
          expect([f.inbox.readAsStringSync(), ...f.copies].join('\n'), contains(theirBytes));
        });
      }
    }

    test('text written into the file moved aside keeps that file as a copy', () async {
      put(before);
      f.hook = (w) => w.beforeAsideDelete = (aside) async => aside.writeAsStringSync('$before$theirs');
      await f.file('one');
      expect(f.entries, ['kept', 'text of one']);
      expect(f.copies, ['$before$theirs']);
    });

    test('an inbox that keeps changing: not_filed, and nothing of it is lost', () async {
      put(before);
      var n = 0;
      f.hook = (w) => w.beforeAside = () async => put('$before\nchange ${++n}\n');
      expect(await f.file('one'), ('not_filed', InboxFiler.changing));
      expect(n, InboxFiler.tries);
      expect(f.inbox.readAsStringSync(), '$before\nchange $n\n');
      expect(f.copies, isEmpty);
    });

    test('a missing Inbox.md that someone makes in the same moment is the one that is used', () async {
      var made = false;
      f.publish = (tmp, target) async {
        if (!made) put(before);
        made = true;
        if (File(target).existsSync()) return false;
        tmp.renameSync(target);
        return true;
      };
      expect(await f.file('one'), ('filed', null));
      expect(f.entries, ['kept', 'text of one']);
    });

    test('a file another program holds for a moment (Windows)', () async {
      put(before);
      final lock = await RunningLock.holdFile(f.inbox.path);
      final filed = f.file('one');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await lock.release();
      final (status, _) = await filed;
      expect(status, anyOf('filed', 'not_filed'));
      expect((await f.file('one')).$1, anyOf('filed', 'already_filed'));
      expect(f.entries, ['kept', 'text of one']);
    }, skip: Platform.isWindows ? false : 'locks are only advisory here');
  });

  group('a volume without stamps', () {
    test('files once, by the bytes', () async {
      f.hook = (w) => w.stampOf = (_) => noStampsHere;
      f.inbox.writeAsStringSync(before);
      expect(await f.file('one'), ('filed', null));
      expect(await f.file('one'), ('already_filed', null));
      expect(f.entries, ['kept', 'text of one']);
    });

    test('an entry whose fate isn\'t known is found, but not sent again', () async {
      f.hook = (w) => w.stampOf = (_) => noStampsHere;
      f.inbox.writeAsStringSync(before);
      await b().connect();
      // The write is refused, and the row that says so isn't kept.
      var line = 0;
      f.filing.writeLine = (hold, text) => line++ != 2 && hold.append(text);
      f.publish = (tmp, target) => throw const FileSystemException('not here');
      expect((await f.file('one')).$1, 'unknown');
      f.publish = null;
      expect(await f.elsewhere('one'), ('unknown', InboxFiler.notFound));
      expect(f.entries, ['kept']);
    });

    test('with stamps the same entry is sent again', () async {
      f.inbox.writeAsStringSync(before);
      await b().connect();
      var line = 0;
      f.filing.writeLine = (hold, text) => line++ != 2 && hold.append(text);
      f.publish = (tmp, target) => throw const FileSystemException('not here');
      expect((await f.file('one')).$1, 'unknown');
      f.publish = null;
      expect(await f.elsewhere('one'), ('filed', null));
      expect(f.entries, ['kept', 'text of one']);
    });

    test('where nothing can be published without replacing: nothing is written', () async {
      f.publish = (tmp, target) => throw const FileSystemException('not here');
      expect(await f.file('one'), ('not_filed', LocalFiling.cantWrite));
      f.inbox.writeAsStringSync(before);
      expect(await f.file('two'), ('not_filed', LocalFiling.cantWrite));
      expect(f.entries, ['kept']);
      expect(f.names, ['Inbox.md']);
    });
  });

  group('taken back while the entry is on its way', () {
    final changes = <String, void Function()>{
      'the binder taken off the list': () => b().choose([b().grant('Taxes')]),
      'reading only': () => b().choose([b().grant('Trips')]),
      'another phrase': () => b().choose([b().grant('Trips', fallback: LocalGrantFallback.nothing, file: true)]),
      'the grants file gone': () => b().grantsFile.deleteSync(),
      'the Reader revoked': () => b().codes(readers: []),
      'the folder replaced': () => b().replaceFolder('Trips'),
      'a second folder with the binder': () {
        final copy = Directory('${b().root.path}${Platform.pathSeparator}Copy')..createSync();
        File('${b().folder('Trips')}/$binderFileName').copySync('${copy.path}/$binderFileName');
        b().list(copy.path);
      },
      'another listed folder becomes this binder': () => File(
        '${b().folder('Trips')}/$binderFileName',
      ).copySync('${b().folder('Taxes')}/$binderFileName'),
    };
    for (final change in changes.entries) {
      for (final at in ['the file is moved aside', 'the new one is published', 'the first is made']) {
        test('${change.key}, before $at', () async {
          if (at != 'the first is made') f.inbox.writeAsStringSync(before);
          var done = false;
          Future<void> act() async {
            if (done) return;
            done = true;
            change.value();
          }

          if (at == 'the first is made') {
            await b().connect();
            f.filing.beforeTry = (n) async => n == 0 ? null : act();
          } else {
            f.hook = (w) => at == 'the file is moved aside' ? w.beforeAside = act : w.beforePublish = act;
          }
          final (status, why) = await f.file('one');
          expect(done, isTrue);
          expect((status, why), ('not_filed', InboxFiler.withdrawn));
          for (final d in b().root.listSync().whereType<Directory>()) {
            for (final i in d.listSync().whereType<File>().where((x) => x.path.endsWith('.md'))) {
              expect(i.readAsStringSync(), anyOf(before, utf8.decode(inboxNewFileBytes())), reason: 'nothing was filed');
            }
          }
          if (at == 'the file is moved aside') expect(f.copies, isEmpty);
        });
      }
    }

    test('the folder is asked about where a temporary file is made', () async {
      for (final has in [true, false]) {
        if (has) f.inbox.writeAsStringSync(before);
        final said = <bool?>[];
        f.hook = (w) => w.beforeStaging = () async {
          said.add(w.isGranted?.call(b().folder('Trips')));
          b().replaceFolder('Trips');
          said.add(w.isGranted?.call(b().folder('Trips')));
        };
        expect((await f.file('one')).$1, 'not_filed');
        expect(said, [true, false]);
        expect(f.names, [if (has) 'Inbox.md']);
        f = FilingBench();
      }
    });

    test('a change of nothing that matters is looked at again, and the entry filed', () async {
      f.inbox.writeAsStringSync(before);
      var n = 0;
      f.hook = (w) => w.beforeAside = () async {
        if (n++ == 0) b().choose([b().grant('Trips', file: true)]);
      };
      expect(await f.file('one'), ('filed', null));
      expect(f.entries, ['kept', 'text of one']);
    });
  });

  group('the label', () {
    test('is one line of the name the app gives, else Local AI', () {
      expect(inboxLabel('Claude Code'), 'Claude Code');
      expect(inboxLabel('a\nb\u2028c\u0007'), 'a b c');
      expect(inboxLabel(' \t '), 'Local AI');
      expect(inboxLabel(''), 'Local AI');
      expect(inboxLabel('x' * 500), hasLength(aiLinkMaxAppLength));
      expect(inboxLabel('a\uD800b'), 'ab');
    });

    test('one with marks of its own is written and found again', () async {
      for (final (i, name) in ['## a · b', 'x <!-- y', '\u200f- [ ] z', '中文 é'].indexed) {
        final label = inboxLabel(name);
        expect(await f.elsewhere('e$i', label: label), ('filed', null), reason: name);
        expect(await f.crash('c$i', 'drop', label: label), isNull);
        expect(await f.elsewhere('c$i', label: 'later'), ('already_filed', null), reason: name);
      }
      expect(f.entries, hasLength(8));
    });
  });

  test('a page tool\'s log line and a filing at once: neither is lost', () async {
    b().codes(more: [codeOf(idWriterA, AiCodeTarget.binder(b().idOf('Trips')))]);
    await Future.wait([f.file('one'), b().call('read_page', {'page_id': Ids.binderPriv, 'code': token(idWriterA)}), f.file('two')]);
    expect(f.entries.toSet(), {'text of one', 'text of two'});
    expect(b().log.where((e) => e.op != 'file_to_inbox'), isNotEmpty);
  });
}
