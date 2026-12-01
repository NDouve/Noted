// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Web spike probe tooling (throwaway, spike/web only).
//
// A tiny static server: `dart serve.dart PORT LOGFILE /=dir /probe=dir`.
// POST /log appends the body (plus a timestamp) to LOGFILE, so a page that is
// killed mid-run still leaves its progress behind.

import 'dart:io';

const mime = {
  'html': 'text/html; charset=utf-8',
  'js': 'text/javascript; charset=utf-8',
  'mjs': 'text/javascript; charset=utf-8',
  'json': 'application/json',
  'wasm': 'application/wasm',
  'png': 'image/png',
  'otf': 'font/otf',
  'ttf': 'font/ttf',
  'css': 'text/css',
  'txt': 'text/plain',
};

Future<void> main(List<String> args) async {
  final port = int.parse(args[0]);
  final log = File(args[1]);
  final maps = <String, String>{};
  for (final a in args.skip(2)) {
    final i = a.indexOf('=');
    maps[a.substring(0, i)] = a.substring(i + 1);
  }
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
  stdout.writeln('listening $port');
  await for (final req in server) {
    try {
      final path = Uri.decodeComponent(req.uri.path);
      if (req.method == 'POST' && path == '/log') {
        final body = await req.fold<List<int>>([], (a, b) => a..addAll(b));
        log.writeAsStringSync(
          '${DateTime.now().millisecondsSinceEpoch} ${String.fromCharCodes(body)}\n',
          mode: FileMode.append,
          flush: true,
        );
        req.response.statusCode = 204;
        await req.response.close();
        continue;
      }
      String? best;
      for (final p in maps.keys) {
        final pre = p == '/' ? '' : p;
        if ((path == pre || path.startsWith('$pre/')) &&
            (best == null || p.length > best.length)) {
          best = p;
        }
      }
      if (best == null) {
        req.response.statusCode = 404;
        await req.response.close();
        continue;
      }
      final pre = best == '/' ? '' : best;
      var rel = path.substring(pre.length);
      if (rel.isEmpty || rel.endsWith('/')) rel += 'index.html';
      final f = File('${maps[best]}$rel');
      if (rel.contains('..') || !f.existsSync()) {
        req.response.statusCode = 404;
        await req.response.close();
        continue;
      }
      final ext = rel.split('.').last;
      req.response.headers.contentType = ContentType.parse(
        mime[ext] ?? 'application/octet-stream',
      );
      req.response.headers.set('Cache-Control', 'no-store');
      await req.response.addStream(f.openRead());
      await req.response.close();
    } catch (e) {
      stdout.writeln('error $e');
    }
  }
}
