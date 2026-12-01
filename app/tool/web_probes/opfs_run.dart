// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Web spike probe tooling (throwaway, spike/web only).
//
// `dart opfs_run.dart BROWSER STEP [ARGS]` drives opfs/index.html on
// localhost:8081 (see serve.dart; POST /log writes LOGFILE). Steps:
// features, semantics, wsem, race, tabs, persist, quota, killwrite MODE,
// killswap.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'browsers.dart';

late String browserName;
late File logFile;
int logPos = 0;
const base = 'http://localhost:8081/probe/index.html';
int runCounter = 0;
final stamp = DateTime.now().millisecondsSinceEpoch % 100000;

String profileFor(String b) =>
    '${Directory.systemTemp.path}\\noted-probe-$b-opfs';

/// Reads the log lines of run [r] appended since the last call.
final pending = <Map<String, dynamic>>[];

/// Lines of run [r] not yet handed out (other runs' lines stay queued).
List<Map<String, dynamic>> newLines(String r) {
  pending.addAll(readNew());
  final mine = [
    for (final l in pending)
      if (l['r'] == r) l,
  ];
  pending.removeWhere((l) => l['r'] == r);
  return mine;
}

/// Puts lines back at the front of the queue.
void giveBack(List<Map<String, dynamic>> lines) => pending.insertAll(0, lines);

List<Map<String, dynamic>> newAll() {
  pending.addAll(readNew());
  final all = List.of(pending);
  pending.clear();
  return all;
}

List<Map<String, dynamic>> readNew() {
  final raf = logFile.openSync();
  raf.setPositionSync(logPos);
  final bytes = raf.readSync(raf.lengthSync() - logPos);
  raf.closeSync();
  // Only whole lines.
  final text = utf8.decode(bytes, allowMalformed: true);
  final end = text.lastIndexOf('\n');
  if (end < 0) return [];
  logPos += utf8.encode(text.substring(0, end + 1)).length;
  final out = <Map<String, dynamic>>[];
  for (final line in text.substring(0, end).split('\n')) {
    final i = line.indexOf(' ');
    try {
      final j = jsonDecode(line.substring(i + 1)) as Map<String, dynamic>;
      out.add(j);
    } catch (_) {}
  }
  return out;
}

Future<Browser> launch(
  String test, {
  String mode = '',
  String r = '',
  String extra = '',
}) {
  final url = '$base?t=$test&m=$mode&r=$r$extra';
  return Browser.launch(
    browserName,
    url,
    port: 9400 + Random().nextInt(300),
    profileDir: profileFor(browserName),
  );
}

/// Runs until [done] returns true for the run's lines, or [secs] pass.
Future<List<Map<String, dynamic>>> collect(
  String r,
  bool Function(Map<String, dynamic>) done, {
  int secs = 120,
  void Function(Map<String, dynamic>)? onLine,
}) async {
  final all = <Map<String, dynamic>>[];
  final sw = Stopwatch()..start();
  while (sw.elapsed.inSeconds < secs) {
    final batch = newLines(r);
    for (var i = 0; i < batch.length; i++) {
      final l = batch[i];
      all.add(l);
      onLine?.call(l);
      if (done(l)) {
        giveBack(batch.sublist(i + 1));
        return all;
      }
    }
    await Future<void>.delayed(const Duration(milliseconds: 3));
  }
  all.add({'ev': 'DRIVER-TIMEOUT'});
  return all;
}

bool isEnd(Map<String, dynamic> l) => l['ev'] == 'end' || l['ev'] == 'fatal';

String show(
  List<Map<String, dynamic>> lines, {
  Set<String> skip = const {'start', 'end'},
}) {
  final b = StringBuffer();
  for (final l in lines) {
    if (skip.contains(l['ev'])) continue;
    final m = Map.of(l)
      ..remove('r')
      ..remove('t');
    b.writeln(jsonEncode(m));
  }
  return b.toString();
}

Future<List<Map<String, dynamic>>> simple(
  String test, {
  String extra = '',
  int secs = 120,
  bool Function(Map<String, dynamic>)? until,
}) async {
  final r = '$test-${stamp}-${runCounter++}';
  newLines(r);
  final b = await launch(test, r: r, extra: extra);
  try {
    return await collect(r, until ?? isEnd, secs: secs);
  } finally {
    await b.kill();
  }
}

