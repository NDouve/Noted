// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Every place that removes a file by path (`.delete(`, `deleteSync(`) or
// renames over a name (`.rename(`, `renameSync(`) in the app and the packages
// is listed here with its reason (0131, 0132). A new site, a changed line or a
// vanished one fails the test: a new site has to be checked (see
// deleteFileIfMatches and publishExclusive) or named here on purpose.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// One allowed line: the file (from the repository root), the trimmed line, how
/// many times it occurs in the file, and why it is not a checked delete.
typedef Site = (String file, String text, int count, String reason);

const String _unique = 'its own temporary file (a name only this writer makes)';
const String _call =
    'not a file delete: a call on a store, a transaction or the notebook';
const String _private = 'an app-private file or folder, not shared storage';
const String _emptyDir =
    'a non-recursive folder delete: it fails when anything is in it';
const String _primitive = 'the checked primitive itself';

const List<Site> deleteSites = [
  ('app/lib/src/update/update_run.dart', 'if (file.existsSync()) file.deleteSync();', 1, _private),
  ('app/lib/src/update/update_run.dart', 'if (entry.listSync(followLinks: false).isEmpty) entry.deleteSync();', 1, _emptyDir),
  (
    'packages/boxes/attachments/lib/src/image_module.dart',
    'await tmp.delete();',
    1,
    '$_private: a temporary file of the display-copy cache, its own or one that a write of the same picture left',
  ),
  (
    'packages/boxes/plan/lib/src/ui/active_plan.dart',
    '(commands) => commands.delete(marks.selected, places: marks.places),',
    1,
    'not a file: the selected items of a plan, as an edit of its data',
  ),
  (
    'app/lib/src/working_copies.dart',
    'if (await tmp.exists()) await tmp.delete();',
    1,
    '$_unique, in a working copy\'s own new folder; an opened copy is never deleted',
  ),
  (
    'app/lib/src/ai/access_log_trim.dart',
    'void deleteBeside() => beside.deleteSync();',
    1,
    _private,
  ),
  ('app/lib/src/ai/ai_link_server.dart', 'file.deleteSync();', 1, _private),
  ('app/lib/src/app_commands.dart', 'invoke: () => a.delete(p),', 1, _call),
  (
    'app/lib/src/menu_bar.dart',
    'Future<void> delete(PageMeta page) => _go((a) => a.delete(page));',
    1,
    _call,
  ),
  (
    'app/lib/src/page_tree_view.dart',
    'deleted = await _nb.delete(p.id);',
    1,
    _call,
  ),
  (
    'app/lib/src/secure_token_store.dart',
    'Future<void> delete(String key) => _storage.delete(key: key);',
    1,
    _call,
  ),
  (
    'app/lib/src/encrypted_access_service.dart',
    'if (k.startsWith(rememberedKekPrefix)) await _storage.delete(key: k);',
    1,
    'not a file: a remembered encrypted-box key in the keychain or keystore (Forget on this device)',
  ),
  (
    'app/lib/src/attachment_copy.dart',
    'if (await tmp.exists()) await tmp.delete();',
    3,
    _unique,
  ),
  (
    'app/lib/src/attachment_copy.dart',
    'await dir.delete(recursive: recursive);',
    1,
    'coordinated: removeFolderCoordinated, one write on the parent (N4); callers remove an empty folder or, for the failed-delete rollback, the emptied trash folder',
  ),
  (
    'app/lib/src/notebook.dart',
    'if (await tmp.exists()) await tmp.delete();',
    2,
    _unique,
  ),
  (
    'app/lib/src/notebook.dart',
    "final r = await _templateLocked(binder, snap, 'delete', () => TemplateStore(dir).delete(item.path, item.identity, expect: check));",
    1,
    'checked: TemplateStore.delete is deleteFileIfMatches with the listed identity',
  ),
  (
    'app/lib/src/notebook.dart',
    'await tx.delete(e);',
    1,
    'a recovery-store transaction (app-private): an entry whose files kept copies hold now',
  ),
  (
    'app/lib/src/notebook.dart',
    'await tx.delete(e, guarded: !landed);',
    1,
    'a recovery-store transaction (app-private): a keep deletes an older entry only while the one it wrote is read again and holds, or one that is done or landed',
  ),
  (
    'app/lib/src/notebook.dart',
    'await tx.delete(e, guarded: true);',
    1,
    'a recovery-store transaction (app-private): an entry whose files kept copies hold now, while its page still holds its edits',
  ),
  (
    'app/lib/src/notebook.dart',
    'await tx.delete(x);',
    1,
    'a recovery-store transaction (app-private): a kept copy made just before, with the check of its files at the unlink',
  ),
  (
    'app/lib/src/notebook.dart',
    'await tx.delete(x, guarded: true, byUser: true);',
    1,
    'a recovery-store transaction (app-private): a kept copy made just before, only while the entry it is of still holds it all',
  ),
  (
    'app/lib/src/notebook.dart',
    'await rec.delete(e);',
    1,
    'the recovery store (app-private): a kept copy, with the check of its files at the unlink',
  ),
  (
    'app/lib/src/notebook.dart',
    'await tx.delete(e, guarded: pageHolds != null, byUser: byUser?.call(e) ?? false);',
    1,
    'a recovery-store transaction (app-private)',
  ),
  (
    'app/lib/src/notebook.dart',
    'return tx.delete(e, guarded: guarded, twin: gone ? twin : null);',
    1,
    'a recovery-store transaction (app-private): an entry that landed, or while another entry still holds it all; an exact copy for another folder counts when the folder of this one is gone',
  ),
  (
    'app/lib/src/notebook.dart',
    'await tx.delete(e, guarded: true, byUser: true);',
    1,
    'a recovery-store transaction (app-private): the user deletes a held AI write after confirming (0235); only that generation',
  ),
  (
    'app/lib/src/recovery_store.dart',
    'if (await f.exists()) await f.delete();',
    1,
    _private,
  ),
  (
    'app/lib/src/recovery_store.dart',
    'tmp.deleteSync();',
    1,
    'an unfinished write of its own whose content an entry holds; both read again right before (app-private)',
  ),
  (
    'app/lib/src/storage_check.dart',
    'await f.delete();',
    1,
    'the probe file the check made itself',
  ),
  (
    'app/lib/src/storage_check.dart',
    'if (f.existsSync()) f.deleteSync();',
    1,
    'the probe file the check made itself',
  ),
  (
    'packages/noted_auth/lib/src/auth_session.dart',
    'await _store.delete(refreshKey(previous));',
    1,
    _call,
  ),
  (
    'packages/noted_auth/lib/src/auth_session.dart',
    'await _store.delete(k);',
    1,
    _call,
  ),
  (
    'packages/noted_auth/lib/src/auth_session.dart',
    'await _store.delete(refreshKey(key));',
    2,
    _call,
  ),
  (
    'packages/noted_canvas/lib/src/canvas_commands.dart',
    'if (id != null) c.delete(id);',
    1,
    _call,
  ),
  (
    'packages/noted_core/lib/src/ai/locked_file.dart',
    'if (tmp.existsSync()) tmp.deleteSync();',
    1,
    _unique,
  ),
  (
    'packages/noted_core/lib/src/ai/local_grant_store.dart',
    'if (f.existsSync()) f.deleteSync();',
    1,
    "the grants store's own leftover temp files (name.RANDOM.tmp), removed under its lock",
  ),
  (
    'packages/noted_core/lib/src/ai/ai_alias_store.dart',
    'if (f.existsSync()) f.deleteSync();',
    1,
    "the alias store's own leftover temp files (name.RANDOM.tmp), removed under its lock",
  ),
  (
    'packages/noted_core/lib/src/storage/page_store.dart',
    'if (await tmp.exists()) await tmp.delete();',
    3,
    _unique,
  ),
  (
    'packages/noted_core/lib/src/template/template.dart',
    'if (await tmp.exists()) await tmp.delete();',
    1,
    _unique,
  ),
  (
    'packages/noted_core/lib/src/storage/drop_verified.dart',
    'drop.deleteSync();',
    1,
    'deleteFileIfMatches: the verified file renamed to a fresh name, checked again just before',
  ),
  (
    'app/lib/src/notebook.dart',
    // Delete… on a steward's delete request (B4): the canvas's own box
    // delete, one undo step of the open page.
    'c.delete(t.box!);',
    1,
    _call,
  ),
  (
    'app/lib/src/notebook_steward.dart',
    // Delete… on a delete request in Binder settings' inbox: the same canvas
    // box delete, one undo step of the open page.
    'c.delete(box);',
    1,
    _call,
  ),
  (
    'packages/boxes/note/lib/src/table_formulas.dart',
    'if (endOld > start) change.delete(endOld - start);',
    1,
    'not a file: a text change in a table cell',
  ),
  (
    'packages/boxes/note/lib/src/table_menu.dart',
    'TableActions.delete(node, position, editor, dir);',
    1,
    'not a file: a table row or column delete in the editor',
  ),
  (
    'packages/noted_sync/lib/src/journal.dart',
    'await part.delete();',
    1,
    _private,
  ),
  (
    'packages/noted_sync/lib/src/journal.dart',
    'if (part.existsSync()) await part.delete();',
    1,
    'its own blob copy: .part-<random> file in the app-private base folder, after a failed copy',
  ),
  (
    'packages/noted_sync/lib/src/journal.dart',
    'await f.delete();',
    1,
    _private,
  ),
  (
    'packages/noted_sync/lib/src/pull_engine.dart',
    'await e.delete(recursive: true);',
    1,
    _private,
  ),
  (
    'packages/noted_sync/lib/src/pull_engine.dart',
    'if (tmp.existsSync()) tmp.deleteSync();',
    2,
    'its own download or compare temp (a unique name in the app-private state folder)',
  ),
  (
    'packages/noted_sync/lib/src/pull_engine.dart',
    'await tmp.delete();',
    2,
    'its own download temp (a unique name in the app-private state folder)',
  ),
  (
    'packages/noted_sync/lib/src/webdav/webdav_client.dart',
    'if (dest.existsSync()) dest.deleteSync();',
    1,
    'the fresh temp the engine gave the download (a unique name in the app-private state folder), dropped when the body was not the listed size',
  ),
  (
    'packages/noted_sync/lib/src/pull_engine.dart',
    'if (f.existsSync()) f.deleteSync();',
    1,
    _private,
  ),
  (
    'packages/noted_sync/lib/src/pull_engine.dart',
    'dir.deleteSync();',
    1,
    _emptyDir,
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_move.dart',
    'Directory(made.path).deleteSync();',
    1,
    'removeMadeFolderIfIntact: a folder this app made, still plain, empty and the same one (its identity), checked in the same synchronous call inside the removal grant; a non-recursive delete refuses a non-empty folder',
  ),
  (
    'packages/noted_core/lib/src/storage/exclusive_move.dart',
    'Directory(path).deleteSync();',
    1,
    'removeEmptyFolder: a plain, empty folder, checked in the same synchronous call inside the removal grant; a non-recursive delete refuses a non-empty folder',
  ),
  (
    'app/lib/src/webdav_sync.dart',
    'await store.delete(conn.passwordKey);',
    1,
    'not a file: a keychain item of a connection that could not be saved',
  ),
  (
    'app/lib/src/webdav_sync.dart',
    'await store.delete(c.passwordKey);',
    1,
    'not a file: the keychain item of the connection being disconnected',
  ),
  (
    'app/lib/src/webdav_sync.dart',
    'if (await file.exists()) await file.delete();',
    1,
    'the connection file in the app-private state folder; Disconnect forgets it',
  ),
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    'if (isReached && _isFolder(path) && Directory(path).listSync(followLinks: false).isEmpty) Directory(path).deleteSync();',
    1,
    'the remote server\'s folder of a copy it ended, below cache in its own locked data folder: $_emptyDir',
  ),
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    'Directory(\'\${_at(key, number)}/\$_beside\').deleteSync();',
    1,
    'the remote server\'s mark, an empty folder it made itself, that a new copy isn\'t used yet, below cache in its own locked data folder: $_emptyDir',
  ),
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    'Directory(mark).deleteSync();',
    1,
    'the remote server\'s mark, an empty folder it made itself, that Microsoft refuses the folder a copy is of, gone once that is listed again; below cache in its own locked data folder: $_emptyDir',
  ),
  ('packages/noted_connector/lib/src/microsoft.dart', 'await _store.delete(AuthSession.refreshKey(key));', 1, _call),
  (
    'packages/noted_sync/lib/src/retire.dart',
    'await File(path).delete();',
    2,
    'a file of an ended copy that its journal lists, in place and with the recorded content, or one of the pull\'s own in its state folder (a numbered download, a kept copy that holds the content it is named by); anything else stays and is reported',
  ),
  (
    'packages/noted_sync/lib/src/retire.dart',
    'await File(beside).delete();',
    1,
    'the journal\'s own temporary file beside it, of an ended copy',
  ),
  (
    'packages/noted_sync/lib/src/retire.dart',
    'if (!inUse) await store.file.delete();',
    1,
    'the journal of an ended copy, once none of the files it lists is left; before them where the copy is given up because a refusal can\'t be written with it, so that no restart takes it for a whole one',
  ),
  ('packages/noted_sync/lib/src/retire.dart', 'await Directory(path).delete();', 1, _emptyDir),
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    'if (exists(name)) folder.file(name).deleteSync();',
    1,
    'dropTemporary: a `.new` file the journal left in the connector\'s own locked data folder when it was stopped before its rename; any other name is refused just before, and it never took a file\'s place, so what it was to replace is still there',
  ),
];

