// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Devices at random with whole pages: boxes added, typed in, moved, deleted and
// encrypted, conflicts settled each way, undo and redo, files delivered late or put
// back, saves without an answer, another program's edits that keep the revision. One may run a build from before PageLine. Then one person works at a time,
// and the others get only the last file. See [_Run.run] for what must hold.

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/merge/merge_rules.dart' as rules show contentHash, mergedRev, unstampedRev;

import 'support/line_support.dart';
import 'support/replaced_versions.dart';

const _seeds = int.fromEnvironment('WIDE_SEEDS', defaultValue: 60);
const _from = int.fromEnvironment('WIDE_FROM');

typedef _Setup = ({int devices, bool older, bool closed, bool changes, bool encrypts, bool unsaved, bool doubt, bool outside});

final _codecs = CodecRegistry()..register(const ParagraphCodec());

// Every piece of text is typed once, so it can be found anywhere it is kept.
final _token = RegExp(r't\d+q');
Set<String> _tokens(Object? json) => {for (final m in _token.allMatches(json is String ? json : jsonEncode(json))) m[0]!};

Iterable<BoxRecord> _recorded(BoxRecord b) => [
  for (final c in b.conflicts)
    if (c.node case final node?) readNode(node, fallbackId: '') as BoxRecord,
];

class _Open {
  _Open(this.name, this.page, {required this.older, required this.closed}) : file = page;
  final String name;
  final bool older;
  final bool closed;
  NotedPage file;
  NotedPage page;
  PageLine line = PageLine();
  final guard = ReplacedVersions();
  PageHistory? history;

  // A save that gave no answer, and whether it is in the file.
  ({NotedPage page, bool landed})? sent;

  // Each file this device had, as text, and their headers and AI access.
  final had = <String>{}, headers = <String>{}, accesses = <String>{};

  void sees(NotedPage file) {
    headers.add(file.meta.fields.toRaw().text);
    accesses.add('${file.meta.aiAccess}');
  }

  bool get saved => writePage(page) == writePage(file);
}

// The box [id] settled as a build from before PageLine does: the version kept has
// the revision it had.
NotedPage _settledBefore(NotedPage p, String id, BoxConflict c, NotedPage Function(NotedPage, String, {BoxConflict? conflict}) how) {
  final box = boxOf(p, id), settled = how(p, id, conflict: c);
  final now = boxOf(settled, id);
  final kept = [box, readNode(c.node!, fallbackId: id) as BoxRecord].firstWhere((x) => sameBoxContent(x, now));
  return settled.replaceNode(now.withLayoutRestored(now.rawLayout, rev: kept.rev, baseRev: kept.baseRev));
}

class _Run {
  _Run(this.seed, this.setup) : random = Random(seed);

  final int seed;
  final _Setup setup;
  final Random random;
  late final List<_Open> devices;
  final files = <NotedPage>[];
  final log = <String>[];
  var clock = 100, count = 0;

  // What was typed, and what a person took away: still, or anywhere at any time.
  final typed = <String>{}, dropped = <String>{}, everDropped = <String>{};

  // Known limits, by cause.
  final limits = <String, int>{};

  // The AI access a person set last, and whether a file that isn't one of before
  // loosened it since, as any change of the header there does.
  AiAccess? access;
  String? loosened;
  final gone = <String>{};
  void limit(String cause, [String? text]) {
    limits[cause] = (limits[cause] ?? 0) + 1;
    if (text != null) gone.add(text);
  }

  String token() {
    final t = 't${count++}q';
    typed.add(t);
    return t;
  }

  static bool isLooser(NotedPage p, AiAccess? than) => (p.meta.aiAccess?.strictness ?? -1) < (than?.strictness ?? -1);

  static String show(NotedPage p) {
    String one(BoxRecord b) => '${b.id}${isEncryptedBox(b) ? '*' : ''}${b.data!.text}@${b.rev}<${b.baseRev}';
    return [
      '"${p.meta.title}" ${p.meta.aiAccess?.value}',
      for (final n in p.nodes.cast<BoxRecord>())
        '${one(n)}${[for (final c in n.conflicts) c.deleted ? 'gone' : one(readNode(c.node!, fallbackId: '') as BoxRecord)]}',
    ].join(' | ');
  }

  Never bad(String what) => fail('seed $seed: $what\n${log.join('\n')}');

