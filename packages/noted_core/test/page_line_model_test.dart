// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Models of two and three devices that keep one page through a file, with
// PageLine: they type, get each other's files late or in the wrong order, get
// older files back, settle conflicts and write to the page while it is closed.
// Once nobody does anything they all hold one page, and PageLine loses no text
// that today's merge of the same three pages keeps. Text no page holds any more
// is in the line of a device, or set aside there, and what is set aside changes
// no merge.

import 'dart:convert';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core.dart';
import 'package:noted_core/src/merge/merge_rules.dart' as rules;

import 'support/line_support.dart';

// Runs for each set-up; more with --dart-define=LINE_SEEDS=20000.
const _seeds = int.fromEnvironment('LINE_SEEDS', defaultValue: 60);

typedef _Setup = ({int devices, bool putBack, bool closed, bool settles, bool twice, int skew, String type});

class _Run {
  _Run(this.seed, this.setup, {required this.lines}) : r = Random(seed);

  final int seed;
  final _Setup setup;

  // Without: the merge of before, mergePage alone.
  final bool lines;
  final Random r;
  final codecs = CodecRegistry()..register(const ParagraphCodec());
  final files = <NotedPage>[];
  final log = <String>[];
  var clock = 100;
  var _tokens = 0, _revs = 0;

  // What was typed, and what someone dropped by settling a conflict.
  final typed = <String>{'a'}, dropped = <String>{};

  // Text a merge lost that mergePage of the same pages keeps.
  final lostHere = <String>[];

  static Set<String> _all(NotedPage p) => {for (final t in texts(p)) ...t};

  String show(NotedPage p) => '${texts(p)}${boxOf(p).rev}';

  late final List<_Open> devices;

  BoxRecord edit(BoxRecord b, int skew) {
    final t = 't${_tokens++}';
    typed.add(t);
    return edited(b, [...linesOf(b), t], rev: 'e${_revs++}', at: (clock + skew) * minute);
  }

  void save(_Open d) {
    if (writePage(d.page) == writePage(d.file)) return;
    _change(d, () => d.line.saved(d.file, d.page, at: clock * minute));
    d.file = d.page = reread(d.page);
    files.add(d.file);
  }

  void take(_Open d, NotedPage file) {
    if (writePage(file) == writePage(d.file)) return;
    final before = '${d.name}: b=${show(d.file)} m=${show(d.page)} t=${show(file)}';
    final plain = mergePage(d.file, d.page, file, codecs, theirsTime: 7).page;
    if (!lines) {
      d.file = file;
      d.page = plain;
      log.add('$before => ${show(d.page)}');
      return save(d);
    }
    final line = d.line;
    final known = {
      for (final x in ((line.toJson()?['boxes'] as Map?)?['b'] as Map?)?['past'] as List? ?? const [])
        '${(x as Map)['rev']}',
    };
    // Closed: the page kept is base and mine; open: the file and the screen.
    final closed = d.closed && line.newest != null;
    final m = closed
        ? line.repair(file, codecs, fileTime: 7)!
        : line.merge(d.file, d.page, file, codecs, theirsTime: 7);
    expect(m.lost, isNull, reason: '$seed ${log.join('\n')}\n$before');
    // The same without what is set aside, and with the very versions merged set
    // aside too.
    final others = line.newest == null
        ? const <PageLine>[]
        : [
            if (line.setAside.isNotEmpty) _with(line, const []),
            _with(line, {for (final p in [file, d.page, d.file]) boxOf(p).withoutConflicts()}),
          ];
    for (final other in others) {
      final same = closed
          ? other.repair(file, codecs, fileTime: 7)!
          : other.merge(d.file, d.page, file, codecs, theirsTime: 7);
      expect(writePage(same.page), writePage(m.page), reason: '$seed $before');
      expect(same.conflictedIds, m.conflictedIds);
      expect(same.lost, isNull);
      other.took(same, at: clock * minute, written: closed);
    }
    log.add('$before => ${show(m.page)}');
    final got = _all(m.page), today = _all(plain);
    final gone = {
      ..._all(d.page).intersection(today).difference(got),
      // An older version of a line is text the newer one was made from.
      if (!known.contains(boxOf(file).rev)) ..._all(file).intersection(today).difference(got),
    };
    gone.removeAll(dropped);
    if (gone.isNotEmpty) lostHere.add('$gone: ${log.last}');
    _change(d, () => line.took(m, at: clock * minute, written: closed));
    for (final other in others) {
      expect(jsonEncode(_bareJson(other)), jsonEncode(_bareJson(line)), reason: '$seed $before');
    }
    d.file = file;
    d.page = m.page;
    if (closed) {
      if (m.differs) files.add(d.file = d.page = reread(m.page));
    } else {
      save(d);
    }
  }

