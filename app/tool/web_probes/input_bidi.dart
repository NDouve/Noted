// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Web spike probe tooling (throwaway, spike/web only).
//
// `dart input_bidi.dart SHOTDIR`: Firefox input through WebDriver BiDi
// `input.performActions` (synthetic, through the browser's own input
// pipeline; no IME API exists in BiDi) against localhost:8081.

import 'dart:convert';
import 'dart:io';

import 'browsers.dart';

late Bidi f;
late String shots;

Future<void> pause([int ms = 400]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

Future<void> perform(List<Map<String, dynamic>> sources) =>
    f.send('input.performActions', {'context': f.context, 'actions': sources});

Map<String, dynamic> keys(List<Map<String, String>> acts) => {
  'type': 'key',
  'id': 'kb',
  'actions': acts,
};

const special = {
  'End': '',
  'Home': '',
  'Enter': '',
  'ArrowLeft': '',
  'ArrowRight': '',
  'Backspace': '',
  'Shift': '',
  'Control': '',
};

Future<void> key(String k, {bool ctrl = false, bool shift = false}) {
  final v = special[k] ?? k;
  return perform([
    keys([
      if (ctrl) {'type': 'keyDown', 'value': special['Control']!},
      if (shift) {'type': 'keyDown', 'value': special['Shift']!},
      {'type': 'keyDown', 'value': v},
      {'type': 'keyUp', 'value': v},
      if (shift) {'type': 'keyUp', 'value': special['Shift']!},
      if (ctrl) {'type': 'keyUp', 'value': special['Control']!},
    ]),
  ]);
}

Future<void> typeText(String s) async {
  for (final ch in s.split('')) {
    await key(ch);
    await pause(30);
  }
}

Map<String, dynamic> pointer(String type, List<Map<String, dynamic>> acts) => {
  'type': 'pointer',
  'id': 'p-$type',
  'parameters': {'pointerType': type},
  'actions': acts,
};

Future<void> click(double x, double y, {int count = 1}) => perform([
  pointer('mouse', [
    {
      'type': 'pointerMove',
      'x': x.round(),
      'y': y.round(),
      'origin': 'viewport',
    },
    for (var i = 0; i < count; i++) ...[
      {'type': 'pointerDown', 'button': 0},
      {'type': 'pointerUp', 'button': 0},
    ],
  ]),
]);

Future<void> drag(
  String type,
  double x0,
  double y0,
  double dx,
  double Function(int) dy,
  int n, {
  double Function(int)? pressure,
}) => perform([
  pointer(type, [
    {
      'type': 'pointerMove',
      'x': x0.round(),
      'y': y0.round(),
      'origin': 'viewport',
    },
    {
      'type': 'pointerDown',
      'button': 0,
      if (pressure != null) 'pressure': pressure(0),
    },
    for (var i = 1; i <= n; i++)
      {
        'type': 'pointerMove',
        'x': (x0 + i * dx).round(),
        'y': (y0 + dy(i)).round(),
        'origin': 'viewport',
        'duration': 15,
        if (pressure != null) 'pressure': pressure(i),
      },
    {'type': 'pointerUp', 'button': 0},
  ]),
]);

Future<Map<String, dynamic>> dump() async {
  final raw = await f.eval('__notedDump()') as String;
  final nodes = jsonDecode(raw) as List;
  final notes = <dynamic>[];
  final strokes = <String>[];
  for (final n in nodes) {
    final t = n['noted']['type'];
    final data = n['noted']['data'];
    if (t == 'noted.note') {
      notes.add([
        for (final p in data['document']['children'] as List)
          p['data']['delta'],
      ]);
    } else if (t == 'noted.drawing') {
      for (final s in data['strokes'] as List) {
        final pts = s['pts'] as List;
        strokes.add(
          '{id:${s['id']}, pressure:${s['pressure']}, npts:${pts.length ~/ 4}, '
          'pressures:${[for (var i = 2; i < pts.length; i += 4) pts[i]].take(8).toList()}}',
        );
      }
    }
  }
  return {'notes': notes, 'strokes': strokes};
}

Future<void> report(String step) async {
  await pause(1200);
  final d = await dump();
  stdout.writeln('--- $step');
  stdout.writeln(jsonEncode(d['notes']));
  stdout.writeln('strokes: ${(d['strokes'] as List).length}');
  await f.screenshot('$shots\\firefox-${step.split(' ').first}.png');
}

Future<void> main(List<String> a) async {
  shots = a[0];
  final b = await Browser.launch(
    'firefox',
    'http://localhost:8081/',
    port: 9335,
  );
  try {
    f = await Bidi.connect(9335);
    await pause(10000);
    stdout.writeln('UA: ${await f.eval('navigator.userAgent')}');
    stdout.writeln('has __notedDump: ${await f.eval('typeof __notedDump')}');
    await f.screenshot('$shots\\firefox-00-load.png');

    await click(300, 118);
    await pause();
    await key('End');
    await typeText(' Typed by BiDi.');
    await report('01-typing');

    await key('Enter');
    await typeText('bold me');
    await perform([
      keys([
        {'type': 'keyDown', 'value': special['Shift']!},
        for (var i = 0; i < 7; i++) ...[
          {'type': 'keyDown', 'value': special['ArrowLeft']!},
          {'type': 'keyUp', 'value': special['ArrowLeft']!},
        ],
        {'type': 'keyUp', 'value': special['Shift']!},
      ]),
    ]);
    await pause();
    await f.screenshot('$shots\\firefox-02a-selected.png');
    await key('b', ctrl: true);
    await pause();
    await key('ArrowRight');
    await typeText(' and plain');
    await report('02-bold-shortcut');

    await key('Home');
    await typeText('Q');
    await key('End');
    await typeText('Z');
    await report('02c-home-end');

    await key('z', ctrl: true);
    await report('03-undo');
    await key('y', ctrl: true);
    await report('04-redo');

    // Paste: the page writes the clipboard (after the clicks above, a user
    // gesture is active), then Ctrl+V.
    stdout.writeln(
      'clipboard write: ${await f.eval("navigator.clipboard.writeText('PASTED-FROM-CLIPBOARD').then(()=>'ok',e=>String(e))")}',
    );
    await key('Enter');
    await key('v', ctrl: true);
    await report('05-paste-ctrl-v');

    // Synthetic DOM composition events on the focused element: NOT the
    // browser's IME (BiDi has none), shown only to see if Flutter's input
    // listeners react.
    final ime = await f.eval('''(() => {
      const el = document.activeElement;
      if (!el) return 'no active element';
      const desc = el.tagName + '#' + (el.className||'');
      el.dispatchEvent(new CompositionEvent('compositionstart', {data: '', bubbles: true}));
      el.dispatchEvent(new CompositionEvent('compositionupdate', {data: 'にほ', bubbles: true}));
      return desc;
    })()''');
    stdout.writeln('synthetic composition target: $ime');
    await report('07-synthetic-composition');

    await click(700, 500);
    await pause();
    Future<void> synthetic(
      String type,
      double x0,
      double y0,
      double dx,
      int n,
    ) => f
        .eval('''(async () => {
          const t = document.elementFromPoint($x0, $y0);
          const ev = (name, x, y, p) => t.dispatchEvent(new PointerEvent(name, {
            pointerType: '$type', pointerId: 7, isPrimary: true, bubbles: true,
            cancelable: true, composed: true, clientX: x, clientY: y,
            pressure: p, button: 0, buttons: name === 'pointerup' ? 0 : 1,
          }));
          ev('pointerdown', $x0, $y0, 0.2);
          for (let i = 1; i <= $n; i++) {
            ev('pointermove', $x0 + i * $dx, $y0 + 30 * (i % 6 < 3 ? i % 6 : 6 - i % 6), 0.1 + i * 0.04);
            await new Promise(r => setTimeout(r, 15));
          }
          ev('pointerup', $x0 + $n * $dx, $y0, 0);
          return t.tagName;
        })()''')
        .then((v) => stdout.writeln('synthetic $type target: $v'));
    try {
      await drag(
        'pen',
        600,
        400,
        8,
        (i) => 30.0 * (i % 6 < 3 ? i % 6 : 6 - i % 6),
        20,
        pressure: (i) => 0.1 + i * 0.04,
      );
    } catch (e) {
      stdout.writeln('BiDi pen: $e');
      await synthetic('pen', 600, 400, 8, 20);
    }
    await report('10-pen-stroke');

    await click(73, 26);
    await pause();
    await drag('mouse', 300, 400, 10, (i) => (i % 4) * 15.0, 15);
    await report('11-mouse-with-pen-tool');

    try {
      await drag('touch', 300, 550, 10, (i) => (i % 3) * 20.0, 15);
    } catch (e) {
      stdout.writeln('BiDi touch: $e');
      await synthetic('touch', 300, 550, 10, 15);
    }
    await report('12-touch-with-pen-tool');
    final d = await dump();
    for (final s in d['strokes'] as List) {
      stdout.writeln('  $s');
    }
  } finally {
    await b.kill();
  }
}
