// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_connector/src/filing.dart';
import 'package:noted_connector/src/journal.dart';
import 'package:noted_connector/src/onedrive.dart';
import 'package:noted_core/noted_core.dart' show noFileStampsForTest;
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart' show InboxProgress;

import 'support/drive_bench.dart';

/// Filing to `Inbox.md` on OneDrive. Every test ends with [DriveBench.close], which
/// fails when anything but an `Inbox.md` was written (onlyInboxWrites).
void main() {
  late DriveBench d;

  Future<void> start({bool isFilingOn = true, bool isPersonal = true, List<int>? holding, bool isMissing = false, bool adopted = false}) async {
    d = await DriveBench.start(
      isFilingOn: isFilingOn,
      isPersonal: isPersonal,
      adopted: adopted,
      holding: isMissing ? null : Uint8List.fromList(holding ?? inboxWith(['Milk'])),
    );
    addTearDown(d.close);
  }

  List<WriteStep> steps() => [for (final w in d.graph.writes()) w.step!];
  const whole = WriteStep.values;

  // Runs [change] once, when the request of [step] has come and isn't answered yet.
  void at(WriteStep step, FutureOr<void> Function() change) => d.graph.onWrite = (s, _) async {
    if (s != step) return;
    d.graph.onWrite = null;
    await change();
  };

  test('deviceToInbox: sign in, choose, list, read and file; Noted shows exactly one new entry', () async {
    await start();
    expect((await d.ai.call('list_pages')).$1, 'ok');
    expect((await d.ai.call('read_page', {'page_id': lisbon})).$1, 'ok');
    final before = d.entries;
    expect(await d.file('Book the hotel', 'e1'), ('filed', null));
    expect(d.entries.map((e) => e.hash).take(before.length), before.map((e) => e.hash));
    expect(d.entries, hasLength(before.length + 1));
    expect((d.entries.last.writer, d.entries.last.body.trim()), ('Claude', 'Book the hotel'));
    expect(steps(), whole);
    expect(d.receipt('e1')!.progress, InboxProgress.landed);
    expect(await d.file('Book the hotel', 'e1'), ('already_filed', null));
    expect(steps(), whole, reason: 'the receipt says it');
  });

  test('a missing inbox is made with Noted\'s header, and the entry is added to it', () async {
    await start(isMissing: true);
    expect((await d.file('Book the hotel', 'e1')).$1, 'filed');
    final file = InboxFile.parse(d.bytes!, adopted: false);
    expect([file.problem, file.hasHeader, d.texts], [null, true, ['Book the hotel']]);
    expect(steps(), [...whole, ...whole]);
    expect(d.graph.writes(WriteStep.session).first.ifMatch, isNull);
    expect(d.graph.writes(WriteStep.commit).last.ifMatch, isNotNull);
  });

  test('a later entry of another program, a blank line before it, hides none of ours from a retry', () async {
    await start();
    d.graph.loseAnswer[WriteStep.commit] = 1;
    expect(await d.file('Book the hotel', 'e1'), ('unknown', RemoteFiling.lost));
    d.put(withEntry(d.bytes!, 'Call home'));
    expect(await d.file('Book the hotel', 'e1'), ('already_filed', null));
    expect(d.texts, ['Milk', 'Book the hotel', 'Call home']);
    expect(steps(), whole);
  });

  group('twoWriters', () {
    test('two AIs at once: both entries, one after the other', () async {
      await start();
      final other = await d.connect();
      late final Future<(String, String?)> second;
      at(WriteStep.session, () async {
        second = d.file('Two', 'e', by: other);
        await Future<void>.delayed(const Duration(milliseconds: 300));
      });
      expect(await d.file('One', 'e'), ('filed', null));
      expect(await second, ('filed', null));
      expect(d.texts, ['Milk', 'One', 'Two']);
      expect(steps(), [...whole, ...whole], reason: 'they take turns, so none is refused');
    });

    test('the same entry sent twice at once lands once', () async {
      await start();
      final said = await Future.wait([d.file('One', 'e'), d.file('One', 'e')]);
      expect(said.map((s) => s.$1), unorderedEquals(['filed', 'already_filed']));
      expect(d.texts, ['Milk', 'One']);
    });

    test('and another program at every step: every entry is there', () async {
      await start();
      var i = 0;
      d.graph.onWrite = (step, _) async {
        if (i < 3) d.put(withEntry(d.bytes!, 'Other ${i++}'));
      };
      expect((await d.file('Ours', 'e')).$1, 'filed');
      expect(d.texts, ['Milk', 'Other 0', 'Other 1', 'Other 2', 'Ours']);
    });
  });

  for (final (name, step) in [('beforeSession', WriteStep.session), ('beforeCommit', WriteStep.commit)]) {
    test('$name: an edit just then survives, and the entry goes in at the next try', () async {
      await start();
      at(step, () => d.put(inboxWith(['Milk', 'Bread'])));
      expect(await d.file('Ours', 'e'), ('filed', null));
      expect(d.texts, ['Milk', 'Bread', 'Ours']);
      expect(d.graph.writes(step), hasLength(2));
    });
  }

  test('an inbox that changes at every try is left as it is, and the entry can be sent again', () async {
    await start();
    var i = 0;
    d.graph.onWrite = (step, _) async => step == WriteStep.commit ? d.put(inboxWith(['Edit ${++i}'])) : null;
    expect(await d.file('Ours', 'e'), ('not_filed', RemoteFiling.changing));
    expect([d.texts, d.graph.writes(WriteStep.commit).length], [['Edit 5'], RemoteFiling.tries]);
    d.graph.onWrite = null;
    expect((await d.file('Ours', 'e')).$1, 'filed');
    expect(d.texts, ['Edit 5', 'Ours']);
  });

  group('lostReply', () {
    test('it landed: unknown, and a second call finds it', () async {
      await start();
      d.graph.loseAnswer[WriteStep.commit] = 1;
      expect(await d.file('Ours', 'e'), ('unknown', RemoteFiling.lost));
      expect(steps(), whole, reason: 'the commit isn\'t repeated');
      expect(await d.file('Ours', 'e'), ('already_filed', null));
      expect([d.texts, steps()], [['Milk', 'Ours'], whole]);
    });

    test('it didn\'t land: unknown, and a second call files it once', () async {
      await start();
      for (final status in [408, 429, 500, 503, 302]) {
        d.graph.refuse[WriteStep.commit] = [(status, 'x')];
        expect(await d.file('Ours $status', 'e$status'), ('unknown', RemoteFiling.lost), reason: '$status');
        expect((await d.file('Ours $status', 'e$status')).$1, 'filed');
      }
      expect(d.texts.where((t) => t.startsWith('Ours')), hasLength(5));
    });

    test('the user has cleared the inbox since: unknown for good, and never written again', () async {
      await start();
      d.graph.loseAnswer[WriteStep.commit] = 1;
      await d.file('Ours', 'e');
      d.put(inboxWith([]));
      for (var i = 0; i < 2; i++) {
        expect(await d.file('Ours', 'e'), ('unknown', RemoteFiling.notFound));
      }
      expect([d.texts, steps()], [isEmpty, whole]);
      expect((await d.file('Ours', 'e2')).$1, 'filed', reason: 'a new id is a new entry');
    });

    test('a 412 to a second commit proves nothing about the first', () async {
      await start();
      d.graph.refuse[WriteStep.commit] = [(503, 'x')];
      expect((await d.file('Ours', 'e')).$1, 'unknown');
      at(WriteStep.commit, () => d.put(inboxWith(['Milk', 'Bread'])));
      expect(await d.file('Ours', 'e'), ('unknown', RemoteFiling.notFound));
      expect(d.texts, ['Milk', 'Bread']);
      expect(d.receipt('e')!.progress, InboxProgress.pending);
    });

    test('a commit that says yes and an inbox that can\'t be read back: unknown, then found', () async {
      await start();
      at(WriteStep.commit, () => d.graph.fail('/children', times: 1));
      expect(await d.file('Ours', 'e'), ('unknown', RemoteFiling.lost));
      expect((await d.file('Ours', 'e')).$1, 'already_filed');
    });

    test('a commit that says yes and an inbox without the entry: unknown', () async {
      await start();
      d.graph.slow = (path) async {
        if (path.endsWith('/children') && d.graph.writes(WriteStep.commit).isNotEmpty) d.put(inboxWith(['Milk']));
      };
      expect(await d.file('Ours', 'e'), ('unknown', RemoteFiling.lost));
    });

    test('a commit nobody answers in time: unknown', () async {
      await start();
      d.filingTimeout = const Duration(milliseconds: 300);
      await d.restart();
      final go = Completer<void>();
      at(WriteStep.commit, () => go.future);
      expect(await d.file('Ours', 'e'), ('unknown', RemoteFiling.lost));
      go.complete();
    });
  });

  test('createRace: an inbox that is made meanwhile is kept, and the entry goes into it', () async {
    for (final step in [WriteStep.session, WriteStep.commit]) {
      await start(isMissing: true);
      at(step, () => d.graph.addFile(DriveBench.inbox, inboxWith(['Theirs'])));
      expect((await d.file('Ours', 'e')).$1, 'filed');
      expect(d.texts, ['Theirs', 'Ours'], reason: step.name);
    }
  });

  group('offlineFile', () {
    test('nothing is sent, and the entry isn\'t filed', () async {
      await start();
      d.graph.fail('/v1.0/', lose: true, times: 1000);
      final (status, why) = await d.file('Ours', 'e');
      expect([status, why], ['not_filed', contains('can\'t be reached now')]);
      expect(steps(), isEmpty);
    });

    test('OneDrive goes away once the filing has begun', () async {
      await start();
      final other = d.folder;
      for (final (part, why) in [('/children', 'reading'), ('/createUploadSession', 'the session'), ('/upload/', 'the bytes')]) {
        d.graph.fail(part, lose: true, times: part == '/children' ? 0 : 1);
        if (part == '/children') {
          // The first of the filing's own requests.
          d.graph.onRequest = (path) {
            if (path.endsWith('/items/$other/children')) {
              d.graph.onRequest = null;
              d.graph.fail('/children', lose: true);
            }
          };
        }
        expect(await d.file('Ours', 'e'), ('not_filed', RemoteFiling.unreachable), reason: why);
        expect(d.texts, ['Milk']);
      }
      expect((await d.file('Ours', 'e')).$1, 'filed');
    });

    test('after a lost answer it is unknown, not said to be missing', () async {
      await start();
      d.graph.loseAnswer[WriteStep.commit] = 1;
      await d.file('Ours', 'e');
      d.graph.fail('/v1.0/', lose: true, times: 1000);
      expect((await d.file('Ours', 'e')).$1, 'unknown');
    });
  });

  group('receiptCrash', () {
    // The disk takes nothing more: what the files hold now is what a server that is
    // started again finds.
    void die() => d.bench.files.failAt = (_) => true;
    void lose(String part) => d.graph.fail(part, lose: true);
    bool holds(String text) => utf8.decode(d.bytes!).contains(text);

    for (final (volume, stamps) in [('with file stamps', true), ('without them', false)]) {
      for (final (point, crash, kept, landed, then) in [
        ('before the receipt', () => d.bench.files.failAt = (o) => o.startsWith('append state'), null, false, 'filed'),
        (
          'after the receipt',
          () => at(WriteStep.session, () {
            die();
            d.graph.refuse[WriteStep.session] = [(503, 'x')];
          }),
          InboxProgress.pending,
          false,
          'filed',
        ),
        (
          'after the session',
          () => at(WriteStep.upload, () {
            die();
            lose('/items/${d.folder}:/Inbox.md');
          }),
          InboxProgress.pending,
          false,
          'filed',
        ),
        (
          'after the commit, before its outcome is kept',
          () => at(WriteStep.commit, die),
          InboxProgress.pending,
          true,
          'already_filed',
        ),
        (
          'after the outcome is kept, before the answer',
          () {
            var kept = 0;
            d.bench.files.failAt = (o) => o.startsWith('append access-log') && kept > 1 || o.startsWith('append state') && ++kept > 2;
          },
          InboxProgress.landed,
          true,
          'already_filed',
        ),
      ]) {
        test('$point, on a disk $volume: the entry is there once after another call', () async {
          noFileStampsForTest = !stamps;
          addTearDown(() => noFileStampsForTest = false);
          await start();
          crash();
          final (said, _) = await d.file('Ours', 'e');
          expect(said, isNot('not_filed'));
          expect(holds('Ours'), landed);
          await d.restart();
          // What was on the disk, before another call can find the entry.
          expect(d.receipt('e')?.progress, kept);
          final writes = steps().length;
          expect((await d.file('Ours', 'e')).$1, then);
          expect(steps().length - writes, landed ? 0 : 3);
          expect(d.texts, ['Milk', 'Ours']);
          await d.restart();
          expect((await d.file('Ours', 'e')).$1, 'already_filed');
          expect(d.receipt('e')!.progress, InboxProgress.landed);
        });
      }
    }

    test('the text of an entry that landed stays in the journal\'s previous file until a start that follows another change', () async {
      await start();
      late final String text;
      at(WriteStep.commit, () => text = base64.encode(d.receipt('e')!.entry));
      expect((await d.file('Ours', 'e')).$1, 'filed');
      String journal(String name) => File('${d.bench.dataPath}/$name').readAsStringSync();
      expect(journal(Journal.stateName), contains(text));
      for (var i = 0; i < 3; i++) {
        await d.restart();
        expect(journal(Journal.stateName), isNot(contains(text)));
        expect(journal(Journal.previousState), contains(text), reason: 'start ${i + 1}');
      }
      expect((await d.file('Next', 'e2')).$1, 'filed');
      await d.restart();
      expect(journal(Journal.previousState), isNot(contains(text)));
    });

    test('a receipt that can\'t be kept: no write request goes out', () async {
      await start();
      d.bench.files.failAt = (o) => o.startsWith('append state');
      expect((await d.file('Ours', 'e')).$1, 'unknown');
      expect(steps(), isEmpty);
    });

    test('the receipt is on the disk before the first write request', () async {
      await start();
      String? kept;
      at(WriteStep.session, () => kept = File('${d.bench.dataPath}/state.v1.jsonl').readAsLinesSync().last);
      await d.file('Ours', 'e');
      expect(kept, allOf(contains('"filing"'), contains('"pending"')));
    });

    test('while another program has the store\'s files open', () async {
      await start();
      final open = [
        for (final name in ['state.v1.jsonl', 'heads.v1.jsonl']) File('${d.bench.dataPath}/$name').openSync(),
      ];
      try {
        d.graph.loseAnswer[WriteStep.commit] = 1;
        expect((await d.file('Ours', 'e')).$1, 'unknown');
        expect((await d.file('Ours', 'e')).$1, 'already_filed');
      } finally {
        for (final f in open) {
          f.closeSync();
        }
      }
      await d.restart();
      expect((await d.file('Ours', 'e')).$1, 'already_filed');
      expect(d.texts, ['Milk', 'Ours']);
    });
  });

  group('revokeAtCommit', () {
    Map<String, String> connection() => {'connection': d.ai.connectionId};
    for (final (what, said, change) in [
      ('the connection is revoked', '401', () => d.press('revoke', connection())),
      ('filing is taken from it', 'not_filed', () => d.press('grant', {...connection(), 'binder': 'b1', 'permission': 'read'})),
      ('the owner signs out of Microsoft', 'not_filed', () => d.press('microsoft-signout')),
      (
        'the owner signs in to another account',
        'not_filed',
        () async {
          await d.press('microsoft-signout');
          d.microsoft.account = 'account-2';
          await d.signIn();
        },
      ),
      ('the binder\'s folder is removed', 'not_filed', () => d.press('folder_removed', {'item': d.folder})),
    ]) {
      for (final step in [WriteStep.session, WriteStep.upload]) {
        test('$what while the ${step.name} is sent: nothing is sent after it', () async {
          await start();
          final before = d.bytes;
          at(step, change);
          expect((await d.file('Ours', 'e')).$1, said);
          expect(steps(), whole.take(step.index + 1));
          expect(d.bytes, before);
        });
      }

      test('$what while the inbox is read: no write request', () async {
        await start();
        final id = d.graph.idOf(DriveBench.inbox);
        final path = '/items/$id';
        d.graph.slow = (p) async {
          if (!p.endsWith(path)) return;
          d.graph.slow = null;
          await change();
        };
        expect((await d.file('Ours', 'e')).$1, said);
        expect(steps(), isEmpty);
      });
    }

    test('revoked while the commit is under way: it is told what became of it, and gets nothing more', () async {
      await start();
      at(WriteStep.commit, () => d.press('revoke', connection()));
      expect((await d.file('Ours', 'e')).$1, 'filed');
      expect([d.texts, d.bench.store.state.filings], [['Milk', 'Ours'], isEmpty]);
      expect((await d.file('Ours', 'e')).$1, '401');
    });
  });

  group('a binder that is in another chosen folder now', () {
    // Trips is allowed in its first folder; a sync leaves it in the second.
    Future<void> moved({List<int>? instead, bool keepsInbox = false}) async {
      await start();
      final trips = d.graph.lookup('Noted/Trips/$binderFileName')!.bytes;
      d.graph.addFile('Noted/Moved/$binderFileName', binderFile('b5', 'Before'));
      await d.press('folder', {'item': d.graph.idOf('Noted/Moved')});
      d.graph.replaceFile('Noted/Moved/$binderFileName', trips);
      d.move('Noted/Trips/$lisbon.canvas', 'Noted/Moved');
      instead == null ? d.graph.delete('Noted/Trips/$binderFileName') : d.graph.replaceFile('Noted/Trips/$binderFileName', instead);
      if (!keepsInbox) d.graph.delete(DriveBench.inbox);
    }

    for (final (what, isOther, keepsInbox) in [
      ('its old one empty', false, false),
      ('its old one with nothing but the inbox', false, true),
      ('another binder in its old one', true, true),
    ]) {
      test('$what: read as before, not filed, and no write request goes out', () async {
        await moved(instead: isOther ? binderFile('b9', 'Other') : null, keepsInbox: keepsInbox);
        final before = d.bytes;
        expect((await d.ai.call('read_page', {'page_id': lisbon})).$1, 'ok');
        final (status, why) = await d.file('Ours', 'e');
        expect(steps(), isEmpty);
        expect([status, why], ['not_filed', allOf(contains('in another folder now'), contains('setup page'))]);
        expect(d.bytes, before);
        expect(d.graph.lookup('Noted/Moved/$inboxFileName'), isNull);
        expect(d.receipt('e'), isNull);
      });
    }

    test('both pages say it files again in that same folder, and a new one with its name isn\'t it', () async {
      await moved();
      const kept = 'Reading only here. Filing to its inbox stays allowed in Noted&#47;Trips: it works again when the binder is back in that same folder.';
      // Another binder in it, so that it has a name to show.
      d.graph.addFile('Noted/Trips/$binderFileName', binderFile('b9', 'Other'));
      expect((await d.owner.page()).body, contains(kept));
      expect((await d.owner.browser.get(Client(d.bench).target())).body, contains(kept));
      d.graph.delete('Noted/Trips');
      d.graph.addFile('Noted/Trips/$inboxFileName', inboxWith(['Milk']));
      d.graph.addFile('Noted/Trips/$binderFileName', d.graph.lookup('Noted/Moved/$binderFileName')!.bytes);
      d.graph.delete('Noted/Moved/$binderFileName');
      await d.press('folder', {'item': d.graph.idOf('Noted/Trips')});
      expect((await d.file('Ours', 'e')).$1, 'not_filed');
      expect(d.texts, ['Milk']);
    });

    test('after a lost answer it is unknown, and nothing is written', () async {
      await start();
      d.graph.refuse[WriteStep.commit] = [(503, 'x')];
      expect((await d.file('Ours', 'e')).$1, 'unknown');
      final writes = steps().length, trips = d.graph.lookup('Noted/Trips/$binderFileName')!.bytes;
      d.graph.addFile('Noted/Moved/$binderFileName', binderFile('b5', 'Before'));
      await d.press('folder', {'item': d.graph.idOf('Noted/Moved')});
      d.graph
        ..replaceFile('Noted/Moved/$binderFileName', trips)
        ..delete('Noted/Trips/$binderFileName')
        ..delete('Noted/Trips/$lisbon.canvas');
      expect((await d.file('Ours', 'e')).$1, 'unknown');
      expect([steps().length, d.texts], [writes, ['Milk']]);
    });

    test('and is filed to once the owner allows it there', () async {
      await moved();
      await d.press('grant', {'connection': d.ai.connectionId, 'binder': 'b1', 'permission': 'readAndFile'});
      expect((await d.file('Ours', 'e')).$1, 'filed');
      expect([d.bytes, d.graph.lookup('Noted/Moved/$inboxFileName')], [isNull, isNotNull]);
    });

    // The settings page's default is for new connections only, whatever folder it is for.
    for (final permission in ['read', 'readAndFile']) {
      test('and stays unfiled to when a default for new connections is saved there ($permission)', () async {
        await moved();
        await d.press('default', {'binder': 'b1', 'permission': permission});
        final (status, why) = await d.file('Ours', 'e');
        expect([status, why], ['not_filed', contains('in another folder now')]);
        expect([steps(), d.graph.lookup('Noted/Moved/$inboxFileName')], [isEmpty, isNull]);
      });
    }

    test('back in its first folder it is filed to there again, though a default was saved meanwhile', () async {
      await moved();
      await d.press('default', {'binder': 'b1', 'permission': 'read'});
      d.graph
        ..addFile('Noted/Trips/$binderFileName', d.graph.lookup('Noted/Moved/$binderFileName')!.bytes)
        ..delete('Noted/Moved/$binderFileName');
      expect((await d.file('Ours', 'e')).$1, 'filed');
      expect([d.bytes, d.graph.lookup('Noted/Moved/$inboxFileName')], [isNotNull, isNull]);
    });

    test('an entry whose answer was lost is never sent to the new folder, allowed there or not', () async {
      await start();
      d.graph.refuse[WriteStep.commit] = [(503, 'x')];
      expect((await d.file('Ours', 'e')).$1, 'unknown');
      final writes = steps().length, trips = d.graph.lookup('Noted/Trips/$binderFileName')!.bytes, kept = d.receipt('e')!.folderId;
      d.graph.addFile('Noted/Moved/$binderFileName', binderFile('b5', 'Before'));
      await d.press('folder', {'item': d.graph.idOf('Noted/Moved')});
      d.graph
        ..replaceFile('Noted/Moved/$binderFileName', trips)
        ..delete('Noted/Trips/$binderFileName')
        ..delete('Noted/Trips/$lisbon.canvas');
      for (final (action, fields) in [
        ('default', {'permission': 'read'}),
        ('grant', {'connection': d.ai.connectionId, 'permission': 'readAndFile'}),
      ]) {
        await d.press(action, {'binder': 'b1', ...fields});
        expect((await d.file('Ours', 'e')).$1, isNot('filed'), reason: action);
        expect([steps().length, d.texts, d.receipt('e')!.folderId], [writes, ['Milk'], kept], reason: action);
      }
      // Another entry may go there now.
      expect((await d.file('Theirs', 'f')).$1, 'filed');
      expect(d.texts, ['Milk']);
    });
  });

  group('the binder file isn\'t the one the call was decided by', () {
    void other() => d.graph.replaceFile('Noted/Trips/$binderFileName', binderFile('b9', 'Other'));
    const changed = 'The binder changed on OneDrive';

    test('any more when a call that waited gets its turn: neither is committed', () async {
      await start();
      final second = await d.connect();
      late final Future<(String, String?)> waiting;
      at(WriteStep.upload, () async {
        waiting = d.file('Two', 'e', by: second);
        while (d.logged.length < 2) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
        other();
      });
      final said = [await d.file('One', 'e'), await waiting];
      expect(d.graph.writes(WriteStep.commit), isEmpty);
      expect([for (final (status, why) in said) '$status $why'], everyElement(startsWith('not_filed $changed')));
      expect(d.texts, ['Milk']);
      expect([d.receipt('e')!.progress, d.receipt('e', of: second)!.progress], everyElement(InboxProgress.refused));
    });

    for (final (what, change, why) in <(String, void Function(), String)>[
      ('another binder\'s', other, changed),
      ('gone', () => d.graph.delete('Noted/Trips/$binderFileName'), changed),
      ('named otherwise', () => d.graph.rename('Noted/Trips/$binderFileName', 'NOTED-BINDER.JSON'), changed),
      ('one that can\'t be read', () => d.graph.failDownloads(status: 500), RemoteFiling.unreachable),
      ('refused', () => d.graph.failDownloads(status: 403), RemoteFiling.denied),
      ('damaged on its way', () => d.graph.corruptContent = true, changed),
    ]) {
      for (final isMissing in [false, true]) {
        test('between session and commit: $what, ${isMissing ? 'no inbox yet' : 'an inbox'}', () async {
          await start(isMissing: isMissing);
          at(WriteStep.upload, change);
          final (status, said) = await d.file('Ours', 'e');
          expect(steps(), [WriteStep.session, WriteStep.upload]);
          expect([status, said], ['not_filed', startsWith(why)]);
          expect(d.receipt('e')?.progress, isMissing ? isNull : InboxProgress.refused);
        });
      }
    }

    test('at a second try after another\'s edit', () async {
      await start();
      at(WriteStep.commit, () {
        d.put(inboxWith(['Milk', 'Bread']));
        other();
      });
      expect((await d.file('Ours', 'e')).$1, 'not_filed');
      expect([d.graph.writes(WriteStep.commit).length, d.texts], [1, ['Milk', 'Bread']]);
    });

    test('at a retry after a lost answer: it stays unknown and isn\'t sent again', () async {
      await start();
      d.graph.refuse[WriteStep.commit] = [(503, 'x')];
      expect((await d.file('Ours', 'e')).$1, 'unknown');
      at(WriteStep.upload, other);
      final (status, why) = await d.file('Ours', 'e');
      expect([d.graph.writes(WriteStep.commit).length, d.texts], [1, ['Milk']]);
      expect([status, why, d.receipt('e')!.progress], ['unknown', startsWith(changed), InboxProgress.pending]);
    });

    test('an earlier commit is still found', () async {
      await start();
      d.graph.loseAnswer[WriteStep.commit] = 1;
      expect((await d.file('Ours', 'e')).$1, 'unknown');
      final inbox = '/items/${d.graph.idOf(DriveBench.inbox)}/content';
      d.graph.onRequest = (path) => path.endsWith(inbox) ? other() : null;
      expect(await d.file('Ours', 'e'), ('already_filed', null));
      expect(steps(), whole);
    });

    test('and no longer says that the user chose the headerless inbox', () async {
      await start(holding: utf8.encode('My notes\n'), adopted: true);
      at(WriteStep.upload, () => d.graph.replaceFile('Noted/Trips/$binderFileName', binderFile('b1', 'Trips')));
      expect((await d.file('Ours', 'e')).$1, 'not_filed');
      expect([d.graph.writes(WriteStep.commit), utf8.decode(d.bytes!)], [isEmpty, 'My notes\n']);
      expect(await d.file('Ours', 'e'), ('not_filed', RemoteFiling.notChosen));
    });
  });

  group('invalidInbox', () {
    for (final (what, bytes, why) in [
      ('no header, not chosen by the user', utf8.encode('My notes\n'), RemoteFiling.notChosen),
      ('an empty file', <int>[], RemoteFiling.notChosen),
      ('a newer header', utf8.encode('<!-- noted-inbox 2: anything -->\n'), RemoteFiling.newer),
      ('bytes that aren\'t UTF-8', [...inboxNewFileBytes(), 0xff, 0xfe, 0x0a], RemoteFiling.notUtf8),
      ('over 16 MiB', Uint8List(inboxFileMaxBytes + 1)..setAll(0, inboxNewFileBytes()), RemoteFiling.tooLarge),
      ('no room for the entry below 16 MiB', Uint8List(inboxFileMaxBytes)..fillRange(0, inboxFileMaxBytes, 0x20)..setAll(0, inboxNewFileBytes()), RemoteFiling.noFit),
    ]) {
      test('$what: not filed, untouched', () async {
        await start(holding: bytes);
        expect(await d.file('Ours', 'e'), ('not_filed', why));
        expect([d.bytes, steps()], [bytes, isEmpty]);
        expect(d.receipt('e'), isNull);
      });
    }

    test('no header, chosen by the user: filed', () async {
      await start(holding: utf8.encode('My notes\n'), adopted: true);
      expect((await d.file('Ours', 'e')).$1, 'filed');
      expect(utf8.decode(d.bytes!), startsWith('My notes\n'));
      expect(d.texts.last, 'Ours');
    });

    for (final (what, put, why) in <(String, void Function(), String)>[
      ('a folder of that name', () => d.graph.addFolder(DriveBench.inbox), RemoteFiling.notAFile),
      ('a placeholder', () => d.graph.addSpecial(DriveBench.inbox, 'remoteItem'), RemoteFiling.notAFile),
      ('another case', () => d.graph.addFile('Noted/Trips/INBOX.md', inboxWith([])), RemoteFiling.otherCase),
    ]) {
      test('$what: not filed, untouched', () async {
        await start(isMissing: true);
        put();
        expect(await d.file('Ours', 'e'), ('not_filed', why));
        expect(steps(), isEmpty);
      });
    }

    test('conflict copies beside it: filed into the main file, the copies untouched', () async {
      await start();
      final copies = {for (final n in ['Inbox-PC.md', 'Inbox (1).md']) 'Noted/Trips/$n': inboxWith(['Copy of $n'])};
      copies.forEach(d.graph.addFile);
      expect((await d.file('Ours', 'e')).$1, 'filed');
      expect(d.texts, ['Milk', 'Ours']);
      for (final c in copies.entries) {
        expect(d.graph.lookup(c.key)!.bytes, c.value);
      }
    });

    test('an inbox that broke after a lost answer: unknown, not said to be missing', () async {
      await start();
      d.graph.loseAnswer[WriteStep.commit] = 1;
      await d.file('Ours', 'e');
      d.put(utf8.encode('My notes\n'));
      expect(await d.file('Ours', 'e'), ('unknown', RemoteFiling.notFound));
    });
  });

  group('what the AI is told when', () {
    test('filing is off: not filed, no write request, and every text says so', () async {
      await start(isFilingOn: false);
      expect(await d.file('Ours', 'e'), ('not_filed', 'Filing is switched off on this server.'));
      expect(steps(), isEmpty);
      expect(d.receipt('e'), isNull);
      expect((await d.owner.page()).body, contains('Starting the server with <code>--onedrive-filing</code> switches it on.'));
      expect((await d.owner.browser.get(Client(d.bench).target())).body, contains('but this server can&#39;t do that now.'));
    });

    test('the account is one of work or school: not filed, no write request, whatever the switch', () async {
      for (final isOn in [true, false]) {
        await start(isPersonal: false, isFilingOn: isOn);
        final (status, why) = await d.file('Ours', 'e');
        expect([status, why], ['not_filed', contains('with a work or school account')]);
        expect(steps(), isEmpty);
        expect((await d.owner.page()).body, contains('Filing to an inbox isn&#39;t possible with a work or school account'));
      }
    });

    group('filing is on for one account only', () {
      const other = 'Filing is switched on for another account than the one this server uses now. Its owner knows from the setup page.';

      // Files for the account that is signed in now.
      Future<void> startForThis() async {
        await start();
        d.filingFor = OneDriveStorage.markOf(d.bench.store.state.oneDrive!.account);
        await d.restart();
      }

      Future<String> instructions() async => (await d.ai.send({
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2025-11-25', 'capabilities': <String, Object?>{}, 'clientInfo': {'name': 'c', 'version': '0'}},
      })).body;

      Future<void> choose() async {
        await d.press('folder', {'item': d.folder});
        await d.press('default', {'binder': 'b1', 'permission': 'readAndFile'});
        await d.press('grant', {'connection': d.ai.connectionId, 'binder': 'b1', 'permission': 'readAndFile'});
      }

      test('it files for that one, and for no other: not after another sign-in, nor after a restart', () async {
        await startForThis();
        expect((await d.file('Ours', 'e1')).$1, 'filed');
        expect(await instructions(), isNot(contains('This server can\'t file')));
        d.graph.requests.clear();

        await d.press('microsoft-signout');
        d.microsoft.account = 'account-2';
        await d.signIn();
        await choose();
        for (final id in ['e2', 'e3']) {
          expect((await d.ai.call('read_page', {'page_id': lisbon})).$1, 'ok');
          expect(await d.file('Theirs', id), ('not_filed', other));
          expect(d.receipt(id), isNull);
          expect(await instructions(), contains('This server can\'t file'));
          expect((await d.owner.page()).body, contains('switched on for another Microsoft account than this one'));
          expect((await d.owner.browser.get(Client(d.bench).target())).body, contains('but this server can&#39;t do that now.'));
          await d.restart();
        }
        expect(d.graph.writes(), isEmpty);

        await d.press('microsoft-signout');
        d.microsoft.account = 'account-1';
        await d.signIn();
        await choose();
        expect(await d.file('Ours', 'e4'), ('filed', null));
      });

      for (final step in [WriteStep.session, WriteStep.upload]) {
        test('the same account has become one of work while the ${step.name} is sent: nothing is sent after it', () async {
          await startForThis();
          final before = d.bytes;
          at(step, () async {
            d.graph.driveType = 'business';
            await d.press('microsoft-signout');
            await d.signIn();
            await choose();
          });
          expect((await d.file('Ours', 'e')).$1, 'not_filed');
          expect(steps(), whole.take(step.index + 1));
          expect(d.bytes, before);
        });
      }
    });

    test('filing is on: nothing says that it isn\'t possible', () async {
      await start();
      expect((await d.owner.page()).body, isNot(anyOf(contains('nothing was filed'), contains('can&#39;t do that now'))));
      expect((await d.owner.browser.get(Client(d.bench).target())).body, isNot(contains('can&#39;t do that now')));
      final a = await d.ai.send({
        'id': 1,
        'method': 'initialize',
        'params': {'protocolVersion': '2025-11-25', 'capabilities': <String, Object?>{}, 'clientInfo': {'name': 'c', 'version': '0'}},
      });
      expect(a.body, isNot(contains('This server can\'t file')));
    });

    test('filing was switched off after a lost answer: unknown', () async {
      await start();
      d.graph.loseAnswer[WriteStep.commit] = 1;
      await d.file('Ours', 'e');
      d.isFilingOn = false;
      await d.restart();
      expect(await d.file('Ours', 'e'), ('unknown', 'Filing is switched off on this server.'));
    });

    test('nobody is signed in to Microsoft: not filed, and a read has no storage', () async {
      await start();
      await d.press('microsoft-signout');
      expect(await d.file('Ours', 'e'), ('not_filed', RemoteFiling.signedOut));
      expect((await d.ai.call('read_page', {'page_id': lisbon})).$1, 'storage_unavailable');
      expect(steps(), isEmpty);
    });

    test('Microsoft refuses the sign-in in the middle of a filing: not filed', () async {
      await start();
      d.graph.refuse[WriteStep.session] = [(401, 'x'), (401, 'x')];
      expect(await d.file('Ours', 'e'), ('not_filed', RemoteFiling.signedOut));
      expect(d.graph.writes(WriteStep.commit), isEmpty);
    });

    test('OneDrive is too busy before the commit: not filed, and it isn\'t asked again', () async {
      await start();
      for (final step in [WriteStep.session, WriteStep.upload]) {
        d.graph.refuse[step] = [(429, 'x')];
        expect(await d.file('Ours', 'e'), ('not_filed', RemoteFiling.busy), reason: step.name);
      }
      expect(steps(), [WriteStep.session, WriteStep.session, WriteStep.upload]);
      expect((await d.file('Ours', 'e')).$1, 'filed');
    });

    test('OneDrive refuses the write: not filed', () async {
      await start();
      for (final step in whole) {
        d.graph.refuse[step] = [(403, 'accessDenied')];
        expect(await d.file('Ours', 'e'), ('not_filed', RemoteFiling.refused), reason: step.name);
      }
      expect(d.texts, ['Milk']);
    });

    test('the drive is full: not filed', () async {
      await start();
      d.graph.isFull = true;
      expect(await d.file('Ours', 'e'), ('not_filed', RemoteFiling.full));
      expect(d.texts, ['Milk']);
      d.graph.isFull = false;
      expect((await d.file('Ours', 'e')).$1, 'filed');
    });

    test('an entry_id comes back with another text: not filed', () async {
      await start();
      await d.file('Ours', 'e');
      expect(await d.file('Another', 'e'), ('not_filed', RemoteFiling.usedId));
      expect(d.texts, ['Milk', 'Ours']);
    });
  });

  group('allowedOrigins', () {
    test('the upload address gets no token, and Graph the token on every request', () async {
      await start();
      await d.file('Ours', 'e');
      expect(steps(), whole);
      for (final w in d.graph.writes()) {
        expect(w.authorization, w.step == WriteStep.upload ? isNull : 'Bearer ${d.graph.expectedToken}', reason: w.step!.name);
      }
    });

    test('an upload address in the clear, on this network or with a user gets nothing', () async {
      await start();
      for (final to in ['http://files.example.com/x', 'https://127.0.0.1/x', 'https://[::1]/x', 'https://a:b@files.example.com/x', 'nowhere']) {
        d.graph.uploadAt = (_) => to;
        expect((await d.file('Ours', 'e')).$1, 'not_filed', reason: to);
      }
      expect(steps().toSet(), {WriteStep.session});
    });
  });

  group('a stop during a filing', () {
    test('at the commit: the receipt stays, and a call after the start finds the entry', () async {
      await start();
      final reached = Completer<void>(), go = Completer<void>();
      at(WriteStep.commit, () {
        reached.complete();
        return go.future;
      });
      final said = d.file('Ours', 'e').then<void>((_) {}, onError: (_) {});
      await reached.future;
      await d.bench.stop();
      go.complete();
      await said;
      final since = Stopwatch()..start();
      while (d.entries.length < 2 && since.elapsed < const Duration(seconds: 10)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await d.restart();
      expect(d.receipt('e')!.progress, InboxProgress.pending);
      expect((await d.file('Ours', 'e')).$1, 'already_filed');
      expect([d.texts, steps()], [['Milk', 'Ours'], whole]);
    });

    for (final step in [WriteStep.session, WriteStep.upload]) {
      test('at the ${step.name}: no commit goes out, and a call after the start files it once', () async {
        await start();
        final reached = Completer<void>(), go = Completer<void>();
        at(step, () {
          reached.complete();
          return go.future;
        });
        final said = d.file('Ours', 'e').then<void>((_) {}, onError: (_) {});
        await reached.future;
        await d.bench.stop();
        go.complete();
        await said;
        expect(d.graph.writes(WriteStep.commit), isEmpty);
        await d.restart();
        expect((await d.file('Ours', 'e')).$1, 'filed');
        expect(d.texts, ['Milk', 'Ours']);
      });
    }
  });

  test('the access log has each filing\'s start and outcome, and never its text', () async {
    await start();
    const text = 'SENTINEL text';
    await d.file(text, 'SENTINEL-1');
    await d.file(text, 'SENTINEL-1');
    d.graph.isFull = true;
    await d.file(text, 'SENTINEL-2');
    d.graph
      ..isFull = false
      ..loseAnswer[WriteStep.commit] = 1;
    await d.file(text, 'SENTINEL-3');
    expect(d.logged, ['started', 'filed', 'started', 'already_filed', 'started', 'not_filed', 'started', 'unknown']);
    expect(File('${d.bench.dataPath}/access-log.jsonl').readAsStringSync(), isNot(contains('SENTINEL')));
    expect(d.bench.problems, isEmpty);
  });

  test('a filing goes by the inbox on OneDrive, never by the server\'s copy of the folder', () async {
    await start();
    final other = inboxWith(['Milk', 'Eggs']);
    // What is in the copy came before this edit.
    d.graph.onRequest = (path) {
      if (!path.endsWith('/items/${d.folder}/children')) return;
      d.graph.onRequest = null;
      d.put(other);
    };
    expect((await d.file('Ours', 'e')).$1, 'filed');
    expect(d.texts, ['Milk', 'Eggs', 'Ours']);
    final copy = [for (final f in Directory('${d.bench.dataPath}/cache').listSync(recursive: true)) f.uri.pathSegments.last];
    expect(copy, allOf(contains('noted-binder.json'), isNot(contains('Inbox.md'))));
  });
}
