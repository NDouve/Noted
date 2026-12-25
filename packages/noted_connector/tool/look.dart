// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Looks at a connector from outside, for deploy/noted: each prints one sentence.

const String lookUsage = '''
look local PORT ORIGIN     The connector on this computer's port.
look tunnel ADDRESS        cloudflared, at the address of its metrics.
look public ORIGIN         The public address: the way there, its certificate, OAuth.
''';

Future<void> main(List<String> arguments) async {
  exitCode = await runLook(arguments, HttpClient(), out: stdout);
}

/// Returns 0 when it is as it should be.
Future<int> runLook(List<String> arguments, HttpClient client, {required StringSink out}) async {
  final String? problem;
  final String good;
  client
    ..findProxy = ((_) => 'DIRECT')
    ..connectionTimeout = const Duration(seconds: 10);
  try {
    switch (arguments) {
      case ['local', final port, final origin]:
        good = 'The connector answers on this computer, at 127.0.0.1:$port.';
        problem = await _local(client, port, origin);
      case ['tunnel', final address]:
        good = 'The tunnel is connected to Cloudflare.';
        problem = await _tunnel(client, address);
      case ['public', final origin]:
        good = 'The public address leads to the connector, with a valid certificate: $origin';
        problem = await _public(client, origin);
      default:
        out.write(lookUsage);
        return 64;
    }
  } finally {
    client.close(force: true);
  }
  out.writeln(problem ?? good);
  return problem == null ? 0 : 1;
}

const String _resource = '/.well-known/oauth-protected-resource/mcp';
const String _server = '/.well-known/oauth-authorization-server';

typedef _Got = ({int status, Map<String, Object?> json});

Future<_Got> _get(HttpClient client, Uri at, {String? host}) => () async {
  final r = await client.getUrl(at);
  r.followRedirects = false;
  if (host != null) r.headers.set('host', host);
  final a = await r.close();
  final bytes = await a.take(256).expand((b) => b).toList();
  Object? json;
  try {
    json = jsonDecode(utf8.decode(bytes, allowMalformed: true));
  } on FormatException {
    // Not the connector's.
  }
  return (status: a.statusCode, json: json is Map<String, Object?> ? json : const <String, Object?>{});
}().timeout(const Duration(seconds: 15));

Future<String?> _local(HttpClient client, String port, String origin) async {
  try {
    final a = await _get(client, Uri.parse('http://127.0.0.1:$port$_resource'), host: Uri.parse(origin).authority);
    if (a.status == 421) return 'The connector answers at 127.0.0.1:$port, but it is set to another address than $origin.';
    if (a.status != 200 || a.json['resource'] != '$origin/mcp') return 'Something else than the connector answers at 127.0.0.1:$port (HTTP ${a.status}).';
    return null;
  } on Exception {
    return 'The connector doesn\'t answer at 127.0.0.1:$port.';
  }
}

Future<String?> _tunnel(HttpClient client, String address) async {
  try {
    if ((await _get(client, Uri.parse('http://$address/ready'))).status == 200) return null;
  } on Exception {
    // Said below.
  }
  return 'The tunnel isn\'t connected to Cloudflare. Check this computer\'s internet connection and the tunnel\'s token.';
}

Future<String?> _public(HttpClient client, String origin) async {
  final _Got resource, server;
  try {
    resource = await _get(client, Uri.parse('$origin$_resource'));
    server = await _get(client, Uri.parse('$origin$_server'));
  } on HandshakeException {
    return 'The certificate of $origin isn\'t valid. Check the public hostname at Cloudflare, or your proxy\'s certificate.';
  } on TimeoutException {
    return 'The public address doesn\'t answer in time: $origin';
  } on SocketException catch (e) {
    return e.message.contains('host lookup')
        ? 'The name of the public address isn\'t known in DNS yet: $origin'
        : 'The public address can\'t be reached: $origin';
  } on Exception {
    return 'The public address doesn\'t answer as it should: $origin';
  }
  if (resource.status == 421 || server.status == 421) {
    return 'The public address leads to the connector, but the Host header is changed on the way. Pass it on as it came.';
  }
  if (resource.status != 200 || server.status != 200) {
    return 'The public address answers, but not with the connector (HTTP ${resource.status != 200 ? resource.status : server.status}). '
        'Check where the public hostname or your proxy leads.';
  }
  bool isHere(String name) => '${server.json[name]}'.startsWith('$origin/');
  final isGood =
      resource.json['resource'] == '$origin/mcp' &&
      server.json['issuer'] == origin &&
      ['authorization_endpoint', 'token_endpoint', 'registration_endpoint'].every(isHere);
  return isGood ? null : 'The public address leads to a connector that is set to another address than $origin.';
}
