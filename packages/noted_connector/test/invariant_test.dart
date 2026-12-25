// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Invariant 4 for the remote connector: no key access, no decryption code, and
// it writes only its own data folder. These tests walk everything the
// executable can import, and pin which library may open a socket or write.
void main() {
  // flutter test runs from packages/noted_connector.
  final config = jsonDecode(File('../../.dart_tool/package_config.json').readAsStringSync()) as Map<String, Object?>;
  final configDir = Directory('../../.dart_tool').absolute.uri;
  final packages = <String, Uri>{
    for (final p in (config['packages']! as List).cast<Map<String, Object?>>())
      p['name']! as String: configDir.resolve('${p['rootUri']}/').resolve('${p['packageUri'] ?? 'lib/'}'),
  };
  File fileOf(Uri uri) => uri.scheme == 'package'
      ? File.fromUri(packages[uri.pathSegments.first]!.resolve(uri.pathSegments.skip(1).join('/')))
      : File.fromUri(uri);

  /// Every library reachable from [entry]; from the connector's own libraries
  /// only when [own].
  Set<String> reachable(Uri entry, {bool own = false}) {
    final seen = <String>{};
    final todo = <Uri>[entry];
    final directive = RegExp(r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''', multiLine: true);
    while (todo.isNotEmpty) {
      final uri = todo.removeLast();
      if (!seen.add('$uri') || uri.scheme == 'dart') continue;
      if (own && uri.scheme == 'package' && uri.pathSegments.first != 'noted_connector') continue;
      for (final m in directive.allMatches(fileOf(uri).readAsStringSync())) {
        final target = Uri.parse(m.group(1)!);
        todo.add(target.hasScheme ? target : uri.resolveUri(target));
      }
    }
    return seen;
  }

  const mine = 'package:noted_connector/src/';
  final graph = reachable(File('bin/noted_connector.dart').absolute.uri);

  /// The connector's own libraries, by file name, without comment lines.
  final sources = {
    for (final f in [...Directory('lib').listSync(recursive: true), ...Directory('bin').listSync()].whereType<File>())
      f.uri.pathSegments.last: f.readAsStringSync().split(RegExp(r'\r?\n')).where((l) => !l.trimLeft().startsWith('//')).join('\n'),
  };
  Map<String, int> uses(RegExp api) => {
    for (final e in sources.entries)
      if (api.allMatches(e.value).length case final n when n > 0) e.key: n,
  };

  test('the walk sees the connector, the tools and the read-only core, and every library is in it', () {
    expect(graph, containsAll(['package:noted_mcp/noted_mcp.dart', 'package:noted_core/noted_core_read.dart', 'dart:io']));
    for (final name in sources.keys) {
      if (name != 'noted_connector.dart') expect(graph, contains('$mine$name'));
    }
  });

  test('no encryption, key store, sign-in to a cloud, app or Flutter library is reachable', () {
    final package = RegExp(
      r'^package:(flutter|flutter_\w+|cryptography\w*|local_auth\w*|pointycastle|encrypt\w*|\w*sodium\w*|\w*secure_storage\w*|noted_auth|noted_sync|noted_app)/',
    );
    final word = RegExp(r'crypt|cipher|keystore|key_store|keychain|secret|password', caseSensitive: false);
    expect([
      for (final lib in graph)
        if (!lib.startsWith('package:crypto/'))
          if (package.hasMatch(lib) || lib == 'dart:ui' || word.hasMatch(lib.split('/').skip(1).join('/').split('noted_connector/').last))
            lib,
    ], isEmpty);
    expect(graph, isNot(contains('package:noted_core/noted_core.dart')));
    expect(
      {
        for (final lib in graph)
          if (lib.startsWith('package:noted_core/src/storage/')) lib.split('/').last,
      },
      {'exclusive_publish.dart', 'drop_verified.dart', 'coordination.dart', 'dataless.dart', 'stored_read.dart'},
      reason: 'what noted_mcp reaches and the routed read of binder files, and no more',
    );
  });

  test('what noted_mcp has for local use is not used: the closed-app writer, codes, aliases, the link and its toolbox', () {
    final names = RegExp(
      r'\b(Closed\w+|AliasReader|AiLinkClient|LockGate|LockHold|NotedMcpServer|NotedToolbox|publishExclusive\w*|dropVerified)\b',
    );
    expect(uses(names), isEmpty);
  });

  test('sockets: the server listens in one place, and only the metadata reader connects', () {
    expect(uses(RegExp(r'\b(HttpServer|ServerSocket|RawServerSocket|SecureServerSocket)\.\w+\(')), {'server.dart': 1});
    expect(uses(RegExp(r'\b(Socket|SecureSocket|RawSocket|RawSecureSocket|WebSocket|RawDatagramSocket)\.\w+\(')), {
      'client_metadata.dart': 2,
    });
    expect(uses(RegExp(r'\bHttpClient\s*\(')), {'client_metadata.dart': 1});
    expect(uses(RegExp(r'\bInternetAddress\.lookup\b')), {'client_metadata.dart': 1});
    expect(sources['client_metadata.dart'], contains('Socket.connect(address, port)'), reason: 'to the address that was checked');
    expect(
      uses(RegExp(r'\b(SecurityContext\s*\(|badCertificateCallback|findProxy\w*)')).keys.toSet().difference({'client_metadata.dart'}),
      isEmpty,
    );
    expect(uses(RegExp(r'badCertificateCallback')), isEmpty);
  });

  test('files: only the data folder\'s library writes, and only there', () {
    final writes = RegExp(
      r'\.(create|createTemp|rename|delete|copy|setLastModified|truncate|setPosition|lock)(Sync)?\s*\(|\.write(From|String|Byte|AsBytes|AsString)(Sync)?\s*\(|\bopenWrite\b|FileMode\.\w+|\.open(Sync)?\s*\(',
    );
    // `.open(` and `.create(` of the connector's own types, and of its sessions.
    final own = RegExp(r'\b(DataFolder|Journal|ConnectorStore|_sessions|sessions|files)\.(open|create)\(');
    expect({
      for (final e in sources.entries)
        if (e.key != 'data_folder.dart' && writes.hasMatch(e.value.replaceAll(own, 'own('))) e.key,
    }, isEmpty);
    final src = sources['data_folder.dart']!;
    int count(String of) => of.allMatches(src).length;
    expect(count('folder.createSync('), 1);
    expect(count('.createSync('), 2);
    expect(count('.renameSync('), 1);
    expect(count('.deleteSync('), 1);
    expect(count('.writeFromSync('), 1);
    expect(src, matches(RegExp(r'f\.writeFromSync\(bytes\);\s+f\.flushSync\(\);')), reason: 'no write is answered before it is flushed');
    expect(count('FileMode.append'), 2);
    expect(RegExp(r'FileMode\.(?!append\b)').hasMatch(src), isFalse, reason: 'nothing is overwritten in place');
    expect(uses(RegExp(r'\bLink\s*\(|\bProcess\.\w+\(')), isEmpty);
    expect(uses(RegExp(r'\bIsolate\.')), {'derivations.dart': 1});
    expect(uses(RegExp(r'''['"]dart:ffi['"]''')), {'data_folder.dart': 1});
    expect(uses(RegExp('lookupFunction')), {'data_folder.dart': 1});
  });

  test('the folders, the queue, the log and the cut never reach the tokens, the store or the sign-in', () {
    const signIn = {'state', 'store', 'journal', 'authority', 'owner_sessions', 'consent', 'setup', 'tokens', 'clients', 'client_metadata'};
    for (final name in ['storage', 'local_storage', 'derivations', 'access_log', 'cut']) {
      final reached = reachable(Uri.parse('$mine$name.dart'), own: true);
      expect(
        {
          for (final s in signIn)
            if (reached.contains('$mine$s.dart')) s,
        },
        isEmpty,
        reason: name,
      );
    }
    // What the tools are given.
    final made = RegExp(r'RemoteTools\(([\s\S]*?)\n    \);').firstMatch(sources['connector.dart']!)![1]!;
    expect(RegExp(r'\b(store|authority|sessions|files)\b').hasMatch(made), isFalse);
    expect(uses(RegExp(r'\bRemoteTools\s*\(')), {'connector.dart': 1});
  });

  test('randomness and hashes come from one library; pages hash only their style', () {
    expect(uses(RegExp(r'\bRandom\b')), isEmpty, reason: 'the core\'s secure helpers');
    expect(uses(RegExp(r'\bsha256\b')).keys.toSet(), {'tokens.dart', 'pages.dart'});
    expect(uses(RegExp(r'\bHmac\b')).keys.toSet(), {'tokens.dart'});
    expect(uses(RegExp(r'\b(md5|sha1|sha224|sha384|sha512)\b')), isEmpty);
  });

  test('nothing is printed but by the command line', () {
    expect(uses(RegExp(r'\b(print|debugPrint|log)\s*\(|\bstdout\b|\bstderr\b')).keys, ['noted_connector.dart']);
  });

  test('the package depends on crypto, dart_mcp, noted_core and noted_mcp only', () {
    final pubspec = File('pubspec.yaml').readAsStringSync().replaceAll('\r\n', '\n');
    final deps = RegExp(r'^dependencies:\n((?:  .*\n|\s*#.*\n|\n)*)', multiLine: true).firstMatch(pubspec)![1]!;
    expect(
      {for (final m in RegExp(r'^  (\w+):', multiLine: true).allMatches(deps)) m[1]},
      {'crypto', 'dart_mcp', 'noted_core', 'noted_mcp'},
    );
  });
}
