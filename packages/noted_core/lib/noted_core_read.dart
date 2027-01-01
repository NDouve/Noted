// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The part of Noted core a process needs to read saved pages, check an AI
/// code and write an AI box, and nothing more: the page model and file
/// format (including the splice that replaces one box's record in a page
/// file's text), binders, the page tree, search matching, the page AI access,
/// module availability, the code format and the local link, the AI write
/// (`applyAiWrite`), note markdown (including the markdown importer), the
/// flow box's model, text, ops and roll-up (`flowAiText`, `flowSnapshot`,
/// `applyFlowOps`, `flowRollup`) and the steward's flow writes, and,
/// read-only, the code store (`AiAccessView`, `AiCode`, `verifyAiCode`) and
/// the server's access log format (`AiMcpLogEntry`, `parseAiMcpLog`), the
/// project keys of AI connections (`deriveProjectKey`), the parse of the
/// grants file (`LocalGrantsFile`) and the inbox
/// file's format (`InboxFile`).
///
/// The MCP server (`packages/noted_mcp`, invariant 4) imports only this. Its
/// hashing is `package:crypto`'s SHA-256 and HMAC-SHA256, used to check a code's
/// or a project's key against the stored hash and to name inbox entries; there is no code store writer, file lock, log writer,
/// attachment or storage-writing code and (later) no encryption code in its
/// import graph, and its tests check that. Everything here is pure Dart: no
/// file access at all.
///
/// It includes the managed layout's pure geometry (`BoxLayout`, `placeManagedNew`,
/// `placeManagedMove`, `reflowManaged`): no storage, key or encryption code.
library;

export 'src/ai/ai_access.dart';
export 'src/ai/ai_access_read.dart';
export 'src/ai/ai_alias.dart';
export 'src/ai/ai_box.dart';
export 'src/ai/ai_code.dart';
export 'src/ai/ai_code_format.dart';
export 'src/ai/ai_link.dart';
export 'src/ai/box_revision.dart';
export 'src/ai/ai_mcp_log.dart';
export 'src/ai/box_settings.dart';
export 'src/ai/local_grants.dart';
export 'src/ai/project_binding.dart';
export 'src/ai/server_version.dart';
export 'src/binder/binder.dart';
export 'src/format/code_box_text.dart';
export 'src/format/flow/flow_data.dart';
export 'src/format/flow/flow_dates.dart';
export 'src/format/flow/flow_ops.dart';
export 'src/format/flow/flow_proposals.dart';
export 'src/format/flow/flow_rollup.dart';
export 'src/format/flow/flow_steward.dart';
export 'src/format/flow/flow_text.dart';
export 'src/format/flow/flow_tracker.dart';
export 'src/format/flow/flow_tree.dart';
export 'src/format/inbox_file.dart';
export 'src/format/inbox_state.dart';
export 'src/format/noted_link.dart';
export 'src/format/note_markdown.dart';
export 'src/format/note_markdown_import.dart';
export 'src/format/note_snapshot.dart';
export 'src/format/page_format.dart';
export 'src/format/page_splice.dart';
export 'src/format/snapshot_box_text.dart';
export 'src/json/keep_stored.dart' show encodeKeepingStored;
export 'src/json/raw_json.dart';
export 'src/model/bounds.dart';
export 'src/model/box_layout.dart';
export 'src/model/managed_layout.dart';
export 'src/model/box_seal.dart';
export 'src/model/box_types.dart';
export 'src/model/config_source.dart';
export 'src/model/page.dart';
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
export 'src/tree/page_tree.dart';