  void save(_Open d, {bool sure = true}) {
    if (d.sent case (:final page, :final landed)?) {
      // Looked at before the next save.
      if (landed) take(d, page);
      d.sent = null;
    }
    if (d.saved) return;
    d.page = reread(d.page);
    if (!sure && setup.doubt && !d.older && random.nextInt(3) == 0) {
      final landed = random.nextBool();
      d.sent = (page: d.page, landed: landed);
      d.line.saved(d.file, d.page, at: clock * minute);
      if (landed) {
        d.guard.saved(d.file, d.page);
        files.add(d.page);
      }
      return log.add('${d.name}: no answer, ${landed ? 'landed' : 'lost'}');
    }
    if (!d.older) d.line.saved(d.file, d.page, at: clock * minute);
    d.guard.saved(d.file, d.page);
    files.add(d.file = d.page);
    d.had.add(writePage(d.file));
    d.sees(d.file);
  }

  void maybeSave(_Open d) {
    if (!setup.unsaved || random.nextInt(3) > 0) save(d, sure: false);
  }

  void take(_Open d, NotedPage file) {
    if (writePage(file) == writePage(d.file)) return;
    typed.addAll(_tokens(writePage(file)));
    // As the app's _mergeOpen takes it.
    final base = switch (d.sent) {
      null => d.file,
      (:final page, landed: _) when writePage(page) == writePage(file) => file,
      (:final page, landed: _) => mergeBaseInDoubt(d.file, page, file),
    };
    d.sent = null;
    final isKnown = !d.had.add(writePage(file));
    final today = mergePage(base, d.page, file, _codecs, theirsTime: 7).page;
    final guarded = d.guard.merge(base, d.page, file, _codecs, theirsTime: 7).page;
    log.add('${d.name}: ${show(d.page)}\n   takes ${show(file)}');
    if (d.older) {
      d
        ..file = file
        ..page = reread(today);
      return maybeSave(d);
    }
    final json = jsonEncode(d.line.toJson());
    final line = d.line = PageLine.tryRead(jsonDecode(json))!;
    expect(jsonEncode(line.toJson()), json);
    final closed = d.closed && d.saved && identical(base, d.file);
    final m = closed
        ? line.repair(file, _codecs, fileTime: 7)!
        : line.merge(base, d.page, file, _codecs, theirsTime: 7);
    log.add('   => ${show(m.page)}\n   today ${show(today)}\n   guarded ${show(guarded)}');
    if (m.lost case final why?) bad(why);
    final known = {
      for (final MapEntry(:key, :value) in (line.toJson()!['boxes']! as Map<String, Object?>).entries)
        for (final x in (value! as Map)['past']! as List) '$key ${(x as Map)['rev']}',
    };
    final full = [
      for (final box in (line.toJson()!['boxes']! as Map<String, Object?>).values)
        ((box! as Map)['past']! as List).where((x) => (x as Map).containsKey('node')).length,
    ].any((n) => n >= PageLine.bytesLimit);
    final had = {..._tokens(json), ..._tokens(writePage(d.page)), ..._tokens(writePage(file))};
    // A file of before: a box of it goes back from the newest version saved here.
    final goesBack = file.nodes.cast<BoxRecord>().any((n) {
      final box = line.newest!.node(n.id);
      return box is BoxRecord &&
          box.rev != n.rev &&
          box.rev != rules.unstampedRev(n.rev ?? '', rules.contentHash(n)) &&
          known.contains('${n.id} ${n.rev}');
    });
    if (isKnown && goesBack) {
      List<String> order(NotedPage p) => [
        for (final n in p.nodes)
          if (file.node(n.id) != null && m.page.node(n.id) != null && d.page.node(n.id) != null) n.id,
      ];
      // But for an AI access that is stricter there; one set here since stays.
      final kept = stricterAiAccess(d.page.meta, file.meta, topOfChain: false);
      if (![kept, d.page.meta].any((x) => m.page.meta.fields.toRaw() == x.fields.toRaw())) bad('the header went back');
      if ('${order(m.page)}' != '${order(d.page)}') bad('the order went back');
    } else if (isLooser(m.page, d.page.meta.aiAccess)) {
      // Its device was behind: a box is an earlier version, or made from one.
      final isBehind = file.nodes.cast<BoxRecord>().any((n) {
        final now = line.newest!.node(n.id);
        final hash = rules.contentHash(n);
        // An earlier text chosen again there, maybe over the newest one.
        final isChosen = json.contains(hash) || n.rev == rules.mergedRev(n.baseRev, now is BoxRecord ? now.rev : null, hash);
        return now is BoxRecord &&
            now.rev != n.rev &&
            (goesBack || now.rev != n.baseRev && !isChosen && known.contains('${n.id} ${n.baseRev}'));
      });
      if (isBehind && d.accesses.contains('${file.meta.aiAccess}')) bad('an AI access of before came back');
      loosened = isBehind ? 'one this device never had' : 'set there, no box older';
    }
    d.sees(file);
    line.took(m, at: clock * minute, written: closed);
    final page = _tokens(writePage(m.page));

    // Text that today's merge shows, or the guard before PageLine, isn't only in the line: not what was on screen,
    // nor what the file has that isn't known here as older.
    final fresh = {
      ..._tokens(writePage(d.page)),
      for (final n in file.nodes.cast<BoxRecord>())
        if (!known.contains('${n.id} ${n.rev}')) ..._tokens(n.toRaw().text),
    };
    final hidden = {..._tokens(writePage(today)), ..._tokens(writePage(guarded))}
        .intersection(fresh).difference(page).difference(everDropped);
    if (hidden.isNotEmpty) bad('$hidden is only in the line');

    // No text is in no place.
    for (final t in had.difference(page).difference(_tokens(line.toJson())).difference(dropped)) {
      final boxes = [
        for (final p in [d.page, d.file, file])
          for (final n in p.nodes)
            if (_tokens(n.toRaw().text).contains(t)) m.page.node(n.id),
      ];
      if (boxes.any((b) => b == null)) {
        limit('in a box deleted elsewhere', t);
      } else if (boxes.any((b) => isEncryptedBox(b! as BoxRecord))) {
        limit('plain text of a box encrypted elsewhere', t);
      } else if (full || boxes.isEmpty) {
        limit('past the versions kept', t);
      } else {
        bad('$t is in no place');
      }
    }

    // No plain text goes under an encrypted box.
    for (final b in m.page.nodes.cast<BoxRecord>().where(isEncryptedBox)) {
      Set<String?> plain(CanvasNode? n) => {
        if (n is BoxRecord)
          for (final c in n.conflicts)
            if (c.node case final node? when !isEncryptedBox(readNode(node, fallbackId: '') as BoxRecord)) node.text,
      };
      final news = plain(b).difference({...plain(d.page.node(b.id)), ...plain(file.node(b.id))});
      if (news.isNotEmpty) bad('plain text under ${b.id}');
    }

    d
      ..file = file
      ..page = reread(m.page);
    if (!closed) return maybeSave(d);
    if (!m.differs) return;
    d.guard.saved(file, d.page);
    files.add(d.file = d.page);
  }

