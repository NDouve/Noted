// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every raw write in the app and the packages (`writeAsBytes`, `writeAsString`,
// `openWrite(`, a file opened for write or append, an exclusive create, a copy,
// a write through an opened file, and the system calls the primitives use) is
// listed here with its reason, as delete_sites_test.dart lists the deletes and
// renames (0131, 0132, 0186, 0189, 0190). A new site, a changed line or a
// vanished one fails the test: a new site has to publish through a checked
// primitive (publishExclusive, replaceIfUnchanged), or be named here on
// purpose. A reason starting `followUp:` is a write on binder storage that
// bypasses publish-if-unchanged; it is a known gap, not an approval.
//
// The second group checks that each checked primitive runs its file-system
// calls inside `coordinated(`, and lists the callers of the uncoordinated forms.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// One allowed line: the file (from the repository root), the trimmed line, how
/// many times it occurs in the file, and why it is allowed.
typedef Site = (String file, String text, int count, String reason);

const String _ownTemp =
    'its own temporary file (a unique name made for this call) that a checked primitive then publishes, or the call removes';
const String _private =
    'an app-private file (settings, caches, the recovery store, keys, logs, sync state), not in a binder or synced folder';
const String _systemTemp =
    'a copy in the system temp folder, outside binder storage (an embedded file opened with another program)';
const String _zipLocal =
    "a binder .zip share's own file in its fresh folder in the system temp folder, removed by deleteFileIfMatches";
const String _zipStaging =
    "an open's private staging folder (.NAME.noted-open-RANDOM), created exclusively and then moved by moveExclusive or emptied by deleteFileIfMatches";
const String _exportOut =
    'export to a user-chosen file outside binder storage: the exclusive create of the export code, never replacing';
const String _primitive = 'the checked primitive itself';
const String _notFile = 'not a file: the system clipboard';
const String _testSeam =
    'a test seam: the marker beside a gate file a test made';
const String _followCreateFill =
    'followUp: _createExclusive, the no-hard-link fallback of attachment publishing, creates the target name in the binder folder and fills it in place (a reader can see a partial file); it never replaces and rolls back with deleteFileIfMatches, but is not a publish of a finished temp';
const String _followLanding =
    'followUp: the landing temp <target>.landing.tmp is a fixed name in the binder folder written by a copy (not a unique temp published exclusively), so a file another writer puts at that name is not protected';