const String _ownTemp =
    'a unique or fixed own temporary file renamed over an app-private file';
const String _rename = 'not a file operation: a rename of a page or a command';

final List<Site> renameSites = [
  ('app/lib/src/update/update_run.dart', 'tmp.renameSync(path);', 1, _ownTemp),
  ('app/lib/src/update/app_update.dart', "part.renameSync(joinPath(folder, 'setup.exe'));", 1, _ownTemp),
  for (final call in [
    'Directory(from).renameSync(to);',
    'Link(from).renameSync(to);',
    'File(from).renameSync(to);',
  ])
    (
      'packages/noted_core/lib/src/storage/exclusive_move.dart',
      call,
      1,
      "Android after a refused link, without renameat2 or where it can't rename: the rename runs in the same synchronous call as an lstat that found no target, in Noted's only writing isolate",
    ),
  (
    'app/lib/src/ai/ai_link_server.dart',
    'tmp.renameSync(file.path);',
    1,
    _ownTemp,
  ),
  ('app/lib/src/app_commands.dart', 'invoke: () => a.rename(p),', 1, _rename),
  ('app/lib/src/install_id.dart', 'tmp.renameSync(file.path);', 1, _ownTemp),
  ('app/lib/src/app_settings.dart', 'tmp.renameSync(f.path);', 1, _ownTemp),
  (
    'app/lib/src/menu_bar.dart',
    'Future<void> rename(PageMeta page) => _go((a) => a.rename(page));',
    1,
    _rename,
  ),
  (
    'app/lib/src/notebook.dart',
    '() => tmp.rename(f.path),',
    1,
    'coordinated: move the temp, write the folder (N4; outside every root, so direct); $_ownTemp',
  ),
  (
    'app/lib/src/onedrive_sync.dart',
    'await tmp.rename(file.path);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/webdav_sync.dart',
    'await tmp.rename(file.path);',
    1,
    _ownTemp,
  ),
  (
    'app/lib/src/page_title_field.dart',
    'await nb.rename(id, typed);',
    1,
    _rename,
  ),
  (
    'app/lib/src/page_title_field.dart',
    '_nb.rename(widget.pageId, t).ignore();',
    1,
    _rename,
  ),
  (
    'app/lib/src/page_title_field.dart',
    'await nb.rename(id, t);',
    1,
    _rename,
  ),
  (
    'app/lib/src/page_tree_view.dart',
    'if (title != null && title.trim().isNotEmpty) await _nb.rename(p.id, title.trim());',
    1,
    _rename,
  ),
  ('app/lib/src/recovery_store.dart', 'await tmp.rename(f.path);', 1, _ownTemp),
  (
    'app/lib/src/recovery_store.dart',
    'tmp.renameSync(path);',
    1,
    'an unfinished write of its own over the entry of the same page it was for; both read again right before (app-private)',
  ),
  (
    'app/lib/src/recovery_store.dart',
    'await from.rename(to.path);',
    1,
    "a desktop volume that can't rename without replacing, after an occupancy check",
  ),
  (
    'packages/noted_core/lib/src/ai/locked_file.dart',
    'tmp.renameSync(file.path);',
    1,
    _ownTemp,
  ),
  (
    'packages/noted_core/lib/src/ai/local_grant_store.dart',
    'tmp.renameSync(file.path);',
    1,
    "its own restricted temp renamed over the grants file under the store's lock, once",
  ),
  (
    'packages/noted_core/lib/src/ai/local_grant_store.dart',
    "file.renameSync('\${file.path}.damaged-\${randomBytesBase64Url(8)}');",
    1,
    "Start over: the damaged grants file kept beside, under a new random name, under the store's lock",
  ),
  (
    'packages/noted_core/lib/src/ai/ai_alias_store.dart',
    'tmp.renameSync(file.path);',
    1,
    "its own restricted temp renamed over the alias store under the store's lock, once",
  ),
  (
    'packages/noted_core/lib/src/storage/drop_verified.dart',
    'await aside.rename(dropPath);',
    1,
    _primitive,
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    'await File(target).rename(aside.path);',
    2,
    _primitive,
  ),
  (
    'packages/noted_core/lib/src/storage/replace_if_unchanged.dart',
    "aside = await aside.rename('\$base\$verifiedSuffix');",
    1,
    _primitive,
  ),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    'await file.rename(aside.path);',
    1,
    'the MCP writer sets the page aside (exclusive, checked afterwards)',
  ),
  (
    'packages/noted_sync/lib/src/journal.dart',
    'await tmp.rename(file.path);',
    1,
    _ownTemp,
  ),
  (
    'packages/noted_sync/lib/src/journal.dart',
    'await part.rename(fileFor(sha).path);',
    1,
    'the journal (app-private)',
  ),
  (
    'packages/boxes/attachments/lib/src/image_module.dart',
    'await tmp.rename(cache.path);',
    1,
    'app-private: the display-copy cache entry, a temp only this writer names renamed over it',
  ),
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    'folder.file(from).renameSync(folder.file(to).path);',
    1,
    'the journal\'s own `.new` file, read back and compared just before, over its state, heads or previous file in the connector\'s own data folder, whose lock one process holds; a repair or a compaction first keeps the state and heads it replaces under another name (a compaction in place of the ones kept before)',
  ),
];