Future<void> setupTarget() async {
  final r = 'setup-$stamp-${runCounter++}';
  final b = await launch('setup', r: r);
  final ls = await collect(r, isEnd, secs: 60);
  await Future<void>.delayed(const Duration(milliseconds: 500));
  await b.kill();
  if (!ls.any((l) => l['ev'] == 'setup-done'))
    stdout.writeln('SETUP FAILED: ${show(ls)}');
}

/// Summarises a verify line.
String verdict(Map<String, dynamic> l, {int? fullNew}) {
  final o = l['out'] as Map<String, dynamic>;
  if (o['target'] != null)
    return 'TARGET MISSING (${o['target']}) listing=${o['listing']}';
  final runs = (o['runs'] as List)
      .map((e) => '0x${(e[0] as int).toRadixString(16)}x${e[1]}')
      .toList();
  final String kind;
  final rs = o['runs'] as List;
  if (rs.length == 1 && rs[0][0] == 0x41) {
    kind = 'OLD bytes, complete';
  } else if (rs.length == 1 && rs[0][0] == 0x42) {
    kind = fullNew == null || o['size'] == fullNew
        ? 'NEW bytes, complete'
        : 'PARTIAL NEW: a prefix of the new bytes (${o['size']} of $fullNew), old bytes gone = TORN';
  } else if (rs.length == 1) {
    kind = 'uniform other (0x${(rs[0][0] as int).toRadixString(16)})';
  } else {
    kind = 'TORN/MIXED';
  }
  return '$kind size=${o['size']} runs=$runs${o['manyRuns'] == true ? '+' : ''} listing=${o['listing']}';
}

Future<void> killWrite(String mode) async {
  final points = <(String, int)>[
    ('early', 3),
    ('mid', 64),
    ('late', 120),
    ('closing', -1),
  ];
  for (final (label, chunk) in points) {
    await setupTarget();
    final r = 'kw-$mode-$label-$stamp-${runCounter++}';
    final b = await launch('killwrite', mode: mode, r: r);
    var last = -2;
    var sawClosing = false;
    final ls = await collect(r, (l) {
      if (l['ev'] == 'chunk') last = l['i'] as int;
      if (l['ev'] == 'closing') sawClosing = true;
      if (chunk >= 0 && last >= chunk) return true;
      if (chunk < 0 && sawClosing) return true;
      return l['ev'] == 'closed' ||
          l['ev'] == 'fatal' ||
          l['ev'] == 'move-error';
    }, secs: 120);
    await b.kill();
    final reason = ls.last['ev'];
    final v = await verifyRun(fullNew: 134217728);
    stdout.writeln(
      '[$browserName kill:$mode @$label] last chunk logged=$last stopOn=$reason closing=$sawClosing -> $v',
    );
  }
}

Future<String> verifyRun({int? fullNew}) async {
  final r = 'verify-$stamp-${runCounter++}';
  final b = await launch('verify', r: r);
  final ls = await collect(r, isEnd, secs: 120);
  await b.kill();
  final v = ls.where((l) => l['ev'] == 'verify');
  return v.isEmpty
      ? 'NO VERIFY: ${show(ls)}'
      : verdict(v.first, fullNew: fullNew);
}

Future<void> killSwap(String mode, int trials, int seed) async {
  await setupTarget();
  final rnd = Random(seed);
  for (var trial = 1; trial <= trials; trial++) {
    final r = 'ks-$stamp-${runCounter++}';
    final b = await launch('killwrite', mode: mode, r: r);
    final delay = 300 + rnd.nextInt(1500);
    var lastMoving = 0, lastMoved = 0;
    var firstSeen = false;
    final sw = Stopwatch();
    String? stop;
    final ls = await collect(r, (l) {
      if (l['ev'] == 'moving') {
        lastMoving = l['i'] as int;
        if (!firstSeen) {
          firstSeen = true;
          sw.start();
        }
      }
      if (l['ev'] == 'moved') lastMoved = l['i'] as int;
      if (l['ev'] == 'move-error') {
        stop = 'move-error ${l['e']}';
        return true;
      }
      if (l['ev'] == 'done' || l['ev'] == 'fatal') {
        stop = l['ev'] as String;
        return true;
      }
      return firstSeen && sw.elapsedMilliseconds >= delay;
    }, secs: 60);
    final killedAfter = sw.elapsedMilliseconds;
    await b.kill();
    final v = await verifyRun();
    stdout.writeln(
      '[$browserName $mode trial $trial] killed $killedAfter ms after first move'
      ' (logged: moving=$lastMoving moved=$lastMoved ${stop ?? ''}) -> $v',
    );
    if (ls.any((l) => l['ev'] == 'move-error')) break;
  }
}

