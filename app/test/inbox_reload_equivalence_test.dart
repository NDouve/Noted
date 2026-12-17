// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Reload equivalence for the binder inbox (design 2026-12-16-01-t4-binder-inbox,
// "Reload equivalence").
//
// Two notebooks (two devices) on one binder folder and an outside writer run a
// seeded sequence: appends by each (B), outside appends, File to page… and
// Dismiss (E, F), a filing killed between its writes, a filed box deleted, an
// inbox copy, a fake clock +31 days (nothing is ever cut: C is not built), a kill at one of its
// seams, the copy merge and its Delete (D), and passes (S, A). A kill throws at
// the chosen step seam of one op; what the files hold then stays. At the end the
// notebooks are dropped and new ones started on the same files, and:
//  1. the Inbox page's data read from the live notebooks equals what the
//     restarted ones read;
//  2. no occurrence was lost: every occurrence anyone appended is in the count of
//     `Inbox.md` (also while it is absent), or was
//     owed by a `pending` record (nothing cuts `Inbox.md`);
//  3. settling is idempotent: another pass changes neither `Inbox.md`
//     nor the saved inbox state.
// A second variant runs one notebook on an iCloud root (the fake channel) and
// lands a version of `Inbox.md` as `Inbox-icloud-<h>.md`, which D merges.
//
// Seeds 1-12 are fixed; `--dart-define=INBOX_SEEDS=60` adds more.

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted/main.dart' show buildModules;
import 'package:noted/src/notebook.dart';
import 'package:noted_core/noted_core.dart';

import 'support/icloud_world.dart';
import 'support/notebook_folder.dart' show deleteTestFolder;

const int _extraSeeds = int.fromEnvironment('INBOX_SEEDS', defaultValue: 0);
const int _fixedSeeds = 12;
const int _ops = 22;

// The entries anyone appends: few, so identical occurrences happen.
final List<String> _pool = [
  for (var i = 0; i < 4; i++) '## 2026-12-1${i + 1}T09:00:00Z · Writer $i\n\nentry number $i\n',
];

class _Dev {
  _Dev(this.nb, this.name);
  final Notebook nb;
  final String name;
}

