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
// The guard is per line text and count in a file, not per call site: a second
// identical line in a file that already lists that line (with a higher count) is
// caught only by the count, and a listed line moved to another function is not
// caught at all.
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
const String _landingOut =
    'the landing temp of a kept file (.noted-land-<sha256>-RANDOM.landing.tmp), created exclusively inside the coordinated write of its folder, then published by replaceIfUnchanged';

const List<Site> writeSites = [
  ('app/lib/src/update/update_run.dart', 'tmp.writeAsStringSync(text, flush: true);', 1, _private),
  ('app/lib/src/update/update_feed.dart', 'final out = part.openSync(mode: FileMode.write);', 1, _private),
  ('app/lib/src/update/update_feed.dart', 'out.writeFromSync(chunk);', 1, _private),
  (
    'app/lib/src/ai/ai_access_service.dart',
    'raf = mcpLog.openSync(mode: FileMode.append);',
    1,
    _private,
  ),
  (
    'app/lib/src/ai/access_log_trim.dart',
    'raf = log.openSync(mode: FileMode.append);',
    1,
    _private,
  ),
  (
    'app/lib/src/ai/access_log_trim.dart',
    'raf.writeFromSync(utf8.encode(back));',
    1,
    _private,
  ),
  (
    'app/lib/src/ai/access_log_trim.dart',
    'raf.writeFromSync(bytes);',
    1,
    _private,
  ),
  (
    'app/lib/src/ai/access_log_trim.dart',
    'beside.writeAsStringSync(copy, flush: true);',
    1,
    _private,
  ),
  (
    'app/lib/src/ai/access_log_trim.dart',
    'beside.writeAsStringSync(\'\', flush: true);',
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
    'tmp.writeAsStringSync(jsonEncode(next), flush: true);',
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
    'app/lib/src/notebook_inbox.dart',
    'candidate.createSync(exclusive: true);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/notebook_inbox.dart',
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
    'final o = await step(tmp.open(mode: FileMode.write).then((f) => out = f));',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/attachment_copy.dart',
    'await step(o.writeFrom(parts.current));',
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
    'return _copied(clipboard.copy(text, origin: origin, boxId: boxId, pageId: pageId));',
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
    'app/lib/src/export/exclusive_create.dart',
    ': _write = k32.lookupFunction<_WriteFileC, _WriteFileD>(\'WriteFile\', isLeaf: true),',
    1,
    _landingOut,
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
  (
    'app/lib/src/onedrive_sync.dart',
    'await tmp.writeAsString(jsonEncode(root.toJson()), flush: true);',
    1,
    _private,
  ),
  // A working copy's own new folder in this device's app data. An existing
  // working copy is never written to.
  ('app/lib/src/working_copies.dart', 'await tmp.create(exclusive: true);', 1, _private),
  (
    'app/lib/src/working_copies.dart',
    'final out = await tmp.open(mode: FileMode.writeOnlyAppend);',
    1,
    _private,
  ),
  ('app/lib/src/working_copies.dart', 'await out.writeFrom(source.current);', 1, _private),
  (
    'app/lib/src/working_copies.dart',
    'await File(\'\${own.path}\${_sep}name\').writeAsString(name, flush: true);',
    1,
    _private,
  ),
  (
    'app/lib/src/working_copies.dart',
    'await File(\'\${own.path}\${_sep}ready\').create(exclusive: true);',
    1,
    _private,
  ),
  (
    'app/lib/src/recovery_lock.dart',
    'raf = file.openSync(mode: FileMode.append);',
    1,
    _private,
  ),
  (
    'app/lib/src/steward_history.dart',
    'await tmp.writeAsBytes(bytes, flush: true);',
    1,
    _ownTemp,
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
  ('packages/noted_core/lib/src/ai/local_grant_store.dart', 'tmp.createSync(exclusive: true);', 1, _private),
  ('packages/noted_core/lib/src/ai/local_grant_store.dart', 'tmp.writeAsBytesSync(bytes, flush: true);', 1, _private),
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
  // The remote server's own data folder, whose lock one process holds; serving
  // refuses one inside the binder folder. First its lock file, never written.
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    "file = File('\$real/\$lockName').openSync(mode: FileMode.append);",
    1,
    _private,
  ),
  // The same file, opened to see whether its lock is refused, never written.
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    "file = File('\$path/\$lockName').openSync(mode: FileMode.append);",
    1,
    _private,
  ),
  // A new file of its journal; fails when the name is there.
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    'folder.file(name).createSync(exclusive: true);',
    1,
    _private,
  ),
  // Its journal and access log, only added to; the journal checks the length and
  // the last line of both its files just before a row.
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    'final f = folder.file(name).openSync(mode: FileMode.append);',
    1,
    _private,
  ),
  // The bytes of that append, flushed before it returns.
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    'f.writeFromSync(bytes);',
    1,
    _private,
  ),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    'final raf = await _log.open(mode: FileMode.append);',
    1,
    _private,
  ),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    '_raf.writeStringSync(\'\$lead\$line\\n\');',
    1,
    _private,
  ),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    'file.createSync(exclusive: true);',
    1,
    _ownTemp,
  ),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    'final raf = file.openSync(mode: FileMode.writeOnlyAppend);',
    1,
    _ownTemp,
  ),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    'raf.writeFromSync(text);',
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
    '() => publishExclusiveUncoordinated(tmp, target, beforeOsCall: _busyUnless(expect, target, beforeOsCall)),',
    1,
    'the body of publishExclusive\'s coordinated call',
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_publish.dart',
    '() => publishForAnswerUncoordinated(tmp, target, beforeOsCall: _busyUnless(expect, target, beforeOsCall)),',
    1,
    'the body of publishForAnswer\'s coordinated call',
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_publish.dart',
    'final answer = await publishForAnswerUncoordinated(',
    1,
    'the body of publishExclusiveIf\'s coordinated call',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    'final answer = await publishForAnswerUncoordinated(file, target, beforeOsCall: hook);',
    1,
    '_publishKept, for _keepAsConflictCopy, _restore and _keepForDelete: $_inCoordinated; for _sweepNamed: the body of sweepAsideFiles\'s coordinated call, or the direct pass when the folder is under no registered root',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    '() => publishForAnswerUncoordinated(tmp, target, beforeOsCall: beforePublish, retainLink: retainLink),',
    2,
    '_publishAllowed and _replaceIfUnchanged: $_inCoordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    '() => publishForAnswerUncoordinated(',
    1,
    '_publishAllowed: $_inCoordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    'return dropVerified(',
    1,
    '_dropAside: $_inCoordinated',
  ),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    'final dropped = await dropVerified(',
    // The aside, and the temporary file.
    2,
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
    'packages/noted_core/lib/src/storage/exclusive_publish.dart',
    'publishForAnswer',
    'coordinated',
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_publish.dart',
    'publishNew',
    'publishForAnswer',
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
  ('app/lib/src/attachment_copy.dart', '_publishDetailed', 'publishForAnswer'),
];