const List<Site> writeSites = [
  (
    'app/lib/src/ai/ai_access_service.dart',
    'raf = mcpLog.openSync(mode: FileMode.append);',
    2,
    _private,
  ),
  (
    'app/lib/src/ai/ai_access_service.dart',
    'raf.writeFromSync(tail.toBytes());',
    1,
    _private,
  ),
  (
    'app/lib/src/ai/ai_entry_log.dart',
    'final raf = file.openSync(mode: FileMode.append);',
    1,
    _private,
  ),
  (
    'app/lib/src/ai/ai_entry_log.dart',
    'raf.writeStringSync(\'\$lead\${jsonEncode(row.toJson())}\\n\');',
    1,
    _private,
  ),
  ('app/lib/src/ai/ai_link_server.dart', 'tmp.writeAsStringSync(', 1, _private),
  (
    'app/lib/src/ai/ai_running_lock.dart',
    'file = File(\'\${dataFolder.path}\${Platform.pathSeparator}\$aiRunningLockFileName\').openSync(mode: FileMode.append);',
    1,
    _private,
  ),
  (
    'app/lib/src/ai/ai_running_lock.dart',
    'file.writeStringSync(\'\$pid\\n\');',
    1,
    _private,
  ),
  (
    'app/lib/src/app_settings.dart',
    'tmp.writeAsStringSync(jsonEncode(_raw), flush: true);',
    1,
    _private,
  ),
  (
    'app/lib/src/attachment_copy.dart',
    'await tmp.writeAsBytes(bytes, flush: true);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/attachment_copy.dart',
    'final out = await dst.open(mode: FileMode.write);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/attachment_copy.dart',
    'await out.writeFrom(chunk);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/attachment_copy.dart',
    'await f.create(exclusive: true);',
    1,
    _followCreateFill,
  ),
  (
    'app/lib/src/attachment_copy.dart',
    'final o = out = await f.open(mode: FileMode.writeOnlyAppend);',
    1,
    _followCreateFill,
  ),
  (
    'app/lib/src/attachment_copy.dart',
    'await o.writeFrom(chunk);',
    1,
    _followCreateFill,
  ),
  (
    'app/lib/src/binder_zip/binder_share.dart',
    'File(dst).createSync(exclusive: true);',
    1,
    _zipLocal,
  ),
  (
    'app/lib/src/binder_zip/binder_share.dart',
    'final raf = File(dst).openSync(mode: FileMode.append);',
    1,
    _zipLocal,
  ),
  (
    'app/lib/src/binder_zip/binder_share.dart',
    'raf.writeFromSync(c);',
    1,
    _zipLocal,
  ),
  (
    'app/lib/src/binder_zip/binder_share.dart',
    'File(_zip).createSync(exclusive: true);',
    1,
    _zipLocal,
  ),
  (
    'app/lib/src/binder_zip/zip_extract.dart',
    'File(path).createSync(exclusive: true);',
    1,
    _zipStaging,
  ),
  (
    'app/lib/src/binder_zip/zip_extract.dart',
    'final raf = File(path).openSync(mode: FileMode.append);',
    1,
    _zipStaging,
  ),
  (
    'app/lib/src/binder_zip/zip_extract.dart',
    'raf.writeFromSync(bytes, written, end);',
    1,
    _zipStaging,
  ),
  (
    'app/lib/src/binder_zip/zip_writer.dart',
    'final dst = File(to).openSync(mode: FileMode.append);',
    1,
    _zipLocal,
  ),
  (
    'app/lib/src/binder_zip/zip_writer.dart',
    'final raf = File(zipPath).openSync(mode: FileMode.append);',
    2,
    _zipLocal,
  ),
  (
    'app/lib/src/binder_zip/zip_writer.dart',
    'raf.writeFromSync(_localHeader(name, method, time, date, 0, 0, 0));',
    1,
    _zipLocal,
  ),
  (
    'app/lib/src/binder_zip/zip_writer.dart',
    'raf.writeFromSync(_localHeader(name, method, time, date, crc.value, sink.written, size));',
    1,
    _zipLocal,
  ),
  (
    'app/lib/src/binder_zip/zip_writer.dart',
    'File(\'\${pause.gate}.reached\').writeAsStringSync(\'\');',
    1,
    _testSeam,
  ),
  (
    'app/lib/src/binder_zip/zip_writer.dart',
    'raf.writeFromSync(cdBytes);',
    1,
    _zipLocal,
  ),
  (
    'app/lib/src/binder_zip/zip_writer.dart',
    'raf.writeFromSync(end.buffer.asUint8List());',
    1,
    _zipLocal,
  ),
  (
    'app/lib/src/binder_zip/zip_writer.dart',
    'File(to).createSync(exclusive: true);',
    1,
    _zipLocal,
  ),
  (
    'app/lib/src/binder_zip/zip_writer.dart',
    '_raf.writeFromSync(data);',
    1,
    _zipLocal,
  ),
  (
    'app/lib/src/binder_zip/zip_writer.dart',
    'dst.writeFromSync(buffer, 0, n);',
    1,
    _zipLocal,
  ),
  (
    'app/lib/src/encrypted_access_service.dart',
    'final copied = await clipboard.copy(text);',
    1,
    _notFile,
  ),
  (
    'app/lib/src/export/exclusive_create.dart',
    'final open = libc.lookupFunction<_OpenC, _OpenD>(\'open\');',
    1,
    _exportOut,
  ),
  (
    'app/lib/src/export/exclusive_create.dart',
    ': _write = libc.lookupFunction<_WriteC, _WriteD>(\'write\'),',
    1,
    _exportOut,
  ),
  (
    'app/lib/src/export/export_write.dart',
    'final out = await tmp.open(mode: FileMode.writeOnly);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/export/export_write.dart',
    'await out.writeFrom(chunk);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/export/export_write.dart',
    'await tmp.writeAsBytes(bytes, flush: true);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/export/export_write.dart',
    'await a.writeAsBytes(probe, flush: true);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/icloud_folders.dart',
    'await s.create(exclusive: true);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/icloud_folders.dart',
    'await s.writeAsBytes(bytes, flush: true);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/icloud_folders.dart',
    'await part.writeAsBytes(nonce, flush: true);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/icloud_folders.dart',
    'await tmp.writeAsBytes(bytes, flush: true);',
    2,
    _ownTemp,
  ),
  (
    'app/lib/src/icloud_folders.dart',
    'await t2.writeAsBytes(fresh, flush: true);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/install_id.dart',
    'final out = tmp.openSync(mode: FileMode.write);',
    1,
    _private,
  ),
  ('app/lib/src/install_id.dart', 'out.writeStringSync(fresh);', 1, _private),
  (
    'app/lib/src/link_log.dart',
    'if (target.existsSync() && target.lengthSync() > linkLogLimit) target.writeAsStringSync(\'\');',
    1,
    _private,
  ),
  (
    'app/lib/src/link_log.dart',
    'target.writeAsStringSync(\'\${DateTime.now().toIso8601String()} \$line\\n\', mode: FileMode.append, flush: true);',
    1,
    _private,
  ),
  (
    'app/lib/src/notebook.dart',
    'await tmp.writeAsString(text, flush: true);',
    2,
    _ownTemp,
  ),
  (
    'app/lib/src/notebook.dart',
    'await tmp.writeAsString(\'\${_settings.toRaw().text}\\n\', flush: true);',
    1,
    _private,
  ),
  ('app/lib/src/notebook.dart', '() => e.copy(tmp.path),', 1, _followLanding),
  (
    'app/lib/src/onedrive_sync.dart',
    'await tmp.writeAsString(jsonEncode(root.toJson()), flush: true);',
    1,
    _private,
  ),
  (
    'app/lib/src/page_attachments.dart',
    'await file.writeAsBytes(bytes, flush: true);',
    1,
    _systemTemp,
  ),
  (
    'app/lib/src/recovery_lock.dart',
    'raf = file.openSync(mode: FileMode.append);',
    1,
    _private,
  ),
  (
    'app/lib/src/recovery_store.dart',
    'await tmp.writeAsString(text, flush: true);',
    2,
    _private,
  ),
  (
    'app/lib/src/recovery_store.dart',
    'await tmp.writeAsString(jsonEncode(meta), flush: true);',
    1,
    _private,
  ),
  (
    'app/lib/src/recovery_store.dart',
    'await tmp.writeAsString(marked, flush: true);',
    1,
    _private,
  ),
  (
    'app/lib/src/storage_check.dart',
    'await f.writeAsString(\'x\', flush: true);',
    1,
    _private,
  ),
  (
    'app/lib/src/webdav_sync.dart',
    'await tmp.writeAsString(jsonEncode(conn.toJson()), flush: true);',
    1,
    _private,
  ),
  (
    'packages/boxes/attachments/lib/src/image_module.dart',
    'await tmp.writeAsBytes(copy, flush: true);',
    1,
    _private,
  ),
  (
    'packages/noted_core/lib/src/ai/ai_alias_store.dart',
    'tmp.createSync(exclusive: true);',
    2,
    _private,
  ),
  (
    'packages/noted_core/lib/src/ai/ai_alias_store.dart',
    'tmp.writeAsBytesSync(',
    1,
    _private,
  ),
  (
    'packages/noted_core/lib/src/ai/locked_file.dart',
    'final lock = File(\'\${file.path}.lock\').openSync(mode: FileMode.append);',
    1,
    _private,
  ),
  (
    'packages/noted_core/lib/src/ai/locked_file.dart',
    'tmp.writeAsStringSync(text, flush: true);',
    1,
    _private,
  ),
  (
    'packages/noted_core/lib/src/binder/binder_store.dart',
    'Future<void> writeTemp(File temp, List<int> bytes) => temp.writeAsBytes(bytes, flush: true);',
    1,
    _ownTemp,
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_move.dart',
    'final move = k32.lookupFunction<_MoveFileExC, _MoveFileExD>(\'MoveFileExW\');',
    1,
    _primitive,
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_move.dart',
    'final rename = libc.lookupFunction<_RenameXC, _RenameXD>(\'renamex_np\');',
    1,
    _primitive,
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_move.dart',
    'final rename = libc.lookupFunction<_Rename2C, _Rename2D>(\'renameat2\');',
    1,
    _primitive,
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_move.dart',
    'final syscall = libc.lookupFunction<_SyscallC, _SyscallD>(\'syscall\');',
    1,
    _primitive,
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_move.dart',
    'final link = libc.lookupFunction<_LinkC, _LinkD>(\'link\');',
    1,
    _primitive,
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_move.dart',
    'final unlink = libc.lookupFunction<_UnlinkC, _UnlinkD>(\'unlink\');',
    1,
    _primitive,
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_publish.dart',
    'final move = k32.lookupFunction<_MoveFileExC, _MoveFileExD>(\'MoveFileExW\', isLeaf: true);',
    1,
    _primitive,
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_publish.dart',
    'final link = libc.lookupFunction<_Link2C, _Link2D>(\'link\');',
    1,
    _primitive,
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_publish.dart',
    'final unlink = libc.lookupFunction<_UnlinkC, _UnlinkD>(\'unlink\');',
    1,
    _primitive,
  ),
  (
    'packages/noted_core/lib/src/storage/page_store.dart',
    'await tmp.writeAsString(text, flush: true);',
    1,
    _ownTemp,
  ),
  (
    'packages/noted_core/lib/src/storage/page_store.dart',
    'await tmp.writeAsString(written, flush: true);',
    1,
    _ownTemp,
  ),
  (
    'packages/noted_core/lib/src/template/template.dart',
    'await tmp.writeAsString(template.write(), flush: true);',
    1,
    _ownTemp,
  ),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    'final raf = await _log.open(mode: FileMode.append);',
    1,
    _private,
  ),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    'await raf.writeString(\'\$lead\$line\\n\');',
    1,
    _private,
  ),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    'await made.create(exclusive: true);',
    2,
    _ownTemp,
  ),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    'await tmp.writeAsBytes(text, flush: true);',
    1,
    _ownTemp,
  ),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    'await made.writeAsBytes(text, flush: true);',
    1,
    _ownTemp,
  ),
  (
    'packages/noted_sync/lib/src/graph_client.dart',
    'final sink = dest.openWrite();',
    1,
    _private,
  ),
  (
    'packages/noted_sync/lib/src/journal.dart',
    'await tmp.writeAsString(jsonEncode(journal.toJson()), flush: true);',
    1,
    _private,
  ),
  (
    'packages/noted_sync/lib/src/journal.dart',
    'await src.copy(part.path);',
    1,
    _private,
  ),
  (
    'packages/noted_sync/lib/src/pull_engine.dart',
    'await keep.copy(tmp.path);',
    1,
    _ownTemp,
  ),
  (
    'packages/noted_sync/lib/src/pull_engine.dart',
    'await File(oldAbs).copy(copy.path);',
    1,
    _ownTemp,
  ),
  (
    'packages/noted_sync/lib/src/webdav/webdav_client.dart',
    'final sink = dest.openWrite();',
    1,
    _private,
  ),
];