void main() {
  for (var seed = 1; seed <= _fixedSeeds + _extraSeeds; seed++) {
    test('seed $seed: two devices and an outside writer; live equals restarted; nothing lost; settling is idempotent', () async {
      await _run(seed, icloud: false);
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
  for (var seed = 1; seed <= 4 + _extraSeeds ~/ 10; seed++) {
    test('iCloud variant, seed $seed: a landed Inbox-icloud copy is merged; the same checks', () async {
      await _run(seed, icloud: true);
    }, timeout: const Timeout(Duration(minutes: 3)));
  }
}

Future<void> _run(int seed, {required bool icloud}) async {
  final rnd = Random(seed * (icloud ? 7919 : 1));
  final world = icloud ? IcloudWorld() : null;
  final Directory root;
  if (world != null) {
    await world.init();
    root = world.root;
  } else {
    root = await Directory.systemTemp.createTemp('noted_inbox_equiv');
  }
  final binderDir = await Directory('${icloud ? world!.drive.path : root.path}/Work').create();
  final binderPath = binderDir.path;
  var clock = DateTime.now();
  final devices = <_Dev>[];
  final lived = <Notebook>[];

  Future<_Dev> launch(String name) async {
    final data = await Directory('${root.path}/data-$name').create(recursive: true);
    final Notebook nb;
    if (world != null) {
      final f = world.folders.isEmpty ? await world.picked() : world.folders.first;
      nb = world.notebook(f);
    } else {
      nb = Notebook(
        PageStore(await Directory('${data.path}/pages').create()),
        buildModules(),
        saveDelay: Duration.zero,
        bindersFile: File('${data.path}/binders.json'),
        deviceName: name,
        // The same install after a restart keeps its id.
        inboxDeviceId: contentHash(utf8.encode(name)).substring(0, 16),
      );
    }
    lived.add(nb);
    await nb.load();
    if (!nb.binders.any((b) => b.path == binderPath)) await nb.addBinder(binderPath);
    nb.now = () => clock;
    return _Dev(nb, name);
  }

  Future<void> drop() async {
    for (final d in devices) {
      try {
        await d.nb.flush();
      } on Object {
        // A killed op.
      }
      if (world == null) d.nb.dispose(); // the iCloud world disposes its own
    }
    devices.clear();
  }

  final names = icloud ? ['A'] : ['A', 'B'];
  for (final n in names) {
    devices.add(await launch(n));
  }
  final pages = <String>[];
  for (var i = 0; i < 2; i++) {
    pages.add(await devices.first.nb.createPage(binderPath: binderPath));
  }
  await devices.first.nb.flush();
  for (final d in devices.skip(1)) {
    await d.nb.reopenForTest(binderPath);
  }

  final sep = Platform.pathSeparator;
  File inboxFile() => File('$binderPath${sep}Inbox.md');
  File binderFile() => File('$binderPath$sep$binderFileName');
  // Occurrences added directly to Inbox.md (an outside append, or a Noted append that returned):
  // Inbox.md only grows, so each is in its count (or owed by a pending record).
  final appended = <String, int>{};
  void add(String h) => appended[h] = (appended[h] ?? 0) + 1;
  // Entries that came by a copy (a conflict copy, or an iCloud version landed as one): merged by the
  // larger count, so only their presence anywhere is certain.
  final copied = <String>{};
  final log = <String>[];
  var copyN = 0;

  Future<void> quietly(Future<void> Function() op) async {
    try {
      await op();
    } on NotebookException {
      // A refusal.
    } on StateError {
      // A kill at a seam.
    } on Object catch (e) {
      // An unexpected failure is a finding, unless it is the file being briefly absent.
      if (e is! FileSystemException) rethrow;
    }
  }

  void armKill(_Dev d) {
    var n = 0;
    final at = 1 + rnd.nextInt(3);
    d.nb.inboxSeamForTest = (s) {
      if (++n == at) throw StateError('kill at $s');
    };
  }

  Future<List<String>> hashes() async => (await devices.first.nb.refreshInbox(binderPath, pass: false)).items.map((i) => i.hash).toList();

  await devices.first.nb.inboxPass(binderPath);
  for (var i = 0; i < _ops; i++) {
    final d = devices[rnd.nextInt(devices.length)];
    final kill = rnd.nextInt(5) == 0;
    if (kill) armKill(d);
    final which = rnd.nextInt(13);
    log.add('$i:case$which${kill ? "!" : ""}@${d.name}');
    switch (which) {
      case 0:
      case 1:
        final e = _pool[rnd.nextInt(_pool.length)];
        // An outside writer: reads, appends at the end, saves.
        if (inboxFile().existsSync()) {
          add(parseInboxEntries(utf8.encode(e))!.single.hash);
          final cur = inboxFile().readAsStringSync();
          inboxFile().writeAsStringSync('$cur${cur.endsWith('\n') ? '\n' : '\n\n'}$e');
        }
      case 2:
      case 3:
        await quietly(() async {
          final r = Random(rnd.nextInt(1 << 20)).nextInt(_pool.length);
          final parsed = parseInboxEntries(utf8.encode(_pool[r]))!.single;
          await d.nb.inboxAppendEntry(binderPath, label: 'Writer $r', body: parsed.body.trim());
          add(parseInboxEntries(utf8.encode(inboxEntryText(time: clock, label: 'Writer $r', body: parsed.body.trim())))!.single.hash);
        });
      case 4:
      case 5:
        final hs = await hashes();
        if (hs.isNotEmpty) await quietly(() => d.nb.inboxFileToPage(binderPath, hs[rnd.nextInt(hs.length)], pages[rnd.nextInt(2)]));
      case 6:
        final hs = await hashes();
        if (hs.isNotEmpty) await quietly(() => d.nb.inboxDismiss(binderPath, hs[rnd.nextInt(hs.length)]));
      case 7:
        // A filed box deleted from its page.
        final page = pages[rnd.nextInt(2)];
        final f = File('$binderPath$sep$page.canvas');
        if (f.existsSync()) {
          try {
            var p = readPage(f.readAsStringSync());
            final marked = p.nodes.whereType<BoxRecord>().where((b) => b.toRaw().text.contains('md-')).toList();
            if (marked.isNotEmpty) {
              p = p.removeNode(marked.first.id);
              f.writeAsStringSync(writePage(p));
            }
          } on Object {
            // A page being written.
          }
        }
      case 8:
        copyN++;
        final pick = [for (final e in _pool) if (rnd.nextBool()) e];
        for (final e in pick) {
          copied.add(parseInboxEntries(utf8.encode(e))!.single.hash);
        }
        File('$binderPath${sep}Inbox-conflict-${copyN.toString().padLeft(8, '0')}.md').writeAsStringSync('$inboxHeaderLine\n\n${pick.join('\n')}');
      case 9:
        clock = clock.add(const Duration(days: 31));
      case 10:
        // A pass long after (the clock moved): nothing is ever cut.
        await quietly(() => d.nb.inboxPass(binderPath));
      case 11:
        await quietly(() => d.nb.inboxPass(binderPath));
      default:
        final copies = [for (final f in binderDir.listSync()) if (f is File && f.path.split(sep).last.startsWith('Inbox-')) f.path.split(sep).last];
        if (copies.isNotEmpty) await quietly(() => d.nb.inboxDeleteCopy(binderPath, copies[rnd.nextInt(copies.length)]));
    }
    d.nb.inboxSeamForTest = null;
    for (final x in devices) {
      await x.nb.reopenForTest(binderPath); // the scan a running device does
    }
    _checkNoLoss(binderDir, appended, copied, 'seed $seed op $i (case $which, ${d.name}, kill: $kill) ${log.join(" ")}');
    if (world != null && rnd.nextInt(6) == 0 && inboxFile().existsSync()) {
      // iCloud keeps another device's version of Inbox.md; landing it makes a copy.
      final cur = inboxFile().readAsStringSync();
      final e = _pool[rnd.nextInt(_pool.length)];
      copied.add(parseInboxEntries(utf8.encode(e))!.single.hash);
      world.channel.addVersion(inboxFile().path, utf8.encode('$cur\n$e'));
      await world.folders.first.landVersions([inboxFile().path]);
    }
  }

  // The live notebooks' view, then restarted ones.
  Future<String> view(Notebook nb) async {
    final data = await nb.refreshInbox(binderPath, pass: false);
    final items = [
      for (final i in data.items) [i.hash, i.count, i.unfiled, i.status, i.boxGone, i.removed],
    ]..sort((a, b) => (a[0] as String).compareTo(b[0] as String));
    return jsonEncode({
      'items': items,
      'files': [for (final f in data.files) [f.name, f.redundant, f.identified]],
      'problems': data.problems,
      'exists': data.exists,
    });
  }

  final live = [for (final d in devices) await view(d.nb)];
  if (world == null) {
    // An independent replica: a new device (its own profile and id) on the same files reads what
    // the live ones do, and the two live ones agree.
    final replica = await launch('R');
    try {
      expect(await view(replica.nb), live.first, reason: 'seed $seed: an independent replica reads another view than device A');
    } finally {
      replica.nb.dispose();
    }
    expect(live[1], live.first, reason: 'seed $seed: the two devices read different views');
  }
  await drop();
  for (final n in names) {
    devices.add(await launch(n));
  }
  final restarted = [for (final d in devices) await view(d.nb)];
  expect(restarted, live, reason: 'seed $seed: the restarted view differs from the live one');

  // Settle: a pass on every device, twice; the second changes nothing.
  Future<void> settle() async {
    for (final d in devices) {
      await quietly(() => d.nb.inboxPass(binderPath));
    }
  }

  clock = clock.add(const Duration(days: 31));
  await settle();
  await settle();
  final inboxBefore = inboxFile().existsSync() ? inboxFile().readAsBytesSync() : <int>[];
  final stateBefore = binderFile().readAsStringSync();
  await settle();
  expect(inboxFile().existsSync() ? inboxFile().readAsBytesSync() : <int>[], inboxBefore, reason: 'seed $seed: settling again changed Inbox.md');
  final st = Binder.parse(binderFile().readAsStringSync()).inboxState;
  expect(jsonEncode(st.toJson()), jsonEncode(Binder.parse(stateBefore).inboxState.toJson()), reason: 'seed $seed: settling again changed the inbox state');

  // Nothing lost, counted: each occurrence anyone appended is in Inbox.md's count or still owed by a
  // `pending` record (nothing cuts Inbox.md).
  _checkNoLoss(binderDir, appended, copied, 'seed $seed, settled');

  await drop();
  if (world != null) {
    await world.dispose();
  } else {
    await deleteTestFolder(root);
  }
}

// Every occurrence anyone appended is in Inbox.md's count, or owed by a
// `pending` record that wants that many; an entry that came by a copy is
// somewhere (Inbox.md, a copy, or `pending`). Checked also while Inbox.md is
// absent: then nothing may have been appended.
void _checkNoLoss(Directory dir, Map<String, int> appended, Set<String> copied, String where) {
  final sep = Platform.pathSeparator;
  final st = Binder.parse(File('${dir.path}$sep$binderFileName').readAsStringSync()).inboxState;
  final inbox = File('${dir.path}${sep}Inbox.md');
  final main = inbox.existsSync() ? InboxFile.parse(inbox.readAsBytesSync(), adopted: st.adopted).counts : <String, int>{};
  final anywhere = <String>{};
  for (final e in dir.listSync()) {
    final name = e.path.split(sep).last;
    if (e is File && inboxNameKind(name) != InboxNameKind.other) {
      anywhere.addAll(InboxFile.parse(e.readAsBytesSync(), adopted: true).counts.keys);
    }
  }
  int owed(String h) => [
    for (final p in st.pending.entries)
      if (p.key.startsWith('$h:')) p.value.n,
    0,
  ].reduce(max);
  for (final a in appended.entries) {
    final have = max(main[a.key] ?? 0, owed(a.key));
    expect(have, greaterThanOrEqualTo(a.value), reason: '$where: ${a.value} occurrences of ${a.key} were appended, ${main[a.key] ?? 0} in Inbox.md; state ${jsonEncode(st.toJson())}');
  }
  for (final h in copied) {
    expect(anywhere.contains(h) || owed(h) > 0, isTrue, reason: '$where: entry $h (from a copy) was lost');
  }
}