// Every create and write of a file or folder (`.create(`, `createSync(`,
// `writeAsBytes`/`writeAsString`, `openWrite(`, `.copy(`, `FileMode.`) in the
// app and the packages, each marked (R5.4, N4):
//  - `coordinated`: one `coordinated()` call, with the intents R5.4 names;
//  - `temp`: a fresh, unique name that no presenter, version or other writer
//    knows (its publish or removal is inside a primitive's call);
//  - `outside roots`: app-private state, or a file nothing registers a root for
//    (the server's, a system temp folder, the recovery folder);
//  - `gap`: not coordinated yet, and not in R5.4's table. Each is a site a
//    later step or the maintainer decides; a gap has to be named here.
// A new or changed site fails the test until it is listed with a mark.
const String _coordinatedMark = 'coordinated';
const String _tempMark = 'temp';
const String _outsideMark = 'outside roots';
const String _gapMark = 'gap';
const List<String> _marks = [_coordinatedMark, _tempMark, _outsideMark, _gapMark];

const String _appState = '$_outsideMark: app-private state';
const String _appTemp = '$_outsideMark: its temp in app-private state, renamed over an app-private file';
const String _workingCopy = '$_outsideMark: a new file in a working copy\'s own new folder, app-private state';
const String _freshTemp =
    '$_tempMark: a unique name made for this call, published or removed by it';

