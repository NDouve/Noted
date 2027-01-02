// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// 0190: a file that is not downloaded is never read and never taken for
// absent, so every read of a stored file goes through `readStored` and its
// siblings (`packages/noted_core/lib/src/storage/stored_read.dart`). This test
// scans the source for a direct read and fails on one that is not listed.
//
// The scan strips comments and string text with a small tokenizer, keys each
// call by `file::declaration::call` (the declaration comes from brace depth, so
// moved lines and formatting don't matter), and compares the count of each key
// with the allow-list, exactly. A key that is not listed fails, and so does a
// listed key that no longer matches (no stale entries).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// The calls that read a file's data, or open it (every `.open(` of anything:
/// write-only opens and opens of something that is not a file are listed too).
final RegExp _calls = RegExp(
  r'\.(readAsBytes|readAsString|readAsLines|openRead|copy|open)(Sync)?\b(?!\w)',
);

// -- The allow-list --------------------------------------------------------------
//
// Each entry is `file::declaration::call` with its exact count and a reason from
// one of the classes below. There are no whole-file entries.

const String _appState = 'app state in the data folder, never in a storage location';
const String _ownTemp = 'a temp this same call wrote';
const String _picked = 'a source the user or the OS picked (the OS downloads it first)';
const String _cache = 'local cache';
const String _hydrate = 'deliberate hydration';
const String _pullPrivate = "the in-app pull's private folder (nothing evicts there)";
const String _mcp = 'the MCP server: guarded just before (0190)';
const String _writeOnly = 'a write-only open (append or write mode, no read)';
const String _notFile = 'not a file';
const String _program = 'a program file of this app, never in a storage location';
const String _failClosed = 'outside the lock; any error counts as not holding (design t8 N1)';

typedef _Allowed = ({int count, String reason});

