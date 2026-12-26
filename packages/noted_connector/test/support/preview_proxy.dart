// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

/// Shows a local connector's owner pages in a browser without HTTPS: the part a
/// tunnel or a proxy with a certificate plays. For looking at the pages only.
///
///     dart test/support/preview_proxy.dart PORT CONNECTOR_PORT PUBLIC_ORIGIN
Future<void> main(List<String> arguments) async {
  final port = int.parse(arguments[0]), to = int.parse(arguments[1]);
  final public = Uri.parse(arguments[2]), here = 'http://127.0.0.1:$port';
  final server = await HttpServer.bind('127.0.0.1', port);
  stdout.writeln('$here/setup');
  final client = HttpClient()..autoUncompress = false;
  await for (final r in server) {
    try {
      final sent = await client.openUrl(r.method, Uri.parse('http://127.0.0.1:$to${r.uri}'));
      sent.followRedirects = false;
      r.headers.forEach((name, values) {
        if (const {'host', 'connection', 'accept-encoding'}.contains(name)) return;
        var value = values.join(name == 'cookie' ? '; ' : ', ');
        if (name == 'origin' && value == here) value = public.origin;
        // A browser takes these cookies over HTTPS only.
        if (name == 'cookie') value = value.replaceAll('preview-', '__Host-');
        sent.headers.set(name, value);
      });
      sent.headers.set('host', public.authority);
      await sent.addStream(r);
      final got = await sent.close();
      r.response.statusCode = got.statusCode;
      got.headers.forEach((name, values) {
        if (const {'connection', 'transfer-encoding'}.contains(name)) return;
        for (final v in values) {
          r.response.headers.add(name, switch (name) {
            'set-cookie' => v.replaceFirst('__Host-', 'preview-').replaceFirst('; Secure', ''),
            'location' when v.startsWith(public.origin) => v.replaceFirst(public.origin, here),
            _ => v,
          });
        }
      });
      await r.response.addStream(got);
      await r.response.close();
    } on Object catch (e) {
      stderr.writeln(e.runtimeType);
      r.response.statusCode = 502;
      await r.response.close();
    }
  }
}
