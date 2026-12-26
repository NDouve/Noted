// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The owner, an AI and Microsoft, for a noted_connector in a container without a
// network (.github/scripts/connector_container.sh). They share its loopback, where the
// names of Microsoft's servers lead.
//
//   container_client setup CERTIFICATE KEY OWNER_KEY_FILE TOKEN_FILE
//   container_client offline TOKEN_FILE

import 'dart:io';

import 'package:noted_core/noted_core.dart';

import '../../noted_mcp/test/fixture.dart' as fixture;
import '../../noted_sync/test/fake_graph.dart';
import 'support/fake_microsoft.dart';
import 'support/site.dart';

const String _page = 'a000000000000001';

/// The connector on its port, reached as by a proxy on the same computer.
final class RunningConnector extends Site {
  RunningConnector(this.ownerKey, {this.port = 8787});

  @override
  final String ownerKey;
  @override
  final int port;
}

/// A step that didn't go as it must.
final class Unexpected implements Exception {
  Unexpected(this.what);

  final String what;

  @override
  String toString() => what;
}

void _must(bool isSo, String what) {
  if (!isSo) throw Unexpected(what);
  stdout.writeln('ok: $what');
}

/// What the setup page [a] says went wrong.
String _said(Answer a) => [
  for (final m in RegExp('role="alert">([^<]*)<').allMatches(a.body))
    m[1]!.replaceAll('&#39;', "'").replaceAll('&quot;', '"').replaceAll('&amp;', '&'),
].join(' ');

/// From an empty data folder to an AI that reads a page on OneDrive and files an entry
/// to the inbox there. Returns the AI's access token.
///
/// The error of a step that fails has what the setup page says then, and which of
/// Microsoft's hosts were asked, but no secret.
Future<String> setUpAndRead(Site site, FakeMicrosoft microsoft) async {
  final owner = Owner(site);
  final seen = <(String, String)>{};
  try {
    return await _setUpAndRead(site, owner, microsoft, seen);
  } on Object catch (e) {
    String said;
    try {
      said = _said(await owner.page());
    } on Object {
      said = 'it doesn\'t answer';
    }
    var text = '$e. The setup page: ${said.isEmpty ? 'no problem' : said}. Asked: ${seen.isEmpty ? 'no host' : _hosts(seen)}.';
    for (final secret in [site.ownerKey, 'ABCD-1234', 'device-secret', microsoft.refresh]) {
      text = text.replaceAll(secret, '(left out)');
    }
    throw Unexpected(text);
  }
}

String _hosts(Set<(String, String)> seen) => ({for (final s in seen) s.$1}.toList()..sort()).join(' ');

Future<String> _setUpAndRead(Site site, Owner owner, FakeMicrosoft microsoft, Set<(String, String)> seen) async {
  final graph = microsoft.graph;
  List<InboxEntry> filed() =>
      InboxFile.parse(graph.lookup('Noted/Trips/$inboxFileName')?.bytes ?? const [], adopted: false).entries;
  final login = graph.before;
  graph.before = (r) async {
    seen.add((r.headers.host ?? '', r.method));
    return await login!(r);
  };
  final binder = Binder.create(id: 'b1', title: 'Trips', color: binderPalette.first).withAiAccess(AiAccess.open);
  final page = fixture.page(_page, 'Lisbon');
  graph
    ..addFile('Noted/Trips/$binderFileName', binder.write().codeUnits)
    ..addFile('Noted/Trips/$_page.canvas', writePage(page).codeUnits);

  await owner.signIn();
  Future<void> press(String action, [Map<String, String> fields = const {}]) async {
    final a = await owner.act(action, fields);
    // A refusal is said in the answer only, not on the page after it.
    if (a.status != 303) throw Unexpected('setup: $action (${a.status}) ${_said(a)}');
    stdout.writeln('ok: setup: $action (${a.status})');
  }

  await press('storage', {'kind': 'onedrive'});
  await press('microsoft-start');
  _must((await owner.page()).body.contains('ABCD-1234'), 'setup shows the code for Microsoft');
  microsoft.approve();
  final since = Stopwatch()..start();
  while (!(await owner.page()).body.contains('Signed in to Microsoft')) {
    if (since.elapsed > const Duration(seconds: 60)) throw Unexpected('not signed in to Microsoft after a minute');
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  await press('folder', {'item': graph.idOf('Noted/Trips')});
  await press('default', {'binder': 'b1', 'permission': 'readAndFile'});

  // A client's metadata address is out of reach here, so the AI registers.
  const redirect = 'http://localhost/callback';
  final made = await site.postJson('/register', {
    'client_name': 'Claude Code',
    'redirect_uris': [redirect],
  });
  _must(made.status == 201, 'the AI registers (${made.status})');
  final ai = Client(site, id: made.json['client_id']! as String, redirect: redirect);
  await ai.connect(owner.browser);
  final (status, pages) = await ai.call('list_pages');
  _must(status == 'ok' && '$pages'.contains('Lisbon'), 'list_pages names the page ($status)');
  _must((await ai.call('read_page', {'page_id': _page})).$1 == 'ok', 'read_page reads it');
  _must(graph.writes().isEmpty, 'nothing was written on OneDrive by reading');
  const entry = {'text': 'Book the tram.', 'entry_id': 'e'};
  final (first, why) = await ai.call('file_to_inbox', entry);
  _must(first == 'filed', 'file_to_inbox files ($first $why)');
  final (second, _) = await ai.call('file_to_inbox', entry);
  _must(second == 'already_filed', 'the same call again files nothing more ($second)');
  final entries = filed();
  _must(entries.length == 1 && entries.single.body.contains('Book the tram.'), 'the inbox on OneDrive holds the entry once (${entries.length})');
  _must(graph.foreignWrites.isEmpty && graph.writes(WriteStep.commit).length == 2, 'only Inbox.md was written: made once, added to once');
  stdout.writeln('hosts: ${_hosts(seen)}');
  return ai.access!;
}

/// The same AI after a restart, with OneDrive out of reach.
Future<void> readOffline(Site site, String token) async {
  final ai = Client(site)..access = token;
  final a = await ai.send({
    'id': 1,
    'method': 'tools/call',
    'params': {
      'name': 'read_page',
      'arguments': {'page_id': _page},
    },
  });
  _must(a.status == 200 && toolAnswer(a).$1 == 'ok', 'read_page answers from the copy (${a.status})');
  _must(a.body.contains("OneDrive can't be reached"), 'the answer says that OneDrive can\'t be reached');
}

Future<void> main(List<String> args) async {
  try {
    switch (args) {
      case ['setup', final certificate, final key, final ownerKey, final token]:
        for (final host in ['graph.microsoft.com', 'login.microsoftonline.com']) {
          _must((await InternetAddress.lookup(host)).every((a) => a.isLoopback), '$host leads to this computer');
        }
        final tls = SecurityContext()
          ..useCertificateChain(certificate)
          ..usePrivateKey(key);
        final server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 443, tls);
        final microsoft = FakeMicrosoft(FakeGraph.on(server, Uri.parse('https://graph.microsoft.com')));
        final site = RunningConnector(File(ownerKey).readAsStringSync().trim());
        File(token).writeAsStringSync(await setUpAndRead(site, microsoft));
      case ['offline', final token]:
        await readOffline(RunningConnector(''), File(token).readAsStringSync());
      default:
        throw Unexpected('usage: container_client setup CERTIFICATE KEY OWNER_KEY_FILE TOKEN_FILE | offline TOKEN_FILE');
    }
    exit(0);
  } on Object catch (e) {
    stderr.writeln('FAILED: $e');
    exit(1);
  }
}