const Map<String, _Allowed> _allowed = {
  'app/lib/src/update/update_document.dart::NotebookDocument.show::open': (count: 1, reason: _notFile),
  'app/lib/src/update/update_feed.dart::UpdateFeed.download::openSync': (count: 1, reason: _writeOnly),
  'app/lib/src/update/update_run.dart::readSmall::readAsBytesSync': (count: 1, reason: _appState),
  'app/lib/src/update/update_windows.dart::_Process.release::open': (count: 1, reason: _notFile),
  'app/lib/src/update/update_windows.dart::_localAppData::open': (count: 2, reason: _notFile),
  // App state in the data folder, never in a storage location.
  'app/lib/src/app_settings.dart::AppSettings._read::readAsStringSync': (count: 1, reason: _appState),
  'app/lib/src/app_settings.dart::AppSettings._readAgain::readAsBytesSync': (count: 1, reason: _appState),
  'app/lib/src/install_id.dart::InstallId.load::readAsStringSync': (count: 1, reason: _cache),
  'app/lib/src/notebook.dart::Notebook._readSettingsBytesInner::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/icloud_folders.dart::IcloudFolders._readList::readAsBytes': (count: 2, reason: _appState),
  'app/lib/src/icloud_folders.dart::IcloudFolders._mutate::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/icloud_folders.dart::IcloudFolders._retireKept::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/icloud_folders.dart::IcloudFolders._retireKept::readAsBytesSync': (count: 1, reason: _appState),
  'app/lib/src/ai/ai_access_service.dart::AiAccessService._rawLog::readAsBytesSync': (count: 1, reason: _appState),
  'app/lib/src/ai/ai_access_service.dart::AiAccessService.mcpLogEntries::readAsBytesSync': (count: 1, reason: _appState),
  // The texts a steward replaced: in app data, never synced.
  'app/lib/src/steward_history.dart::StewardHistoryFiles._load::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/steward_history.dart::StewardHistoryFiles._drop::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/steward_history.dart::StewardHistoryFiles._delete::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/steward_history.dart::StewardHistoryFiles.keep::readAsBytes': (count: 2, reason: _appState),
  'app/lib/src/steward_history.dart::StewardHistoryFiles.read::readAsBytes': (count: 1, reason: _appState),
  // The log of entry_id appends and the MCP server's log: in app data, never synced.
  'app/lib/src/ai/ai_entry_log.dart::AiEntryLog._read::readAsBytesSync': (count: 1, reason: _appState),
  'app/lib/src/ai/ai_entry_log.dart::AiEntryLog.trim::readAsBytesSync': (count: 1, reason: _appState),
  'app/lib/src/ai/ai_link_server.dart::AiLinkServer._ownsFile::readAsStringSync': (count: 1, reason: _appState),
  // The installed AI server and the one beside the app, compared byte for byte.
  'app/lib/src/ai/local_server.dart::_check::readAsBytesSync': (count: 2, reason: _program),
  'app/lib/src/ai/local_server.dart::_check::readAsStringSync': (count: 1, reason: _program),
  'packages/noted_core/lib/src/ai/ai_access_store.dart::AiAccessStore.read::readAsStringSync': (count: 1, reason: _appState),
  'packages/noted_core/lib/src/ai/ai_activity_log.dart::AiActivityLog._read::readAsStringSync': (count: 1, reason: _appState),
  'packages/noted_core/lib/src/ai/local_grant_store.dart::LocalGrantStore.read::readAsBytesSync': (count: 1, reason: _appState),
  'packages/noted_core/lib/src/ai/local_grant_store.dart::LocalGrantStore._holds::readAsBytesSync': (count: 1, reason: _appState),
  'packages/noted_core/lib/src/ai/ai_alias_store.dart::AiAliasStore._read::readAsBytesSync': (count: 1, reason: _appState),
  'packages/noted_core/lib/src/ai/ai_alias_store.dart::AiAliasStore.readOnce::readAsBytesSync': (count: 1, reason: _appState),
  'packages/noted_mcp/lib/src/alias_reader.dart::AliasReader._read::readAsBytes': (count: 1, reason: _mcp),
  // The same store, read in the step right before a filing's commit.
  'packages/noted_mcp/lib/src/alias_reader.dart::AliasReader.codeNow::readAsBytesSync': (count: 1, reason: _appState),
  'packages/noted_mcp/lib/src/local_grant_reader.dart::LocalGrantReader.read::readAsBytes': (count: 1, reason: _mcp),
  'packages/noted_mcp/lib/src/local_grant_reader.dart::LocalGrantReader.revisionNow::readAsBytesSync': (count: 1, reason: _appState),
  'app/lib/src/onedrive_sync.dart::OneDriveSync._loadChosen::readAsString': (count: 1, reason: _appState),
  'app/lib/src/webdav_sync.dart::WebDavSync._scan::readAsString': (count: 1, reason: _appState),
  'packages/noted_sync/lib/src/journal.dart::JournalStore.load::readAsString': (count: 1, reason: _appState),
  'packages/noted_sync/lib/src/journal.dart::BlobStore.put::copy': (count: 1, reason: _appState),
  'app/lib/src/working_copies.dart::WorkingCopies._nameOf::readAsString': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._deleteNow::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._listNow::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._holderStillHolds::readAsStringSync': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._baseOf::readAsStringSync': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._entryStillHasText::readAsStringSync': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._othersOf::readAsStringSync': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._legacyCanvasHolds::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._markNow::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._settleTmp::readAsStringSync': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._stillHolds::readAsStringSync': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._migrate::readAsBytes': (count: 4, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._peek::readAsString': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._rekeyPass::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._rekeyPass::readAsString': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._removeLeftovers::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._removeLegacy::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._retireAliasPath::readAsBytes': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore._settleTmps::readAsString': (count: 1, reason: _appState),
  'app/lib/src/recovery_store.dart::RecoveryStore.indexReadOnly::readAsBytes': (count: 1, reason: _appState),

  // The remote server's own data folder (its journal and access log), held by its lock.
  // Its store, looked at before its lock file is made.
  'packages/noted_connector/lib/src/data_folder.dart::DataFolder.DataFolder.open::readAsBytesSync': (count: 1, reason: _appState),
  'packages/noted_connector/lib/src/data_folder.dart::StoreFiles.read::readAsBytesSync': (count: 1, reason: _appState),
  'packages/noted_connector/lib/src/data_folder.dart::StoreFiles.tail::openSync': (count: 1, reason: _appState),

  // A temp this same call wrote.
  'app/lib/src/icloud_folders.dart::IcloudFolders._landLocked::readAsBytes': (count: 1, reason: _ownTemp),
  'app/lib/src/icloud_folders.dart::IcloudFolders._stage::readAsBytes': (count: 1, reason: _ownTemp),
  'app/lib/src/icloud_folders.dart::IcloudFolders._landPageVersion::readAsBytes': (count: 1, reason: _ownTemp),
  'app/lib/src/icloud_folders.dart::IcloudFolders._landAttachmentVersion::readAsBytes': (count: 1, reason: _ownTemp),
  'app/lib/src/notebook.dart::Notebook.putBackBinderCopy::readAsBytes': (count: 1, reason: _ownTemp),
  'app/lib/src/attachment_copy.dart::copyAttachmentFile::openRead': (count: 1, reason: _ownTemp),
  'app/lib/src/attachment_copy.dart::writeAttachmentTemp::openRead': (count: 1, reason: _ownTemp),
  'app/lib/src/attachment_copy.dart::_createExclusive::openRead': (count: 2, reason: _ownTemp),

  // A source the user or the OS picked (the OS downloads it first).
  'app/lib/src/attachment_platform.dart::pickAttachments::readAsBytes': (count: 1, reason: _picked),
  'app/lib/src/attachment_platform.dart::readClipboardFiles::readAsBytes': (count: 1, reason: _picked),
  'app/lib/src/open_files.dart::openExistingFile::readAsBytes': (count: 1, reason: _picked),

  // Its receipts beside it, while Noted shortens it.
  'app/lib/src/ai/access_log_trim.dart::AccessLogTrim._trim::readAsBytesSync': (count: 1, reason: _appState),
  // Local cache.
  'packages/boxes/attachments/lib/src/image_module.dart::loadDisplayCopyChecked::readAsBytes': (count: 1, reason: _cache),


  // Deliberate hydration (a Windows placeholder; Apple returns before it).
  'app/lib/src/notebook.dart::Notebook._hydrate::openRead': (count: 1, reason: _hydrate),

  // The in-app pull's private folder (nothing evicts there).
  'packages/noted_sync/lib/src/pull_engine.dart::PullEngine._quick::openRead': (count: 1, reason: _pullPrivate),
  'packages/noted_sync/lib/src/pull_engine.dart::PullEngine._confirmMoving::copy': (count: 1, reason: _pullPrivate),
  // Two of the three copy a journal record in memory, not a file.
  'packages/noted_sync/lib/src/pull_engine.dart::PullEngine._repath::copy': (count: 3, reason: _pullPrivate),

  // The MCP server (its own guarded funnel, behind isDataless).
  'packages/noted_mcp/lib/src/running_probe.dart::LockIdentity.readBytes::readAsBytes': (count: 1, reason: _mcp),
  'packages/noted_mcp/lib/src/running_probe.dart::LockGate.take::open': (count: 1, reason: _mcp),
  'packages/noted_mcp/lib/src/closed_writer.dart::ClosedWriter._replace::readAsBytes': (count: 4, reason: _mcp),
  // Each behind isDataless: the binder files, the list and the codes; the inbox.
  'packages/noted_mcp/lib/src/local_view.dart::bytesNow::readAsBytesSync': (count: 1, reason: _mcp),
  'packages/noted_mcp/lib/src/local_filing.dart::_LocalPlace.look::readAsBytes': (count: 1, reason: _mcp),
  // The server's own access log, when its lock can't be had, and the receipts beside it.
  'packages/noted_mcp/lib/src/local_filing.dart::LocalFiling._unheld::readAsBytes': (count: 1, reason: _appState),
  'packages/noted_mcp/lib/src/local_filing.dart::LocalFiling._beside::readAsBytes': (count: 1, reason: _appState),
  'packages/noted_core/lib/src/storage/archive_holds.dart::archiveHoldsSync::readAsBytesSync': (count: 1, reason: _failClosed),
  'packages/noted_mcp/lib/src/closed_writer.dart::ClosedWriter.archiveHoldsFileSync::readAsBytesSync': (count: 1, reason: _failClosed),
  'packages/noted_core/lib/src/storage/archive_holds.dart::typeAllowedAboveSync::readAsBytesSync': (count: 1, reason: _failClosed),
  'packages/noted_mcp/lib/src/closed_writer.dart::ClosedWriter.typeAllowedAboveFileSync::readAsBytesSync': (count: 1, reason: _failClosed),
  'app/lib/src/notebook.dart::Notebook._stewardRollover::readAsBytes': (count: 1, reason: _failClosed),
  'packages/noted_mcp/lib/src/closed_writer.dart::ClosedWriter._replace::readAsBytesSync': (count: 1, reason: _mcp),
  // Its own temporary file, made and read again in the same call.
  'packages/noted_mcp/lib/src/closed_writer.dart::_Staged.make::openSync': (count: 1, reason: _writeOnly),
  'packages/noted_mcp/lib/src/closed_writer.dart::_Staged.holds::readAsBytesSync': (count: 1, reason: _ownTemp),
  // R-2: the page re-read before the aside goes, behind isDataless and hasStub.
  'packages/noted_mcp/lib/src/closed_writer.dart::ClosedWriter._holdsSync::readAsBytesSync': (count: 1, reason: _failClosed),

  // A binder .zip: the zip a share builds in its own temp folder, read back by
  // the same share (compacted, finished) and by its publish.
  'app/lib/src/binder_zip/zip_writer.dart::appendZipEntries::openSync': (count: 1, reason: _ownTemp),
  'app/lib/src/binder_zip/zip_writer.dart::compactZip::openSync': (count: 2, reason: _ownTemp),
  'app/lib/src/binder_zip/zip_writer.dart::finishZip::openSync': (count: 1, reason: _ownTemp),
  // The share's own copy of the binder file (written by _copyOwn in its temp
  // folder, always a fresh OS temp folder: `workDir` must never be inside a
  // storage location), read to run the open's binder-file checks (0205).
  'app/lib/src/binder_zip/binder_share.dart::BinderZipShare._checkBinderKeys::readAsBytesSync': (count: 1, reason: _ownTemp),
  'app/lib/src/export/exclusive_create.dart::createExclusiveFromFile::openSync': (count: 1, reason: _ownTemp),
  'app/lib/src/export/exclusive_create.dart::createExclusiveFromFile::openRead': (count: 1, reason: _ownTemp),
  'app/lib/src/export/export_write.dart::ExportWriter._copyTo::openRead': (count: 1, reason: _ownTemp),

  // Write-only opens (append or write mode, no read).
  'app/lib/src/binder_zip/binder_share.dart::_copyOwn::openSync': (count: 1, reason: _writeOnly),
  'app/lib/src/binder_zip/zip_extract.dart::createNewFile::openSync': (count: 1, reason: _writeOnly),
  'app/lib/src/export/export_write.dart::ExportWriter._copyTo::open': (count: 1, reason: _writeOnly),
  'app/lib/src/ai/ai_access_service.dart::AiAccessService._lockedMcpLog::openSync': (count: 1, reason: _writeOnly),
  'app/lib/src/ai/access_log_trim.dart::AccessLogTrim.run::openSync': (count: 1, reason: _writeOnly),
  'app/lib/src/ai/ai_entry_log.dart::AiEntryLog._write::openSync': (count: 1, reason: _appState),
  'app/lib/src/ai/ai_running_lock.dart::AiRunningLock._tryOnce::openSync': (count: 1, reason: _writeOnly),
  'app/lib/src/install_id.dart::InstallId.load::openSync': (count: 1, reason: _writeOnly),
  'app/lib/src/recovery_lock.dart::RecoveryLock._tryOnce::openSync': (count: 1, reason: _writeOnly),
  'packages/noted_core/lib/src/ai/locked_file.dart::withFileLock::openSync': (count: 1, reason: _writeOnly),
  // Append mode; a filing reads its receipts through the same handle.
  'packages/noted_mcp/lib/src/closed_writer.dart::ClosedWriter.holdLog::open': (count: 1, reason: _appState),
  'packages/noted_connector/lib/src/data_folder.dart::DataFolder.DataFolder.open::openSync': (count: 1, reason: _writeOnly), // the lock file
  'packages/noted_connector/lib/src/data_folder.dart::DataFolder.isLockRefused::openSync': (count: 1, reason: _writeOnly), // the lock file
  'packages/noted_connector/lib/src/data_folder.dart::StoreFiles.append::openSync': (count: 1, reason: _writeOnly),
  'app/lib/src/attachment_copy.dart::_streamCopy::open': (count: 1, reason: _writeOnly),
  'app/lib/src/attachment_copy.dart::writeAttachmentTemp::open': (count: 1, reason: _writeOnly),
  'app/lib/src/attachment_copy.dart::_createExclusive::open': (count: 1, reason: _writeOnly),
  'app/lib/src/working_copies.dart::WorkingCopies.create::open': (count: 1, reason: _writeOnly),

  // Not a file.
  'app/lib/src/encrypted_access_service.dart::EncryptedAccessService.secureCopy::copy': (count: 1, reason: _notFile),
  'app/lib/src/menu_bar.dart::AppMenuBarState._openAt::open': (count: 1, reason: _notFile),
  'app/lib/src/menu_bar.dart::AppMenuBarState._topMenu::open': (count: 2, reason: _notFile),
  'packages/noted_canvas/lib/src/page_canvas.dart::PageCanvasState._takeFindRequest::open': (count: 1, reason: _notFile),
  'packages/noted_canvas/lib/src/page_canvas.dart::PageCanvasState.openFind::open': (count: 1, reason: _notFile),
  'packages/noted_canvas/lib/src/attachment_convert.dart::_RecordingStore.open::open': (count: 1, reason: _notFile),
  'packages/boxes/attachments/lib/src/file_module.dart::_FileBoxState._content::open': (count: 1, reason: _notFile),
  'packages/boxes/code/lib/src/text_file_module.dart::_TextFileBoxState._openCopy::open': (count: 1, reason: _notFile),
  'app/lib/src/storage_check.dart::freeSpaceBytes::open': (count: 1, reason: _notFile),
  'app/lib/src/known_folders.dart::_roaming::open': (count: 3, reason: _notFile),
  'app/lib/src/export/exclusive_create.dart::_openWindows::open': (count: 1, reason: _notFile),
  'packages/noted_core/lib/src/storage/exclusive_move.dart::_moveWindows::open': (count: 1, reason: _notFile),
  'packages/noted_core/lib/src/storage/exclusive_move.dart::syncRootOf::open': (count: 1, reason: _notFile),
  'packages/noted_core/lib/src/storage/exclusive_move.dart::_mkdirOs::open': (count: 1, reason: _notFile),
  'packages/noted_core/lib/src/storage/exclusive_publish.dart::_moveWindows::open': (count: 1, reason: _notFile),
  'packages/noted_core/lib/src/storage/exclusive_publish.dart::WindowsMetadata.fileIdByte::open': (count: 1, reason: _notFile),
  // The `open()` callbacks (is the client still waiting), not files.
  'app/lib/src/ai/ai_link_authority.dart::AiLinkAuthority._approveCode::open': (count: 1, reason: _notFile),
  'app/lib/src/ai/ai_link_authority.dart::AiLinkAuthority._askShown::open': (count: 2, reason: _notFile),
  'app/lib/src/ai/ai_link_authority.dart::AiLinkAuthority._requestWriterCodes::open': (count: 1, reason: _notFile),
  'packages/noted_core/lib/src/storage/file_stamp.dart::rawFileInfo::open': (count: 1, reason: _notFile),
  'app/lib/src/home.dart::_HomeState._openResult::open': (count: 1, reason: _notFile),
  'app/lib/src/home.dart::_HomeState._showKeptPage::open': (count: 1, reason: _notFile),
  'app/lib/src/page_tree_view.dart::PageTreeViewState._openPage::open': (count: 1, reason: _notFile),
  'app/lib/src/kept_page_view.dart::_KeptPageViewState._openPage::open': (count: 1, reason: _notFile),
  'app/lib/src/open_files.dart::openExistingFile::open': (count: 1, reason: _notFile),
  'app/lib/src/import/folder_store.dart::_Forward.open::open': (count: 1, reason: _notFile),
  'app/lib/src/import/import_images.dart::renderPdfPages::open': (count: 1, reason: _notFile),

  'app/lib/src/import/import_source.dart::ImportSource.ImportSource.fromFile::readAsBytes': (count: 1, reason: _picked),
  'app/lib/src/notebook.dart::Notebook._mergeConflictCopy::open': (count: 1, reason: _notFile),
  'app/lib/src/notebook.dart::Notebook._postIncomplete::copy': (count: 5, reason: _notFile),
  'app/lib/src/notebook.dart::Notebook._undoDeleteNow::copy': (count: 1, reason: _notFile),
  'app/lib/src/notebook.dart::Notebook._scanAsideInner::copy': (count: 1, reason: _notFile), // the notices of a copy, not a file read
  'app/lib/src/notebook.dart::Notebook._retryOwed::copy': (count: 1, reason: _notFile), // the notices of a copy, not a file read
  'app/lib/src/notebook.dart::Notebook.pagesThatLostAiAccess::open': (count: 1, reason: _notFile),
  'app/lib/src/notebook.dart::HeldAiWrite.tooltip::copy': (count: 1, reason: _notFile),
  'packages/noted_mcp/lib/src/tools.dart::NotedTools._canRead::open': (count: 1, reason: _notFile),
  'packages/noted_mcp/lib/src/local_access.dart::LocalAccess._fits::open': (count: 1, reason: _notFile),
  'app/lib/src/notebook_link_host.dart::NotebookLinkHost._show::open': (count: 1, reason: _notFile),
  'packages/noted_canvas/lib/src/noted_link_host.dart::openNotedLink::open': (count: 1, reason: _notFile),
  // The remote server's data folder, store and journal, whose files are read and
  // opened in data_folder.dart alone (above).
  'packages/noted_connector/lib/src/command_line.dart::_ownerCommand::open': (count: 2, reason: _notFile),
  'packages/noted_connector/lib/src/command_line.dart::_serve::open': (count: 2, reason: _notFile),
  'packages/noted_connector/lib/src/store.dart::ConnectorStore.open::open': (count: 1, reason: _notFile),
  // The name of the constructor `DataFolder.open`, under the declaration before it.
  'packages/noted_connector/lib/src/data_folder.dart::DataFolderProblem.toString::open': (count: 1, reason: _notFile),
  // An owner session, opened with the owner key.
  'packages/noted_connector/lib/src/consent.dart::ConsentPages.answer::open': (count: 1, reason: _notFile),
  'packages/noted_connector/lib/src/setup.dart::SetupPages.answer::open': (count: 1, reason: _notFile),
  // The field this.open of a page's constructor, under the declaration before it.
  'packages/noted_connector/lib/src/setup.dart::_holding::open': (count: 1, reason: _notFile),
  // The field of a record: which copy of a folder an answer comes from.
  'packages/noted_connector/lib/src/onedrive.dart::OneDriveStorage._read::copy': (count: 5, reason: _notFile),
  'packages/boxes/plan/lib/src/ui/active_plan.dart::ActivePlan.openLink::open': (count: 1, reason: _notFile),

};