/// Callers of the forms that skip the coordination hook (and the one function,
/// `dropVerified`, that runs only inside a primitive's coordinated call).
const String _inCoordinated =
    'inside the coordinated call of the primitive that contains it (replaceIfUnchanged, deleteFileIfMatches, sweepAsideFiles)';

const List<Site> uncoordinatedCallers = [
  (
    'packages/noted_core/lib/src/storage/exclusive_move.dart',
    'return moveExclusiveUncoordinated(from, to, beforeOsCall: beforeOsCall);',
    1,
    'inside the coordinated call of moveExclusive',
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_publish.dart',
    '() => publishExclusiveUncoordinated(tmp, target, beforeOsCall: beforeOsCall),',
    1,
    'the body of publishExclusive\'s coordinated call',
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_publish.dart',
    'final ok = await publishExclusiveUncoordinated(',
    1,
    'the body of publishExclusiveIf\'s coordinated call',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    'if (await publishExclusiveUncoordinated(file, path)) {',
    1,
    '_keepAsConflictCopy: $_inCoordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    'return _retry(() => publishExclusiveUncoordinated(tmp, target, beforeOsCall: beforePublish));',
    1,
    '_publishAllowed: $_inCoordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    'return await publishExclusiveUncoordinated(',
    1,
    '_publishAllowed: $_inCoordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    '? await publishExclusiveUncoordinated(tmp, target, beforeOsCall: beforePublish)',
    1,
    '_replaceIfUnchanged: $_inCoordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    "if (await publishExclusiveUncoordinated(f, '\$dir\$sep\$targetName')) {",
    1,
    '_sweepNamed: the body of sweepAsideFiles\'s coordinated call, or the direct pass when the folder is under no registered root',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    '() => publishExclusiveUncoordinated(aside, target, beforeOsCall: hook),',
    1,
    '_restore: $_inCoordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    'if (await _retry(() => publishExclusiveUncoordinated(file, target, beforeOsCall: hook))) {',
    1,
    '_keepForDelete: $_inCoordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    '}) => dropVerified(',
    1,
    '_dropAside: $_inCoordinated',
  ),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    'await dropVerified(',
    1,
    'the MCP server registers no coordinator (invariant 4), so its call is direct',
  ),
];