  // Another program writes in the file of [d], or in one delivered before, and leaves
  // the revision as it is.
  void outside(_Open d, {bool latest = false}) {
    final file = latest || random.nextInt(3) > 0 ? d.file : files[random.nextInt(files.length)];
    final boxes = [
      for (final n in file.nodes.cast<BoxRecord>())
        if (!isEncryptedBox(n)) n,
    ];
    if (boxes.isEmpty) return;
    final box = boxes[random.nextInt(boxes.length)];
    final text = [...linesOf(box), token()];
    final next = reread(file.replaceNode(unstamped(box, text)));
    // On no device until one takes it ([take]).
    typed.removeAll(_tokens(writePage(next)).difference(_tokens(writePage(file))));
    files.add(next);
    log.add('--- another program writes ${show(next)}');
    if (latest || random.nextBool()) take(d, next);
  }

  // The text of the versions of box [id] kept on [d].
  Set<String> keptOf(_Open d, String id) {
    final json = d.line.toJson();
    return {for (final key in ['boxes', 'aside']) ..._tokens((json?[key] as Map?)?[id])};
  }

  void act(_Open d) {
    final p = d.page;
    final boxes = p.nodes.cast<BoxRecord>().toList();
    final at = clock * minute, k = random.nextInt(12);
    String rev() => 'r${count++}';
    var next = p;
    final box = boxes.isEmpty ? para([], rev: '') : boxes[random.nextInt(boxes.length)];
    var byChoice = false;
    if (random.nextInt(8) == 0) {
      // The header: its title, its access and a key Noted doesn't know.
      access = AiAccess.values[random.nextInt(3)];
      loosened = null;
      final fields = p.meta.withTitle('title ${count++}').withAiAccess(access).fields;
      d.page = reread(p.withMeta(PageMeta.tryRead(fields.set('later', RawJson.encode(count)))!));
      log.add('${d.name} sets ${show(d.page)}');
      return maybeSave(d);
    }
    if (d.history case final h? when random.nextInt(3) == 0) {
      next = (h.canRedo && random.nextBool() ? h.redo(p, _codecs) : h.undo(p, _codecs)).page ?? p;
      byChoice = true;
    } else if (boxes.isEmpty || (k == 0 && boxes.length < 5)) {
      next = p.insertNode(para([token()], id: 'b${count++}', type: random.nextBool() ? 'x.para' : 'x.none', rev: rev(), at: at));
    } else if (box.isConflicted && random.nextBool()) {
      final c = box.conflicts[random.nextInt(box.conflicts.length)];
      final how = [keepMine, keepOther, placeBoth][random.nextInt(3)];
      byChoice = true;
      if (c.deleted) {
        next = random.nextBool() ? keepBox(p, box.id, conflict: c) : p.removeNode(box.id);
      } else if (d.older) {
        next = _settledBefore(p, box.id, c, how);
      } else {
        if (how != placeBoth) d.history = PageHistory()..record(PageChange.replaced(box));
        next = how(p, box.id, conflict: c);
      }
    } else if (setup.changes && k == 1 && boxes.length > 1) {
      next = p.removeNode(box.id);
      byChoice = true;
    } else if (setup.changes && k == 2) {
      next = p.replaceNode(box.withBounds(Bounds(random.nextInt(100).toDouble(), 0, 10, 10)));
    } else if (setup.changes && k == 3) {
      final layout = RawJson.parse('{"col":${random.nextInt(9)},"span":4,"order":"a"}');
      next = p.replaceNode(box.withLayoutChange(layout, newRev: rev()));
    } else if (setup.changes && k == 4) {
      next = p.moveNode(box.id, 0);
    } else if (setup.encrypts && k == 5 && !isEncryptedBox(box)) {
      next = p.replaceNode(edited(box, ['E', ...linesOf(box)], rev: rev(), at: at, type: 'noted.encrypted'));
      // Its earlier versions, plain text, are forgotten.
      gone.addAll(keptOf(d, box.id).difference(_tokens(writePage(next))));
    } else {
      next = p.replaceNode(edited(box, [...linesOf(box), token()], rev: rev(), at: at));
    }
    if (byChoice) {
      final was = _tokens(writePage(p)), now = _tokens(writePage(next));
      dropped
        ..addAll(was.difference(now))
        ..removeAll(now.difference(was));
      everDropped.addAll(was.difference(now));
      // A box deleted takes what was kept of it along.
      for (final n in p.nodes) {
        if (next.node(n.id) == null) dropped.addAll(keptOf(d, n.id).difference(now));
      }
    }
    d.page = reread(next);
    log.add('${d.name} ${byChoice ? 'chooses' : 'edits'} ${show(d.page)}');
    maybeSave(d);
  }

