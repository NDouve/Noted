// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// All that is outside of an installation of deploy/noted, for the test of it against a
// real Docker (deploy/deploy_container.sh): Microsoft, the owner, an AI, a person at
// OneDrive, and Cloudflare's program.
//
//   deploy_client world APP_ID       Stays. It is Microsoft at port 443.
//   deploy_client do STEP [ARG]      Has the world do a step (World.step). A secret it
//                                    needs comes from standard input; `file` needs two,
//                                    the owner key and the AI's token, a line each.
//   deploy_client tunnel ...         As cloudflared is started: the public address.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:noted_core/noted_core.dart';

import '../../noted_mcp/test/fixture.dart' as fixture;
import '../../noted_sync/test/fake_graph.dart';
import 'container_client.dart' show RunningConnector, Unexpected;
import 'support/fake_microsoft.dart';
import 'support/site.dart';

const String _page = 'a000000000000001';
const int _control = 9000;

/// Microsoft and the people. It knows the connector as [siteOf] gives it for an owner
/// key.
final class World {
  World(this.microsoft, this.siteOf) {
    final binder = Binder.create(id: 'b1', title: 'Trips', color: binderPalette.first).withAiAccess(AiAccess.open);
    microsoft
      ..keepsOldTokens = true
      ..beforeToken = (form) async {
        // The owner finishes every sign-in at once.
        if (form.containsKey('device_code')) microsoft.approve();
      }
      ..graph.addFile('Noted/Trips/$binderFileName', binder.write().codeUnits)
      ..graph.addFile('Noted/Trips/$_page.canvas', writePage(fixture.page(_page, 'Lisbon')).codeUnits)
      ..graph.addFolder('Noted probe');
  }

  final FakeMicrosoft microsoft;
  final Site Function(String ownerKey) siteOf;

  FakeGraph get graph => microsoft.graph;

  /// Does [name] and returns what the test needs of it: a token, or nothing.
  Future<String> step(String name, {String arg = '', String secret = ''}) async {
    switch (name) {
      // The sign-in, with an app id Microsoft doesn't know.
      case 'wrong-app':
        final owner = await _owner(secret);
        await _press(owner, 'storage', {'kind': 'onedrive'});
        await owner.act('microsoft-start');
        _must((await owner.page()).body.contains('AADSTS700016'), 'setup says what Microsoft says of the app id');
        return '';
      // From a connector nobody has signed in to, to an AI that reads.
      case 'connect':
        final owner = await _owner(secret);
        if (!(await owner.page()).body.contains('value="microsoft-start"')) await _press(owner, 'storage', {'kind': 'onedrive'});
        await _signIn(owner);
        await _press(owner, 'folder', {'item': graph.idOf('Noted/Trips')});
        await _press(owner, 'default', {'binder': 'b1', 'permission': 'read'});
        return await _ai(owner);
      // The same after a restore, which kept the folder.
      case 'connect-again':
        final owner = await _owner(secret);
        _must(!(await owner.page()).body.contains('Signed in to Microsoft'), 'nobody is signed in to Microsoft');
        await _signIn(owner);
        await _press(owner, 'default', {'binder': 'b1', 'permission': 'read'});
        return await _ai(owner);
      case 'another-ai':
        return await _ai(await _owner(secret), name: 'Another AI');
      case 'read':
        final ai = Client(siteOf(''))..access = secret;
        final (status, _) = await ai.call('read_page', {'page_id': _page});
        _must(status == 'ok', 'the AI reads the page ($status)');
        return '';
      case 'refused':
        final a = await (Client(siteOf(''))..access = secret).send({'id': 1, 'method': 'tools/list'});
        _must(a.status == 401, 'the token is refused (${a.status})');
        return '';
      case 'file':
        // As deploy/README.md says it: a connection that may only read is given more.
        final [key, token] = secret.split('\n');
        final ai = Client(siteOf(''))..access = token;
        final (before, _) = await ai.call('file_to_inbox', {'text': 'Too early.', 'entry_id': 'early'});
        _must(before != 'filed', 'an AI that may only read files nothing');
        final owner = await _owner(key);
        // Its card in setup has its name.
        final card = (await owner.page()).body.split('<section ').singleWhere((s) => s.contains('<h3>Claude Code</h3>'));
        final id = RegExp('name="connection" value="([^"]+)"').firstMatch(card)![1]!;
        await _press(owner, 'grant', {'connection': id, 'binder': 'b1', 'permission': 'readAndFile'});
        final (status, why) = await ai.call('file_to_inbox', {'text': 'Book the tram.', 'entry_id': 'e'});
        _must(status == 'filed', 'the AI files to the inbox ($status $why)');
        return '';
      // What the probe asks a person for.
      case 'delete':
        graph.delete('Noted probe/$inboxFileName');
        return '';
      case 'rename':
        graph.rename('Noted probe/$inboxFileName', 'Old.md');
        return '';
      case 'account':
        microsoft.account = arg;
        return '';
      default:
        throw Unexpected('no step $name');
    }
  }

  void _must(bool isSo, String what) {
    if (!isSo) throw Unexpected(what);
  }

  Future<Owner> _owner(String key) async {
    final owner = Owner(siteOf(key));
    await owner.signIn();
    return owner;
  }

  Future<void> _press(Owner owner, String action, [Map<String, String> fields = const {}]) async {
    final a = await owner.act(action, fields);
    final said = RegExp('role="alert">([^<]*)<').firstMatch(a.body)?[1];
    _must(a.status == 303, 'setup: $action (${a.status} $said)');
  }