/// A checked primitive: its file, its name, and how it is coordinated. `via`
/// is `coordinated` (its body calls `coordinated(`) or the name of another
/// primitive it calls and that has its own row.
typedef Primitive = (String file, String name, String via);

const List<Primitive> primitives = [
  (
    'packages/noted_core/lib/src/storage/exclusive_publish.dart',
    'publishExclusive',
    'coordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_publish.dart',
    'publishExclusiveIf',
    'coordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_move.dart',
    'moveExclusive',
    'coordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    'replaceIfUnchanged',
    'coordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    'deleteFileIfMatches',
    'coordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    'deleteFileIfUnchanged',
    'deleteFileIfMatches',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    'sweepAsideFiles',
    'coordinated',
  ),
  (
    'app/lib/src/attachment_copy.dart',
    'createFolderCoordinated',
    'coordinated',
  ),
  (
    'app/lib/src/attachment_copy.dart',
    'removeFolderCoordinated',
    'coordinated',
  ),
  ('app/lib/src/attachment_copy.dart', '_createExclusive', 'coordinated'),
  ('app/lib/src/attachment_copy.dart', 'publishAttachment', '_publishDetailed'),
  ('app/lib/src/attachment_copy.dart', '_publishDetailed', 'publishExclusive'),
];

final RegExp _coordinatedUse = RegExp(r'\bcoordinated\s*(<[^>]*>)?\(');