  /// Runs it. In every merge and at rest: text a person didn't take away is in some
  /// place, none that today's merge shows is only in the line, and no plain text goes
  /// under an encrypted box. A file of before changes nothing of the header or the
  /// order. All devices end with one page. After that, one person
  /// working at a time makes no conflict on another device.
  void run() {
    final first = pageOf([
      para([token()], id: 'x', type: 'x.para', rev: 'v0', at: clock * minute),
      para([token()], id: 'y', rev: 'w0', at: clock * minute),
    ]);
    files.add(first);
    devices = [
      for (var i = 0; i < setup.devices; i++)
        _Open('ABC'[i], first, older: setup.older && i == 0, closed: setup.closed && i.isOdd)
          ..line.saved(null, first, at: 0),
    ];
    for (var step = 0; step < 18; step++) {
      clock += random.nextInt(5) + 1;
      final d = devices[random.nextInt(devices.length)];
      if (setup.outside && random.nextInt(4) == 0) {
        outside(d);
        continue;
      }
      switch (random.nextInt(10)) {
        case < 5:
          act(d);
        case < 8:
          take(d, devices[random.nextInt(devices.length)].file);
        default:
          take(d, files[random.nextInt(files.length)]);
      }
    }
    log.add('--- at rest');
    rest();
    // An older build merges every header as a change.
    if (!setup.older && isLooser(devices.first.page, access)) {
      if (loosened == null) bad('the AI access is looser than the one set last');
      limit('a looser access: $loosened');
    }
    // An older build keeps no line, and its files go over each other.
    if (!setup.older) {
      final held = {for (final d in devices) ..._tokens(d.line.toJson())};
      final nowhere = typed.difference(dropped).difference(held).difference(gone);
      if (nowhere.isNotEmpty) bad('$nowhere is on no device');
    }
    for (var i = 0; i < 6; i++) {
      alone();
    }
  }

