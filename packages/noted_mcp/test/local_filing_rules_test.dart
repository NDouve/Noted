// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_core/src/storage/drop_verified.dart' show noStampsHere;
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugFileIdError, folderIdentity, publicationStamp;
import 'package:noted_mcp/noted_mcp.dart';

import 'closed_test.dart' show codeOf;
import 'filing_bench.dart';
import 'local_bench.dart';

// `file_to_inbox` of the local server: what a call may do is looked at again in
// the step of each write and of each answer, doubt is never told as a fact, and
// an entry whose fate can't be known is never sent again.

void main() {
  late FilingBench f;
  LocalBench b() => f.bench;

  setUp(() => f = FilingBench());
  tearDown(() => debugFileIdError = null);

  Directory copyOfTrips([String name = 'Copy']) {
    final copy = Directory('${b().root.path}${Platform.pathSeparator}$name')..createSync();
    File('${b().folder('Trips')}/$binderFileName').copySync('${copy.path}/$binderFileName');
    return copy;
  }

  // The rows as a Noted from before the receipts leaves them when it trims.
  void olderTrim() {
    final log = File('${b().data.path}/$aiMcpLogFileName');
    final kept = [
      for (final line in const LineSplitter().convert(log.readAsStringSync()))
        if (parseAiEntryRow(line)?.inWindow(DateTime.now().toUtc()) ?? false) '$line\n',
    ];
    log.writeAsStringSync(kept.join());
  }

  group('an identity that can\'t be had is doubt', () {
    test('an older inbox put there while the new one is confirmed: unknown', () async {
      f.inbox.writeAsStringSync(before);
      var armed = true;
      Object? stamp(String path) {
        // Once the entry is in and the old file gone, every query fails.
        if (!f.inbox.existsSync() || f.copies.isNotEmpty || !f.entries.contains('text of one')) return publicationStamp(path);
        if (!armed) f.inbox.writeAsStringSync(before);
        armed = false;
        return null;
      }

      f.hook = (w) => w.stampOf = stamp;
      expect((await f.file('one')).$1, 'unknown');
      expect(armed, isFalse);
    });

    test('of the inbox: nothing is filed', () async {
      f.inbox.writeAsStringSync(before);
      f.hook = (w) => w.stampOf = (_) => null;
      expect(await f.file('one'), ('not_filed', LocalFiling.unreadable));
      expect(f.entries, ['kept']);
    });

    test('for a moment only: filed', () async {
      f.inbox.writeAsStringSync(before);
      var fails = 1;
      f.hook = (w) => w.stampOf = (path) => fails-- > 0 ? null : publicationStamp(path);
      expect(await f.file('one'), ('filed', null));
    });

    test('of the chosen folder: not a binder that doesn\'t exist', () async {
      await b().connect();
      debugFileIdError = 5;
      expect(await f.file('one'), ('not_filed', LocalFiling.unreadable));
      expect(await f.file('one', binder: null), ('not_filed', LocalFiling.unreadableOther));
      debugFileIdError = null;
      expect(await f.file('one'), ('filed', null));
    });

    test('of another folder with the binder: not a second one', () async {
      await b().connect();
      final copy = copyOfTrips();
      b().list(copy.path);
      f.filing.identityOf = (path) => path == copy.path ? null : folderIdentity(path);
      expect(await f.file('one'), ('not_filed', LocalFiling.unreadable));
      f.filing.identityOf = folderIdentity;
      expect(await f.file('one'), ('ambiguous_binder', null));
      expect(f.names, isEmpty);
    });

    test('the folder replaced while the entry is confirmed: unknown', () async {
      f.inbox.writeAsStringSync(before);
      var done = false;
      f.hook = (w) => w.stampOf = (path) {
        final stamp = publicationStamp(path);
        if (!done && f.inbox.existsSync() && f.copies.isEmpty && f.entries.contains('text of one')) {
          done = true;
          b().replaceFolder('Trips');
        }
        return stamp;
      };
      expect((await f.file('one')).$1, 'unknown');
      expect(done, isTrue);
    });
  });

  group('an answer is given only while what it was made from holds', () {
    Future<void> late(void Function() change) async {
      await b().connect();
      f.filing.beforeAnswer = () async => change();
    }

    final changes = <String, void Function()>{
      'one binder taken off the list': () => b().choose([b().grant('Trips', file: true)]),
      'a phrase put on one': () => b().choose([
        b().grant('Trips', file: true),
        b().grant('Taxes', file: true, fallback: LocalGrantFallback.nothing),
      ]),
      'a Reader\'s saved name gone': () => b().names({b().trips: idTrips}),
      'a Reader revoked': () => b().codes(readers: [codeOf(idTrips, AiCodeTarget.binder(b().idOf('Trips')))]),
      'a folder replaced': () => b().replaceFolder('Taxes'),
    };
    for (final MapEntry(key: name, value: change) in changes.entries) {
      test('which binder, $name: the titles aren\'t told', () async {
        b().choose([b().grant('Trips', file: true), b().grant('Taxes', file: true)]);
        await late(change);
        expect(await f.file('one', binder: null), ('not_filed', InboxFiler.withdrawn));
      });
    }

    test('which binder, a Reader out of time: the titles aren\'t told', () async {
      b().codes(
        readers: [
          codeOf(idTrips, AiCodeTarget.binder(b().idOf('Trips'))),
          codeOf(idTaxes, AiCodeTarget.binder(b().idOf('Taxes')), expires: DateTime.now().add(const Duration(hours: 1))),
        ],
      );
      b().choose([b().grant('Trips', file: true), b().grant('Taxes', file: true)]);
      await late(() => f.now = DateTime.now().add(const Duration(hours: 2)));
      expect(await f.file('one', binder: null), ('not_filed', InboxFiler.withdrawn));
    });

    final refusals = <String, (void Function(), (String, Object?))>{
      'reading only': (() => b().choose([b().grant('Trips')]), ('read_only', null)),
      'in two places': (() => b().list(copyOfTrips().path), ('ambiguous_binder', null)),
      'a binder file that can\'t be read': (
        () => File('${b().folder('Trips')}/$binderFileName').writeAsStringSync('{"half'),
        ('not_filed', LocalFiling.unreadable),
      ),
      'an inbox that isn\'t one': (() => f.inbox.writeAsStringSync('My own list\n'), ('not_filed', InboxFiler.notChosen)),
      'a stub': (
        () => File('${b().folder('Trips')}/.Inbox.md.icloud').writeAsStringSync('stub'),
        ('not_filed', LocalFiling.notDownloaded),
      ),
    };
    for (final MapEntry(key: name, value: (make, told)) in refusals.entries) {
      test('$name, and the binder taken off the list', () async {
        make();
        expect(await f.file('one'), told);
        await late(() => b().choose([]));
        expect(await f.file('one'), ('not_filed', InboxFiler.withdrawn));
      });
    }

    test('an entry that may be in there stays unknown', () async {
      await f.crash('one', 'drop');
      b().choose([b().grant('Trips')]);
      await late(() => b().choose([]));
      expect(await f.file('one'), ('unknown', InboxFiler.withdrawn));
    });

    // An earlier try may have added the entry: the word stays, and what the binder
    // is like is told only to who may still ask.
    final unknowns = <String, (void Function(), String)>{
      'more than one file moved aside': (
        () {
          f.inbox.deleteSync();
          for (final i in [0, 1]) {
            File('${b().folder('Trips')}/Inbox-NOTED-MCP-000000000000000$i.md').writeAsStringSync(before);
          }
        },
        LocalFiling.asides,
      ),
      'a changed inbox': (() => f.inbox.writeAsStringSync(before), InboxFiler.notFound),
      'a binder file that can\'t be read': (
        () => File('${b().folder('Trips')}/$binderFileName').writeAsStringSync('{"half'),
        LocalFiling.unreadable,
      ),
    };
    for (final MapEntry(key: name, value: (make, told)) in unknowns.entries) {
      test('an entry that may be in there, $name, and the binder taken off the list', () async {
        f.inbox.writeAsStringSync(before);
        await f.crash('one', 'drop');
        make();
        expect(await f.file('one'), ('unknown', told));
        await late(() => b().choose([]));
        expect(await f.file('one'), ('unknown', LocalFiling.lost));
      });
    }
  });

  group('the binder file replaced while a binder is looked for', () {
    // Taxes is in two places: the second is looked at once the library was read,
    // before the file of Trips is needed.
    Future<void> change(Map<String, Object?> Function(Map<String, Object?> json) edit) async {
      final copy = Directory('${b().root.path}${Platform.pathSeparator}Copy')..createSync();
      File('${b().folder('Taxes')}/$binderFileName').copySync('${copy.path}/$binderFileName');
      b().list(copy.path);
      b().choose([b().grant('Trips', file: true), b().grant('Taxes')]);
      f.inbox.writeAsStringSync(before);
      await b().connect();
      final at = f.filing.identityOf;
      var done = false;
      f.filing.identityOf = (path) {
        if (!done && path == copy.path) {
          done = true;
          final file = File('${b().folder('Trips')}/$binderFileName');
          file.writeAsStringSync(jsonEncode(edit(jsonDecode(file.readAsStringSync()) as Map<String, Object?>)));
        }
        return at(path);
      };
      addTearDown(() => expect(done, isTrue));
    }

    final edits = <String, Map<String, Object?> Function(Map<String, Object?>)>{
      'locked': (j) => {...j, 'locked': true},
      'encrypted': (j) => {...j, 'encryption': <String, Object?>{}},
      'renamed': (j) => {...j, 'title': 'Journeys'},
      'another binder': (j) => {...j, 'binderId': 'zz000000000000000000000000'},
    };
    for (final MapEntry(key: name, value: edit) in edits.entries) {
      test('$name: as a call after it, nothing is filed', () async {
        await change(edit);
        expect(await f.file('one'), ('no_such_binder', null));
        expect(f.inbox.readAsStringSync(), before);
        expect(f.names, ['Inbox.md']);
        expect(f.receipts, isEmpty);
      });
    }

    test('nothing that matters: the entry is filed', () async {
      await change((j) => {...j, 'x-other': 1});
      expect(await f.file('one'), ('filed', null));
      expect(f.entries, ['kept', 'text of one']);
    });
  });

  group('every listed folder is looked at for a copy', () {
    for (final (name, make) in <(String, void Function())>[
      ('a chosen one', () {}),
      ('a chosen one whose Reader has no saved name', () => b().names({b().trips: idTrips})),
      ('a chosen one whose Reader is revoked', () => b().codes(readers: [codeOf(idTrips, AiCodeTarget.binder(b().idOf('Trips')))])),
      ('one that isn\'t chosen', () => b().choose([b().grant('Trips', file: true)])),
    ]) {
      for (final at in ['the file is moved aside', 'the new one is published', 'the first is made']) {
        test('$name gets the binder before $at', () async {
          b().choose([b().grant('Trips', file: true), b().grant('Taxes')]);
          make();
          final first = at == 'the first is made';
          if (!first) f.inbox.writeAsStringSync(before);
          var done = false;
          Future<void> act() async {
            if (done) return;
            done = true;
            File('${b().folder('Trips')}/$binderFileName').copySync('${b().folder('Taxes')}/$binderFileName');
          }

          f.hook = (w) => switch (at) {
            'the file is moved aside' => w.beforeAside = act,
            'the new one is published' => w.beforePublish = act,
            _ => w.beforeCreate = act,
          };
          expect(await f.file('one'), ('not_filed', InboxFiler.withdrawn));
          expect(done, isTrue);
          expect(f.names, first ? isEmpty : ['Inbox.md']);
          if (!first) expect(f.inbox.readAsStringSync(), before);
          expect(await f.file('one'), ('ambiguous_binder', null));
        });
      }
    }
  });

  group('taken back while the entry is on its way', () {
    // The folder of Taxes: listed, its binder file not readable at first.
    File taxes() => File('${b().folder('Taxes')}/$binderFileName');
    final changes = <String, void Function()>{
      'the Reader\'s saved name gone': () => b().names({}),
      'the Reader\'s name saved for another code': () => b().names({b().trips: idTaxes}),
      'the Reader out of time': () => f.now = DateTime.now().add(const Duration(hours: 2)),
      'a listed folder that couldn\'t be read holds the binder': () =>
          File('${b().folder('Trips')}/$binderFileName').copySync(taxes().path),
    };
    for (final MapEntry(key: name, value: change) in changes.entries) {
      for (final at in ['the file is moved aside', 'the new one is published', 'the first is made']) {
        test('$name, before $at', () async {
          taxes().writeAsStringSync('{"half');
          b().codes(
            readers: [
              codeOf(idTrips, AiCodeTarget.binder(b().idOf('Trips')), expires: DateTime.now().add(const Duration(hours: 1))),
            ],
          );
          final first = at == 'the first is made';
          if (!first) f.inbox.writeAsStringSync(before);
          var done = false;
          Future<void> act() async {
            if (done) return;
            done = true;
            change();
          }

          f.hook = (w) => switch (at) {
            'the file is moved aside' => w.beforeAside = act,
            'the new one is published' => w.beforePublish = act,
            _ => w.beforeCreate = act,
          };
          expect(await f.file('one'), ('not_filed', InboxFiler.withdrawn));
          expect(done, isTrue);
          expect(f.names, first ? isEmpty : ['Inbox.md']);
          if (!first) expect(f.inbox.readAsStringSync(), before);
        });
      }
    }
  });

  group('a binder that is away', () {
    setUp(() => b().choose([b().grant('Trips', file: true), b().grant('Taxes', file: true, fallback: LocalGrantFallback.readOnly)]));

    test('and may only be read without its phrase isn\'t one of those to choose from', () async {
      Directory(b().folder('Taxes')).renameSync('${b().folder('Taxes')} away');
      expect(await f.file('one', binder: null), ('filed', null));
      expect(f.entries, ['text of one']);
    });

    test('and may be filed to with it: which one is meant can\'t be told', () async {
      Directory(b().folder('Taxes')).renameSync('${b().folder('Taxes')} away');
      expect(await f.file('one', binder: null, phrase: phrase), ('not_filed', LocalFiling.unreadableOther));
      expect(f.names, isEmpty);
    });

    test('and whose Reader is gone is no binder', () async {
      Directory(b().folder('Taxes')).renameSync('${b().folder('Taxes')} away');
      b().names({b().trips: idTrips});
      expect(await f.file('one', binder: null, phrase: phrase), ('filed', null));
      expect(await f.file('two', binder: 'Taxes', phrase: phrase), ('no_such_binder', null));
    });
  });

  group('an entry whose fate can\'t be known is never sent again', () {
    setUp(() => f.inbox.writeAsStringSync(before));

    test('the old inbox comes back after the user deleted the new one', () async {
      await f.crash('one', 'drop');
      expect(f.entries, ['kept', 'text of one']);
      f.inbox.deleteSync();
      expect(await f.elsewhere('one'), ('unknown', InboxFiler.notFound));
      expect(f.inbox.readAsStringSync(), before, reason: 'put back, without the entry');
      expect(await f.elsewhere('one'), ('unknown', InboxFiler.notFound));
      expect(f.entries, ['kept']);
      expect(await f.elsewhere('two'), ('filed', null));
    });

    test('that is on the disk before the inbox is put back, for every such entry', () async {
      await f.crash('one', 'drop');
      f.inbox.deleteSync();
      final was = f.receipts.last;
      InboxReceiptRow? kept;
      await b().connect();
      f.filing.writeLine = (hold, line) {
        final row = parseInboxReceipts(line).rows.values.firstOrNull;
        if (row?.entry == 'one') {
          kept = row;
          expect(f.inbox.existsSync(), isFalse);
        }
        return hold.append(line);
      };
      expect(await f.file('two'), ('filed', null));
      expect(kept!.state, AiEntryState.started);
      expect(kept!.version, isNot(was.version));
      expect(await f.file('one'), ('unknown', InboxFiler.notFound));
    });

    test('and where that can\'t be written the inbox isn\'t put back', () async {
      await f.crash('one', 'drop');
      f.inbox.deleteSync();
      await b().connect();
      f.filing.writeLine = (hold, line) => !isInboxReceiptLine(line) && hold.append(line);
      expect(await f.file('two'), ('not_filed', LocalFiling.logFull));
      expect(f.inbox.existsSync(), isFalse);
      expect(f.copies, [before]);
      f.filing.writeLine = (hold, line) => hold.append(line);
      expect(await f.file('one'), ('unknown', InboxFiler.notFound));
      expect(await f.file('two'), ('filed', null));
    });

    test('a Noted from before the receipts trims the log: still unknown', () async {
      await f.crash('one', 'drop');
      f.inbox.deleteSync();
      expect((await f.elsewhere('one')).$1, 'unknown');
      olderTrim();
      expect(await f.elsewhere('one'), ('unknown', InboxFiler.notFound));
      expect(f.entries, ['kept']);
      // Shown again, as from the other computer: found.
      f.inbox.writeAsStringSync(f.lastCrash!);
      expect(await f.elsewhere('one'), ('already_filed', null));
    });

    test('of several files moved aside the user picks the old one', () async {
      await f.crash('one', 'drop');
      f.inbox.deleteSync();
      final other = File('${b().folder('Trips')}/Inbox-NOTED-MCP-0000000000000000.md')..writeAsStringSync('other');
      expect((await f.elsewhere('two')).$1, 'not_filed');
      other.deleteSync();
      File('${b().folder('Trips')}/${f.names.single}').renameSync(f.inbox.path);
      expect(await f.elsewhere('one'), ('unknown', InboxFiler.notFound));
      expect(f.entries, ['kept']);
    });

    test('the folder replaced and chosen again: looked for, else unknown', () async {
      await f.crash('one', 'drop');
      await f.crash('two', 'drop');
      expect(await f.file('three'), ('filed', null));
      b().replaceFolder('Trips');
      b().choose([b().grant('Trips', file: true)]);
      expect(await f.file('one'), ('already_filed', null));
      f.inbox.writeAsStringSync(before);
      expect(await f.file('two'), ('unknown', InboxFiler.notFound));
      expect(await f.file('three'), ('unknown', InboxFiler.notFound));
      expect(await f.file('two', text: 'other'), ('not_filed', InboxFiler.usedId));
      expect(f.entries, ['kept']);
      expect(await f.file('four'), ('filed', null));
    });

    test('the folder replaced and chosen again: an entry that was refused is filed', () async {
      f.publish = (tmp, target) => throw const FileSystemException('not here');
      expect((await f.file('one')).$1, 'not_filed');
      f.publish = null;
      b().replaceFolder('Trips');
      b().choose([b().grant('Trips', file: true)]);
      expect(await f.file('one'), ('filed', null));
    });
  });

  test('a file the writer kept is a conflict copy by its name', () async {
    f.inbox.writeAsStringSync(before);
    f.hook = (w) => w.beforeFinalCheck = (aside) async => File(aside).writeAsStringSync('$before\ntheirs\n');
    await f.file('one');
    expect(f.names, [matches(RegExp(r'^Inbox-NOTED-MCP-[0-9a-f]{16}\.md$')), 'Inbox.md']);
    expect(f.copies, ['$before\ntheirs\n']);
  });

  test('a volume without stamps: the bytes decide', () async {
    f.inbox.writeAsStringSync(before);
    f.hook = (w) => w.stampOf = (_) => noStampsHere;
    expect(await f.file('one'), ('filed', null));
  });

  group('the log', () {
    ClosedWriter other() => ClosedWriter(dataDir: b().data, folders: const []);

    test('isn\'t held while a phrase is worked out', () async {
      b().choose([b().grant('Trips', file: true, fallback: LocalGrantFallback.nothing)]);
      var free = 0;
      final filing = LocalAccess(
        b().aliasDir,
        AliasReader(b().aliasDir),
        NotedToolbox(b().data, session: 'other'),
        deriveKey: (phrase, salt) async {
          final hold = await other().holdLog(within: const Duration(milliseconds: 300));
          if (hold != null) free++;
          await hold?.release();
          return deriveProjectKey(phrase, salt, iterations: 1);
        },
      ).filing;
      final answer = await filing.file({'binder': 'Trips', 'entry_id': 'one', 'text': 'text of one'}, label: 'x', phrase: phrase);
      expect(answer, (status: 'filed', data: null));
      expect(free, 1);
    });

    test('in use by this process: the wait has the same limit', () async {
      await b().connect();
      f.filing.lockWait = const Duration(milliseconds: 300);
      final hold = await other().holdLog();
      expect(await f.file('one').timeout(const Duration(seconds: 5)), ('unknown', LocalFiling.logBusy));
      expect(f.names, isEmpty);
      await hold!.release();
      expect(await f.file('one'), ('filed', null));
    });
  });
}