void main() {
  group('the scanner', () {
    test('strips comments and string text, keeps interpolated code', () {
      const src = r'''
a.readAsString(); // b.readAsString()
/* c.readAsString() /* nested d.readAsString() */ still comment e.readAsString() */
final s = 'f.readAsString() // g.readAsString() /* h';
final t = "it's ${i.readAsString()} and ${'${j.readAsString()}'} k.open()";
final u = 'it\'s l.open() \' m.open()';
final v = "a\"b n.open()";
final w = r'o.open() \';
final x = """multi
p.open() """;
q.readAsBytes();
final tearOff = r.readAsBytes;
''';
      final code = stripSource(src);
      final found = [for (final m in _calls.allMatches(code)) code.substring(m.start - 1, m.start)];
      // Real calls: a (line 1), the two inside ${...}, and q.
      expect(_calls.allMatches(code).map((m) => code.substring(m.start - 1, m.end)).toList(), [
        'a.readAsString',
        'i.readAsString',
        'j.readAsString',
        'q.readAsBytes',
        'r.readAsBytes',
      ]);
      expect(found, ['a', 'i', 'j', 'q', 'r']);
      expect(code.length, src.length, reason: 'positions are kept');
    });

    test('keys a call by its declaration, from brace depth', () {
      const src = r'''
import 'dart:io';
Future<void> top() async {
  await File('a').readAsBytes();
  final f = () {
    File('b').readAsString();
  };
}
class Foo {
  final x = {1: 2};
  Future<String> member(String p) async {
    if (true) {
      return File(p).readAsString();
    }
    return '';
  }
  @override
  Future<List<int>> expr() => File('a').readAsBytes();
  String get g => File('a').readAsStringSync();
  static Future<void> gen<T>(Map<String, T> m, {int a = 1}) async {
    await File('a').readAsBytes();
  }
}
extension E on File {
  Future<void> viaExtension() async => File('a').openRead();
  void sync() { File('a').openSync(); }
}
''';
      expect(keysOf('x.dart', src), {
        'x.dart::top::readAsBytes': 1,
        'x.dart::top::readAsString': 1,
        'x.dart::Foo.member::readAsString': 1,
        'x.dart::Foo.expr::readAsBytes': 1,
        'x.dart::Foo.g::readAsStringSync': 1,
        'x.dart::Foo.gen::readAsBytes': 1,
        'x.dart::E.viaExtension::openRead': 1,
        'x.dart::E.sync::openSync': 1,
      });
    });

    test('names a declaration whose return type is a record', () {
      const src = r'''
({int a, String b}) _plain(String p) {
  return File(p).readAsStringSync() as dynamic;
}
(int, String) _positional() => File('a').readAsStringSync() as dynamic;
Future<({int a, String b})> _future(String p) async {
  return File(p).readAsBytes() as dynamic;
}
({int a, String b})? _nullable() {
  File('a').openSync();
}
Future<(int, String)?> _futureNullable() async {
  await File('a').openRead();
}
Future<List<(int, String)>> _nested(void Function(int) cb) async {
  await File('a').copy('b');
}
class Foo {
  static ({bool ok, int error}) moved(String a, {int b = 1}) {
    return File(a).readAsStringSync() as dynamic;
  }
  (int, int) get pair => File('a').readAsBytesSync() as dynamic;
  Future<void> after() async {
    File('a').open();
  }
}
''';
      expect(keysOf('x.dart', src), {
        'x.dart::_plain::readAsStringSync': 1,
        'x.dart::_positional::readAsStringSync': 1,
        'x.dart::_future::readAsBytes': 1,
        'x.dart::_nullable::openSync': 1,
        'x.dart::_futureNullable::openRead': 1,
        'x.dart::_nested::copy': 1,
        'x.dart::Foo.moved::readAsStringSync': 1,
        'x.dart::Foo.pair::readAsBytesSync': 1,
        'x.dart::Foo.after::open': 1,
      });
    });
  });

  test('every read of a stored file goes through the routed read', () {
    final root = _repoRoot();
    final found = <String, int>{};
    for (final f in _sources(root)) {
      final rel = f.path.substring(root.length + 1).replaceAll(r'\', '/');
      if (rel == 'packages/noted_core/lib/src/storage/stored_read.dart') continue;
      keysOf(rel, f.readAsStringSync()).forEach((k, v) => found[k] = (found[k] ?? 0) + v);
    }
    final problems = <String>[
      for (final e in found.entries)
        if (!_allowed.containsKey(e.key))
          'not allowed: ${e.key} x${e.value}'
        else if (_allowed[e.key]!.count != e.value)
          'count differs: ${e.key} is ${e.value}, listed ${_allowed[e.key]!.count}',
      for (final k in _allowed.keys)
        if (!found.containsKey(k)) 'stale entry: $k',
    ]..sort();
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('every reader in stored_read.dart asks notDownloaded( before it reads', () {
    final root = _repoRoot();
    final src = File('$root/packages/noted_core/lib/src/storage/stored_read.dart').readAsStringSync();
    final code = stripSource(src);
    final decls = declarationsOf(code);
    final reads = _calls.allMatches(code).toList();
    expect(reads, isNotEmpty);
    for (final m in reads) {
      final d = decls.lastWhere((d) => d.pos <= m.start);
      final from = code.lastIndexOf(RegExp(r'\n\S'), d.pos);
      final before = code.substring(from < 0 ? 0 : from, m.start);
      expect(before, contains('notDownloaded('), reason: '${d.name} reads without the gate');
    }
  });

  test('the allow-list reasons are one of the classes', () {
    const classes = {
      _appState,
      _ownTemp,
      _picked,
      _cache,
      _hydrate,
      _pullPrivate,
      _mcp,
      _writeOnly,
      _notFile,
      _program,
      _failClosed,
    };
    for (final e in _allowed.entries) {
      expect(classes, contains(e.value.reason), reason: e.key);
    }
  });
}

// -- Finding the sources -----------------------------------------------------------

String _repoRoot() {
  var d = Directory.current.absolute;
  while (!File('${d.path}/app/pubspec.yaml').existsSync()) {
    final up = d.parent;
    if (up.path == d.path) fail('the repository root was not found');
    d = up;
  }
  return d.path;
}

Iterable<File> _sources(String root) sync* {
  final libs = <Directory>[Directory('$root/app/lib')];
  for (final group in [Directory('$root/packages')]) {
    for (final p in group.listSync().whereType<Directory>()) {
      libs.add(Directory('${p.path}/lib'));
      if (p.path.endsWith('boxes')) {
        for (final b in p.listSync().whereType<Directory>()) {
          libs.add(Directory('${b.path}/lib'));
        }
      }
    }
  }
  for (final d in libs) {
    if (!d.existsSync()) continue;
    for (final f in d.listSync(recursive: true).whereType<File>()) {
      if (f.path.endsWith('.dart')) yield f;
    }
  }
}

// -- The tokenizer -----------------------------------------------------------------

class _Ctx {
  _Ctx.string(this.quote, this.triple, this.raw) : interp = false;
  _Ctx.interp() : quote = '', triple = false, raw = false, interp = true;

  final String quote;
  final bool triple;
  final bool raw;
  final bool interp;
  int braces = 0;
}

/// [src] with comments (`//` and nested `/* */`) and the text of string
/// literals blanked, and its length and line breaks kept. The code inside
/// `${...}` stays, nested strings in it included. The quotes stay; the `${`
/// and its closing `}` are blanked.
String stripSource(String src) {
  final n = src.length;
  final o = src.codeUnits.toList();
  void blank(int i) {
    if (i < n && o[i] != 0x0a && o[i] != 0x0d) o[i] = 0x20;
  }

  bool isIdent(String c) => RegExp(r'[A-Za-z0-9_$]').hasMatch(c);
  final stack = <_Ctx>[];
  var i = 0;
  while (i < n) {
    final c = src[i];
    final next = i + 1 < n ? src[i + 1] : '';
    final top = stack.isEmpty ? null : stack.last;
    if (top == null || top.interp) {
      if (c == '/' && next == '/') {
        while (i < n && src[i] != '\n') {
          blank(i++);
        }
        continue;
      }
      if (c == '/' && next == '*') {
        var depth = 1;
        blank(i);
        blank(i + 1);
        i += 2;
        while (i < n && depth > 0) {
          if (src.startsWith('/*', i)) {
            depth++;
            blank(i);
            blank(i + 1);
            i += 2;
          } else if (src.startsWith('*/', i)) {
            depth--;
            blank(i);
            blank(i + 1);
            i += 2;
          } else {
            blank(i++);
          }
        }
        continue;
      }
      var raw = false;
      var j = i;
      if (c == 'r' && (next == "'" || next == '"') && (i == 0 || !isIdent(src[i - 1]))) {
        raw = true;
        j = i + 1;
      }
      if (src[j] == "'" || src[j] == '"') {
        final q = src[j];
        final triple = src.startsWith(q * 3, j);
        stack.add(_Ctx.string(q, triple, raw));
        i = j + (triple ? 3 : 1);
        continue;
      }
      if (top != null) {
        if (c == '{') {
          top.braces++;
        } else if (c == '}') {
          if (top.braces == 0) {
            blank(i);
            stack.removeLast();
            i++;
            continue;
          }
          top.braces--;
        }
      }
      i++;
      continue;
    }
    // Inside a string literal.
    final endLen = top.triple ? 3 : 1;
    if (top.raw) {
      if (src.startsWith(top.quote * endLen, i)) {
        stack.removeLast();
        i += endLen;
      } else {
        blank(i++);
      }
      continue;
    }
    if (c == r'\') {
      blank(i);
      blank(i + 1);
      i += 2;
      continue;
    }
    if (c == r'$' && next == '{') {
      blank(i);
      blank(i + 1);
      stack.add(_Ctx.interp());
      i += 2;
      continue;
    }
    if (src.startsWith(top.quote * endLen, i)) {
      stack.removeLast();
      i += endLen;
      continue;
    }
    blank(i++);
  }
  return String.fromCharCodes(o);
}

// -- Declarations ------------------------------------------------------------------

typedef ScanDecl = ({int pos, String name});

final RegExp _container = RegExp(r'^(?:(?:abstract|base|final|interface|sealed|mixin)\s+)*(class|mixin|extension|enum)\b');

/// [header] with its record types (and function types) blanked: a `(`...`)` group
/// inside type arguments, or one followed by an identifier that is not
/// `async`/`sync` (the return type in `(int, String) f()`, `({int a})? f()`,
/// `Future<(int, String)> f()`). What is left is the parameter list.
String _withoutRecordTypes(String header) {
  final o = header.split('');
  var angle = 0;
  var i = 0;
  while (i < o.length) {
    final c = o[i];
    if (c == '<') {
      angle++;
    } else if (c == '>' && angle > 0) {
      angle--;
    } else if (c == '(') {
      var d = 0;
      var j = i;
      for (; j < o.length; j++) {
        if (o[j] == '(') d++;
        if (o[j] == ')' && --d == 0) break;
      }
      if (j >= o.length) break;
      final after = header.substring(j + 1);
      final isType = angle > 0 || RegExp(r'^\s*\??\s*(?!(?:async|sync)\b)[A-Za-z_$]').hasMatch(after);
      if (isType) {
        for (var k = i; k <= j; k++) {
          o[k] = ' ';
        }
      }
      i = j + 1;
      continue;
    }
    i++;
  }
  return o.join();
}

String? _nameOf(String header) {
  var h = _withoutRecordTypes(header.replaceAll(RegExp(r'@[A-Za-z_$][\w$.]*(\([^)]*\))?'), ' ')).trim();
  if (h.isEmpty) return null;
  final paren = h.indexOf('(');
  final eq = RegExp(r'(?<![=!<>])=(?![=>])').firstMatch(h)?.start ?? -1;
  var cut = h.length;
  if (paren >= 0) cut = paren;
  if (eq >= 0 && eq < cut) cut = eq;
  h = h.substring(0, cut).trim();
  // A generic method: `name<T>`.
  var prev = '';
  while (prev != h) {
    prev = h;
    h = h.replaceAll(RegExp(r'<[^<>]*>\s*$'), '').trim();
  }
  return RegExp(r'([A-Za-z_$][\w$.]*)$').firstMatch(h)?.group(1);
}

/// The declarations of stripped source [code]: where each one's body (or `=>`)
/// begins and its name, `Owner.member` inside a class, mixin, extension or enum.
List<ScanDecl> declarationsOf(String code) {
  final out = <ScanDecl>[];
  String? owner;
  var depth = 0;
  var headStart = 0;
  for (var i = 0; i < code.length; i++) {
    final c = code[i];
    final level = owner == null ? 0 : 1;
    if (c == '{' || c == '(' || c == '[') {
      if (c == '{' && depth == level) {
        final header = code.substring(headStart, i);
        final h = header.replaceAll(RegExp(r'@[A-Za-z_$][\w$.]*(\([^)]*\))?'), ' ').trim();
        final m = _container.firstMatch(h);
        if (m != null && owner == null) {
          final kind = m.group(1);
          final name = kind == 'extension'
              ? RegExp(r'^extension\s+(?:type\s+)?(?!on\b)([A-Za-z_$][\w$]*)').firstMatch(h)?.group(1) ?? 'extension'
              : RegExp('$kind\\s+([A-Za-z_\$][\\w\$]*)').firstMatch(h)?.group(1) ?? kind!;
          owner = name;
          headStart = i + 1;
        } else {
          final n = _nameOf(header);
          if (n != null) out.add((pos: i, name: owner == null ? n : '$owner.$n'));
        }
      }
      depth++;
      continue;
    }
    if (c == '}' || c == ')' || c == ']') {
      depth--;
      if (c == '}' && depth == level) {
        headStart = i + 1;
      } else if (c == '}' && depth == 0 && owner != null) {
        owner = null;
        headStart = i + 1;
      }
      continue;
    }
    if (depth == level && c == ';') {
      headStart = i + 1;
    } else if (depth == level && c == '=' && i + 1 < code.length && code[i + 1] == '>') {
      final n = _nameOf(code.substring(headStart, i));
      if (n != null) out.add((pos: i, name: owner == null ? n : '$owner.$n'));
    }
  }
  return out;
}

/// The keys (`file::declaration::call`) of the matching calls in [src], with
/// their counts.
Map<String, int> keysOf(String file, String src) {
  final code = stripSource(src);
  final decls = declarationsOf(code);
  final out = <String, int>{};
  for (final m in _calls.allMatches(code)) {
    final d = decls.where((d) => d.pos <= m.start).lastOrNull;
    final key = '$file::${d?.name ?? '(top)'}::${m.group(1)}${m.group(2) ?? ''}';
    out[key] = (out[key] ?? 0) + 1;
  }
  return out;
}