  void rest() {
    devices.forEach(save);
    for (var round = 0; round < 60; round++) {
      if ({for (final d in devices) writePage(d.file)}.length == 1 && devices.every((d) => d.saved)) return;
      final file = files.last;
      for (final d in devices) {
        take(d, file);
        save(d);
        if (!identical(files.last, file)) break;
      }
      if (!identical(files.last, file)) continue;
      for (final d in devices) {
        take(d, file);
        save(d);
      }
    }
    bad('it never ends');
  }

  // One person at one device; the others get only the last file.
  void alone() {
    clock += random.nextInt(20) + 1;
    // A choice made in an older build looks like an older version: known.
    final now = [for (final d in devices) if (!d.older) d];
    final d = now[random.nextInt(now.length)];
    log.add('--- ${d.name} alone');
    final before = d.page;
    for (var i = random.nextInt(4); i >= 0; i--) {
      clock++;
      act(d);
    }
    if (setup.outside && random.nextInt(3) == 0) {
      save(d);
      outside(d, latest: true);
    }
    save(d);
    final want = d.file;
    for (final e in devices) {
      if (e == d) continue;
      final known = jsonEncode(e.line.toJson()?['boxes']), aside = [for (final v in e.line.setAside) v.node];
      take(e, want);
      if (e.page.meta.fields.toRaw() != want.meta.fields.toRaw()) bad('${e.name} has another header');
      for (final n in want.nodes.cast<BoxRecord>()) {
        final got = e.page.node(n.id), was = before.node(n.id);
        if (got is BoxRecord && got.conflicts.length <= n.conflicts.length && sameBoxVersion(got, n)) continue;
        if (was is BoxRecord && isEncryptedBox(was) && !isEncryptedBox(n)) {
          limit('made plain and typed in, unseen');
        } else if (was is BoxRecord && ([..._recorded(was), ...aside].any((x) => x.id == n.id && sameBoxContent(x, n)) || (sameBoxContent(was, n) && known.contains('"${n.rev}"')))) {
          // Also when it was made here before, and lost: the same choice has the same
          // revision.
          limit('chosen again after a choice nobody else saw');
        } else {
          bad('${e.name} has ${show(e.page)}');
        }
      }
      save(e);
    }
    rest();
  }
}

void main() {
  const plain = (devices: 2, older: false, closed: false, changes: false, encrypts: false, unsaved: false, doubt: false, outside: false);
  const setups = <String, _Setup>{
    'two devices': plain,
    'two devices, typing not saved yet': (devices: 2, older: false, closed: false, changes: false, encrypts: false, unsaved: true, doubt: false, outside: false),
    'three devices, one with the page closed': (devices: 3, older: false, closed: true, changes: false, encrypts: false, unsaved: false, doubt: false, outside: false),
    'boxes moved and deleted': (devices: 2, older: false, closed: false, changes: true, encrypts: false, unsaved: true, doubt: false, outside: false),
    'boxes encrypted': (devices: 2, older: false, closed: false, changes: false, encrypts: true, unsaved: true, doubt: false, outside: false),
    'three devices, everything': (devices: 3, older: false, closed: true, changes: true, encrypts: true, unsaved: true, doubt: false, outside: false),
    'two devices and an older build': (devices: 3, older: true, closed: false, changes: false, encrypts: false, unsaved: false, doubt: false, outside: false),
    'two devices and an older build, everything': (devices: 3, older: true, closed: true, changes: true, encrypts: true, unsaved: true, doubt: false, outside: false),
    'saves without an answer': (devices: 2, older: false, closed: false, changes: false, encrypts: false, unsaved: false, doubt: true, outside: false),
    'saves without an answer, everything': (devices: 3, older: false, closed: true, changes: true, encrypts: true, unsaved: true, doubt: true, outside: false),
    'two devices, edits by another program': (devices: 2, older: false, closed: false, changes: false, encrypts: false, unsaved: true, doubt: false, outside: true),
    'three devices, edits by another program': (devices: 3, older: false, closed: true, changes: false, encrypts: false, unsaved: true, doubt: false, outside: true),
    'edits by another program, everything': (devices: 3, older: false, closed: true, changes: true, encrypts: true, unsaved: true, doubt: true, outside: true),
  };
  for (final MapEntry(key: name, value: setup) in setups.entries) {
    test('$name: one page at rest, no text in no place, no conflict for one person', () {
      final limits = <String, int>{};
      for (var seed = _from; seed < _from + _seeds; seed++) {
        final run = _Run(seed, setup)..run();
        run.limits.forEach((cause, n) => limits[cause] = (limits[cause] ?? 0) + 1);
      }
      // ignore: avoid_print
      if (const bool.fromEnvironment('LINE_COUNTS')) print('$name: of $_seeds, $limits');
    });
  }
}
