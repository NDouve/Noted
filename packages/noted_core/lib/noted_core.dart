// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Noted core: page model, page file format, page tree, storage and the data
/// side of the Box API. Pure Dart; nothing in this library imports Flutter.
library;

export 'src/ai/ai_access.dart';
export 'src/ai/ai_access_read.dart';
export 'src/ai/ai_mcp_log.dart';
export 'src/ai/box_settings.dart';
export 'src/ai/ai_access_store.dart';
export 'src/ai/ai_alias.dart';
export 'src/ai/ai_alias_store.dart';
export 'src/ai/local_grant_store.dart';
export 'src/ai/local_grants.dart';
export 'src/ai/server_version.dart';
export 'src/ai/ai_activity_log.dart';
export 'src/ai/ai_box.dart';
export 'src/ai/ai_code.dart';
export 'src/ai/ai_code_format.dart';
export 'src/ai/ai_link.dart';
export 'src/ai/box_revision.dart';
export 'src/ai/project_binding.dart';
export 'src/ai/ai_token.dart';
export 'src/attachments/attachments.dart';
export 'src/attachments/json_attachments.dart';
export 'src/binder/binder.dart';
export 'src/binder/binder_store.dart';
export 'src/box_api/box_codec.dart';
export 'src/box_api/box_find.dart';
export 'src/box_api/codec_registry.dart';
export 'src/edit/page_history.dart';
export 'src/edit/stacking.dart';
export 'src/format/flow/flow_csv.dart';
export 'src/format/flow/flow_data.dart';
export 'src/format/flow/flow_dates.dart';
export 'src/format/flow/flow_file.dart';
export 'src/format/flow/flow_merge.dart';
export 'src/format/flow/flow_ops.dart';
export 'src/format/flow/flow_proposals.dart';
export 'src/format/flow/flow_rollup.dart';
export 'src/format/flow/flow_steward.dart';
export 'src/format/flow/flow_text.dart';
export 'src/format/flow/flow_tracker.dart';
export 'src/format/flow/flow_tree.dart';
export 'src/format/code_box_text.dart';
export 'src/format/export_links.dart';
export 'src/format/inbox_file.dart';
export 'src/format/inbox_state.dart';
export 'src/format/inbox_tidy.dart';
export 'src/format/noted_link.dart';
export 'src/format/note_blocks_build.dart';
export 'src/format/note_html.dart';
export 'src/format/note_html_import.dart';
export 'src/format/note_markdown.dart';
export 'src/format/note_markdown_import.dart';
export 'src/format/note_snapshot.dart';
export 'src/format/page_format.dart'
    hide pageParseCount, resetPageParseCount;
export 'src/format/page_splice.dart';
export 'src/format/snapshot_box_text.dart';
export 'src/json/keep_stored.dart' show encodeKeepingStored;
export 'src/json/raw_json.dart';
export 'src/merge/conflict_copy.dart' hide recordedForm;
export 'src/merge/page_issues.dart' hide holdsRestrictionsOf;
export 'src/merge/page_merge.dart' hide fitFrame;
export 'src/merge/replaced_versions.dart';
export 'src/model/bounds.dart';
export 'src/model/box_layout.dart';
export 'src/model/managed_layout.dart';
export 'src/model/box_seal.dart';
export 'src/model/box_types.dart';
export 'src/model/config_source.dart';
export 'src/model/ids.dart';
export 'src/model/page.dart';
export 'src/search/search_index.dart'
    hide searchBoxesExamined, resetSearchBoxesExamined;
export 'src/search/search_query.dart';
export 'src/search/text_folding.dart';
export 'src/steward/rollover.dart';
export 'src/steward/steward_correct.dart';
export 'src/steward/steward_inbox.dart';
export 'src/steward/steward_owner.dart';
export 'src/steward/steward_effective.dart';
export 'src/steward/steward_reach.dart';
export 'src/steward/steward_rules.dart';
export 'src/steward/steward_settings.dart';
export 'src/steward/steward_write.dart';
export 'src/storage/coordination.dart' hide folderOf;
export 'src/storage/dataless.dart'
    hide
        debugDatalessAbi,
        debugDatalessKey,
        debugDatalessPaths,
        debugDatalessLookupFailure,
        debugMarkDataless,
        debugResetDataless,
        debugUnmarkDataless,
        lstatBytes,
        lstatInto,
        lstatKnown,
        lstatSymbolFor,
        sfDataless,
        StatFields,
        statFields,
        StatLayout,
        statLayoutFor;
export 'src/storage/exclusive_move.dart'
    hide
        createFolderExclusiveUncoordinated,
        debugNoFolderIdentity,
        debugCreateFolderErrno,
        debugMoveAnswer,
        debugMoveStrategy,
        debugMoveVolumeOf,
        debugNoReplaceErrno,
        debugRenameDelay,
        MoveStrategy,
        moveExclusiveUncoordinated,
        publishByRename;
export 'src/storage/exclusive_publish.dart'
    hide
        ExclusivePublish,
        publishExclusiveIf,
        checkWindowsName,
        debugFileIdError,
        debugLinkCalls,
        debugLinkErrno,
        debugPublishAsAndroid,
        fileIdUnsupported,
        PublishRefused,
        nonLinkPublisher,
        posixFolderIdentity,
        nonLinkPublisherInDoubt,
        publicationStamp,
        publicationStampOfWindows,
        publishAnswerOf,
        publishExclusiveUncoordinated,
        readWindowsMetadata,
        WindowsMetadata,
        publishForAnswerUncoordinated,
        windowsPath;
export 'src/storage/file_stamp.dart' show FileStamp, fileStamp, fileStampSeenForTest, noFileStampsForTest, stampDoubtForTest;
export 'src/storage/folder_locks.dart';
export 'src/storage/folder_walk.dart' hide debugAppleMode, debugListDir;
export 'src/storage/local_change.dart';
export 'src/storage/archive_holds.dart';
export 'src/storage/page_store.dart';
export 'src/storage/quick_xor_hash.dart';
export 'src/storage/replace_if_unchanged.dart';
export 'src/storage/stored_read.dart';
export 'src/template/bundled_templates.dart';
export 'src/template/template.dart';
export 'src/tree/page_tree.dart';