Future<void> tabsStep() async {
  final ra = 'tabs-$stamp-${runCounter++}';
  newLines(ra);
  final a = await launch('tabs', r: ra, extra: '&role=a');
  try {
    final pre = await collect(
      ra,
      (l) => l['ev'] == 'a-ready' || l['ev'] == 'fatal',
      secs: 60,
    );
    stdout.writeln(show(pre));
    final rb = '$ra-b';
    final urlB = '$base?t=tabs&m=&r=$rb&role=b';
    if (browserName == 'firefox') {
      final f = await Bidi.connect(a.port);
      final c = await f.send('browsingContext.create', {'type': 'tab'});
      await f.send('browsingContext.navigate', {
        'context': c['context'],
        'url': urlB,
        'wait': 'none',
      });
    } else {
      final cl = HttpClient();
      final req = await cl.putUrl(
        Uri.parse(
          'http://127.0.0.1:${a.port}/json/new?${Uri.encodeComponent(urlB)}',
        ),
      );
      await (await req.close()).drain<void>();
      cl.close();
    }
    // The B tab's results and A's remaining lines.
    final both = <Map<String, dynamic>>[];
    final sw = Stopwatch()..start();
    var doneA = false, doneB = false;
    while (sw.elapsed.inSeconds < 40 && !(doneA && doneB)) {
      for (final l in newAll()) {
        if (l['r'] == ra) {
          both.add(l);
          if (l['ev'] == 'a-done' || l['ev'] == 'fatal') doneA = true;
        } else if (l['r'] == rb) {
          both.add(Map.of(l)..['tab'] = 'B');
          if (l['ev'] == 'end' || l['ev'] == 'fatal') doneB = true;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    stdout.writeln(show(both));
  } finally {
    await a.kill();
  }
}

Future<void> persistStep() async {
  final r = 'persist-$stamp-${runCounter++}';
  newLines(r);
  final b = await launch('persist', r: r);
  try {
    final ls = await collect(
      r,
      (l) => l['ev'] == 'persist-ready' || l['ev'] == 'fatal',
      secs: 60,
    );
    stdout.writeln(show(ls));
    // A real click (user activation) on the page's button.
    await Future<void>.delayed(const Duration(seconds: 1));
    if (browserName == 'firefox') {
      final f = await Bidi.connect(b.port);
      await f.send('input.performActions', {
        'context': f.context,
        'actions': [
          {
            'type': 'pointer',
            'id': 'm',
            'parameters': {'pointerType': 'mouse'},
            'actions': [
              {'type': 'pointerMove', 'x': 40, 'y': 25, 'origin': 'viewport'},
              {'type': 'pointerDown', 'button': 0},
              {'type': 'pointerUp', 'button': 0},
            ],
          },
        ],
      });
    } else {
      final c = await Cdp.connect(b.port, urlContains: 'localhost');
      for (final t in ['mousePressed', 'mouseReleased']) {
        await c.send('Input.dispatchMouseEvent', {
          'type': t,
          'x': 40,
          'y': 25,
          'button': 'left',
          'clickCount': 1,
        });
      }
    }
    final after = await collect(
      r,
      (l) => l['ev'] == 'persist-click' || l['ev'] == 'fatal',
      secs: 40,
    );
    stdout.writeln(show(after));
  } finally {
    await b.kill();
  }
}

const origin = 'http://localhost:8081';

/// Quota exceeded: Chrome and Edge through Storage.overrideQuotaForOrigin,
/// Firefox through a pref in the throwaway profile.
Future<void> quotaStep(int quotaMb, int writeMb) async {
  final r = 'quota-$stamp-${runCounter++}';
  newLines(r);
  final url = '$base?t=quota&m=&r=$r&mb=$writeMb';
  if (browserName == 'firefox') {
    final dir = Directory(profileFor('firefox'));
    dir.createSync(recursive: true);
    File('${dir.path}/user.js').writeAsStringSync(
      'user_pref("dom.quotaManager.temporaryStorage.fixedLimit", ${quotaMb * 1024});\n',
    );
    final b = await launch('quota', r: r, extra: '&mb=$writeMb');
    try {
      stdout.write(show(await collect(r, isEnd, secs: 180)));
    } finally {
      await b.kill();
      File('${dir.path}/user.js').deleteSync();
    }
    return;
  }
  final b = await Browser.launch(
    browserName,
    'about:blank',
    port: 9400 + Random().nextInt(300),
    profileDir: profileFor(browserName),
  );
  try {
    final c = await Cdp.connect(b.port);
    await c.send('Storage.overrideQuotaForOrigin', {
      'origin': origin,
      'quotaSize': quotaMb * 1024 * 1024,
    });
    await c.send('Page.navigate', {'url': url});
    stdout.write(show(await collect(r, isEnd, secs: 180)));
    final u = await c.send('Storage.getUsageAndQuota', {'origin': origin});
    stdout.writeln('Storage.getUsageAndQuota after: ${jsonEncode(u)}');
  } finally {
    await b.kill();
  }
}

/// What "clear site data" (the stand-in for eviction) does to OPFS.
Future<void> clearStep() async {
  await setupTarget();
  if (browserName == 'firefox') {
    final dir = Directory('${profileFor('firefox')}/storage/default');
    final hits = dir.existsSync()
        ? dir.listSync().where((e) => e.path.contains('localhost')).toList()
        : <FileSystemEntity>[];
    stdout.writeln(
      'origin storage folders in the profile: ${hits.map((e) => e.path.split(RegExp(r'[\\/]')).last).toList()}',
    );
    for (final h in hits) {
      h.deleteSync(recursive: true);
    }
    stdout.writeln(
      'deleted them with the browser closed (what an eviction does to an origin); verify: ${await verifyRun()}',
    );
    return;
  }
  final r = 'clear-$stamp-${runCounter++}';
  final b = await launch('persist', r: r);
  try {
    final c = await Cdp.connect(b.port, urlContains: 'localhost');
    await Future<void>.delayed(const Duration(seconds: 2));
    final u0 = await c.send('Storage.getUsageAndQuota', {'origin': origin});
    stdout.writeln('before clear: ${jsonEncode(u0)}');
    await c.send('Storage.clearDataForOrigin', {
      'origin': origin,
      'storageTypes': 'all',
    });
    final u1 = await c.send('Storage.getUsageAndQuota', {'origin': origin});
    stdout.writeln('after clear: ${jsonEncode(u1)}');
  } finally {
    await b.kill();
  }
  stdout.writeln('verify after clear: ${await verifyRun()}');
}

Future<void> main(List<String> args) async {
  browserName = args[0];
  // The file serve.dart appends to (its second argument), in PROBE_LOG.
  logFile = File(Platform.environment['PROBE_LOG']!);
  logPos = logFile.existsSync() ? logFile.lengthSync() : 0;
  switch (args[1]) {
    case 'features':
    case 'semantics':
    case 'race':
      stdout.write(show(await simple(args[1])));
    case 'wsem':
      stdout.write(show(await simple('workerSemantics')));
    case 'tabs':
      await tabsStep();
    case 'persist':
      await persistStep();
    case 'quota':
      await quotaStep(int.parse(args[2]), int.parse(args[3]));
    case 'clear':
      await clearStep();
    case 'killwrite':
      await killWrite(args[2]);
    case 'killswap':
      await killSwap(
        args[2],
        args.length > 3 ? int.parse(args[3]) : 8,
        args.length > 4 ? int.parse(args[4]) : 7,
      );
  }
}