const String _zipLocal =
    "$_outsideMark: a binder .zip share's own file in its fresh folder in the system temp folder, removed by deleteFileIfMatches";
const String _zipStaging =
    "$_tempMark: an open's private staging folder (.NAME.noted-open-RANDOM from createTemp), created exclusively, renamed by moveExclusive or emptied by deleteFileIfMatches";

const List<Site> writeSites = [
  ('app/lib/src/update/update_run.dart', 'tmp.writeAsStringSync(text, flush: true);', 1, _appTemp),
  ('app/lib/src/update/update_run.dart', 'Directory(r).createSync(recursive: true);', 1, _appState),
  ('app/lib/src/update/update_run.dart', 'Directory(u).createSync();', 1, _appState),
  ('app/lib/src/update/update_test_hook.dart', 'Directory(folder).createSync(recursive: true);', 1, _appState),
  ('app/lib/src/update/update_feed.dart', 'final out = part.openSync(mode: FileMode.write);', 1, _appState),
  (
    'app/lib/src/encrypted_access_service.dart',
    'return _copied(clipboard.copy(text, origin: origin, boxId: boxId, pageId: pageId));',
    1,
    '$_outsideMark: not a file, the system clipboard (a secure copy from an encrypted box)',
  ),
  ('app/lib/src/binder_zip/binder_share.dart', 'File(dst).createSync(exclusive: true);', 1, _zipLocal),
  ('app/lib/src/binder_zip/binder_share.dart', 'final raf = File(dst).openSync(mode: FileMode.append);', 1, _zipLocal),
  ('app/lib/src/binder_zip/binder_share.dart', 'File(_zip).createSync(exclusive: true);', 1, _zipLocal),
  ('app/lib/src/binder_zip/zip_writer.dart', 'final raf = File(zipPath).openSync(mode: FileMode.append);', 2, _zipLocal),
  ('app/lib/src/binder_zip/zip_writer.dart', 'File(to).createSync(exclusive: true);', 1, _zipLocal),
  ('app/lib/src/binder_zip/zip_writer.dart', 'final dst = File(to).openSync(mode: FileMode.append);', 1, _zipLocal),
  ('app/lib/src/binder_zip/zip_writer.dart', "File('\${pause.gate}.reached').writeAsStringSync('');", 1, '$_outsideMark: a test seam, the marker beside a gate file a test made'),
  ('app/lib/src/binder_zip/zip_extract.dart', 'File(path).createSync(exclusive: true);', 1, _zipStaging),
  ('app/lib/src/binder_zip/zip_extract.dart', 'final raf = File(path).openSync(mode: FileMode.append);', 1, _zipStaging),
  ('app/lib/src/binder_zip/zip_extract.dart', 'Directory(p).createSync();', 1, _zipStaging),
  (
    'app/lib/src/export/export_write.dart',
    'final out = await tmp.open(mode: FileMode.writeOnly);',
    1,
    "$_tempMark: the export's staging temp streamed from a file (.NAME.noted-export-RANDOM.tmp), published by publishExclusive or removed by deleteFileIfMatches",
  ),
  ('app/lib/src/ai/ai_access_service.dart', 'raf = mcpLog.openSync(mode: FileMode.append);', 1, '$_outsideMark: the MCP access log in app data'),
  ('app/lib/src/ai/access_log_trim.dart', 'raf = log.openSync(mode: FileMode.append);', 1, '$_outsideMark: the MCP access log in app data'),
  ('app/lib/src/ai/access_log_trim.dart', 'beside.writeAsStringSync(copy, flush: true);', 1, '$_outsideMark: the receipts beside that log'),
  ('app/lib/src/ai/access_log_trim.dart', 'beside.writeAsStringSync(\'\', flush: true);', 1, '$_outsideMark: the same file emptied before it is deleted'),
  ('app/lib/src/ai/ai_entry_log.dart', 'final raf = file.openSync(mode: FileMode.append);', 1, '$_outsideMark: the log of entry_id appends in app data, only appended to'),
  ('app/lib/src/ai/ai_link_server.dart', 'file.parent.createSync(recursive: true);', 1, _appState),
  ('app/lib/src/ai/ai_link_server.dart', 'tmp.writeAsStringSync(', 1, _appTemp),
  ('app/lib/src/ai/ai_running_lock.dart', 'if (!dataFolder.existsSync()) dataFolder.createSync(recursive: true);', 1, _appState),
  (
    'app/lib/src/ai/ai_running_lock.dart',
    "file = File('\${dataFolder.path}\${Platform.pathSeparator}\$aiRunningLockFileName').openSync(mode: FileMode.append);",
    1,
    _appState,
  ),
  ('app/lib/src/app_settings.dart', 'f.parent.createSync(recursive: true);', 1, _appState),
  ('app/lib/src/app_settings.dart', 'tmp.writeAsStringSync(jsonEncode(next), flush: true);', 1, _appTemp),
  (
    'app/lib/src/attachment_copy.dart',
    'await dir.create(recursive: recursive);',
    1,
    '$_coordinatedMark: createFolderCoordinated, one write on the parent (the folder creates of R5.4)',
  ),
  ('app/lib/src/attachment_copy.dart', 'await tmp.writeAsBytes(bytes, flush: true);', 1, _freshTemp),
  (
    'app/lib/src/notebook_inbox.dart',
    'candidate.createSync(exclusive: true);',
    1,
    '$_tempMark: the temp of Create Inbox.md and of tidy, a random name made exclusively (up to five draws), published by publishExclusive or removed by deleteFileIfMatches',
  ),
  (
    'app/lib/src/notebook_inbox.dart',
    'await tmp.writeAsBytes(bytes, flush: true);',
    1,
    '$_tempMark: the temp of Create Inbox.md (the header only) or of tidy (the new text), published by publishExclusive or replaceIfUnchanged, or removed by deleteFileIfMatches',
  ),
  (
    'app/lib/src/export/export_write.dart',
    'await tmp.writeAsBytes(bytes, flush: true);',
    1,
    "$_tempMark: the export's staging temp (.NAME.noted-export-RANDOM.tmp), published by publishExclusive or removed by deleteFileIfMatches",
  ),
  (
    'app/lib/src/export/export_write.dart',
    'await a.writeAsBytes(probe, flush: true);',
    1,
    "$_tempMark: the hard-link probe's temp (a staging name), linked by publishExclusive and removed by deleteFileIfMatches",
  ),
  ('app/lib/src/attachment_copy.dart', 'final out = await dst.open(mode: FileMode.write);', 1, _freshTemp),
  ('app/lib/src/attachment_copy.dart', 'final o = await step(tmp.open(mode: FileMode.write).then((f) => out = f));', 1, _freshTemp),
  (
    'app/lib/src/attachment_copy.dart',
    'await f.create(exclusive: true);',
    1,
    '$_coordinatedMark: _createExclusive, write: the folder (C2)',
  ),
  (
    'app/lib/src/attachment_copy.dart',
    'final o = out = await f.open(mode: FileMode.writeOnlyAppend);',
    1,
    '$_coordinatedMark: _createExclusive\'s fill, write: the folder (C2)',
  ),
  (
    'app/lib/src/cloud_sync.dart',
    'await dir.create(recursive: true);',
    1,
    '$_outsideMark: the sync working folder, app-private on the device and never an iCloud root',
  ),
  ('app/lib/src/icloud_folders.dart', 'await part.writeAsBytes(nonce, flush: true);', 1, '$_tempMark: the probe\'s source, a fresh random name published by publishExclusive'),
  ('app/lib/src/icloud_folders.dart', 'await s.create(exclusive: true);', 1, '$_tempMark: the staged twin of a version temp, a fresh random name published or removed (checked) by the landing'),
  ('app/lib/src/icloud_folders.dart', 'await s.writeAsBytes(bytes, flush: true);', 1, '$_tempMark: the staged twin of a version temp, a fresh random name published or removed (checked) by the landing'),
  ('app/lib/src/icloud_folders.dart', 'await file.parent.create(recursive: true);', 1, _appState),
  ('app/lib/src/icloud_folders.dart', 'await tmp.writeAsBytes(bytes, flush: true);', 2, _appTemp),
  ('app/lib/src/icloud_folders.dart', 'await t2.writeAsBytes(fresh, flush: true);', 1, _appTemp),
  ('app/lib/src/link_log.dart', 'target.parent.createSync(recursive: true);', 1, _appState),
  ('app/lib/src/link_log.dart', "if (target.existsSync() && target.lengthSync() > linkLogLimit) target.writeAsStringSync('');", 1, _appState),
  (
    'app/lib/src/link_log.dart',
    "target.writeAsStringSync('\${DateTime.now().toIso8601String()} \$line\\n', mode: FileMode.append, flush: true);",
    1,
    _appState,
  ),
  ('app/lib/src/notebook.dart', 'await tmp.writeAsString(text, flush: true);', 2, _freshTemp),
  (
    'app/lib/src/notebook.dart',
    "await tmp.writeAsString('\${_settings.toRaw().text}\\n', flush: true);",
    1,
    '$_tempMark: the settings temp, renamed under coordinated() (outside every root)',
  ),
  ('app/lib/src/onedrive_sync.dart', 'await file.parent.create(recursive: true);', 1, _appState),
  ('app/lib/src/onedrive_sync.dart', 'await tmp.writeAsString(jsonEncode(root.toJson()), flush: true);', 1, _appTemp),
  ('app/lib/src/working_copies.dart', 'await _folder(key).create(recursive: true);', 1, _appState),
  ('app/lib/src/working_copies.dart', 'await tmp.create(exclusive: true);', 1, _workingCopy),
  ('app/lib/src/working_copies.dart', 'final out = await tmp.open(mode: FileMode.writeOnlyAppend);', 1, _workingCopy),
  ('app/lib/src/working_copies.dart', 'await File(\'\${own.path}\${_sep}name\').writeAsString(name, flush: true);', 1, _workingCopy),
  ('app/lib/src/working_copies.dart', 'await File(\'\${own.path}\${_sep}ready\').create(exclusive: true);', 1, _workingCopy),
  ('app/lib/src/install_id.dart', 'dir.createSync(recursive: true);', 1, _appState),
  ('app/lib/src/install_id.dart', 'final out = tmp.openSync(mode: FileMode.write);', 1, _appState),
  ('app/lib/src/recovery_lock.dart', 'file.parent.createSync(recursive: true);', 1, _appState),
  ('app/lib/src/recovery_lock.dart', 'raf = file.openSync(mode: FileMode.append);', 1, _appState),
  ('app/lib/src/steward_history.dart', 'await directory.create(recursive: true);', 1, _appState),
  ('app/lib/src/steward_history.dart', 'await tmp.writeAsBytes(bytes, flush: true);', 1, _appState),
  ('app/lib/src/recovery_store.dart', 'await tmp.writeAsString(text, flush: true);', 2, _appState),
  ('app/lib/src/recovery_store.dart', 'await directory.create(recursive: true);', 1, _appState),
  ('app/lib/src/recovery_store.dart', 'await tmp.writeAsString(jsonEncode(meta), flush: true);', 1, _appState),
  ('app/lib/src/recovery_store.dart', 'await tmp.writeAsString(marked, flush: true);', 1, _appState),
  (
    'app/lib/src/storage_check.dart',
    'await dir.create(recursive: true);',
    1,
    '$_outsideMark: the folder the write check probes is the app data folder, never an iCloud root',
  ),
  (
    'app/lib/src/storage_check.dart',
    "await f.writeAsString('x', flush: true);",
    1,
    '$_tempMark: the probe, a unique name the check removes itself',
  ),
  ('app/lib/src/webdav_sync.dart', 'await file.parent.create(recursive: true);', 1, _appState),
  ('app/lib/src/webdav_sync.dart', 'await tmp.writeAsString(jsonEncode(conn.toJson()), flush: true);', 1, _appTemp),
  ('packages/boxes/attachments/lib/src/image_module.dart', 'await cache.parent.create(recursive: true);', 1, '$_outsideMark: the display-copy cache folder in app data'),
  ('packages/boxes/attachments/lib/src/image_module.dart', 'await tmp.writeAsBytes(copy, flush: true);', 1, _appTemp),
  ('packages/noted_core/lib/src/ai/locked_file.dart', 'if (!dir.existsSync()) dir.createSync(recursive: true);', 2, _appState),
  ('packages/noted_core/lib/src/ai/locked_file.dart', "final lock = File('\${file.path}.lock').openSync(mode: FileMode.append);", 1, _appState),
  ('packages/noted_core/lib/src/ai/locked_file.dart', 'tmp.writeAsStringSync(text, flush: true);', 1, _appTemp),
  ('packages/noted_core/lib/src/ai/local_grant_store.dart', 'tmp.createSync(exclusive: true);', 1, _freshTemp),
  ('packages/noted_core/lib/src/ai/local_grant_store.dart', 'tmp.writeAsBytesSync(bytes, flush: true);', 1, _freshTemp),
  ('packages/noted_core/lib/src/ai/ai_alias_store.dart', 'dir.createSync(recursive: true);', 1, _appState),
  ('packages/noted_core/lib/src/ai/ai_alias_store.dart', 'tmp.createSync(exclusive: true);', 2, _freshTemp),
  ('packages/noted_core/lib/src/ai/ai_alias_store.dart', 'tmp.writeAsBytesSync(', 1, _freshTemp),
  (
    'packages/noted_core/lib/src/binder/binder_store.dart',
    'Future<void> writeTemp(File temp, List<int> bytes) => temp.writeAsBytes(bytes, flush: true);',
    1,
    '$_tempMark: BinderStore.newTempFile, a fresh name published by publishExclusive',
  ),
  (
    'packages/noted_core/lib/src/binder/binder_store.dart',
    'await directory.create(recursive: true);',
    1,
    '$_coordinatedMark: BinderStore.create\'s folder create, write: the folder that holds it',
  ),
  (
    'packages/noted_core/lib/src/storage/page_store.dart',
    'await directory.create(recursive: true);',
    1,
    '$_coordinatedMark: PageStore.scan\'s folder create, write: the folder that holds it',
  ),
  ('packages/noted_core/lib/src/storage/page_store.dart', 'await tmp.writeAsString(text, flush: true);', 1, _freshTemp),
  ('packages/noted_core/lib/src/storage/page_store.dart', 'await tmp.writeAsString(written, flush: true);', 1, _freshTemp),
  (
    'packages/noted_core/lib/src/template/template.dart',
    'await directory.create(recursive: true);',
    1,
    '$_coordinatedMark: TemplateStore.save\'s folder create, write: the folder (C2)',
  ),
  ('packages/noted_core/lib/src/template/template.dart', 'await tmp.writeAsString(template.write(), flush: true);', 1, _freshTemp),
  ('packages/noted_connector/lib/src/data_folder.dart', 'folder.createSync(recursive: true);', 1, '$_outsideMark: init makes the connector\'s own data folder, only when nothing is at the path'),
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    "file = File('\$real/\$lockName').openSync(mode: FileMode.append);",
    1,
    '$_outsideMark: the lock file in the connector\'s own data folder; nothing is written to it',
  ),
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    "file = File('\$path/\$lockName').openSync(mode: FileMode.append);",
    1,
    '$_outsideMark: isLockRefused tries the lock file in the connector\'s own data folder; nothing is written to it',
  ),
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    'if (FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) Directory(path).createSync();',
    1,
    '$_outsideMark: the empty folders of a new copy, and the one that says Microsoft refuses the folder it is of, below cache in the connector\'s own data folder',
  ),
  ('packages/noted_connector/lib/src/data_folder.dart', 'folder.file(name).createSync(exclusive: true);', 1, '$_outsideMark: a new file of the journal in the connector\'s own data folder; fails when the name is there'),
  (
    'packages/noted_connector/lib/src/data_folder.dart',
    'final f = folder.file(name).openSync(mode: FileMode.append);',
    1,
    '$_outsideMark: the journal and the access log in the connector\'s own data folder, only added to',
  ),
  ('packages/noted_mcp/lib/src/closed_writer.dart', 'final raf = await _log.open(mode: FileMode.append);', 1, '$_outsideMark: the server\'s own access log'),
  (
    'packages/noted_mcp/lib/src/closed_writer.dart',
    // The replacement's temporary file or the steward's new page's (0241).
    'file.createSync(exclusive: true);',
    1,
    '$_outsideMark: the server registers no coordinator (invariant 4), so its writes are direct',
  ),
  ('packages/noted_mcp/lib/src/closed_writer.dart', 'final raf = file.openSync(mode: FileMode.writeOnlyAppend);', 1, _freshTemp),
  ('packages/noted_mcp/lib/src/running_probe.dart', 'raf = await File(path).open(mode: FileMode.read);', 1, '$_outsideMark: a read, in app data'),
  ('packages/noted_sync/lib/src/graph_client.dart', 'final sink = dest.openWrite();', 1, '$_outsideMark: the fresh download temp in the app-private state folder'),
  ('packages/noted_sync/lib/src/webdav/webdav_client.dart', 'final sink = dest.openWrite();', 1, '$_outsideMark: the fresh download temp in the app-private state folder'),
  ('packages/noted_sync/lib/src/journal.dart', 'await dir.create(recursive: true);', 2, _appState),
  ('packages/noted_sync/lib/src/journal.dart', 'await tmp.writeAsString(jsonEncode(journal.toJson()), flush: true);', 1, _appTemp),
  ('packages/noted_sync/lib/src/journal.dart', 'await src.copy(part.path);', 1, _appState),
  ('packages/noted_sync/lib/src/pull_engine.dart', 'await stateDir.create(recursive: true);', 1, _appState),
  ('packages/noted_sync/lib/src/pull_engine.dart', 'await _tmpDir.create(recursive: true);', 1, _appState),
  ('packages/noted_sync/lib/src/pull_engine.dart', 'await keep.copy(tmp.path);', 1, '$_tempMark: _newTmp, a fresh name in the state folder'),
  (
    'packages/noted_sync/lib/src/pull_engine.dart',
    'dir.createSync();',
    1,
    '$_outsideMark: the pull engine works in the app-private OneDrive or WebDAV working folder, never an iCloud root',
  ),
  ('packages/noted_sync/lib/src/pull_engine.dart', 'await File(oldAbs).copy(copy.path);', 1, '$_tempMark: _newTmp, a fresh name in the state folder'),
];

