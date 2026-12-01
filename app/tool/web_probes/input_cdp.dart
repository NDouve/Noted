// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Web spike probe tooling (throwaway, spike/web only).
//
// `dart input_cdp.dart chrome|edge SHOTDIR`: real-browser input through the
// DevTools Protocol (synthetic: dispatched into the browser's input pipeline,
// not from hardware) against the spike's page on localhost:8081.

import 'dart:convert';
import 'dart:io';

import 'browsers.dart';

late Cdp c;
late String shots;
late String name;

Future<void> pause([int ms = 400]) =>
    Future<void>.delayed(Duration(milliseconds: ms));

Future<void> mouse(
  String type,
  double x,
  double y, {
  String button = 'left',
  int clickCount = 1,
  String pointerType = 'mouse',
  double force = 0,
  int modifiers = 0,
}) => c.send('Input.dispatchMouseEvent', {
  'type': type,
  'x': x,
  'y': y,
  'button': type == 'mouseMoved' ? 'none' : button,
  'buttons': type == 'mouseReleased' ? 0 : 1,
  'clickCount': type == 'mouseMoved' ? 0 : clickCount,
  'pointerType': pointerType,
  'force': force,
  'modifiers': modifiers,
});

Future<void> click(double x, double y, {int count = 1}) async {
  await mouse('mouseMoved', x, y);
  for (var i = 1; i <= count; i++) {
    await mouse('mousePressed', x, y, clickCount: i);
    await mouse('mouseReleased', x, y, clickCount: i);
  }
}

// Virtual key codes for the keys used.
const vk = {
  'End': 35,
  'Home': 36,
  'ArrowUp': 38,
  'ArrowDown': 40,
  'Enter': 13,
  'Backspace': 8,
  'ArrowLeft': 37,
  'ArrowRight': 39,
  'Escape': 27,
  'Tab': 9,
  'Delete': 46,
};

Future<void> key(
  String k, {
  int modifiers = 0,
  String? code,
  String? text,
}) async {
  // Modifier keys are pressed as keys of their own first, as a keyboard sends
  // them: Flutter tracks them from key events, not from the modifiers field.
  const mods = [
    (1, 'Alt', 'AltLeft', 18),
    (2, 'Control', 'ControlLeft', 17),
    (8, 'Shift', 'ShiftLeft', 16),
  ];
  var held = 0;
  for (final (bit, mk, mc, mv) in mods) {
    if (modifiers & bit == 0) continue;
    held |= bit;
    await c.send('Input.dispatchKeyEvent', {
      'type': 'rawKeyDown',
      'key': mk,
      'code': mc,
      'windowsVirtualKeyCode': mv,
      'modifiers': held,
    });
  }
  await _key(k, modifiers: modifiers, code: code, text: text);
  for (final (bit, mk, mc, mv) in mods.reversed) {
    if (modifiers & bit == 0) continue;
    held &= ~bit;
    await c.send('Input.dispatchKeyEvent', {
      'type': 'keyUp',
      'key': mk,
      'code': mc,
      'windowsVirtualKeyCode': mv,
      'modifiers': held,
    });
  }
}

Future<void> _key(
  String k, {
  int modifiers = 0,
  String? code,
  String? text,
}) async {
  final isChar = k.length == 1;
  final up = k.toUpperCase();
  final vcode = vk[k] ?? (k == '.' ? 190 : (isChar ? up.codeUnitAt(0) : 0));
  final cd =
      code ??
      (isChar
          ? (RegExp('[a-zA-Z]').hasMatch(k)
                ? 'Key$up'
                : (k == ' ' ? 'Space' : ''))
          : k);
  final t = modifiers & 6 != 0
      ? null
      : (text ?? (isChar ? k : (k == 'Enter' ? '\r' : null)));
  await c.send('Input.dispatchKeyEvent', {
    'type': t != null ? 'keyDown' : 'rawKeyDown',
    'key': k,
    'code': cd,
    'windowsVirtualKeyCode': vcode,
    'nativeVirtualKeyCode': vcode,
    'modifiers': modifiers,
    if (k == 'End') 'commands': ['moveToEndOfLine'],
    if (t != null) 'text': t,
    if (t != null) 'unmodifiedText': t,
  });
  await c.send('Input.dispatchKeyEvent', {
    'type': 'keyUp',
    'key': k,
    'code': cd,
    'windowsVirtualKeyCode': vcode,
    'nativeVirtualKeyCode': vcode,
    'modifiers': modifiers,
  });
}