  // The versions [line] holds besides its page's, as text by version, and how
  // many of them are the line's and how many set aside.
  static (Map<String, Set<String>>, int, int) _kept(PageLine line) {
    final past = [
      for (final x in (((line.toJson()?['boxes'] as Map?)?['b'] as Map?)?['past'] as List?) ?? const [])
        if ((x as Map)['node'] case final String node) readNode(RawJson.parse(node), fallbackId: '') as BoxRecord,
    ];
    final aside = [for (final x in line.setAside) x.node];
    return ({for (final b in [...past, ...aside]) '${b.rev} ${b.data!.text}': linesOf(b).toSet()}, past.length, aside.length);
  }

  // The text the devices still hold in their lines.
  Set<String> held() => {for (final d in devices) for (final t in _kept(d.line).$1.values) ...t};

  // Text of versions that went because the box had as many as are kept.
  final byLimit = <String>{};

  // Does [change] to [d]'s line. A version kept there leaves only for the page
  // or for the limit.
  void _change(_Open d, void Function() change) {
    final (before, _, _) = _kept(d.line);
    change();
    final (after, past, aside) = _kept(d.line);
    final page = d.line.newest;
    final onPage = {
      if (page != null)
        for (final b in [
          boxOf(page),
          for (final c in boxOf(page).conflicts)
            if (c.node case final node?) readNode(node, fallbackId: '') as BoxRecord,
        ])
          '${b.rev} ${b.data!.text}',
    };
    for (final MapEntry(key: k, value: t) in before.entries) {
      if (after.containsKey(k) || onPage.contains(k)) continue;
      expect([past, aside], contains(PageLine.bytesLimit), reason: 'seed $seed: $k left ${d.name}:\n${log.join('\n')}');
      byLimit.addAll(t);
    }
  }

  // [line] with [aside] set aside in place of what is.
  static PageLine _with(PageLine line, Iterable<BoxRecord> aside) => PageLine.tryRead({
    ..._bareJson(line)!,
    'aside': {
      'b': [
        for (final (rev, data) in {for (final b in aside) (b.rev, b.data!.text)})
          {
            'rev': rev,
            'hash': rules.contentHash(aside.firstWhere((b) => b.rev == rev && b.data!.text == data)),
            'replaced': 1,
            'node': aside.firstWhere((b) => b.rev == rev && b.data!.text == data).toRaw().text,
          },
      ],
    },
  })!;
  static Map<String, Object?>? _bareJson(PageLine line) => line.toJson()?..remove('aside');

  // The text lost at the end, or null when the devices never came to rest.
  Set<String>? run() {
    final first = pageOf([para(['a'], type: setup.type, rev: 'v0', at: clock * minute)]);
    files.add(first);
    devices = [
      for (var i = 0; i < setup.devices; i++)
        _Open('D$i', first, closed: setup.closed && i.isOdd, skew: setup.skew == 0 ? 0 : r.nextInt(setup.skew)),
    ];
    if (lines) {
      for (final d in devices) {
        d.line.saved(null, first, at: 0);
      }
    }
    for (var step = 0; step < 14; step++) {
      clock += r.nextInt(5) + 4;
      final d = devices[r.nextInt(devices.length)];
      switch (r.nextInt(10)) {
        case < 3:
          var b = edit(boxOf(d.page), d.skew);
          if (setup.twice && r.nextInt(3) == 0) b = edit(b, d.skew);
          d.page = d.page.replaceNode(b);
          log.add('${d.name} types ${show(d.page)}');
          save(d);
        case < 6:
          take(d, devices[r.nextInt(devices.length)].file);
        case 6 when setup.putBack:
          log.add('put back');
          take(d, files[r.nextInt(files.length)]);
        case 7 when setup.settles && boxOf(d.page).isConflicted:
          final box = boxOf(d.page), was = _all(d.page);
          final settle = r.nextBool() ? keepOther : keepMine;
          d.page = settle(d.page, 'b', conflict: box.conflicts[r.nextInt(box.conflicts.length)]);
          dropped.addAll(was.difference(_all(d.page)));
          log.add('${d.name} settles ${show(d.page)}');
          save(d);
        case 8 when setup.closed:
          final from = files[r.nextInt(files.length)];
          final to = reread(from.replaceNode(edit(boxOf(from), d.skew)));
          log.add('${d.name} writes ${show(to)} from ${show(from)}');
          if (lines) _change(d, () => d.line.wrote(from, to, at: clock * minute));
          files.add(to);
          take(d, to);
      }
    }
    log.add('---');
    for (var round = 0; round < 60; round++) {
      if ({for (final d in devices) writePage(d.file)}.length == 1) {
        return typed.difference(_all(devices.first.file)).difference(dropped);
      }
      final file = files.last;
      for (final d in devices) {
        take(d, file);
        if (!identical(files.last, file)) break;
      }
      if (identical(files.last, file)) {
        for (final d in devices) {
          take(d, file);
        }
      }
    }
    return null;
  }
}