/// The source of the top-level function [name] in [source]: from its first
/// line to the next top-level declaration, doc comment or annotation.
String? functionSource(String source, String name) {
  final lines = source.replaceAll('\r\n', '\n').split('\n');
  final start = RegExp('^[A-Za-z_][^=;]*\\b$name\\(');
  final from = lines.indexWhere(start.hasMatch);
  if (from < 0) return null;
  var to = from + 1;
  while (to < lines.length &&
      !RegExp(r'^(///|//|@|[A-Za-z_])').hasMatch(lines[to])) {
    to++;
  }
  return lines.sublist(from, to).join('\n');
}

void main() {
  // The repository root: the app's tests run in `app/`.
  final root = Directory.current.parent;

  // Every source line (not a comment) of `app/lib`, `packages/*/lib` and
  // `packages/boxes/*/lib` that matches [pattern], counted by file and trimmed
  // text. [skip] drops a line (a definition).
  Map<(String, String), int> found(
    RegExp pattern, {
    bool Function(String)? skip,
  }) {
    final dirs = [
      Directory('${root.path}/app/lib'),
      for (final p in Directory(
        '${root.path}/packages',
      ).listSync().whereType<Directory>()) ...[
        Directory('${p.path}/lib'),
        if (p.path.replaceAll(r'\', '/').endsWith('/boxes'))
          for (final b in p.listSync().whereType<Directory>())
            Directory('${b.path}/lib'),
      ],
    ];
    final out = <(String, String), int>{};
    for (final d in dirs.where((d) => d.existsSync())) {
      for (final f
          in d
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.endsWith('.dart'))) {
        final rel = f.path
            .substring(root.path.length + 1)
            .replaceAll(r'\', '/');
        if (rel.contains('third_party')) continue;
        for (final line in f.readAsLinesSync()) {
          final text = line.trim();
          if (text.startsWith('//') || !pattern.hasMatch(text)) continue;
          if (skip != null && skip(text)) continue;
          out.update((rel, text), (n) => n + 1, ifAbsent: () => 1);
        }
      }
    }
    return out;
  }

  void expectOnly(
    Map<(String, String), int> actual,
    List<Site> allowed,
    String what,
    String advice,
  ) {
    final want = {for (final s in allowed) (s.$1, s.$2): s.$3};
    expect(want.length, allowed.length, reason: 'an entry is listed twice');
    for (final s in allowed) {
      expect(s.$4, isNotEmpty);
    }
    final extra = [
      for (final e in actual.entries)
        if (want[e.key] != e.value)
          '${e.key.$1}: ${e.key.$2} (x${e.value}, listed ${want[e.key] ?? 0})',
    ];
    final gone = [
      for (final e in want.entries)
        if (!actual.containsKey(e.key)) '${e.key.$1}: ${e.key.$2}',
    ];
    expect(extra, isEmpty, reason: 'a new or changed $what site: $advice');
    expect(
      gone,
      isEmpty,
      reason: 'a listed $what site is gone or changed: update the list',
    );
  }

  test('every raw write is listed with its reason', () {
    final reasons = {
      _ownTemp,
      _private,
      _systemTemp,
      _zipLocal,
      _zipStaging,
      _exportOut,
      _primitive,
      _notFile,
      _testSeam,
    };
    for (final s in writeSites) {
      expect(
        reasons.contains(s.$4) ||
            (s.$4.startsWith('followUp: ') && !s.$4.contains('\n')),
        isTrue,
        reason:
            '${s.$1}: ${s.$2} needs one of the shared reasons or a one-line "followUp: ..."',
      );
    }
    expectOnly(
      found(
        RegExp(
          r'\bwriteAs(Bytes|String)(Sync)?\(|openWrite\(|FileMode\.(write|append|writeOnly|writeOnlyAppend)\b|\b(create|createSync)\(exclusive: true\)|\.copy(Sync)?\([^)]|\.(writeFrom|writeString|writeByte)(Sync)?\(|lookupFunction<[^>]*>\(\s*.(write|open|link|unlink|MoveFileExW|renamex_np|renameat2|syscall).[,)]',
        ),
      ),
      writeSites,
      'raw write',
      'write a temporary file and publish it with publishExclusive (or replaceIfUnchanged for a file that exists), or list it here with one of the shared reasons (own temporary file, app-private file, system temp, export) or "followUp: <why it bypasses the primitive>"',
    );
  });

  test(
    'the callers of the uncoordinated primitives are listed with their reason',
    () {
      expectOnly(
        found(
          RegExp(
            r'\b(publishExclusiveUncoordinated|moveExclusiveUncoordinated|dropVerified)\(',
          ),
          skip: (t) => RegExp(
            r'^(Future<[A-Za-z]+>|MoveOutcome)\s+(publishExclusiveUncoordinated|moveExclusiveUncoordinated|dropVerified)\(',
          ).hasMatch(t),
        ),
        uncoordinatedCallers,
        'uncoordinated call',
        'call publishExclusive, moveExclusive or another checked primitive, or list the caller with the reason it is already inside a coordinated call',
      );
    },
  );

  group('each checked primitive runs its file-system calls inside coordinated(', () {
    for (final p in primitives) {
      test(p.$2, () {
        final source = File('${root.path}/${p.$1}').readAsStringSync();
        final body = functionSource(source, p.$2);
        expect(
          body,
          isNotNull,
          reason: '${p.$2} is not in ${p.$1}: update the list',
        );
        if (p.$3 == 'coordinated') {
          expect(
            _coordinatedUse.hasMatch(body!),
            isTrue,
            reason:
                '${p.$2} must run inside coordinated( (coordination.dart), or be listed as calling a primitive that does',
          );
        } else {
          expect(
            RegExp('\\b${p.$3}\\(').hasMatch(body!),
            isTrue,
            reason:
                '${p.$2} is listed as calling ${p.$3}, which does not appear in its body',
          );
          expect(
            primitives.any((q) => q.$2 == p.$3),
            isTrue,
            reason: '${p.$3} needs its own row in the primitives list',
          );
        }
      });
    }

    test('a body that skips coordinated( is found', () {
      const bad =
          'Future<bool> publishX(File a) async {\n  return a.exists();\n}\n';
      const good =
          'Future<bool> publishX(File a) => coordinated(w, () => f());\n';
      expect(
        _coordinatedUse.hasMatch(functionSource(bad, 'publishX')!),
        isFalse,
      );
      expect(
        _coordinatedUse.hasMatch(functionSource(good, 'publishX')!),
        isTrue,
      );
    });
  });
}
