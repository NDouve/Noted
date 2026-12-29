// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Invariant 4: the MCP server is a separate executable with no key access
// and no decryption code. These tests walk everything the executable can
// import and fail on any library that could hold keys, encryption or the
// live screen.
void main() {
  // flutter test runs from packages/noted_mcp.
  final config = jsonDecode(File('../../.dart_tool/package_config.json').readAsStringSync()) as Map<String, Object?>;
  final configDir = Directory('../../.dart_tool').absolute.uri;
  final packages = <String, Uri>{
    for (final p in (config['packages']! as List).cast<Map<String, Object?>>())
      p['name']! as String: configDir.resolve('${p['rootUri']}/').resolve('${p['packageUri'] ?? 'lib/'}'),
  };

  /// Every library reachable from [entry], as `package:` or file URIs, with
  /// the `dart:` libraries it uses.
  // Every library in the graph, third-party included, that imports dart:ffi.
  final ffiImporters = <String>{};

  Set<String> reachable(Uri entry) {
    final seen = <String>{};
    final todo = <Uri>[entry];
    final directive = RegExp(r'''^\s*(?:import|export|part)\s+['"]([^'"]+)['"]''', multiLine: true);
    while (todo.isNotEmpty) {
      final uri = todo.removeLast();
      if (!seen.add(uri.toString())) continue;
      if (uri.scheme == 'dart') continue;
      final file = uri.scheme == 'package'
          ? File.fromUri(packages[uri.pathSegments.first]!.resolve(uri.pathSegments.skip(1).join('/')))
          : File.fromUri(uri);
      for (final m in directive.allMatches(file.readAsStringSync())) {
        final target = Uri.parse(m.group(1)!);
        if (target.toString() == 'dart:ffi') ffiImporters.add(uri.toString());
        todo.add(target.hasScheme ? target : (uri.scheme == 'package' ? uri.resolveUri(target) : file.uri.resolveUri(target)));
      }
    }
    return seen;
  }

  final entry = File('bin/noted_mcp.dart').absolute.uri;
  final graph = reachable(entry);

  test('dart:ffi is imported by the exclusive publisher and the dataless check and by no other library in the whole graph', () {
    expect(ffiImporters, {
      'package:noted_core/src/storage/exclusive_publish.dart',
      'package:noted_core/src/storage/dataless.dart',
    });
  });

  test('the page mover and the file stamp are unreachable from the executable (they rename and stamp files)', () {
    expect(graph, isNot(contains('package:noted_core/src/storage/exclusive_move.dart')));
    expect(graph, isNot(contains('package:noted_core/src/storage/file_stamp.dart')));
  });

  test('the walk sees the server and the read-only core', () {
    expect(graph, contains('package:noted_mcp/noted_mcp.dart'));
    expect(graph, contains('package:noted_core/noted_core_read.dart'));
    expect(graph, contains('package:dart_mcp/server.dart'));
  });

  test('no encryption, key, FFI or Flutter library is reachable (package:crypto is allowed, SHA-256 only: see below)', () {
    final forbiddenPackages = RegExp(r'^package:(flutter|flutter_\w+|cryptography\w*|local_auth\w*|pointycastle|encrypt\w*|\w*sodium\w*|\w*secure_storage\w*)/');
    final forbiddenWords = RegExp(r'crypt|cipher|keystore|key_store|keychain|secret|password', caseSensitive: false);
    final bad = [
      for (final lib in graph)
        // package:crypto is allowed (its use is checked in the SHA-256 test).
        if (!lib.startsWith('package:crypto/') &&
            (forbiddenPackages.hasMatch(lib) ||
            lib == 'dart:ui' ||
            forbiddenWords.hasMatch(lib.split('/').skip(1).join('/'))))
          lib,
    ];
    expect(bad, isEmpty);
  });

  test('of Noted\'s own code only the read-only core and the server itself are reachable', () {
    const allowedCore = {'ai', 'binder', 'format', 'json', 'model', 'search', 'steward', 'tree'};
    // The storage files, exactly: the exclusive publisher, the checked drop, the coordination hook (dart:async and dart:io only; empty in the server) and the dataless check (metadata only) the narrow writer and the library use.
    const storage = {
      'package:noted_core/src/storage/exclusive_publish.dart',
      'package:noted_core/src/storage/drop_verified.dart',
      'package:noted_core/src/storage/coordination.dart',
      'package:noted_core/src/storage/dataless.dart',
    };
    final bad = [
      for (final lib in graph)
        if (lib.startsWith('package:noted') && !lib.startsWith('package:noted_mcp/') && !storage.contains(lib))
          if (!lib.startsWith('package:noted_core/') ||
              lib == 'package:noted_core/noted_core.dart' ||
              (lib.startsWith('package:noted_core/src/') && !allowedCore.contains(lib.split('/')[2])))
            lib,
    ];
    expect(bad, isEmpty, reason: 'no canvas, box modules, storage writes, attachments or the full core');
    expect(
      {for (final lib in graph) if (lib.startsWith('package:noted_core/src/storage/')) lib},
      storage,
      reason: 'the allowed storage files are exactly exclusive_publish, drop_verified, coordination, dataless',
    );
  });

  /// The source of every Noted library in the graph (the server, the
  /// executable's entry and the core files it reaches), with comments cut.
  Map<String, String> notedSources() {
    final out = <String, String>{};
    for (final lib in graph) {
      if (lib.startsWith('dart:')) continue;
      if (!lib.startsWith('package:noted') && !lib.startsWith('file:')) continue;
      final uri = Uri.parse(lib);
      final file = uri.scheme == 'package'
          ? File.fromUri(packages[uri.pathSegments.first]!.resolve(uri.pathSegments.skip(1).join('/')))
          : File.fromUri(uri);
      out[lib] = file.readAsStringSync().split(RegExp(r'\r?\n')).where((l) => !l.trimLeft().startsWith('//')).join('\n');
    }
    return out;
  }

  const linkClient = 'package:noted_mcp/src/link_client.dart';
  const closedWriter = 'package:noted_mcp/src/closed_writer.dart';
  const runningProbe = 'package:noted_mcp/src/running_probe.dart';
  const projectKeys = 'package:noted_mcp/src/project_keys.dart';
  const exclusivePublish = 'package:noted_core/src/storage/exclusive_publish.dart';
  const dropVerifiedLib = 'package:noted_core/src/storage/drop_verified.dart';

  test('the dataless check: metadata only, two leaf lstat lookups, no native memory of its own', () {
    const dataless = 'package:noted_core/src/storage/dataless.dart';
    final src = notedSources()[dataless]!;
    // Its imports: dart:ffi, dart:io, dart:typed_data and nothing else.
    expect(
      RegExp(r'''^\s*import\s+['"]([^'"]+)['"]''', multiLine: true).allMatches(src).map((m) => m.group(1)).toSet(),
      {'dart:ffi', 'dart:io', 'dart:typed_data'},
    );
    // The lookups are exactly lstat and lstat$INODE64, each a leaf call.
    final lookups = RegExp(r'@Native<[^\n]*>\(([^)]*)\)').allMatches(src).map((m) => m.group(1)!).toList();
    final names = {
      for (final l in lookups) RegExp(r"symbol:\s*r?'([\w$]+)'").firstMatch(l)!.group(1),
    };
    expect(names, {'lstat', r'lstat$INODE64'});
    expect(lookups.length, 2);
    for (final l in lookups) {
      expect(l, contains('isLeaf: true'));
    }
    expect(RegExp(r'\bexternal\b').allMatches(src).length, lookups.length);
    expect(RegExp(r'lookupFunction|\.lookup\(').hasMatch(src), isFalse, reason: 'no other lookup');
    expect(RegExp('malloc|calloc|free|Arena|allocate').hasMatch(src), isFalse);
    // No write call (the write-API scan covers it too).
    expect(RegExp(r'\.(rename|delete|create|open|writeAs\w+)\w*\(').hasMatch(src), isFalse);
  });
  test('crypto is SHA-256 and HMAC-SHA256 only: `show sha256` in the code format and the inbox, `show Hmac, sha256` in the link and the project binding, nothing else hashes', () {
    final sources = notedSources();
    final imports = RegExp(r'''^\s*(?:import|export)\s+['"]package:crypto/[^'"]*['"][^;]*;''', multiLine: true);
    final found = {
      for (final e in sources.entries)
        for (final m in imports.allMatches(e.value)) '${e.key}: ${m.group(0)!.trim()}',
    };
    expect(found, {
      'package:noted_core/src/ai/ai_code_format.dart: import \'package:crypto/crypto.dart\' show sha256;',
      'package:noted_core/src/ai/ai_link.dart: import \'package:crypto/crypto.dart\' show Hmac, sha256;',
      'package:noted_core/src/ai/project_binding.dart: import \'package:crypto/crypto.dart\' show Hmac, sha256;',
      'package:noted_core/src/format/inbox_file.dart: import \'package:crypto/crypto.dart\' show sha256;',
    });
    // No other digest, MAC or crypto API is named by any Noted library in the graph. Hmac is named in
    // the link helper (a MAC key that unlocks no data; it verifies the app's proof) and in the project
    // binding (a remote connection's project key, checked by its hash; it unlocks no data either).
    const linkLib = 'package:noted_core/src/ai/ai_link.dart';
    const bindingLib = 'package:noted_core/src/ai/project_binding.dart';
    final other = RegExp(r'\b(md5|sha1|sha224|sha384|sha512|Digest|Hash|AccumulatorSink|ByteConversionSink)\b');
    final bad = [
      for (final e in sources.entries)
        if (other.hasMatch(e.value)) e.key,
    ];
    expect(bad, isEmpty);
    expect([for (final e in sources.entries) if (RegExp(r'\bHmac\b').hasMatch(e.value)) e.key]..sort(), [linkLib, bindingLib]);
    // sha256 is used in those four libraries only.
    expect([for (final e in sources.entries) if (RegExp(r'\bsha256\b').hasMatch(e.value)) e.key]..sort(), [
      'package:noted_core/src/ai/ai_code_format.dart',
      linkLib,
      bindingLib,
      'package:noted_core/src/format/inbox_file.dart',
    ]);
  });

  test('randomness: only Random.secure, in the id and session-id helpers', () {
    final bad = [
      for (final e in notedSources().entries)
        if (RegExp(r'\bRandom\s*\(|\bRandom\.(?!secure\b)').hasMatch(e.value)) e.key,
    ];
    expect(bad, isEmpty, reason: 'only Random.secure()');
    final users = [
      for (final e in notedSources().entries)
        if (RegExp(r'\bRandom\b').hasMatch(e.value)) e.key,
    ]..sort();
    expect(users, [
      'package:noted_core/src/model/ids.dart',
      'package:noted_mcp/src/closed_access.dart',
      'package:noted_mcp/src/closed_writer.dart',
      'package:noted_mcp/src/toolbox.dart',
    ]);
  });

  test('the source scan covers the server, the link client and the core', () {
    final names = notedSources().keys;
    expect(names, contains(linkClient));
    expect(names, contains('package:noted_mcp/src/library.dart'));
    expect(names, contains('package:noted_mcp/src/toolbox.dart'));
    expect(names, contains('package:noted_core/src/ai/ai_access.dart'));
    expect(names, contains('package:noted_core/src/ai/ai_link.dart'));
    expect(names, contains(dropVerifiedLib));
    expect(names, contains('package:noted_core/src/ai/inbox_receipt_log.dart'));
    expect(names, containsAll([for (final n in ['connection', 'inbox_append', 'inbox_filing', 'local_filing', 'remote_tools'])'package:noted_mcp/src/$n.dart']));
    expect(names.where((n) => n.startsWith('file:')), isNotEmpty, reason: 'the executable\'s entry');
  });

  test('file-writing APIs appear only in the narrow writer: no Noted library it reaches writes a file', () {
    final writes = {
      'open': RegExp(r'\.open(Sync)?\s*\('),
      'RandomAccessFile write': RegExp(r'\.(writeString|writeFrom|writeByte|truncate)(Sync)?\s*\('),
      'writeAsString': RegExp(r'\bwriteAsString(Sync)?\s*\('),
      'writeAsBytes': RegExp(r'\bwriteAsBytes(Sync)?\s*\('),
      'openWrite': RegExp(r'\bopenWrite\s*\('),
      'FileMode.write/append': RegExp(r'\bFileMode\.(write|append|writeOnly|writeOnlyAppend)\b'),
      // Any create/copy/touch call, except a model constructor such as
      // `PageMeta.create(` (a capitalised type name before the dot).
      'create/copy': RegExp(
        r'(?:(?<![A-Za-z0-9_.])(?![A-Z])[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*|\))'
        r'\s*\.(?:create|createTemp|copy|setLastModified)(?:Sync)?\s*\(',
      ),
      'File/Directory create': RegExp(r'\b(File|Directory|Link)\s*\([^)]*\)\s*\.create'),
      'createSync': RegExp(r'\.createSync\s*\('),
      // On any receiver, with a dot or a cascade.
      'createTemp/copy/cascade': RegExp(r'\.\.?(?:createTemp|copy)(?:Sync)?\s*\(|\.\.create(?:Sync)?\s*\('),
      'Isolate': RegExp(r'\bIsolate\.(spawn|spawnUri|run)\b'),
      'rename': RegExp(r'\.rename(Sync)?\s*\('),
      'delete': RegExp(r'\.delete(Sync)?\s*\('),
      'Link': RegExp(r'(?<![A-Za-z0-9_])Link\s*\('),
      'Process': RegExp(r'\bProcess\.(run|start|runSync)\b'),
    };
    final sources = notedSources();
    final bad = [
      for (final e in sources.entries)
        if (e.key != closedWriter)
          for (final w in writes.entries)
            // The running probe opens one file, read-only (checked below).
            if (!(e.key == runningProbe && w.key == 'open') &&
                // The exclusive publisher loads the OS library (`DynamicLibrary.open`);
                // its calls are checked in their own test below.
                !(e.key == exclusivePublish && w.key == 'open') &&
                // The checked drop renames and deletes once each (checked below).
                !(e.key == dropVerifiedLib && (w.key == 'rename' || w.key == 'delete')) &&
                // The project keys are derived in an isolate (checked below).
                !(e.key == projectKeys && w.key == 'Isolate') &&
                w.value.hasMatch(e.value))
              '${e.key}: ${w.key}',
    ];
    expect(bad, isEmpty);
    // `.create(` / `.createSync(` on any receiver: only these model
    // constructors (`PageMeta.create(`, ...) are allowed, by name.
    const modelConstructors = {'Binder', 'BoxRecord', 'PageMeta', 'NotedPage'};
    final create = RegExp(r'([A-Za-z_][A-Za-z0-9_]*|[)\]])\s*\.create(?:Sync)?\s*\(');
    final badCreate = [
      for (final e in sources.entries)
        if (e.key != closedWriter)
          for (final m in create.allMatches(e.value))
            if (!modelConstructors.contains(m.group(1))) '${e.key}: ${m.group(0)}',
    ];
    expect(badCreate, isEmpty);
    final keys = sources[projectKeys]!;
    expect(writes['Isolate']!.allMatches(keys).length, 1);
    expect(keys, contains('Isolate.run(() => deriveProjectKey(phrase, salt))'));
    final probe = sources[runningProbe]!;
    expect(writes['open']!.allMatches(probe).length, 1);
    expect(probe, contains('FileMode.read'));
    expect(RegExp(r'FileMode\.(?!read\b)').hasMatch(probe), isFalse, reason: 'read-only');
    expect(probe, contains('FileLock.shared'));
    expect(probe, isNot(contains('FileLock.exclusive')));
    // The narrow writer itself: exactly its three jobs (the log, a page
    // replacement, a steward's new page) and nothing wider.
    final src = sources[closedWriter]!;
    int count(RegExp r) => r.allMatches(src).length;
    final allowedHere = {
      'open',
      'RandomAccessFile write',
      'FileMode.write/append',
      'rename',
      'create/copy',
      'createSync',
    };
    expect(count(writes['create/copy']!), 1, reason: 'the temporary file of a replacement or of a steward\'s new page, created exclusively');
    expect(src, contains('file.createSync(exclusive: true);'));
    expect([for (final w in writes.entries) if (!allowedHere.contains(w.key) && w.value.hasMatch(src)) w.key], isEmpty);
    expect(count(writes['open']!), 2, reason: 'the log, for appending; the temporary file just made');
    expect(count(RegExp(r'\bFileMode\.append\b')), 1);
    expect(count(RegExp(r'\bFileMode\.(write|writeOnly|writeOnlyAppend)\b')), 1);
    expect(src, contains('final raf = file.openSync(mode: FileMode.writeOnlyAppend);'));
    expect(count(writes['RandomAccessFile write']!), 3, reason: 'the log line; the new text into the temporary file, emptied again when it doesn\'t fit');
    expect(src, contains('raf.writeFromSync(text);'));
    expect(src, contains('raf.truncateSync(0);'));
    // Filled only once the handle is known to be of the file made, in its folder.
    expect(
      src.indexOf('if (!home.stands || publicationStamp(file.path) != made) return false;'),
      inInclusiveRange(src.indexOf('FileMode.writeOnlyAppend'), src.indexOf('raf.writeFromSync(text);')),
    );
    // Move-aside publication, by shape. The new text goes to a temporary
    // file (one create, one write); the page file is moved aside once; every
    // other move goes through the exclusive publisher, which never replaces.
    expect(count(writes['rename']!), 1, reason: 'the one move aside');
    expect(src, contains('await file.rename(aside.path);'));
    expect(RegExp(r'\bpublishExclusive(If)?\s*\(').hasMatch(src), isFalse, reason: 'only through the `publish` seam, defaulting to it');
    expect(src, contains('publish = publish ?? publishExclusive'));
    expect(
      count(RegExp(r'\bpublish\(')),
      6,
      reason:
          'the exclusivity probe; publish the new text; put the aside back; give a kept inbox a copy\'s name again; publish a new page; '
          'give another\'s file at the temporary name its name again',
    );
    expect(src, contains('if (dropped.file?.path == drop && await tmp.home.standsSoon()) await publish(File(drop), name);'));
    expect(src, contains('await home.standsSoon() && await publish(aside, file.path);'), reason: 'put back in its own folder only');
    expect(src, contains('if (!await home.standsSoon() || await publish(kept, name)) return;'));
    // A new page is published only at a name nothing holds, after the hold's check.
    expect(src, contains('if (!await publish(staged.file, target)) return PageCreate.taken;'));
    expect(src.indexOf('if (mayCommit != null && !mayCommit()) return PageCreate.busy;'), lessThan(src.indexOf('publish(staged.file, target)')));
    expect(src, contains('if (!staged.stands) return PageReplace.busy;\n      if (!await publish(staged.file, probe.path)) return PageReplace.refused;'));
    // The exclusivity probe comes before anything moves.
    expect(src.indexOf('publish(staged.file, probe.path)'), lessThan(src.indexOf('await file.rename(aside.path);')));
    expect(src, contains('published = await publish(staged.file, file.path);'));
    // Deletes: none of its own. A temporary file (a replacement's or a new
    // page's) and the aside go only through the checked drop.
    expect(count(writes['delete']!), 0);
    expect(count(RegExp(r'\bdropVerified\(')), 2);
    expect(src, contains('if (!await tmp.home.standsSoon() || !tmp.isOwn()) return;'));
    expect(src, contains('stillAllowed: () => tmp.home.stands && (tmp.isOwn(drop) || tmp.isOwn(name)),'));
    expect(src, contains("import 'package:noted_core/src/storage/drop_verified.dart' show definitelyRefused, dropVerified, isSharingViolation, noStampsHere, verifiedSuffix;"));
    final afterAside = src.substring(src.indexOf('await file.rename(aside.path);'), src.indexOf('Future<bool> _putBack'));
    // The aside is dropped only once the new text is published, never in a
    // changed or busy branch; the temporary file only in the final clause.
    expect(afterAside.indexOf('dropVerified('), greaterThan(afterAside.indexOf('if (!published) return PageReplace.busy;')));
    expect(afterAside, contains(r"'${aside.path}.$pid-"));
    expect(afterAside, contains(r'$verifiedSuffix'));
    // The drop: dart:io only, one rename and one synchronous delete, nothing else.
    final dv = sources[dropVerifiedLib]!;
    expect(RegExp(r'''^\s*import\s+['"]([^'"]+)['"]''', multiLine: true).allMatches(dv).map((m) => m.group(1)).toList(), ['dart:io']);
    expect(RegExp(r'\bRandom\b|sha256|crypto|dart:ffi|publishExclusive').hasMatch(dv), isFalse);
    expect(writes['rename']!.allMatches(dv).length, 1);
    expect(writes['delete']!.allMatches(dv).length, 1);
    expect(dv, contains('await aside.rename(dropPath);'));
    expect(dv, contains('drop.deleteSync();'));
    expect([for (final w in writes.entries) if (w.key != 'rename' && w.key != 'delete' && w.value.hasMatch(dv)) w.key], isEmpty);
    expect(
      ([for (final e in sources.entries) if (RegExp(r'\bdropVerified\b').hasMatch(e.value)) e.key]..sort()),
      [dropVerifiedLib, closedWriter],
    );
    expect(afterAside.indexOf('_cleanUp(tmp'), greaterThan(afterAside.indexOf('finally')));
    // Nothing is written at the page's path after the move aside.
    expect(RegExp(r'writeAs|\.create\(|\.open\(|FileMode').hasMatch(afterAside), isFalse);
    // A kept copy is a conflict-copy name the core's scanner reads.
    expect(src, contains(r'$stem-NOTED-MCP-'));
    // The publisher: Windows MoveFileExW without a replace flag; POSIX link then
    // unlink (no rename); and the writer is its only caller.
    final pub = sources[exclusivePublish]!;
    // MoveFileExW and GetLastError are leaf calls, so the error code read right
    // after the move is the move's (task 4, run 2026-12-13-01).
    expect(pub, contains("lookupFunction<_MoveFileExC, _MoveFileExD>('MoveFileExW', isLeaf: true)"));
    expect(pub, contains("lookupFunction<_LastErrorC, _LastErrorD>('GetLastError', isLeaf: true)"));
    expect(pub, contains('move(a, b, 0)'));
    expect(pub, isNot(contains('REPLACE_EXISTING')));
    expect(pub, contains("lookupFunction<_Link2C, _Link2D>('link')"));
    expect(pub, contains("lookupFunction<_UnlinkC, _UnlinkD>('unlink')"));
    expect(RegExp(r"lookupFunction<[^>]*>\('(\w+)'(?:, isLeaf: true)?\)").allMatches(pub).map((m) => m.group(1)).toSet(), {
      'MoveFileExW',
      'GetLastError',
      'LocalAlloc',
      'LocalFree',
      'CreateFileW',
      'GetFileInformationByHandleEx',
      'CloseHandle',
      'link',
      'unlink',
      'malloc',
      'free',
    });
    // The publication identity (discovery R-1) is metadata only: one handle
    // that asks for attributes (FILE_READ_ATTRIBUTES) on an existing file, never
    // through a link, and nothing read or written through it.
    expect(RegExp(r'createFile\(').allMatches(pub).length, 1);
    expect(pub, contains('createFile(name, 0x80, 0x7, nullptr, 3, 0x00200000 | 0x02000000, 0)'));
    expect(RegExp(r"'(ReadFile|WriteFile|DeviceIoControl|SetFileInformationByHandle)'").hasMatch(pub), isFalse);
    for (final e in sources.entries) {
      if (e.key == exclusivePublish || e.key == closedWriter) continue;
      expect(e.value.contains('publishExclusive'), isFalse, reason: e.key);
      // The publish stand-in is a test-only constructor parameter.
      expect(RegExp(r'\bpublish\s*:').hasMatch(e.value), isFalse, reason: e.key);
    }
    expect(src, contains('endsWith(pageExtension)'), reason: 'only page files');
    expect(src, contains('followLinks: false'), reason: 'never through a link');
    expect(src, contains('resolveSymbolicLinks'), reason: 'inside a listed folder, by real path');
    expect(src, isNot(contains('Socket')));
    // Beside page files it touches one more name, `Inbox.md` in exactly this case,
    // and its own moved-aside form of it (invariant 4 (4)).
    expect(src, contains('!(await inboxNames(File(path).parent.path)).isExact'));
    expect(src, contains(r"RegExp(r'^Inbox-NOTED-MCP-[0-9a-f]{16}\.md(\.[0-9]+-[0-9a-f]+-[0-9a-f]+\.cas-verified)?$')"));
    expect(RegExp(r"'\.\w+'").allMatches(src).map((m) => m.group(0)).toSet(), {"'.canvas'", "'.md'"}, reason: 'no other kind of file');
    // Nothing else in the package reaches the writer's methods except the
    // closed-app access, and for the inbox and the log it holds meanwhile the
    // local filing (and the tests of both).
    List<String> callers(RegExp call) => [
      for (final e in sources.entries)
        if (e.key.startsWith('package:noted_mcp/') && e.key != closedWriter && call.hasMatch(e.value)) e.key,
    ];
    expect(callers(RegExp(r'\b(replacePage|createPage|appendLog)\(')), ['package:noted_mcp/src/closed_access.dart']);
    expect(callers(RegExp(r'\b(replaceInbox|createInbox|restoreInbox|holdLog)\(')), ['package:noted_mcp/src/local_filing.dart']);
    // The binder file writer lives in the full core only.
    expect(sources.keys, isNot(contains('package:noted_core/src/binder/binder_store.dart')));
    expect(sources.keys, contains('package:noted_core/src/binder/binder.dart'));
  });

  test('the coordination hook stays empty in the server: only coordination.dart names a coordinator', () {
    const coordination = 'package:noted_core/src/storage/coordination.dart';
    final sources = notedSources();
    expect(sources.keys, contains(coordination));
    // Any mention: prefixed, generic or aliased forms are caught too.
    final names = RegExp('registerCoordinator|StorageCoordinator', caseSensitive: false);
    expect(names.hasMatch('class A implements StorageCoordinator {}'), isTrue);
    expect(names.hasMatch('class A extends x.StorageCoordinator<int> {}'), isTrue);
    expect(names.hasMatch('registerCoordinator(root, c);'), isTrue);
    expect(names.hasMatch('final StorageCoordinator? c;'), isTrue);
    expect(names.hasMatch('coordinated(write, body)'), isFalse);
    final bad = [
      for (final e in sources.entries)
        if (e.key != coordination && names.hasMatch(e.value)) e.key,
    ];
    expect(bad, isEmpty);
  });

  test('the library that reads the alias store has no write API: the store writer and the file lock are unreachable (0272)', () {
    const reader = 'package:noted_mcp/src/alias_reader.dart';
    const parse = 'package:noted_core/src/ai/ai_alias.dart';
    final sources = notedSources();
    expect(sources.keys, containsAll([reader, parse]));
    expect(graph, isNot(contains('package:noted_core/src/ai/ai_alias_store.dart')));
    expect(graph, isNot(contains('package:noted_core/src/ai/locked_file.dart')));
    // The reader only reads: one `readAsBytes`, and nothing that creates, opens, writes, renames or deletes.
    final src = sources[reader]!;
    expect(RegExp(r'\.readAsBytes\(').allMatches(src).length, 1);
    expect(RegExp(r'\.(open|create|rename|delete|copy|lock|unlock|writeAs\w+|openWrite)\w*\(').hasMatch(src), isFalse);
    // The parse and the name rules are pure: no dart:io, no file or random use.
    final p = sources[parse]!;
    expect(RegExp(r'''^\s*import\s+['"]([^'"]+)['"]''', multiLine: true).allMatches(p).map((m) => m.group(1)).toSet(), {
      'dart:convert',
      'ai_code_format.dart',
    });
    // No Noted library in the graph writes a file named for the store.
    expect([for (final e in sources.entries) if (e.key != reader && e.key != parse && e.value.contains('aiAliasFileName')) e.key], isEmpty);
  });

  test('the server only reads the grants file: its parse is pure, and the app\'s publisher is unreachable', () {
    const reader = 'package:noted_mcp/src/local_grant_reader.dart';
    const parse = 'package:noted_core/src/ai/local_grants.dart';
    final sources = notedSources();
    expect(sources.keys, containsAll([reader, parse, for (final n in ['local_access', 'local_view']) 'package:noted_mcp/src/$n.dart']));
    expect(graph, isNot(contains('package:noted_core/src/ai/local_grant_store.dart')));
    final src = sources[reader]!;
    expect(RegExp(r'\.readAsBytes\(').allMatches(src).length, 1);
    expect(RegExp(r'\.(open|create|rename|delete|copy|lock|unlock|writeAs\w+|openWrite)\w*\(').hasMatch(src), isFalse);
    expect(sources[parse], isNot(contains('dart:io')));
    expect([for (final e in sources.entries) if (e.key != reader && e.key != parse && e.value.contains('localGrantsFileName')) e.key], isEmpty);
  });

  test('the gate is the only user of the running lock (run 2026-11-06-02)', () {
    final sources = notedSources();
    final named = [
      for (final e in sources.entries)
        if (e.value.contains('aiRunningLockFileName')) e.key,
    ];
    expect(named, [runningProbe], reason: 'only the gate names the running-lock file');
    final lockCalls = RegExp(r'\.(lock|lockSync|unlock|unlockSync)\s*\(');
    final users = [
      for (final e in sources.entries)
        if (lockCalls.hasMatch(e.value)) e.key,
    ]..sort();
    expect(users, [closedWriter, runningProbe]);
    // In the writer, the lock calls are inside appendLog, on the log file.
    final src = sources[closedWriter]!;
    final start = src.indexOf('Future<bool> appendLog(');
    final end = src.indexOf('static bool _isLockViolation');
    expect(start, greaterThan(0));
    expect(end, greaterThan(start));
    expect(lockCalls.hasMatch(src.substring(0, start)), isFalse);
    expect(lockCalls.hasMatch(src.substring(end)), isFalse);
    final open = RegExp(r'\.open\s*\(');
    expect(open.allMatches(src.substring(start, end)).length, 1, reason: 'the one open in appendLog');
    expect(src.substring(start, end), contains('_log.open(mode: FileMode.append)'), reason: 'on the log file');
    expect(open.allMatches(src).length, 1, reason: 'no other asynchronous open in the writer');
  });

  test('only the link client touches a socket, HTTP or WebSocket API', () {
    final net = RegExp(
      r'\b(Socket|ServerSocket|RawSocket|RawServerSocket|SecureSocket|RawSecureSocket|RawDatagramSocket|HttpClient|HttpServer|WebSocket|InternetAddress|NetworkInterface)\b|dart:(io_http|html)',
    );
    final bad = [
      for (final e in notedSources().entries)
        if (e.key != linkClient && net.hasMatch(e.value)) e.key,
    ];
    expect(bad, isEmpty);
  });

  test('the link client connects to the loopback address only', () {
    final src = notedSources()[linkClient]!;
    expect(RegExp(r'Socket\.connect\(\s*InternetAddress\.loopbackIPv4\s*,').allMatches(src), hasLength(1));
    expect(RegExp(r'\.(connect|bind|listen)\(').allMatches(src).length, 1, reason: 'one connect, no listener');
    // The only address the file names is the loopback one: nothing is parsed from a file or an argument.
    expect(RegExp(r'InternetAddress\b').allMatches(src).length, 1);
    expect(src, isNot(contains('InternetAddress(')));
    expect(src, isNot(contains('InternetAddress.anyIPv')));
    expect(src, isNot(contains('lookup')));
    expect(src, isNot(contains('SecurityContext')));
  });

  test('no code of the server sets a test seam of the writer or of the filing', () {
    // The analyzer's `@visibleForTesting` comes from package:meta, which the
    // server doesn't depend on (see the last test here).
    final seams = <String>{};
    for (final path in ['lib/src/closed_writer.dart', 'lib/src/local_filing.dart']) {
      final lines = File(path).readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final doc = <String>[];
        while (i < lines.length && lines[i].startsWith('  ///')) {
          doc.add(lines[i++]);
        }
        if (!doc.join(' ').contains(RegExp(r'[Tt]est (seam|hook)'))) continue;
        // The members right below the comment.
        final before = seams.length;
        for (; i < lines.length && lines[i].startsWith(RegExp(r'  \S')) && !lines[i].startsWith('  //'); i++) {
          if (RegExp(r'(\w+)(?: = .*|;)$').firstMatch(lines[i]) case final m?) seams.add(m.group(1)!);
        }
        expect(seams.length, greaterThan(before), reason: 'no member found below: ${doc.first}');
      }
    }
    expect(
      seams,
      containsAll([
        'beforePublish', 'beforeAsideDelete', 'afterFinalRead', 'stampOf', 'sharingRetryDelays', 'afterAside', 'beforeCreate', //
        'beforeStaging', 'beforeProbe', 'beforeStagedCheck',
        'clock', 'lockWait', 'makeWriter', 'writeLine', 'beforeTry', 'afterReceipt', 'beforeAnswer', 'identityOf',
      ]),
    );
    final set = RegExp('\\.(${seams.join('|')})\\s*\\??\\??=(?![=>])');
    expect(set.hasMatch('w..lockWait = x'), isTrue);
    expect(set.hasMatch('w.stampOf ??= x'), isTrue);
    expect(set.hasMatch('if (w.stampOf == null) {}'), isFalse);
    expect(
      [
        for (final MapEntry(key: lib, value: src) in notedSources().entries)
          for (final m in set.allMatches(src)) '${lib.split('/').last}: ${m.group(1)}',
      ],
      // Handed on from the reader's own seam, null in production.
      ['closed_access.dart: beforeAsideDelete'],
    );
  });

  test('only exclusive_move.dart assigns the non-link publisher, in any non-test source', () {
    // Every library of Noted's own code, not only the server's graph: the hook
    // that lets Android rename instead of link must be set in one place.
    final assign = RegExp(r'\bnonLinkPublisher\s*=(?!=)');
    expect(assign.hasMatch('nonLinkPublisher = publishByRename;'), isTrue);
    expect(assign.hasMatch('x.nonLinkPublisher=f;'), isTrue);
    expect(assign.hasMatch('if (nonLinkPublisher == null) {}'), isFalse);
    final roots = [
      for (final d in ['../noted_core/lib', '../noted_mcp/lib', '../noted_connector/lib', '../noted_sync/lib', '../../app/lib'])
        if (Directory(d).existsSync()) Directory(d),
      if (Directory('../boxes').existsSync())
        for (final e in Directory('../boxes').listSync())
          if (e is Directory && Directory('${e.path}/lib').existsSync()) Directory('${e.path}/lib'),
    ];
    final seen = <String>[];
    final assigned = <String>[];
    for (final dir in roots) {
      for (final f in dir.listSync(recursive: true)) {
        if (f is! File || !f.path.endsWith('.dart')) continue;
        final name = f.path.replaceAll('\\', '/');
        seen.add(name);
        final text = f.readAsStringSync().split(RegExp(r'\r?\n')).where((l) => !l.trimLeft().startsWith('//')).join('\n');
        if (assign.hasMatch(text)) assigned.add(name.split('/').last);
      }
    }
    expect(seen.any((n) => n.endsWith('storage/exclusive_move.dart')), isTrue, reason: 'the walk finds the core');
    expect(seen.any((n) => n.endsWith('app/lib/main.dart')), isTrue, reason: 'the walk finds the app');
    expect(assigned, ['exclusive_move.dart']);
  });

  test('the package depends on dart_mcp and noted_core only', () {
    // Line endings follow the checkout (CRLF on a Windows runner).
    final pubspec = File('pubspec.yaml').readAsStringSync().replaceAll('\r\n', '\n');
    final deps = RegExp(r'^dependencies:\n((?:  .*\n|\s*#.*\n|\n)*)', multiLine: true).firstMatch(pubspec)!.group(1)!;
    final names = RegExp(r'^  (\w+):', multiLine: true).allMatches(deps).map((m) => m.group(1)).toSet();
    expect(names, {'dart_mcp', 'noted_core'});
  });
}