  Future<void> _signIn(Owner owner) async {
    await _press(owner, 'microsoft-start');
    final since = Stopwatch()..start();
    while (!(await owner.page()).body.contains('Signed in to Microsoft')) {
      _must(since.elapsed < const Duration(seconds: 60), 'signed in to Microsoft within a minute');
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  // A new AI that the owner allows, and that reads. Returns its token.
  Future<String> _ai(Owner owner, {String name = 'Claude Code'}) async {
    const redirect = 'http://localhost/callback';
    final made = await owner.bench.postJson('/register', {
      'client_name': name,
      'redirect_uris': [redirect],
    });
    _must(made.status == 201, 'the AI registers (${made.status})');
    final ai = Client(owner.bench, id: made.json['client_id']! as String, redirect: redirect);
    await ai.connect(owner.browser);
    final (status, _) = await ai.call('read_page', {'page_id': _page});
    _must(status == 'ok', 'the AI reads the page ($status)');
    return ai.access!;
  }
}

/// Sends everything both ways until one side ends.
void _join(Socket a, Socket b, {List<int> Function(List<int> bytes)? change}) {
  void end() {
    a.destroy();
    b.destroy();
  }

  for (final s in [a, b]) {
    unawaited(s.done.then((_) {}, onError: (_) {}));
  }
  a.listen((bytes) => b.add(change == null ? bytes : change(bytes)), onError: (_) => end(), onDone: end);
  b.listen(a.add, onError: (_) => end(), onDone: end);
}

Future<void> _world(String appId) async {
  final tls = SecurityContext()
    ..useCertificateChain('/tls/tls.crt')
    ..usePrivateKey('/tls/tls.key');
  final server = await HttpServer.bindSecure(InternetAddress.anyIPv4, 443, tls);
  final microsoft = FakeMicrosoft(FakeGraph.on(server, Uri.parse('https://graph.microsoft.com')))
    ..clientId = appId
    ..graph.expectedToken = 'graph-access-secret';

  // The connector is reached as from outside: by its name, over TLS.
  final trust = SecurityContext(withTrustedRoots: false)..setTrustedCertificates('/tls/ca.crt');
  final way = await ServerSocket.bind(InternetAddress.loopbackIPv4, 8787);
  way.listen((near) async {
    try {
      _join(near, await SecureSocket.connect(Uri.parse(origin).host, 443, context: trust));
    } on Object {
      near.destroy();
    }
  });

  final world = World(microsoft, RunningConnector.new);
  final control = await HttpServer.bind(InternetAddress.loopbackIPv4, _control);
  stdout.writeln('The world is there.');
  await for (final r in control) {
    final secret = (await utf8.decodeStream(r)).trim();
    try {
      r.response.write(await world.step(r.uri.pathSegments.single, arg: r.uri.queryParameters['arg'] ?? '', secret: secret));
    } on Object catch (e) {
      r.response
        ..statusCode = 500
        ..write('$e');
    }
    await r.response.close();
  }
}

Future<void> _do(String step, String arg) async {
  final secret = await utf8.decodeStream(stdin);
  final client = HttpClient();
  final r = await client.postUrl(Uri(scheme: 'http', host: '127.0.0.1', port: _control, path: step, queryParameters: {'arg': arg}));
  r.write(secret);
  final a = await r.close();
  final said = await utf8.decodeStream(a);
  if (a.statusCode != 200) throw Unexpected('$step: $said');
  if (said.isNotEmpty) stdout.writeln(said);
}

/// Only the token's reader and the way to the connector are cloudflared's here. What
/// goes wrong at Cloudflare is in STAND_IN: `bad-certificate`, `other-host` or `down`.
Future<void> _tunnel(List<String> args) async {
  if (args case ['--metrics', '0.0.0.0:20241', 'run', '--token-file', final token]) {
    final mode = File(token).statSync().mode & 0x1ff;
    if (mode != 0x100) throw Unexpected('the token\'s rights are ${mode.toRadixString(8)}');
    if (File(token).readAsStringSync().length < 40) throw Unexpected('no token');
  } else {
    throw Unexpected('other options: $args');
  }
  final wrong = Platform.environment['STAND_IN'] ?? '';
  final ready = await HttpServer.bind(InternetAddress.anyIPv4, 20241);
  ready.listen((r) {
    r.response.statusCode = r.uri.path == '/ready' && wrong != 'down' ? 200 : 503;
    unawaited(r.response.close());
  });
  final name = wrong == 'bad-certificate' ? 'bad' : 'tls';
  final tls = SecurityContext()
    ..useCertificateChain('/tls/$name.crt')
    ..usePrivateKey('/tls/$name.key');
  final public = await SecureServerSocket.bind(InternetAddress.anyIPv4, 443, tls);
  await for (final far in public.handleError((_) {})) {
    unawaited(() async {
      try {
        final near = await Socket.connect('noted', 8787);
        _join(
          far,
          near,
          change: wrong != 'other-host'
              ? null
              : (bytes) => latin1.encode(latin1.decode(bytes).replaceAll(RegExp('host: noted.example.com', caseSensitive: false), 'host: noted:8787')),
        );
      } on Object {
        far.destroy();
      }
    }());
  }
}

Future<void> main(List<String> args) async {
  // The first process of a container has to end itself.
  if (Platform.isLinux) ProcessSignal.sigterm.watch().listen((_) => exit(0));
  try {
    switch (args) {
      case ['world', final appId]:
        await _world(appId);
      case ['do', final step, ...final rest]:
        await _do(step, rest.join(' '));
      case ['tunnel', ...final rest]:
        await _tunnel(rest);
      default:
        throw Unexpected('usage: deploy_client world APP_ID | do STEP [ARG] | tunnel ...');
    }
    exit(0);
  } on Object catch (e) {
    stderr.writeln('FAILED: $e');
    exit(1);
  }
}