final RegExp _coordinatedUse = RegExp(r'\bcoordinated\s*(<[^>]*>)?\(');

/// A file-system call or an `*Uncoordinated(` call: what has to sit inside the
/// argument span of `coordinated(`.
final RegExp _fsCall = RegExp(
  r'\b(\w+Uncoordinated|dropVerified)\(|\.(rename|renameSync|delete|deleteSync|create|createSync|copy|copySync|writeAs\w+|open|openSync|openWrite)\(',
);

/// [source] with the comments removed and the contents of the string literals
/// blanked (their quotes stay), so a word in a comment or a string is not
/// taken for code. Line breaks are kept.
String stripCommentsAndStrings(String source) {
  final s = source.replaceAll('\r\n', '\n');
  final out = StringBuffer();
  var i = 0;
  while (i < s.length) {
    final c = s[i];
    if (s.startsWith('//', i)) {
      while (i < s.length && s[i] != '\n') {
        i++;
      }
    } else if (s.startsWith('/*', i)) {
      final end = s.indexOf('*/', i + 2);
      final stop = end < 0 ? s.length : end + 2;
      for (; i < stop; i++) {
        if (s[i] == '\n') out.write('\n');
      }
    } else if (c == "'" || c == '"') {
      final triple = s.startsWith(c * 3, i);
      final raw = i > 0 && s[i - 1] == 'r';
      final quote = triple ? c * 3 : c;
      out.write(quote);
      i += quote.length;
      while (i < s.length && !s.startsWith(quote, i)) {
        if (s[i] == '\\' && !raw) i++;
        if (i < s.length && s[i] == '\n') out.write('\n');
        i++;
      }
      out.write(quote);
      i += quote.length;
    } else {
      out.write(c);
      i++;
    }
  }
  return out.toString();
}

/// The text of the argument list of the first `coordinated(` call in [body]
/// (the code with comments and strings stripped), and the rest of [body]
/// outside it; null when there is no such call.
(String span, String outside)? coordinatedSpan(String body) {
  final m = _coordinatedUse.firstMatch(body);
  if (m == null) return null;
  var depth = 0;
  for (var i = m.end - 1; i < body.length; i++) {
    if (body[i] == '(') depth++;
    if (body[i] == ')' && --depth == 0) {
      return (
        body.substring(m.end, i),
        body.substring(0, m.start) + body.substring(i + 1),
      );
    }
  }
  return null;
}