/// This sees only direct calls: a handler around a function that itself calls a
/// primitive (for instance `writeNewAttachmentFile`) is not found, so those
/// handlers are checked by hand and by the refusal tests in
/// `storage_busy_sites_test.dart`.
///
/// The calls a handler has to treat a refusal of: the checked primitives, a
/// `coordinated()` call, the helpers that wrap one (`createFolderCoordinated`,
/// `removeFolderCoordinated`) and `TemplateStore.save`. `moveExclusive` is not
/// here: it answers `MoveOutcome.busy` itself and never throws a StorageBusy.
final RegExp _coordinatedCall = RegExp(
  r'\b(publishExclusive|publishNew|publishForAnswer|replaceIfUnchanged|deleteFileIfUnchanged|deleteFileIfMatches|sweepAsideFiles|coordinated|\w+Coordinated|TemplateStore\([^)]*\)\.save|_mutateIn|into)\(',
);

/// The 1-based line of each `try` in [source] whose body calls a storage
/// primitive and which has an `on FileSystemException` clause with no
/// `on StorageBusy` clause before it.
List<int> handlersWithoutStorageBusy(String source) {
  final text = source
      .replaceAll('\r\n', '\n')
      .split('\n')
      .map((l) {
        final i = l.indexOf('//');
        return i < 0 ? l : l.substring(0, i);
      })
      .join('\n');
  int closing(int open) {
    var depth = 0;
    for (var i = open; i < text.length; i++) {
      if (text[i] == '{') depth++;
      if (text[i] == '}' && --depth == 0) return i;
    }
    return -1;
  }

  final clause = RegExp(
    r'^\s*(on\s+[A-Za-z_<>?]+(\s+catch\s*\([^)]*\))?|catch\s*\([^)]*\))\s*\{',
  );
  final out = <int>[];
  for (final m in RegExp(r'\btry\s*\{').allMatches(text)) {
    final open = m.end - 1;
    final close = closing(open);
    if (close < 0 || !_coordinatedCall.hasMatch(text.substring(open, close))) continue;
    final clauses = <String>[];
    var pos = close + 1;
    while (true) {
      final c = clause.firstMatch(text.substring(pos));
      if (c == null) break;
      clauses.add(c.group(1)!.trim());
      pos = closing(pos + c.end - 1) + 1;
    }
    final fs = clauses.indexWhere((c) => c.startsWith('on FileSystemException'));
    if (fs < 0) continue;
    final busy = clauses.indexWhere((c) => c.startsWith('on StorageBusy'));
    if (busy < 0 || busy > fs) out.add('\n'.allMatches(text.substring(0, m.start)).length + 1);
  }
  return out;
}

