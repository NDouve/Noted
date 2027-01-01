// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Invariant 4 for the remote connector: no key access, no decryption code, and
// it writes only its own data folder and, on OneDrive, inboxes. The sign-in to Microsoft is no key: its token
// opens a file store, never an encrypted box. These tests walk everything the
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

  test('no encryption, key store, app or Flutter library is reachable', () {
    final package = RegExp(
      r'^package:(flutter|flutter_\w+|cryptography\w*|local_auth\w*|pointycastle|encrypt\w*|\w*sodium\w*|\w*secure_storage\w*|noted_app)/',
    );
    final word = RegExp(r'crypt|cipher|keystore|key_store|keychain|secret|password', caseSensitive: false);
    expect([
      for (final lib in graph)
        if (!lib.startsWith('package:crypto/'))
          if (package.hasMatch(lib) || lib == 'dart:ui' || word.hasMatch(lib.split('/').skip(1).join('/').split('noted_connector/').last))
            lib,
    ], isEmpty);
    // The pull keeps its copies with the whole core, which only it and what runs it
    // may use; the word above still finds nothing in there.
    expect(uses(RegExp(r'package:noted_core/noted_core\.dart')).keys.toSet(), {'microsoft.dart', 'mirror.dart', 'onedrive.dart'});
    expect(
      {
        for (final lib in graph)
          if (lib.startsWith('package:noted_core/src/storage/')) lib.split('/').last,
      },
      {
        // What noted_mcp reaches, and the routed read of binder files.
        'exclusive_publish.dart', 'drop_verified.dart', 'coordination.dart', 'dataless.dart', 'stored_read.dart',
        // The pull: how it replaces, moves and removes a file of its copy, and what it compares.
        'replace_if_unchanged.dart', 'exclusive_move.dart', 'file_stamp.dart', 'local_change.dart', 'quick_xor_hash.dart',
        // How the pull keeps a folder's moves in turn, which takes the locks from here.
        'folder_locks.dart',
        // Named by the core's one library, and used by nothing here.
        'page_store.dart', 'folder_walk.dart', 'archive_holds.dart',
      },
    );
    expect(uses(RegExp(r'\b(PageStore|FolderWalk|folderWalk|archiveHolds\w*)\b')), isEmpty);
    expect(uses(RegExp(r'\bFolderLocks\(\)')), {'mirror.dart': 1});
  });

  test('what noted_mcp has for local use is not used: the closed-app writer, codes, aliases, the link and its toolbox', () {
    final names = RegExp(
      r'\b(Closed\w+|AliasReader|AiLinkClient|LockHold|NotedMcpServer|NotedToolbox|publishExclusive\w*|dropVerified)\b',
    );
    expect(uses(names), isEmpty);
    // The one lock of Noted's that is taken: the change requests' writer holds it
    // through its write (0144).
    expect(uses(RegExp(r'\bLockGate\b')), {'request_writer.dart': 3}, reason: 'the import, the one take, and the path of the file that is never opened');
  });

  test('noted_sync and noted_auth are used in the OneDrive libraries only, and only what reads and the inbox', () {
    // filing.dart: the inbox's interface and why it couldn't be read.
    expect(uses(RegExp(r'package:noted_sync/')).keys.toSet(), {'filing.dart', 'microsoft.dart', 'mirror.dart', 'onedrive.dart'});
    expect(uses(RegExp(r'package:noted_auth/')).keys.toSet(), {'microsoft.dart'});
    // The one writer, made in one place and used in one other: it takes no name.
    expect(uses(RegExp(r'\bGraphInbox\s*\(')), {'onedrive.dart': 1});
    expect(uses(RegExp(r'\binbox\.(create|replace)\(')), {'filing.dart': 2});
    // No upload of the app's sync, no conflict copy, no other cloud, no browser flow.
    expect(uses(RegExp(r'\b(LoopbackFlow|WebDav\w*|\w*Push\w*|(?!createUploadSession\b)\w*Upload\w*)\b')), isEmpty);
    // The path of an inbox's request, in the rule for what may leave.
    expect(uses(RegExp(r'\bcreateUploadSession\b')), {'microsoft.dart': 1});
    expect(uses(RegExp(r'\b(PullEngine|retireCopy)\s*\(')), {'mirror.dart': 3}, reason: 'in the folders of CacheFolder: a pull, and a copy that ends or is given up');
  });

  test('sockets: the server listens in one place, and one library connects, to the address that was checked', () {
    expect(uses(RegExp(r'\b(HttpServer|ServerSocket|RawServerSocket|SecureServerSocket)\.\w+\(')), {'server.dart': 1});
    expect(uses(RegExp(r'\b(Socket|SecureSocket|RawSocket|RawSecureSocket|WebSocket|RawDatagramSocket)\.\w+\(')), {
      'outgoing.dart': 2,
    });
    // The metadata reader's, Microsoft's, and the health command's to this computer.
    expect(uses(RegExp(r'\bHttpClient\s*\(')), {'client_metadata.dart': 1, 'microsoft.dart': 1, 'command_line.dart': 1});
    expect(sources['command_line.dart'], contains("Uri(scheme: 'http', host: '127.0.0.1', port: port, path: '/')"));
    expect(uses(RegExp(r'\bInternetAddress\.lookup\b')), {'client_metadata.dart': 1, 'microsoft.dart': 1});
    expect(sources['outgoing.dart'], contains('Socket.connect(address, port)'), reason: 'to the address that was checked');
    expect(
      uses(RegExp(r'\b(SecurityContext\s*\(|badCertificateCallback|findProxy\w*)')).keys.toSet(),
      {'client_metadata.dart', 'microsoft.dart', 'command_line.dart'},
    );
    expect(uses(RegExp(r'badCertificateCallback')), isEmpty);
  });

  test('files: only the data folder\'s library and the change requests\' writer write, each only its own', () {
    final writes = RegExp(
      r'\.(create|createTemp|rename|delete|copy|setLastModified|truncate|setPosition|lock)(Sync)?\s*\(|\.write(From|String|Byte|AsBytes|AsString)(Sync)?\s*\(|\bopenWrite\b|FileMode\.\w+|\.open(Sync)?\s*\(',
    );
    // `.open(` and `.create(` of the connector's own types, and of its sessions, and
    // a sign-in taken out of the token store, which publishes its file anew. And the
    // new inbox, which is on OneDrive.
    final own = RegExp(
      r'\b(DataFolder|Journal|ConnectorStore|_sessions|sessions|files)\.(open|create)\(|\b_store\.delete\(AuthSession\.refreshKey\(|\binbox\.create\(folder, ',
    );
    expect({
      for (final e in sources.entries)
        if (e.key != 'data_folder.dart' && e.key != 'request_writer.dart' && writes.hasMatch(e.value.replaceAll(own, 'own('))) e.key,
    }, isEmpty);
    // The change requests' writer: a new file of its own beside the month's
    // file, and only the core's replacing, publishing and matched removal. With
    // exactly these calls taken out, the scan above finds nothing in it, in
    // either the blocking or the other form.
    final requests = sources['request_writer.dart']!;
    var rest = requests;
    for (final call in [
      '..createSync(exclusive: true)',
      'file.openSync(mode: FileMode.writeOnlyAppend)',
      'raf.writeFromSync(bytes)',
      'tmp.deleteSync()',
    ]) {
      expect(call.allMatches(rest).length, 1, reason: call);
      rest = rest.replaceFirst(call, '');
    }
    expect(writes.allMatches(rest).map((m) => m[0]), isEmpty);
    expect(requests, matches(RegExp(r'raf\.writeFromSync\(bytes\);\s+raf\.flushSync\(\);')));
    expect(RegExp(r'Directory\([^)]*\)\.create').hasMatch(requests), isFalse);
    expect(uses(RegExp(r'\breplaceIfUnchanged\s*\('))['request_writer.dart'], 5, reason: 'the header, the append, the probe, the put back, the copy of a set-aside file');
    expect(uses(RegExp(r'\bdeleteFileIfMatches\s*\('))['request_writer.dart'], 1, reason: 'a set-aside file whose every line is in the month\'s file');
    // The names: the month's queue file, its temporary ones, and a set-aside one
    // put back, removed or kept as a copy. Never a page, a binder file, Inbox.md
    // or a results file.
    expect(requests, contains("File('\$folder\$_sep.\$name.noted_connector-\$pid-\${newId()}.tmp')"));
    expect(requests, contains('if (!isRequestMonthName(name)) return _sent(send, _not(cantWrite));'));
    expect(requests, contains('if (!isRequestMonthName(name)) return false;'));
    expect(requests, contains('if (!isRequestMonthName(name) || '));
    expect(requests, contains("conflictCopyName(name, label: 'recovered', extension: '.jsonl')"));
    expect(RegExp(r'Inbox|binder\.json|\.md\b|requestResults\w*Name\(').hasMatch(requests), isFalse);
    final src = sources['data_folder.dart']!;
    int count(String of) => of.allMatches(src).length;
    expect(count('folder.createSync('), 1);
    expect(count('.createSync('), 3, reason: 'the data folder, a file in it, a folder of a copy or the mark beside it');
    expect(count('.renameSync('), 1);
    expect(count('.deleteSync('), 4, reason: 'a temporary file, an empty folder of a copy, the empty one in a copy that isn\'t used yet, the mark of a refused folder');
    expect(count('.writeFromSync('), 1);
    expect(src, matches(RegExp(r'f\.writeFromSync\(bytes\);\s+f\.flushSync\(\);')), reason: 'no write is answered before it is flushed');
    expect(count('FileMode.append'), 3, reason: 'the lock, the question whether it holds, a write');
    expect(RegExp(r'FileMode\.(?!append\b)').hasMatch(src), isFalse, reason: 'nothing is overwritten in place');
    expect(uses(RegExp(r'\bLink\s*\(')), isEmpty);
    // This very program, asked whether a second process is refused the lock.
    expect(uses(RegExp(r'\bProcess\.\w+\(')), {'command_line.dart': 1});
    expect(sources['command_line.dart'], contains('Process.run(program,'));
    expect(sources['command_line.dart'], contains('program = Platform.resolvedExecutable'));
    expect(uses(RegExp(r'\bIsolate\.')), {'derivations.dart': 1});
    expect(uses(RegExp(r'''['"]dart:ffi['"]''')), {'data_folder.dart': 1});
    expect(uses(RegExp('lookupFunction')), {'data_folder.dart': 1});
  });

  test('the folders, the queues, the log and the cut never reach the tokens, the store or the sign-in', () {
    const signIn = {'state', 'store', 'journal', 'authority', 'owner_sessions', 'consent', 'setup', 'tokens', 'clients', 'client_metadata'};
    for (final name in ['storage', 'binder_folders', 'local_storage', 'outgoing', 'microsoft', 'mirror', 'filing', 'onedrive', 'derivations', 'access_log', 'cut', 'request_writer']) {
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

  test('the package depends on crypto, dart_mcp, http and Noted\'s own packages only', () {
    final pubspec = File('pubspec.yaml').readAsStringSync().replaceAll('\r\n', '\n');
    final deps = RegExp(r'^dependencies:\n((?:  .*\n|\s*#.*\n|\n)*)', multiLine: true).firstMatch(pubspec)![1]!;
    expect(
      {for (final m in RegExp(r'^  (\w+):', multiLine: true).allMatches(deps)) m[1]},
      {'crypto', 'dart_mcp', 'http', 'noted_auth', 'noted_core', 'noted_mcp', 'noted_sync'},
    );
  });
}