/// The code (comments and strings stripped) of the top-level function [name]
/// in [source]: from its declaration line, which names a return type before
/// [name] and does not start with `await` or `return`, to the next top-level
/// declaration or annotation.
String? functionSource(String source, String name) {
  final lines = stripCommentsAndStrings(source).split('\n');
  final start = RegExp('^(?!await\\b|return\\b)[A-Za-z_][^=;(]*\\b$name\\(');
  final from = lines.indexWhere(start.hasMatch);
  if (from < 0) return null;
  var to = from + 1;
  while (to < lines.length && !RegExp(r'^(@|[A-Za-z_])').hasMatch(lines[to])) {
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
        Directory('${p.path}/bin'),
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
        final lines = f.readAsLinesSync();
        for (var i = 0; i < lines.length; i++) {
          var text = lines[i].trim();
          // A native symbol is often named on the next line.
          if (RegExp(r'lookupFunction<|@Native<').hasMatch(text)) {
            for (var j = i + 1; j < lines.length && j <= i + 3; j++) {
              if (RegExp(r'''['"]\w+['"]''').hasMatch(text)) break;
              text = '$text ${lines[j].trim()}';
            }
          }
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
      _landingOut,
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
          r'\bwriteAs(Bytes|String)(Sync)?\(|openWrite\(|FileMode\.(write|append|writeOnly|writeOnlyAppend)\b|\b(create|createSync)\(exclusive: true\)|\.copy(Sync)?\((?!\))|\.(writeFrom|writeString|writeByte)(Sync)?\(|\.open(Sync)?\(mode: (?!FileMode\.read\b)|(lookupFunction<[^(]*>\(\s*|\bsymbol:\s*)r?[\x27"](write|pwrite|open|openat|creat|link|linkat|unlink|unlinkat|rename|renameat|renameat2|renamex_np|truncate|ftruncate|MoveFileExW|MoveFileW|CopyFileW|DeleteFileW|WriteFile|syscall)[\x27"]',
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
            r'\b(publishExclusiveUncoordinated|publishForAnswerUncoordinated|moveExclusiveUncoordinated|dropVerified)\(',
          ),
          skip: (t) => RegExp(
            r'^(Future<[A-Za-z]+>|MoveOutcome)\s+(publishExclusiveUncoordinated|publishForAnswerUncoordinated|moveExclusiveUncoordinated|dropVerified)\(',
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
          final parts = coordinatedSpan(body!);
          expect(
            parts,
            isNotNull,
            reason:
                '${p.$2} must run inside coordinated( (coordination.dart), or be listed as calling a primitive that does',
          );
          expect(
            _fsCall
                .allMatches(parts!.$1)
                .followedBy(RegExp(r'\b_\w+\(').allMatches(parts.$1)),
            isNotEmpty,
            reason:
                '${p.$2}: no file-system call (or private helper) inside its coordinated( span',
          );
          expect(
            _fsCall.allMatches(parts.$2).map((m) => m.group(0)),
            isEmpty,
            reason:
                '${p.$2} calls the file system outside its coordinated( span',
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
          'Future<bool> publishX(File a) => coordinated(w, () => a.rename(b));\n';
      expect(coordinatedSpan(functionSource(bad, 'publishX')!), isNull);
      expect(coordinatedSpan(functionSource(good, 'publishX')!), isNotNull);
    });

    test('a coordinated( in a comment or a string, or a call outside it, is not accepted', () {
      const inComment =
          'Future<bool> publishX(File a) async {\n  // coordinated(w, () => a.rename(b))\n  /* coordinated(w, f) */\n  return a.rename(b);\n}\n';
      const inString =
          "Future<bool> publishX(File a) async {\n  final s = 'coordinated(w, f)';\n  return a.rename(b);\n}\n";
      const outside =
          'Future<bool> publishX(File a) async {\n  await a.rename(b);\n  return coordinated(w, () => a.exists());\n}\n';
      expect(coordinatedSpan(functionSource(inComment, 'publishX')!), isNull);
      expect(coordinatedSpan(functionSource(inString, 'publishX')!), isNull);
      final o = coordinatedSpan(functionSource(outside, 'publishX')!)!;
      expect(_fsCall.hasMatch(o.$1), isFalse);
      expect(_fsCall.hasMatch(o.$2), isTrue);
    });

    test('a call line at column 0 is not taken for the declaration', () {
      const src =
          'void f() {\n}\npublishX(a);\nawait publishX(a);\nFuture<bool> publishX(File a) => coordinated(w, () => a.rename(b));\n';
      final body = functionSource(src, 'publishX')!;
      expect(body.startsWith('Future<bool> publishX('), isTrue);
    });
  });
}