/// Every call in the export code (design: box export, writing the file) of a
/// primitive that publishes, replaces or removes a file: the export publish and
/// replace, the removal of an unpublished temp, the probe's link and its
/// removals, the exclusive create and its cleanup, the Put back publish and the
/// removal of staging temps and their asides. All are checked primitives; the
/// export code has no raw delete or rename of its own.
const List<Site> exportSites = [
  ('app/lib/src/export/export_write.dart', 'this.publish = publishNew,', 1, 'the export publish: never replaces; the probe uses it too'),
  ('app/lib/src/export/export_write.dart', 'published = await publish(tmp, target);', 2, 'the export publish of the staging temp (bytes, or a file: a binder .zip)'),
  ('app/lib/src/export/export_write.dart', 'await deleteFileIfMatches(tmp.path, identity: identity);', 1, "the removal of an unpublished temp streamed from a file, against that file's identity"),
  ('app/lib/src/export/exclusive_create.dart', 'final r = await deleteFileIfMatches(path, identity: head);', 1, "the streamed exclusive create's cleanup: a partial file removed only when it holds the bytes written"),
  ('app/lib/src/export/export_write.dart', 'final r = await deleteFileIfMatches(path, identity: previous, readInTurns: true, stillRedundant: () => fileStamp(target) == stamp);', 1, 'the kept copy of the replaced file, against its bytes, while the target is the file read to hold the export'),
  ('app/lib/src/export/export_write.dart', 'replaceIfUnchanged(tmp, target, null, identity: identity, readInTurns: true);', 1, 'the checked replace, against the identity read before the prompt'),
  ('app/lib/src/export/export_write.dart', 'await deleteFileIfMatches(path, bytes: bytes);', 1, "the removal of an unpublished temp (and of the probe's names), against the bytes written"),
  ('app/lib/src/export/export_write.dart', 'linked = await publish(a, linkPath);', 1, "the probe's link"),
  ('app/lib/src/export/export_write.dart', 'await publish(File(aside), target);', 1, 'the Put back publish: never over a file at the name'),
  ('app/lib/src/export/export_write.dart', 'await deleteFileIfMatches(e.path, identity: id);', 1, 'the removal of a staging temp or its aside, against the identity read'),
  ('app/lib/src/export/export_write.dart', 'final r = await createExclusive(target, bytes, open: opener, sandboxed: sandboxed);', 1, "the exclusive create where hard links don't work"),
  ('app/lib/src/export/exclusive_create.dart', 'final r = await deleteFileIfMatches(path, bytes: Uint8List.sublistView(bytes, 0, written));', 1, "the exclusive create's cleanup: a partial file removed only when it matches what was written"),
];