Future<void> typeText(String s) async {
  for (final ch in s.split('')) {
    await key(ch);
    await pause(30);
  }
}

Future<void> shot(String n) => c.screenshot('$shots\\$name-$n.png');

/// Summarises the in-memory page: the note's plain text and styles, the strokes.
Future<Map<String, dynamic>> dump() async {
  final raw = await c.eval('__notedDump()') as String;
  final nodes = jsonDecode(raw) as List;
  final out = <String, dynamic>{};
  for (final n in nodes) {
    final t = n['noted']['type'];
    final data = n['noted']['data'];
    if (t == 'noted.note') {
      final kids = data['document']['children'] as List;
      out['note'] = [
        for (final p in kids) {'type': p['type'], 'delta': p['data']['delta']},
      ];
    } else if (t == 'noted.drawing') {
      out['drawings'] = (out['drawings'] as List? ?? [])
        ..add({
          'box': n['id'],
          'strokes': [
            for (final s in data['strokes'] as List)
              {
                'id': s['id'],
                'tool': s['tool'],
                'pressure': s['pressure'],
                'npts': (s['pts'] as List).length ~/ 4,
                'firstPts': (s['pts'] as List).take(8).toList(),
                'pressures': [
                  for (var i = 2; i < (s['pts'] as List).length; i += 4)
                    s['pts'][i],
                ].take(8).toList(),
              },
          ],
        });
    }
  }
  return out;
}

Future<void> report(String step) async {
  await pause(1200); // the editor saves to the page on a short debounce
  final d = await dump();
  stdout.writeln('--- $step');
  stdout.writeln(const JsonEncoder().convert(d['note']));
  stdout.writeln(
    'strokes: ${[for (final b in (d['drawings'] as List? ?? [])) (b['strokes'] as List).length]}',
  );
  await shot(step.split(' ').first);
}