class _Open {
  _Open(this.name, this.file, {required this.closed, required this.skew}) : page = file;
  final String name;
  final bool closed;
  final int skew;
  NotedPage file;
  NotedPage page;
  final line = PageLine();
}

void main() {
  const setups = <String, (int, bool, bool, bool)>{
    'one device, everything': (1, true, true, true),
    'two devices': (2, false, false, false),
    'two devices, older files put back': (2, true, false, false),
    'two devices, conflicts settled': (2, false, false, true),
    'two devices, writes to the closed page': (2, false, true, false),
    'two devices, everything': (2, true, true, true),
    'three devices, everything': (3, true, true, true),
  };
  for (final type in ['x.none', 'x.para']) {
    for (final MapEntry(key: name, value: (devices, putBack, closed, settles)) in setups.entries) {
      for (final (twice, skew) in [(false, 0), (true, 4)]) {
        test('$name, $type${twice ? ', two edits a save, clocks apart' : ''}: at rest, nothing lost', () {
          final setup = (
            devices: devices, putBack: putBack, closed: closed, settles: settles, twice: twice, skew: skew, type: type, //
          );
          var lost = 0, before = 0, byLimit = 0;
          for (var seed = 0; seed < _seeds; seed++) {
            final run = _Run(seed, setup, lines: true);
            final gone = run.run();
            expect(gone, isNotNull, reason: 'seed $seed never came to rest:\n${run.log.join('\n')}');
            expect(run.lostHere, isEmpty, reason: 'seed $seed:\n${run.log.join('\n')}');
            if (gone!.isNotEmpty) lost++;
            final untraced = gone.difference(run.held());
            if (untraced.isNotEmpty) byLimit++;
            expect(untraced.difference(run.byLimit), isEmpty, reason: 'seed $seed, without a trace:\n${run.log.join('\n')}');
            if (_Run(seed, setup, lines: false).run()?.isNotEmpty ?? true) before++;
          }
          // Files that overwrite each other lose text either way (a cloud that
          // keeps the last), but in fewer runs than before.
          printOnFailure('runs that lost text: $lost, before $before');
          expect(lost, lessThan(before));
          // ignore: avoid_print
          if (const bool.fromEnvironment('LINE_COUNTS')) print('$name $type $twice: $lost of $_seeds, before $before, by the limits $byLimit');
        });
      }
    }
  }

  // Each device works offline from the same page, and the two swap whole files
  // until neither has anything to save.
  test('two devices that edit offline and swap whole files: it ends', () {
    for (final type in ['x.none', 'x.para']) {
      for (final edits in [1, 2, 3]) {
        final first = pageOf([para(['a'], type: type, rev: 'v0', at: 0)]);
        final a = Device(first), b = Device(first, name: 'B');
        for (final d in [a, b]) {
          d.save();
          for (var i = 0; i < edits; i++) {
            d.saved('${d.name}$i');
          }
        }
        var swaps = 0, saves = 0;
        do {
          final fa = a.file, fb = b.file;
          a.take(fb);
          b.take(fa);
          saves = 0;
          for (final d in [a, b]) {
            if (writePage(d.page) != writePage(d.file)) saves++;
            d.save();
          }
          expect(++swaps, lessThanOrEqualTo(4), reason: '$type $edits');
        } while (saves > 0);
        // One edit names the version both know; of several only the last file is
        // left, as before.
        if (edits == 1) {
          for (final d in [a, b]) {
            expect({for (final t in texts(d.page)) ...t}, {'a', 'A0', 'B0'}, reason: type);
          }
        }
        // The cloud keeps one of the two. It may be one that this device had before:
        // then both texts stay, and the other device follows.
        a.take(b.file);
        b.take(a.save());
        expect(writePage(b.page), writePage(a.file));
      }
    }
  });
}