void main() {
  // The repository root: the app's tests run in `app/`.
  final root = Directory.current.parent;

  // Every source line (not a comment) of `app/lib` and `packages/*/lib` that
  // matches [pattern], counted by file and trimmed text.
  Map<(String, String), int> found(RegExp pattern) {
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
        for (final line in f.readAsLinesSync()) {
          final text = line.trim();
          if (text.startsWith('//') || !pattern.hasMatch(text)) continue;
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
    expect(
      extra,
      isEmpty,
      reason:
          'a new or changed $what site: check it (deleteFileIfMatches / publishExclusive) or list it with a reason',
    );
    expect(
      gone,
      isEmpty,
      reason: 'a listed $what site is gone or changed: update the list',
    );
  }

  test('every delete of a file by path is listed with its reason', () {
    expectOnly(
      found(RegExp(r'\.delete\(|deleteSync\(')),
      deleteSites,
      'delete',
    );
  });

  test('every rename over a name is listed with its reason', () {
    expectOnly(
      found(RegExp(r'\.rename\(|renameSync\(')),
      renameSites,
      'rename',
    );
  });

  test('the export code publishes, replaces and removes only through the checked primitives', () {
    final calls = <(String, String), int>{};
    final raw = <String>[];
    final call = RegExp(r'\bpublish\(|publishNew,|replaceIfUnchanged\(tmp|deleteFileIfMatches\(|\bawait createExclusive\(');
    for (final f in Directory('${root.path}/app/lib/src/export').listSync().whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      final rel = f.path.substring(root.path.length + 1).replaceAll(r'\', '/');
      for (final line in f.readAsLinesSync()) {
        final text = line.trim();
        if (text.startsWith('//')) continue;
        if (RegExp(r'\.delete\(|deleteSync\(|\.rename\(|renameSync\(').hasMatch(text)) raw.add('$rel: $text');
        if (call.hasMatch(text)) calls.update((rel, text), (n) => n + 1, ifAbsent: () => 1);
      }
    }
    expect(raw, isEmpty, reason: 'the export code has no raw delete or rename');
    expectOnly(calls, exportSites, 'export primitive');
  });

  test('PageStore has no unchecked delete', () {
    final text = File(
      '${root.path}/packages/noted_core/lib/src/storage/page_store.dart',
    ).readAsStringSync();
    expect(RegExp(r'Future<void>\s+delete\(').hasMatch(text), isFalse);
  });

  test('PageStore has no blind save (a rename over the page file)', () {
    final text = File(
      '${root.path}/packages/noted_core/lib/src/storage/page_store.dart',
    ).readAsStringSync();
    expect(RegExp(r'Future<void>\s+save\(').hasMatch(text), isFalse);
  });

  // Nothing registers a coordinator in the app yet (R5.14 step 5). The gap rows
  // above are not coordinated, so the step that registers one has to coordinate
  // them first (or list why not): this fails until no gap row is left.
  test('no coordinator is registered in the app while a gap row remains', () {
    final gaps = [for (final s in writeSites) if (s.$4.startsWith('$_gapMark: ')) '${s.$1}: ${s.$2}'];
    final registered = [
      for (final f in Directory('${root.path}/app/lib').listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.dart') && f.readAsStringSync().contains('registerCoordinator('))
          f.path.substring(root.path.length + 1),
    ];
    if (registered.isNotEmpty) {
      expect(gaps, isEmpty, reason: 'registerCoordinator( in $registered, with gap rows left');
    }
  });

  test('every create and write into a folder is listed with a mark (N4)', () {
    for (final s in writeSites) {
      expect(
        _marks.any((m) => s.$4.startsWith('$m: ')),
        isTrue,
        reason: '${s.$1}: ${s.$2} has no mark (${_marks.join(', ')})',
      );
    }
    expectOnly(
      found(
        RegExp(
          r'\.create\((recursive:|exclusive:)|\)\.create\(\)|createSync\(|\bwriteAs(Bytes|String)(Sync)?\(|openWrite\(|\.copy\([^)]|copySync\(|FileMode\.',
        ),
      ),
      writeSites,
      'create or write',
    );
  });

  // C2: a StorageBusy is a FileSystemException, so a handler that catches the
  // second around a storage call has to catch the first before it.
  group('every FileSystemException handler around a storage call catches StorageBusy first (C2)', () {
    for (final file in [
      'app/lib/src/attachment_copy.dart',
      'app/lib/src/page_attachments.dart',
      'app/lib/src/working_copies.dart',
      'packages/noted_core/lib/src/template/template.dart',
      'app/lib/src/notebook.dart',
      'app/lib/src/notebook_unfinished.dart',
      'app/lib/src/notebook_folders.dart',
      'app/lib/src/export/export_write.dart',
      'app/lib/src/recovery_store.dart',
    ]) {
      test(file, () {
        final text = File('${root.path}/$file').readAsStringSync();
        expect(handlersWithoutStorageBusy(text), isEmpty);
      });
    }

    test('the check finds a handler that has none, and accepts one that has', () {
      const bad = '''
Future<void> f() async {
  try {
    await publishExclusive(a, b);
  } on FileSystemException {
    await fallbackWrite();
  }
}''';
      const good = '''
Future<void> f() async {
  try {
    await publishExclusive(a, b);
  } on StorageBusy {
    rethrow;
  } on FileSystemException {
    await fallbackWrite();
  }
}''';
      const late = '''
Future<void> f() async {
  try {
    await deleteFileIfMatches(a, identity: i);
  } on FileSystemException {
    await fallbackWrite();
  } on StorageBusy {
    rethrow;
  }
}''';
      const unrelated = '''
Future<void> f() async {
  try {
    await File(a).readAsString();
  } on FileSystemException {
    await other();
  }
}''';
      expect(handlersWithoutStorageBusy(bad), hasLength(1));
      expect(handlersWithoutStorageBusy(good), isEmpty);
      expect(handlersWithoutStorageBusy(late), hasLength(1), reason: 'StorageBusy must come first');
      expect(handlersWithoutStorageBusy(unrelated), isEmpty);
    });
  });
}
