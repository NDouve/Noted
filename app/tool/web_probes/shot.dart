// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Web spike probe tooling (throwaway, spike/web only).
//
// `dart shot.dart BROWSER URL OUT.png`: load a page, wait, screenshot, quit.

import 'dart:io';

import 'browsers.dart';

Future<void> main(List<String> a) async {
  final b = await Browser.launch(a[0], a[1], port: 9333);
  try {
    if (a[0] == 'firefox') {
      final f = await Bidi.connect(9333);
      await Future<void>.delayed(const Duration(seconds: 10));
      await f.screenshot(a[2]);
      stdout.writeln(await f.eval('document.title'));
    } else {
      final c = await Cdp.connect(9333, urlContains: 'localhost');
      await Future<void>.delayed(const Duration(seconds: 10));
      await c.screenshot(a[2]);
      stdout.writeln(await c.eval('document.title'));
      stdout.writeln(await c.eval('window.__notedDump && __notedDump()'));
    }
  } finally {
    await b.kill();
  }
}
