// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The export write (design: writing the file, and data integrity): a new file
// is published exclusively, a taken name is replaced only after Noted's own
// prompt and only if it is unchanged, and every outcome has a message.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/src/export/exclusive_create.dart';
import 'package:noted/src/export/export_names.dart';
import 'package:noted/src/export/export_write.dart';
import 'package:noted_core/noted_core.dart';
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show debugPublishAsAndroid, nonLinkPublisher;

import 'support/held_file.dart';
import 'support/same_path.dart';

Uint8List b(String s) => Uint8List.fromList(s.codeUnits);

void main() {
  late Directory dir;
  late String target;
  late List<String> asked, askedPutBack;
  var replaceAnswer = true;
  var putBackAnswer = true;
  Future<void> Function()? onReplaceAsk;
  Future<void> Function(String aside)? onPutBackAsk;

  String path(String name) => '${dir.path}${Platform.pathSeparator}$name';
  List<String> names() => [for (final e in dir.listSync()) e.path.split(RegExp(r'[\\/]')).last]..sort();

  ExportWriter writer({
    Future<bool> Function(File, String)? publish,
    ExportReplace? replace,
    Future<bool> Function(String)? hardLinks,
    bool? posix,
    ExclusiveOpener? opener,
    DateTime Function()? now,
    Future<void> Function(String)? afterStaleIdentity,
  }) => ExportWriter(
    askReplace: (name) async {
      asked.add(name);
      await onReplaceAsk?.call();
      return replaceAnswer;
    },
    askPutBack: (name, aside) async {
      askedPutBack.add('$name|${aside.split(RegExp(r'[\\/]')).last}');
      await onPutBackAsk?.call(aside);
      return putBackAnswer;
    },
    publish: publish ?? (tmp, to) => publishExclusive(tmp, to),
    replace: replace,
    hardLinks: hardLinks,
    posix: posix,
    opener: opener,
    now: now,
    afterStaleIdentity: afterStaleIdentity,
  );

  Future<ExportWriteResult> write(ExportWriter w, String content, {String? to}) =>
      w.write(to ?? target, () async => b(content));

  setUp(() {
    dir = Directory.systemTemp.createTempSync('noted_export_write');
    target = path('out.txt');
    asked = [];
    askedPutBack = [];
    replaceAnswer = true;
    putBackAnswer = true;
    onReplaceAsk = null;
    onPutBackAsk = null;
  });

  tearDown(() => dir.deleteSync(recursive: true));

  group('a new file', () {
    test('is written, with a message, and nothing else is left', () async {
      final r = await write(writer(), 'hello');
      expect(r.kind, ExportWriteKind.exported);
      expect(r.message, 'Exported out.txt.');
      expect(File(target).readAsStringSync(), 'hello');
      expect(names(), ['out.txt']);
      expect(asked, isEmpty);
    });

    test('the bytes are made after the housekeeping and may stop the write', () async {
      var made = 0;
      final r = await writer().write(target, () async {
        made++;
        return null;
      });
      expect(r.kind, ExportWriteKind.stopped);
      expect(made, 1);
      expect(names(), isEmpty);
    });
  });

  group('a taken name', () {
    test('is replaced after Noted\'s prompt', () async {
      File(target).writeAsStringSync('old');
      final r = await write(writer(), 'new');
      expect(asked, ['out.txt']);
      expect(r.message, 'Exported out.txt.');
      expect(File(target).readAsStringSync(), 'new');
      expect(names(), ['out.txt'], reason: 'the aside and the temp are gone');
    });

    test('replaced but not confirmed on disk: says it may have been exported, and keeps the old file', () async {
      addTearDown(() => stampDoubtForTest = false);
      File(target).writeAsStringSync('old');
      stampDoubtForTest = true;
      final r = await write(writer(), 'new');
      stampDoubtForTest = false;
      expect(r.kind, ExportWriteKind.failed);
      expect(r.message, contains('may have been exported'));
      expect(File(target).readAsStringSync(), 'new');
      expect([for (final n in names()) File(path(n)).readAsStringSync()], unorderedEquals(['new', 'old']));
    });

    test('a name taken meanwhile (during the bytes) is asked about, not overwritten silently', () async {
      final r = await writer().write(target, () async {
        File(target).writeAsStringSync('someone else');
        return b('mine');
      });
      expect(asked, ['out.txt']);
      expect(r.exported, isTrue);
      expect(File(target).readAsStringSync(), 'mine');
    });

    test('a declined replace writes nothing and removes the temp', () async {
      File(target).writeAsStringSync('old');
      replaceAnswer = false;
      final r = await write(writer(), 'new');
      expect(r.kind, ExportWriteKind.stopped);
      expect(r.message, isNull);
      expect(File(target).readAsStringSync(), 'old');
      expect(names(), ['out.txt']);
    });

    test('one changed while the prompt was open is not replaced, and the other bytes survive', () async {
      File(target).writeAsStringSync('old');
      onReplaceAsk = () async => File(target).writeAsStringSync('changed meanwhile, longer');
      final r = await write(writer(), 'new');
      expect(r.kind, ExportWriteKind.failed);
      expect(r.message, 'out.txt changed since you chose it. Nothing was written.');
      expect(File(target).readAsStringSync(), 'changed meanwhile, longer');
      expect(names(), ['out.txt'], reason: 'the temp is removed');
    });

    test('a large one never holds the screen for as long as reading it takes', () async {
      File(target).writeAsBytesSync(List.filled(24 << 20, 1));
      final sw = Stopwatch()..start();
      ContentIdentity.ofFileSync(target);
      final whole = sw.elapsedMilliseconds;
      sw.reset();
      var last = 0, longest = 0;
      final timer = Timer.periodic(const Duration(milliseconds: 1), (_) {
        final gap = sw.elapsedMilliseconds - last;
        if (gap > longest) longest = gap;
        last = sw.elapsedMilliseconds;
      });
      final r = await write(writer(), 'new');
      await Future(() {}); // the timer, late when the end held the isolate
      timer.cancel();
      expect(r.kind, ExportWriteKind.exported);
      expect(longest, lessThan(whole ~/ 2));
    });

    for (final (what, times, message, files) in [
      ('for a moment', 1, 'Exported out.txt.', ['new']),
      ('for longer', 5, 'Exported out.txt.', ['new']),
      ('all the time', 1000, 'out.txt may have been exported, but another app changed it or has it open.', ['new', 'old']),
    ]) {
      test('one held $what right after it was replaced: $message', () async {
        final file = File(target)..writeAsStringSync('old');
        var left = times;
        bool fails() => left > 0 && file.existsSync() && file.readAsStringSync() == 'new' && left-- > 0;
        // The Windows publish makes its path with [File.absolute]; so does this one.
        final w = writer(publish: (tmp, to) => publishExclusive(tmp, File(to).absolute.path));
        final r = await withHeldFile(target, fails, () => write(w, 'new'));
        expect(r.message, startsWith(message));
        expect([for (final n in names()) File(path(n)).readAsStringSync()], unorderedEquals(files));
      });
    }

    test('one replaced by a file of the same length while the prompt was open is not replaced either', () async {
      File(target).writeAsStringSync('old!');
      onReplaceAsk = () async => File(target).writeAsStringSync('NEW!');
      final r = await write(writer(), 'mine');
      expect(r.message, startsWith('out.txt changed since you chose it.'));
      expect(File(target).readAsStringSync(), 'NEW!');
    });

    test('one changed between the confirm and the replace', () async {
      File(target).writeAsStringSync('old');
      final r = await write(
        writer(
          replace: (tmp, to, id) async {
            File(to).writeAsStringSync('changed after the confirm');
            return replaceIfUnchanged(tmp, to, null, identity: id);
          },
        ),
        'new',
      );
      expect(r.message, 'out.txt changed since you chose it. Nothing was written.');
      expect(File(target).readAsStringSync(), 'changed after the confirm');
      expect(names(), ['out.txt']);
    });

    test('changedKept names the kept path from the result', () async {
      File(target).writeAsStringSync('old');
      final r = await write(
        writer(
          replace: (tmp, to, id) async {
            return replaceIfUnchanged(
              tmp,
              to,
              null,
              identity: id,
              beforeMoveAside: () => File(to).writeAsStringSync('changed'),
              afterRead: () => File(to).writeAsStringSync('newest'),
            );
          },
        ),
        'new',
      );
      expect(r.kind, ExportWriteKind.failed);
      expect(r.message, startsWith('out.txt changed since you chose it. Nothing was written. Your previous out.txt is kept as '));
      final kept = r.message!.split('is kept as ').last;
      expect(kept, endsWith('.'));
      expect(File(kept.substring(0, kept.length - 1)).existsSync(), isTrue);
      expect(File(target).readAsStringSync(), 'newest');
    });

    test('supersededKept names the kept path from the result', () async {
      File(target).writeAsStringSync('old');
      final r = await write(
        writer(
          replace: (tmp, to, id) => replaceIfUnchanged(
            tmp,
            to,
            null,
            identity: id,
            afterRead: () => File(to).writeAsStringSync('another app'),
          ),
        ),
        'new',
      );
      expect(r.kind, ExportWriteKind.failed);
      expect(
        r.message,
        startsWith('out.txt was replaced by another app meanwhile. Nothing was exported. Your previous out.txt is kept as '),
      );
      final kept = r.message!.split('is kept as ').last;
      final keptPath = kept.substring(0, kept.length - 1);
      expect(File(keptPath).readAsStringSync(), 'old');
      expect(File(target).readAsStringSync(), 'another app');
    });

    test('publishedUnconfirmed says the export may have landed, never that nothing was exported', () async {
      File(target).writeAsStringSync('old');
      final r = await write(
        writer(replace: (tmp, to, id) async => const ReplaceResult(ReplaceOutcome.publishedUnconfirmed, 'kept.txt')),
        'new',
      );
      expect(r.kind, ExportWriteKind.failed);
      expect(
        r.message,
        'out.txt may have been exported, but another app changed it or has it open. Check it before exporting again. '
        'Your previous out.txt is kept as kept.txt.',
      );
    });

    test('replaced with a kept path, and every path in alsoKept, are named from the result', () async {
      File(target).writeAsStringSync('old');
      final r = await write(
        writer(
          replace: (tmp, to, id) async => const ReplaceResult(ReplaceOutcome.replaced, '/k/one', ['/k/two']),
        ),
        'new',
      );
      expect(r.kind, ExportWriteKind.exported);
      expect(r.message, 'Exported out.txt. Your previous out.txt is kept as /k/one. Also kept as /k/two.');
    });
  });

  group('failures', () {
    test('a failure before publishing leaves nothing but the target as it was', () async {
      File(target).writeAsStringSync('old');
      final r = await write(
        // Links are known to work (a probe would otherwise take the publish seam too).
        writer(hardLinks: (_) async => true, publish: (tmp, to) async => throw const FileSystemException('refused')),
        'new',
      );
      expect(r.kind, ExportWriteKind.failed);
      expect(r.message, 'Could not write out.txt. Nothing was exported.');
      expect(names(), ['out.txt']);
      expect(File(target).readAsStringSync(), 'old');
    });

    // A network folder that lost the answer of a publish that landed.
    const lost = FileSystemException('lost', null, OSError('the network name is gone', 64));
    Future<bool> landsAndFails(File tmp, String to) async {
      tmp.renameSync(to);
      throw lost;
    }

    test('a new file whose publish landed and then failed is exported', () async {
      final r = await write(writer(hardLinks: (_) async => true, publish: landsAndFails), 'new');
      expect(r.message, 'Exported out.txt.');
      expect(names(), ['out.txt']);
    });

    test('so is one streamed from a made file', () async {
      final source = File(path('made'))..writeAsStringSync('new');
      final r = await writer(
        hardLinks: (_) async => true,
        publish: landsAndFails,
      ).writeFile(target, source.path, ContentIdentity.ofBytes(b('new')));
      expect(r.message, 'Exported out.txt.');
      expect(names(), ['made', 'out.txt']);
    });

    test('so is a replace that landed and then failed', () async {
      File(target).writeAsStringSync('old');
      final r = await write(writer(replace: (tmp, to, id) async => throw await landsAndFails(tmp, to)), 'new');
      expect(r.message, 'Exported out.txt.');
      expect(File(target).readAsStringSync(), 'new');
      expect(names(), ['out.txt']);
    });

    // The old file, moved aside, stays when the replace fails after it landed.
    Future<ReplaceResult> landsBesideTheOld(File tmp, String to, {String then = 'new', String? aside}) async {
      File(to).renameSync(aside ?? path('out.txt.$pid-1a2b3c4d-5e6f7a8b.cas-verified'));
      tmp.renameSync(to);
      if (then != 'new') File(to).writeAsStringSync(then);
      throw lost;
    }

    for (final conflict in [false, true]) {
      test('the old file such a replace left as ${conflict ? 'a conflict copy' : 'an aside'} goes; another app\'s files stay', () async {
        File(target).writeAsStringSync('old');
        // There before the export, and one of a sync client, with the same bytes.
        File(path('out-conflict-00000001.txt')).writeAsStringSync('old');
        final w = writer(
          replace: (tmp, to, id) {
            File(path('out (1).txt')).writeAsStringSync('old');
            return landsBesideTheOld(tmp, to, aside: conflict ? path('out-conflict-0a1b2c3d.txt') : null);
          },
        );
        final r = await write(w, 'new');
        expect(r.message, 'Exported out.txt.');
        expect(names(), ['out (1).txt', 'out-conflict-00000001.txt', 'out.txt']);
      });
    }

    test('one it left that holds something else is named', () async {
      File(target).writeAsStringSync('old');
      final aside = path('out.txt.$pid-1a2b3c4d-5e6f7a8b.cas-verified');
      final w = writer(
        replace: (tmp, to, id) {
          File(to).writeAsStringSync('written meanwhile');
          return landsBesideTheOld(tmp, to);
        },
      );
      final r = await write(w, 'new');
      expect(r.message, 'Exported out.txt. Your previous out.txt is kept as $aside.');
      expect(File(aside).readAsStringSync(), 'written meanwhile');
    });

    test('a replace that landed, failed and was replaced before the look: may have been exported, the old file named', () async {
      File(target).writeAsStringSync('old');
      final r = await write(writer(replace: (tmp, to, id) => landsBesideTheOld(tmp, to, then: 'theirs')), 'new');
      expect(r.kind, ExportWriteKind.failed);
      expect(
        r.message,
        'out.txt may have been exported. Check it before exporting again. '
        'Your previous out.txt is kept as ${path('out.txt.$pid-1a2b3c4d-5e6f7a8b.cas-verified')}.',
      );
      expect(File(target).readAsStringSync(), 'theirs');
    });

    test('so may a new file that was replaced before the look', () async {
      final w = writer(
        hardLinks: (_) async => true,
        publish: (tmp, to) async {
          tmp.renameSync(to);
          File(to).writeAsStringSync('theirs');
          throw lost;
        },
      );
      expect((await write(w, 'new')).message, 'out.txt may have been exported. Check it before exporting again.');
    });

    test('a replace that failed with the old file in place exported nothing', () async {
      File(target).writeAsStringSync('old');
      final r = await write(writer(replace: (tmp, to, id) async => throw lost), 'new');
      expect(r.message, 'Could not write out.txt. Nothing was exported.');
      expect(names(), ['out.txt']);
    });

    test('one that landed, failed and was replaced before the next try may have been exported', () async {
      File(target).writeAsStringSync('old');
      addTearDown(() => debugPublishAsAndroid = nonLinkPublisher = null);
      debugPublishAsAndroid = true;
      var publishes = 0;
      nonLinkPublisher = (from, to, hook, {retainLink = false}) {
        hook?.call();
        // The first call, for the taken name, is not the replace's.
        final file = asked.isNotEmpty && samePath(to, target) && !from.contains('.cas-');
        if (file) publishes++;
        if (File(to).existsSync()) return false;
        File(from).renameSync(to);
        if (!file || publishes > 1) return true;
        File(to).writeAsStringSync('theirs');
        throw const FileSystemException('lost', null, OSError('', 64));
      };
      final r = await write(writer(), 'new');
      expect(publishes, 1, reason: 'never tried over theirs');
      expect(
        r.message,
        startsWith('out.txt may have been exported, but another app changed it or has it open. Check it before exporting again. Your previous out.txt is kept as '),
      );
      expect(File(target).readAsStringSync(), 'theirs');
    });

    test('so is one whose second try found the first there, and the old file goes', () async {
      File(target).writeAsStringSync('old');
      final r = await write(
        writer(
          replace: (tmp, to, id) =>
              replaceIfUnchanged(tmp, to, null, identity: id, beforePublish: () => tmp.copySync(to)),
        ),
        'new',
      );
      expect(r.message, 'Exported out.txt.');
      expect(File(target).readAsStringSync(), 'new');
      expect(names(), ['out.txt']);
    });

    test('one that landed and then failed, and cannot be read, may have been exported', () async {
      final w = writer(hardLinks: (_) async => true, publish: landsAndFails);
      final r = await withHeldFile(target, () => true, () => write(w, 'new'));
      expect(r.kind, ExportWriteKind.failed);
      expect(r.message, 'out.txt may have been exported. Check it before exporting again.');
    });

    test('so may one whose folder is gone after the failure', () async {
      final away = Directory('${dir.path}-away');
      final w = writer(
        hardLinks: (_) async => true,
        publish: (tmp, to) async {
          tmp.renameSync(to);
          dir.renameSync(away.path);
          throw lost;
        },
      );
      final r = await write(w, 'new');
      away.renameSync(dir.path);
      expect(r.message, 'out.txt may have been exported. Check it before exporting again.');
    });

    test('so may one replaced meanwhile by a file that cannot be read', () async {
      File(target).writeAsStringSync('old');
      var held = false;
      final w = writer(
        replace: (tmp, to, id) async {
          final r = await replaceIfUnchanged(tmp, to, null, identity: id, beforePublish: () => tmp.copySync(to));
          held = true;
          return r;
        },
      );
      final r = await withHeldFile(target, () => held, () => write(w, 'new'));
      expect(
        r.message,
        startsWith('out.txt may have been exported, but another app changed it or has it open. Check it before exporting again. Your previous out.txt is kept as '),
      );
      expect([for (final n in names()) File(path(n)).readAsStringSync()], unorderedEquals(['new', 'old']));
    });

    test('a sharing violation names the file', () async {
      File(target).writeAsStringSync('old');
      final r = await write(
        writer(
          replace: (tmp, to, id) async => throw FileSystemException('busy', to, const OSError('sharing violation', 32)),
        ),
        'new',
      );
      expect(r.message, 'out.txt is open in another app. Close it and try again.');
      expect(File(target).readAsStringSync(), 'old');
      expect(names(), ['out.txt']);
    }, skip: !Platform.isWindows);

    test('StorageBusy(dataless) and any other StorageBusy', () async {
      File(target).writeAsStringSync('old');
      var r = await write(
        writer(replace: (tmp, to, id) async => throw StorageBusy(StorageBusyReason.dataless, [to])),
        'new',
      );
      expect(r.message, "out.txt isn't downloaded yet.");
      r = await write(
        writer(replace: (tmp, to, id) async => throw StorageBusy(StorageBusyReason.coordination, [to])),
        'new',
      );
      expect(r.message, 'The folder is busy. Try again.');
      expect(names(), ['out.txt']);
    });
  });

  group('Put back', () {
    String aside(String name, {String suffix = 'cas-old'}) => path('$name.4242-1a2b3c4d-5e6f7a8b.$suffix');

    test('a replace that died after the move aside is put back at the next export into the folder', () async {
      // The state a death leaves: no file at the name, the old bytes under the aside.
      File(aside('out.txt')).writeAsStringSync('the old bytes');
      final r = await write(writer(), 'fresh');
      expect(askedPutBack, ['out.txt|out.txt.4242-1a2b3c4d-5e6f7a8b.cas-old']);
      // Put back published the old file; the export then asked about it.
      expect(asked, ['out.txt']);
      expect(r.exported, isTrue);
      expect(File(target).readAsStringSync(), 'fresh');
    });

    test('putBack alone restores the bytes and removes the aside', () async {
      File(aside('out.txt', suffix: 'cas-verified')).writeAsStringSync('the old bytes');
      await writer().putBack(target);
      expect(File(target).readAsStringSync(), 'the old bytes');
      expect(names(), ['out.txt']);
      expect(askedPutBack, hasLength(1));
    });

    test('a declined Put back leaves the aside', () async {
      File(aside('out.txt')).writeAsStringSync('old');
      putBackAnswer = false;
      await writer().putBack(target);
      expect(File(target).existsSync(), isFalse);
      expect(names(), ['out.txt.4242-1a2b3c4d-5e6f7a8b.cas-old']);
    });

    test('nothing is offered while the target exists', () async {
      File(target).writeAsStringSync('here');
      File(aside('out.txt')).writeAsStringSync('old');
      await writer().putBack(target);
      expect(askedPutBack, isEmpty);
      expect(File(target).readAsStringSync(), 'here');
    });

    test('an aside of another name is left alone', () async {
      File(aside('other.txt')).writeAsStringSync('old');
      await writer().putBack(target);
      expect(askedPutBack, isEmpty);
    });

    test('refuses when the target came back during the prompt', () async {
      File(aside('out.txt')).writeAsStringSync('old');
      onPutBackAsk = (_) async => File(target).writeAsStringSync('came back');
      await writer().putBack(target);
      expect(File(target).readAsStringSync(), 'came back');
      expect(names(), ['out.txt', 'out.txt.4242-1a2b3c4d-5e6f7a8b.cas-old']);
    });

    test('an exception from replaceIfUnchanged runs Put back at once', () async {
      File(target).writeAsStringSync('old');
      final r = await write(
        writer(
          replace: (tmp, to, id) async {
            // The target is moved aside, then the replace fails.
            File(to).renameSync(aside('out.txt'));
            throw const FileSystemException('died');
          },
        ),
        'new',
      );
      expect(askedPutBack, ['out.txt|out.txt.4242-1a2b3c4d-5e6f7a8b.cas-old']);
      expect(File(target).readAsStringSync(), 'old', reason: 'put back');
      expect(r.kind, ExportWriteKind.failed);
      expect(names(), ['out.txt']);
    });

    test('skips an aside of a replace this process has in flight', () async {
      File(target).writeAsStringSync('old');
      final w = writer(
        replace: (tmp, to, id) async {
          // Mid-replace: the target is aside, and a Put back must leave it.
          File(to).renameSync(path('out.txt.$pid-1a2b3c4d-5e6f7a8b.cas-old'));
          await w2!.putBack(to);
          File(path('out.txt.$pid-1a2b3c4d-5e6f7a8b.cas-old')).renameSync(to);
          return replaceIfUnchanged(tmp, to, null, identity: id);
        },
      );
      w2 = w;
      await write(w, 'new');
      expect(askedPutBack, isEmpty);
      expect(File(target).readAsStringSync(), 'new');
    });
  });

  group('staging temps', () {
    final longAgo = DateTime.now().subtract(const Duration(days: 3));

    File temp(String name, String content, {DateTime? at}) {
      final f = File(path(name))..writeAsStringSync(content);
      if (at != null) f.setLastModifiedSync(at);
      return f;
    }

    test('one older than a day is removed, a newer one is kept', () async {
      temp('.out.txt.noted-export-aaaa1111.tmp', 'old temp', at: longAgo);
      temp('.out.txt.noted-export-bbbb2222.tmp', 'new temp');
      temp('.other.txt.noted-export-cccc3333.tmp', 'other name', at: longAgo);
      await write(writer(), 'x');
      expect(names(), ['.other.txt.noted-export-cccc3333.tmp', '.out.txt.noted-export-bbbb2222.tmp', 'out.txt']);
    });

    test('an aside of a staging temp is removed like the temp', () async {
      temp('.out.txt.noted-export-aaaa1111.tmp.99-ab-cd.cas-old', 'x', at: longAgo);
      temp('.out.txt.noted-export-aaaa1111.tmp.99-ab-cd.cas-verified', 'x', at: longAgo);
      await write(writer(), 'x');
      expect(names(), ['out.txt']);
    });

    test('one this process holds in flight is kept', () async {
      // While the replace prompt is open the staging temp is held by this export.
      File(target).writeAsStringSync('old');
      late final ExportWriter w;
      w = writer(now: () => DateTime.now().add(const Duration(days: 10)));
      List<String>? during;
      onReplaceAsk = () async {
        await w.removeStaleTemps(target);
        during = names();
      };
      await write(w, 'new');
      expect(during!.where((n) => n.contains('noted-export')), hasLength(1), reason: 'the held temp survived the cleanup');
      expect(names(), ['out.txt']);
    });

    test('one that changed meanwhile survives', () async {
      final f = temp('.out.txt.noted-export-aaaa1111.tmp', 'old temp', at: longAgo);
      await write(
        writer(afterStaleIdentity: (p) async => f.writeAsStringSync('someone wrote this')),
        'x',
      );
      expect(f.existsSync(), isTrue);
      expect(f.readAsStringSync(), 'someone wrote this');
    });
  });

  group('where hard links do not work', () {
    // No exclusive create on this test's platform: a descriptor on a real file.
    ExclusiveOpener ioOpener() => (p) {
      final f = File(p);
      try {
        f.createSync(exclusive: true);
      } on PathExistsException {
        return null;
      }
      return _IoFile(f.openSync(mode: FileMode.writeOnly));
    };

    test('a taken name is refused before any prompt, and nothing leaves its name', () async {
      File(target).writeAsStringSync('old');
      final r = await write(writer(hardLinks: (_) async => false, opener: ioOpener()), 'new');
      expect(r.kind, ExportWriteKind.failed);
      expect(r.message, "Choose a new name; Noted can't safely replace a file here.");
      expect(asked, isEmpty);
      expect(File(target).readAsStringSync(), 'old');
      expect(names(), ['out.txt']);
    });

    test('a new file uses the exclusive create', () async {
      final r = await write(writer(hardLinks: (_) async => false, opener: ioOpener()), 'brand new');
      expect(r.message, 'Exported out.txt.');
      expect(File(target).readAsStringSync(), 'brand new');
      expect(names(), ['out.txt']);
    });

    test('a failed exclusive create removes its partial file, or in the sandbox names it', () async {
      ExclusiveOpener failing() => (p) {
        File(p).createSync();
        return _FailingFile(File(p).openSync(mode: FileMode.writeOnly));
      };
      var r = await write(writer(hardLinks: (_) async => false, opener: failing()), 'data');
      expect(r.kind, ExportWriteKind.failed);
      expect(r.message, 'Could not write out.txt. Nothing was exported.');
      expect(names(), isEmpty, reason: 'the partial file was the bytes written, so it is removed');
      final sandboxed = ExportWriter(
        askReplace: (name) async => true,
        askPutBack: (name, aside) async => true,
        sandboxed: true,
        hardLinks: (_) async => false,
        opener: failing(),
      );
      r = await write(sandboxed, 'data');
      expect(r.message, 'out.txt may be incomplete.');
      expect(names(), ['out.txt']);
    });

    test('a name taken after the check is refused by the exclusive create itself', () async {
      final r = await writer(hardLinks: (_) async => false, opener: ioOpener()).write(target, () async {
        return b('x');
      });
      expect(r.exported, isTrue);
      // Taken between the check and the create: the opener answers "taken".
      File(path('late.txt')).writeAsStringSync('late');
      final r2 = await write(
        writer(hardLinks: (_) async => false, opener: (p) => null),
        'y',
        to: path('late.txt'),
      );
      expect(r2.message, "Choose a new name; Noted can't safely replace a file here.");
      expect(File(path('late.txt')).readAsStringSync(), 'late');
    });

    test('the probe fails when the publish can not link, simulated through the publish seam', () async {
      var publishes = 0;
      final w = writer(
        posix: true,
        opener: ioOpener(),
        publish: (tmp, to) async {
          publishes++;
          throw const FileSystemException('Operation not permitted');
        },
      );
      final r = await write(w, 'data');
      expect(publishes, 1, reason: 'one probe, no real publish');
      expect(r.message, 'Exported out.txt.');
      expect(File(target).readAsStringSync(), 'data');
      expect(names(), ['out.txt'], reason: 'the probe\'s temp is removed');
    });

    test('a probe that links leaves nothing, and the real publish follows', () async {
      final seen = <String>[];
      final w = writer(
        posix: true,
        publish: (tmp, to) {
          seen.add(to.split(RegExp(r'[\\/]')).last);
          return publishExclusive(tmp, to);
        },
      );
      final r = await write(w, 'data');
      expect(r.exported, isTrue);
      expect(seen, hasLength(2));
      expect(seen.first, matches(RegExp(r'^\.out\.txt\.noted-export-[0-9a-f]+\.link\.tmp$')));
      expect(seen.last, 'out.txt');
      expect(names(), ['out.txt']);
    });

    test('a probe interrupted after the link leaves only names the staging cleanup removes', () async {
      final w = writer(
        posix: true,
        opener: ioOpener(),
        publish: (tmp, to) async {
          // The link was made, then the process went away.
          File(tmp.path).renameSync(to);
          throw StateError('interrupted');
        },
      );
      final r = await write(w, 'data');
      expect(r.kind, ExportWriteKind.failed);
      final left = names();
      expect(left, hasLength(1));
      expect(left.single, matches(RegExp(r'^\.out\.txt\.noted-export-[0-9a-f]+\.link\.tmp$')));
      // A later export, a day on, removes it.
      File(path(left.single)).setLastModifiedSync(DateTime.now().subtract(const Duration(days: 2)));
      await write(writer(), 'x');
      expect(names(), ['out.txt']);
    });
  });

  group('a folder that refuses the probe\'s temp (the macOS sandbox)', () {
    ExclusiveOpener ioOpener() => (p) {
      final f = File(p);
      try {
        f.createSync(exclusive: true);
      } on PathExistsException {
        return null;
      }
      return _IoFile(f.openSync(mode: FileMode.writeOnly));
    };

    ExportWriter sandboxWriter({required bool sandboxed, required OSError? os}) => ExportWriter(
      askReplace: (name) async {
        asked.add(name);
        return true;
      },
      askPutBack: (name, aside) async => true,
      sandboxed: sandboxed,
      posix: true,
      opener: ioOpener(),
      writeProbeTemp: (temp, bytes) async => throw FileSystemException('refused', temp.path, os),
    );

    test('in the sandbox any refusal means no links: the exclusive create writes the file', () async {
      final r = await write(sandboxWriter(sandboxed: true, os: null), 'data');
      expect(r.message, 'Exported out.txt.');
      expect(File(target).readAsStringSync(), 'data');
      expect(names(), ['out.txt']);
    });

    test('EPERM and EACCES mean no links outside the sandbox too, and a taken name is refused', () async {
      for (final code in [1, 13]) {
        File(target).writeAsStringSync('old');
        final r = await write(sandboxWriter(sandboxed: false, os: OSError('denied', code)), 'data');
        expect(r.message, "Choose a new name; Noted can't safely replace a file here.", reason: 'errno $code');
        expect(asked, isEmpty);
        expect(File(target).readAsStringSync(), 'old');
        File(target).deleteSync();
      }
    });

    test('another failure outside the sandbox is still a failure', () async {
      final r = await write(sandboxWriter(sandboxed: false, os: const OSError('io', 5)), 'data');
      expect(r.kind, ExportWriteKind.failed);
      expect(File(target).existsSync(), isFalse);
    });
  });

  test('a name at the cap goes through the whole writer: staging temp, probe link, replace and aside', () async {
    final name = safeExportFileName('${'é' * 300}.txt');
    expect(utf8.encode(name).length, lessThanOrEqualTo(exportNameMaxBytes));
    final long = path(name);
    final w = writer(posix: true);
    var r = await write(w, 'one', to: long);
    expect(r.message, 'Exported $name.');
    r = await write(w, 'two', to: long);
    expect(r.message, 'Exported $name.');
    expect(File(long).readAsStringSync(), 'two');
    expect(names(), [name]);
    // The longest names derived from it all fit.
    final staging = exportTempName(name);
    expect(utf8.encode('$staging.4294967295-ffffffff-ffffffff.cas-verified').length, lessThanOrEqualTo(255));
    expect(utf8.encode(staging.replaceFirst(RegExp(r'\.tmp$'), '.link.tmp')).length, lessThanOrEqualTo(255));
  });

  test('other files in the folder are byte-identical afterwards', () async {
    File(path('page.canvas')).writeAsBytesSync([1, 2, 3, 4]);
    File(path('recovery.json')).writeAsBytesSync([5, 6]);
    await write(writer(), 'x');
    expect(File(path('page.canvas')).readAsBytesSync(), [1, 2, 3, 4]);
    expect(File(path('recovery.json')).readAsBytesSync(), [5, 6]);
  });
}

ExportWriter? w2;

class _IoFile implements ExclusiveFile {
  _IoFile(this.raf);
  final RandomAccessFile raf;

  @override
  int write(Uint8List bytes, int offset) {
    raf.writeFromSync(bytes, offset);
    return bytes.length - offset;
  }

  @override
  void sync() => raf.flushSync();

  @override
  void close() => raf.closeSync();
}

/// A descriptor whose first write fails after writing nothing.
class _FailingFile implements ExclusiveFile {
  _FailingFile(this.raf);
  final RandomAccessFile raf;

  @override
  int write(Uint8List bytes, int offset) => throw const FileSystemException('disk full');

  @override
  void sync() {}

  @override
  void close() => raf.closeSync();
}