Future<void> main(List<String> a) async {
  name = a[0];
  shots = a[1];
  final b = await Browser.launch(name, 'http://localhost:8081/', port: 9334);
  try {
    c = await Cdp.connect(9334, urlContains: 'localhost');
    await c.send('Page.enable');
    await c.send('Runtime.enable');
    await c.send('Browser.grantPermissions', {
      'permissions': ['clipboardReadWrite', 'clipboardSanitizedWrite'],
      'origin': 'http://localhost:8081',
    });
    await pause(9000);
    stdout.writeln('UA: ${await c.eval('navigator.userAgent')}');

    // 1. Click into the note, go to the end, type.
    await click(300, 118);
    await pause();
    await key('End');
    await typeText(' Typed by CDP.');
    await report('01-typing');

    // 2. Enter makes a paragraph; shortcuts: select line with Shift+Home, bold.
    await key('Enter');
    await typeText('bold me');
    for (var i = 0; i < 7; i++) {
      await key('ArrowLeft', modifiers: 8); // Shift+Left
    }
    await pause();
    await shot('02a-selected');
    await key('b', modifiers: 2); // Ctrl+B
    await pause();
    await shot('02b-after-ctrl-b');
    await key('ArrowRight');
    await typeText(' and plain');
    await report('02-bold-shortcut');

    // Home and End.
    await key('Home');
    await typeText('Q');
    await typeText('Z');
    await typeText('\$');
    await report('02c-home-end');

    // 3. Undo (Ctrl+Z) twice, redo (Ctrl+Y).
    await key('z', modifiers: 2);
    await report('03-undo');
    await key('y', modifiers: 2);
    await report('04-redo');

    // 4. Paste: write to the clipboard from the page, then Ctrl+V.
    await c
        .eval(
          "navigator.clipboard.writeText('PASTED-FROM-CLIPBOARD')"
          '.then(()=>"ok",e=>String(e))',
        )
        .then((v) => stdout.writeln('clipboard write: $v'));
    await key('Enter');
    await key('v', modifiers: 2);
    await report('05-paste-ctrl-v');
    // Fallback: Input.insertText (the browser's own insertion, like a paste or an
    // IME commit).
    await c.send('Input.insertText', {'text': ' [insertText]'});
    await report('06-insertText');

    // 5. IME composition: set composition (shown, not yet committed), commit.
    await key('Enter');
    await c.send('Input.imeSetComposition', {
      'text': 'にほ',
      'selectionStart': 2,
      'selectionEnd': 2,
    });
    await pause(600);
    await shot('07-ime-composing');
    stdout.writeln(
      '--- 07 composing (uncommitted): ${jsonEncode((await dump())['note'])}',
    );
    await c.send('Input.imeSetComposition', {
      'text': '日本',
      'selectionStart': 2,
      'selectionEnd': 2,
    });
    await c.send('Input.insertText', {'text': '日本'});
    await report('08-ime-committed');

    // 6. Mouse: drag a selection in the note (triple click selects a paragraph).
    await click(100, 118, count: 3);
    await report('09-triple-click');

    // 7. Pen: click empty canvas to leave the editor, then ink with a pen.
    await click(700, 500);
    await pause();
    final y0 = 400.0;
    await mouse('mouseMoved', 600, y0, pointerType: 'pen');
    await mouse('mousePressed', 600, y0, pointerType: 'pen', force: 0.2);
    for (var i = 1; i <= 20; i++) {
      await mouse(
        'mouseMoved',
        600 + i * 8,
        y0 + 30 * (i % 6 < 3 ? i % 6 : 6 - i % 6),
        pointerType: 'pen',
        force: 0.1 + i * 0.04,
      );
      await pause(15);
    }
    await mouse('mouseReleased', 760, y0, pointerType: 'pen');
    await report('10-pen-stroke');

    // 8. Mouse "pen" tool: pick the pen (toolbar) and draw with the mouse.
    await click(73, 26);
    await pause();
    await mouse('mouseMoved', 300, 400);
    await mouse('mousePressed', 300, 400);
    for (var i = 1; i <= 15; i++) {
      await mouse('mouseMoved', 300 + i * 10, 400 + (i % 4) * 15);
      await pause(15);
    }
    await mouse('mouseReleased', 450, 400);
    await report('11-mouse-with-pen-tool');

    // 9. Touch with the pen tool still picked (a finger inks, as on a tablet).
    await c.send('Emulation.setTouchEmulationEnabled', {
      'enabled': true,
      'maxTouchPoints': 5,
    });
    Future<void> touch(String type, double x, double y) =>
        c.send('Input.dispatchTouchEvent', {
          'type': type,
          'touchPoints': type == 'touchEnd'
              ? []
              : [
                  {'x': x, 'y': y, 'force': 0.5, 'id': 1},
                ],
        });
    await touch('touchStart', 300, 550);
    for (var i = 1; i <= 15; i++) {
      await touch('touchMove', 300 + i * 10, 550 + (i % 3) * 20);
      await pause(15);
    }
    await touch('touchEnd', 450, 550);
    await report('12-touch-with-pen-tool');
    final dd = await dump();
    for (final bx in dd['drawings'] as List) {
      stdout.writeln('drawing ${bx['box']}:');
      for (final st in bx['strokes'] as List) {
        stdout.writeln('  $st');
      }
    }

    // Console errors seen.
    final errs = c.events
        .where(
          (e) =>
              e['method'] == 'Runtime.exceptionThrown' ||
              (e['method'] == 'Runtime.consoleAPICalled' &&
                  e['params']['type'] == 'error'),
        )
        .map((e) => jsonEncode(e['params']))
        .take(5)
        .toList();
    stdout.writeln('console errors: ${errs.length}');
    for (final e in errs) {
      stdout.writeln('  ${e.length > 400 ? e.substring(0, 400) : e}');
    }
  } finally {
    await b.kill();
  }
}
