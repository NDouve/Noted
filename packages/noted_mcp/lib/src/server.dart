// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/server.dart';
import 'package:noted_core/noted_core_read.dart' show aiEntryIdText, notedServerVersion;

import 'alias_reader.dart';
import 'local_access.dart';
import 'local_filing.dart';
import 'project_keys.dart' show DeriveProjectKey;
import 'remote_tools.dart' show RemoteTools, remoteOkStatuses;
import 'toolbox.dart';
import 'tools.dart';

/// Noted's MCP server (invariant 4). It reads the saved page
/// files in [dataDir] afresh on every call, so it never answers from
/// anything a running app has on screen or in memory. While Noted runs, a
/// call with a code is checked by the app ([NotedToolbox]) and a write is a
/// request to that app, which decides. While Noted is closed the server
/// checks the code against the saved store itself, and writes only its access
/// log and what the user allowed closed-app writes for. An entry for a chosen
/// binder's `Inbox.md` it writes itself in both cases ([LocalFiling]).
///
/// Each process makes a random session id at start and sends it, with the
/// MCP client's name, on every request to the app: the app asks the user to
/// allow a code the first time it is used from a session.
base class NotedMcpServer extends MCPServer with ToolsSupport {
  NotedMcpServer(
    super.channel, {
    required Directory dataDir,
    Directory? aliasDir,
    String? session,
    Duration? connectTimeout,
    Duration? greetingTimeout,
    Duration? responseTimeout,
    DeriveProjectKey? deriveKey,
    NotedToolbox? toolboxForTest,
  }) : _aliases = AliasReader(aliasDir),
       toolbox = toolboxForTest ?? NotedToolbox(
         dataDir,
         session: session,
         connectTimeout: connectTimeout,
         greetingTimeout: greetingTimeout,
         responseTimeout: responseTimeout,
       ),
       super.fromStreamChannel(
         implementation: Implementation(name: 'noted', version: notedServerVersion),
         instructions:
             'Access to the user\'s Noted pages. Without a code you see '
             'the pages the user set to Open and the pages of the binders the '
             'user chose in Noted for the AI apps on this computer, never '
             'Guarded ones, and boxes only by their id. If the '
             'user saved a code in Noted under a name, pass that name as '
             '"code_alias" on every call: a page or binder code also lets you '
             'read the Privileged pages it covers, and a box code lets you '
             'read (and, for a Writer code, write) one AI box. Never ask for a '
             'code in the chat: the user saves it in Noted, in the dialog '
             'that shows it ("Save for a local AI as..."), and gives you only '
             'the name. A code the user pasted by hand still works as "code". '
             'In a chosen binder a call that needs a code finds the saved one '
             'by itself; when several fit, nothing is done and the answer is '
             'choose_alias with their names: call again with the right one as '
             '"code_alias". A binder can be bound to a project: if your '
             'project instructions give a project key, pass it as '
             '"project_key" on every call; without it such a binder is missing '
             'or read-only. Never ask the user for it. '
             'To add something to a chosen binder, use file_to_inbox: no code, '
             'also while Noted is closed. '
             'Start with list_pages or search, then read_page. While Noted '
             'runs it checks codes; while it is closed the server checks them '
             'against the saved codes, and the user must have approved the '
             'code in Noted once (otherwise it asks you to have them open '
             'Noted). Writes while Noted is closed work only for a box the '
             'user allowed that for. If the user asks you to help with a Noted '
             'sync conflict, call merge_requests with the alias of the page or '
             'binder code, merge the two versions, and send the result with '
             'propose_merge.',
       ) {
    local = LocalAccess(aliasDir, _aliases, toolbox, deriveKey: deriveKey);
    _tool(listPagesTool, (r, code) => toolbox.listPages(code: code));
    _tool(readPageTool, (r, code) => toolbox.readPage(_arg(r, 'page_id'), code: code));
    _tool(readBoxTool, (r, code) => toolbox.readBox(_arg(r, 'box_id'), code: code, pageId: _opt(r, 'page_id'), range: _opt(r, 'range')));
    _tool(searchTool, (r, code) => toolbox.search(_arg(r, 'query'), code: code));
    _tool(writeBoxTool, _writeBox);
    _tool(describeCodeTool, (r, code) => toolbox.describeCode(code));
    _tool(mergeRequestsTool, (r, code) => toolbox.mergeRequests(code));
    _tool(proposeMergeTool, _proposeMerge);
    for (final t in stewardTools) {
      _tool(t, (r, code) => toolbox.steward(t.name, code: code, args: {...?r.arguments}));
    }
    // Without the library's own argument check, as in [_tool].
    registerTool(fileToInboxTool, _fileToInbox, validateArguments: false);
  }

  // The app's name in the heading of what it files.
  String _inboxLabel = fallbackInboxLabel;

  Future<CallToolResult> _fileToInbox(CallToolRequest r) async {
    CallToolResult answer(String status, Object? data) => CallToolResult(
      content: [TextContent(text: jsonEncode({'status': status, 'data': ?data}))],
      isError: !remoteOkStatuses.contains(status),
    );
    final args = {...?r.arguments};
    if (const ['code', 'code_alias', 'alias'].any(args.containsKey)) {
      return answer('invalid_arguments', 'file_to_inbox takes no code and no alias: it files to the binders the user chose in Noted.');
    }
    final phrase = args.remove('project_key');
    final problem = RemoteTools.argumentProblem(fileToInboxTool, phrase, args, _inboxLabel);
    if (problem != null) return answer('invalid_arguments', problem);
    final (:status, :data) = await local.filing.file(args, label: _inboxLabel, phrase: phrase as String?);
    return answer(status, data);
  }

  /// The tools' implementation, with this process's session id.
  final NotedToolbox toolbox;

  final AliasReader _aliases;

  /// Which of the user's binders a call may use without a code, and what a
  /// project's phrase opens.
  late final LocalAccess local;

  /// What every tool's call goes through (0272). The tool is registered
  /// without the library's own argument check, which would echo a value of the
  /// wrong type: here `code`, `code_alias` and `alias` (nested ones too) are
  /// checked first and refused with a fixed text, then the schema's own
  /// validation runs on the rest. The alias resolves here, in one place; an
  /// alias that doesn't resolve becomes a fresh code that was never issued, so
  /// the call goes on as one with a revoked code. `code`, `code_alias` and
  /// `project_key` are removed from the arguments [impl] gets, which sees the code
  /// only as its second argument; an alias or a phrase is never logged or echoed.
  /// What of the user's binders the call may use is [local]'s.
  void _tool(Tool tool, Future<ToolOutput> Function(CallToolRequest r, String? code) impl) {
    registerTool(tool, (r) async {
      final args = r.arguments ?? const <String, Object?>{};
      if (_hasNonText(args)) return _fail('code, code_alias and alias must be text.');
      if (args['project_key'] case final Object key when key is! String) return _fail('project_key must be text.');
      final code = args['code'] as String?;
      final alias = args['code_alias'] as String?;
      if (code != null && alias != null) return _fail('Give either code_alias or code, not both.');
      final rest = {...args}
        ..remove('code')
        ..remove('code_alias')
        ..remove('project_key');
      final errors = tool.inputSchema.validate(rest);
      if (errors.isNotEmpty) {
        // The kind and the path only: the value is the caller's, and may be a code.
        return CallToolResult(
          content: [
            for (final e in errors) Content.text(text: '${e.error.name} at path #root${e.path.map((p) => '["$p"]').join()}'),
          ],
          isError: true,
        );
      }
      final out = await local.answer(
        tool: tool.name,
        args: rest,
        code: code,
        alias: alias,
        projectKey: args['project_key'] as String?,
        run: (code) => impl(CallToolRequest(name: r.name, arguments: rest, meta: r.meta), code),
      );
      return CallToolResult(content: [TextContent(text: out.text)], isError: out.isError);
    }, validateArguments: false);
  }

  static CallToolResult _fail(String text) => CallToolResult(content: [TextContent(text: text)], isError: true);

  // Whether a `code`, `code_alias` or `alias` anywhere in [v] (a map, or a
  // list of them) holds something other than text.
  static bool _hasNonText(Object? v) {
    if (v is Map) {
      for (final e in v.entries) {
        if ((e.key == 'code' || e.key == 'code_alias' || e.key == 'alias') && e.value is! String) return true;
        if (_hasNonText(e.value)) return true;
      }
    } else if (v is List) {
      for (final e in v) {
        if (_hasNonText(e)) return true;
      }
    }
    return false;
  }

  @override
  FutureOr<InitializeResult> initialize(InitializeRequest request) {
    toolbox.app = appLabel(request.clientInfo.name, request.clientInfo.version);
    _inboxLabel = inboxLabel(request.clientInfo.name);
    return super.initialize(request);
  }

  static String _arg(CallToolRequest r, String name) => '${r.arguments?[name] ?? ''}';

  static String? _opt(CallToolRequest r, String name) {
    final v = r.arguments?[name];
    return v is String ? v : null;
  }

  Future<ToolOutput> _writeBox(CallToolRequest r, String? code) async {
    final content = r.arguments?['content'];
    final expect = r.arguments?['expect_revision'];
    final entry = r.arguments?['entry_id'];
    return content is! String
        ? (text: 'content is required (markdown).', isError: true)
        // A condition that is not a string is refused, never dropped: the
        // write would otherwise land unconditionally.
        : expect != null && expect is! String
        ? (text: 'expect_revision must be a revision from a read (16 hex characters).', isError: true)
        // Nor is an entry_id: the append could then land twice.
        : entry != null && entry is! String
        ? (text: aiEntryIdText, isError: true)
        : toolbox.writeBox(
            boxId: _arg(r, 'box_id'),
            code: code,
            mode: _arg(r, 'mode'),
            content: content,
            expectRevision: _opt(r, 'expect_revision'),
            entryId: entry as String?,
          );
  }

  Future<ToolOutput> _proposeMerge(CallToolRequest r, String? code) async {
    final content = r.arguments?['content'];
    return content is! String
        ? (text: 'content is required (the merged markdown).', isError: true)
        : toolbox.proposeMerge(code: code, requestId: _arg(r, 'request_id'), content: content);
  }

  static final ObjectSchema _remoteFiling = RemoteTools.tools.firstWhere((t) => t.name == 'file_to_inbox').inputSchema;

  /// The remote server's tool of this name, on the binders the user chose for the
  /// AI apps on this computer.
  static final fileToInboxTool = Tool(
    name: 'file_to_inbox',
    description:
        'Adds one entry to the inbox of a binder the user chose in Noted for "Read and file to Inbox". It needs no code and '
        'works whether or not Noted is open. Use it for anything the user wants kept in a binder. add_inbox_entry is only for a '
        'binder\'s steward, with its code. If the answer is unknown or lost, send the same call again with the same entry_id: '
        'an entry_id is remembered for 90 days, so the entry isn\'t added twice. already_filed means an earlier call had added it. not_filed means it was not added; an '
        'entry_id already used for another text or binder answers that too. unknown again means it can\'t be told whether it was '
        'added: tell the user to look in the inbox, and don\'t file it again under a new entry_id without asking them.',
    inputSchema: ObjectSchema(
      properties: {..._remoteFiling.properties!, 'project_key': _projectKey},
      required: _remoteFiling.required,
      additionalProperties: false,
    ),
    annotations: ToolAnnotations(readOnlyHint: false, destructiveHint: false),
  );

  /// The argument of every tool of a remote connection.
  static final Schema projectKeyProperty = Schema.string(
    description: 'The Noted project key, only if your project instructions give one. Never ask the user for it.',
  );

  static final Schema _projectKey = Schema.string(
    description:
        'The Noted project key, only if your project instructions give one: it opens a binder the user bound to that '
        'project. Pass it on every call. Never ask the user for it.',
  );

  static final Schema _aliasProperty = Schema.string(
    description:
        'The name the user saved a code under in Noted. Pass it on every call '
        'you were given one for, or one of the names a choose_alias answer lists. '
        'Never ask the user for a code in the chat.',
  );

  static final Schema _codeProperty = Schema.string(
    description:
        'A code the user pasted into this chat by hand (starts with noted_). Use '
        'code_alias instead whenever you have one. Never ask the user for a code.',
  );

  static final listPagesTool = Tool(
    name: 'list_pages',
    description:
        'Lists the Noted pages you may see, as JSON: id, title, parent page id, '
        'access (open or privileged) and folder or binder. Without a code_alias that '
        'is the Open pages and those of the binders the user chose in Noted, never Guarded ones; with the alias of a page or '
        'binder code, also the pages it covers. A box code does not list pages.',
    inputSchema: Schema.object(properties: {'code_alias': _aliasProperty, 'code': _codeProperty, 'project_key': _projectKey}),
    annotations: ToolAnnotations(readOnlyHint: true),
  );

  /// The arguments of the read tools without a credential: a remote connection's
  /// tools take the same ones.
  static final Map<String, Schema> pageArguments = {
    'page_id': Schema.string(description: 'The page id from list_pages or search.'),
  };
  static final Map<String, Schema> boxArguments = {'box_id': Schema.string(description: 'The box id.')};
  static final Map<String, Schema> rangeArguments = {
    'range': Schema.string(
      description: 'Optional: a part of a sheet box, such as \'My sheet\'!A85:F400 or \'My sheet\'!B2 (no sheet name: the first sheet).',
    ),
  };
  static final Map<String, Schema> searchArguments = {'query': Schema.string(description: 'Words to find.')};

  static final readPageTool = Tool(
    name: 'read_page',
    description:
        'Reads a page as markdown: its title, then each box top to bottom and '
        'left to right, each with its type and box id. Notes are markdown; '
        'drawings are [drawing]; images are [image: alt text] and files [file: '
        'name], each with its size. A flow box is an outline of its items, statuses and links, '
        'then its data as JSON. Code, text file, plan, map and sheet boxes are fenced text. '
        'AI boxes are markdown too, and what an AI wrote is marked '
        '<ai-written>. Without a code_alias it reads an Open page or a page of a binder the user chose in Noted; '
        'for another Privileged page pass the alias of the code the user saved for it '
        'or its binder. A Guarded page is never read. You see boxes only by their id.',
    inputSchema: Schema.object(
      properties: {
        ...pageArguments,
        'code_alias': _aliasProperty, 'code': _codeProperty, 'project_key': _projectKey,
      },
      required: ['page_id'],
    ),
    annotations: ToolAnnotations(readOnlyHint: true),
  );

  static final readBoxTool = Tool(
    name: 'read_box',
    description:
        'Reads one box by its id, as read_page shows it. A long sheet is given in parts: the answer '
        'lists the ranges it left out, and range reads one of them; a formula follows its value in ⟦ ⟧. With the alias of a box code the '
        'user saved (a Reader or Writer code) this reads that AI box and '
        'tells you nothing about its page. Without a code_alias it reads a box on '
        'an Open page or on a page of a binder the user chose in Noted, never on a Guarded one.',
    inputSchema: Schema.object(
      properties: {
        ...boxArguments,
        'page_id': Schema.string(
          description: 'The page the box is on (box ids are only unique per page). Optional; a box code ignores it.',
        ),
        ...rangeArguments,
        'code_alias': _aliasProperty, 'code': _codeProperty, 'project_key': _projectKey,
      },
      required: ['box_id'],
    ),
    annotations: ToolAnnotations(readOnlyHint: true),
  );

  static final searchTool = Tool(
    name: 'search',
    description:
        'Finds pages whose title or text holds every word (put a phrase in '
        'quotes). Only whole words match, ignoring case and accents (tile does not find tiles), so try other forms of a word too. '
        '${NotedTools.searchLimitText} '
        'Returns JSON with page ids and a snippet of each match, and '
        'in a code, text file, sheet, plan or map box where it is (a sheet\'s cell or '
        'row can be given to read_box as range). A line in matches that says something was not searched is not a match. It looks only at the pages you can read: the Open ones, those of the '
        'binders the user chose in Noted (never Guarded ones), and with a page '
        'or binder code the pages it covers.',
    inputSchema: Schema.object(
      properties: {...searchArguments, 'code_alias': _aliasProperty, 'code': _codeProperty, 'project_key': _projectKey},
      required: ['query'],
    ),
    annotations: ToolAnnotations(readOnlyHint: true),
  );

  static final writeBoxTool = Tool(
    name: 'write_box',
    description:
        'Writes markdown to an AI box with the alias of its Writer code '
        '(code_alias). In a binder the user chose in Noted it may be left out: the saved code that fits is used, and '
        'when several fit nothing is written and the answer is choose_alias with their names. While Noted runs it decides (the user may have to allow this '
        'code or each write); while Noted is closed the write goes through '
        'only if the user allowed closed-app writes for the box. The user '
        'sets what a Writer code may do per box (its Writer permission): '
        '"append" adds to the end and is always allowed; "replace_ai" '
        'replaces only the text you wrote earlier and needs Edit or Full '
        'permission; "replace" replaces the whole box (empty content empties '
        'it) and needs Full permission. A mode the box does not allow fails '
        'with not_permitted; do not retry it, ask the user to change the '
        'permission. Text the user wrote in the box is kept except with '
        '"replace". Fenced code blocks and raw HTML become plain paragraphs. '
        'timeout: a question was shown in Noted and nobody answered in time; '
        'nothing was changed. Ask again; the user may be away. '
        'Every box you read shows its revision, and a successful write answers '
        'with the box\'s new one. Give the revision you read as expect_revision '
        'with any mode, "append" too: if the box has changed since (the user '
        'typed, or another AI wrote), nothing is written and the answer is '
        'stale, with the box\'s current revision. Read it again, then write. '
        'To chain appends, give each the revision from the answer to the last '
        'one. An append without expect_revision skips the revision check (the '
        'user, the permission and the box can still refuse it), and the '
        'revision it answers with also covers text that was already in the '
        'box: read the box again before a replace. An append that names a '
        'revision needs a Noted that lists revision2; with an older one it is '
        'refused as not_supported and nothing is sent. '
        'Give each "append" an entry_id of your own, new for every entry. If '
        'the answer is lost, times out or fails, send the same append again '
        'with the same entry_id: it lands at most once, and one that had '
        'landed answers "Already written." with the revision it landed at. '
        'A write that names expect_revision and cannot be saved is never kept '
        'for later. An answer that says the change may have been saved, or '
        'that Noted can\'t tell whether it was written, means read the box '
        'before another try, an append without an entry_id above all; any other '
        'busy, and save_failed that says nothing was changed, mean nothing was '
        'written. '
        'Noted remembers an entry_id for 24 hours on this computer. It is not '
        'the id of an inbox entry.',
    inputSchema: Schema.object(
      properties: {
        'box_id': Schema.string(description: 'The id of the AI box.'),
        'code_alias': _aliasProperty,
        'code': _codeProperty, 'project_key': _projectKey,
        'content': Schema.string(description: 'The markdown to write.'),
        'mode': Schema.string(
          description:
              '"append" (add to the end), "replace_ai" (replace only your own earlier text; needs Edit or '
              'Full permission) or "replace" (replace the whole box; needs Full permission).',
          enumValues: ['append', 'replace_ai', 'replace'],
        ),
        'expect_revision': Schema.string(
          description:
              'Optional, for every mode: the revision of the box as you read it, or as the last write answered. '
              'The write is refused as stale if the box has changed since, an append too (an append needs a Noted '
              'that lists revision2, else it is refused as not_supported). Left out, the revision is not checked.',
        ),
        'entry_id': Schema.string(
          description:
              'Optional, for "append" only: your own id for this entry, 1 to 64 letters, digits, "-" or "_", used for '
              'no other entry of this code and box. Send it again with the same content to retry safely.',
        ),
      },
      required: ['box_id', 'content', 'mode'],
    ),
    annotations: ToolAnnotations(readOnlyHint: false, destructiveHint: false),
  );

  static final mergeRequestsTool = Tool(
    name: 'merge_requests',
    description:
        'Call this when the user asks you to help with a Noted sync conflict '
        '(two computers changed the same box and Noted could not combine '
        'them). Lists the merges the user asked for that the page or binder '
        'code covers, as JSON: request id, page id, box id, box type and the '
        'two versions as markdown ("mine" is the version on the user\'s '
        'computer, "theirs" the other one), each with the computer name and '
        'time it was saved. An AI box keeps <ai-written> lines around what an '
        'AI wrote; keep those lines in your merge. Then merge the two '
        'versions yourself, keeping everything that either side added, and '
        'send the result with propose_merge. A request lasts 10 minutes. '
        'Needs Noted running and a page or binder code (a Reader code is '
        'enough). Nothing here changes any page.',
    inputSchema: Schema.object(
      properties: {
        'code_alias': _aliasProperty,
        'code': _codeProperty, 'project_key': _projectKey,
      },
    ),
    annotations: ToolAnnotations(readOnlyHint: true),
  );

  static final proposeMergeTool = Tool(
    name: 'propose_merge',
    description:
        'Sends the merged markdown for a request from merge_requests. It is '
        'only a proposal: the user sees it next to both versions in Noted and '
        'chooses whether to use it, so nothing changes until they accept. '
        'Write the whole merged box (not a diff); text that is the same in a '
        'version is kept as it was. <ai-written> lines are ignored: Noted decides what counts as AI-written. '
        'Needs Noted running and the same code as merge_requests (a Reader '
        'code is enough). One proposal answers a request; a request that has '
        'expired or was withdrawn fails with no_request.',
    inputSchema: Schema.object(
      properties: {
        'code_alias': _aliasProperty,
        'code': _codeProperty, 'project_key': _projectKey,
        'request_id': Schema.string(description: 'The request id from merge_requests.'),
        'content': Schema.string(description: 'The merged box content, as markdown.'),
      },
      required: ['request_id', 'content'],
    ),
    annotations: ToolAnnotations(readOnlyHint: false, destructiveHint: false),
  );

  static Schema _s(String d) => Schema.string(description: d);

  static final Schema _stewardCode = _codeProperty;

  static final Schema _ops = Schema.list(
    description:
        'Flow ops, applied in order, all or nothing (at most 1 MiB): addItem {id?, title, parent?, group?, status?, '
        'start?, end?, owner?, notes?, progress?, after?}, updateItem {id, fields, expect?}, removeItem {id}, '
        'setStatus {ids, status, expect}, setDates {id, start, end}, move {id, parent?, group?, after?}, '
        'addLink {id?, from, to, kind}, updateLink, removeLink, addStatus, updateStatus, removeStatus, addGroup, '
        'updateGroup, removeGroup, setDirection {direction: "auto", "lr" or "tb", expect?}, setLayout {layout: "auto"}. '
        'Each is an object with "op". Dates are yyyy-mm-dd. Noted lays a flow box out itself: send items, links, lanes (groups) '
        'and an optional direction, never positions ("pos" and "pin" are refused).',
    items: Schema.object(),
  );

  static final Schema _label = Schema.string(
    description:
        'The box\'s label: "digest", "source", "snapshot" or "none" (optional; needs "organize" in the box). '
        'With label and no content, edit_box only labels. A sealed box can\'t be labelled.',
  );

  static Tool _stewardTool(String name, String description, Map<String, Schema> props, List<String> required, {bool read = false}) =>
      Tool(
        name: name,
        description: description,
        inputSchema: Schema.object(properties: {'code_alias': _aliasProperty, 'code': _stewardCode, ...props, 'project_key': _projectKey}, required: required),
        annotations: ToolAnnotations(readOnlyHint: read, destructiveHint: false),
      );

  /// The steward's tools (0239). Each needs the binder's steward code. A
  /// steward never deletes: request_delete asks the user.
  static final List<Tool> stewardTools = [
    _stewardTool(
      'steward_info',
      'What this steward is: its rules (markdown), whether it writes while Noted is closed, its inbox, and the boxes '
          'it may write with their level ("write" or "organize"; every other box is "read"), including the AI boxes it '
          'made (type "ai"). A steward never deletes: request_delete asks the user.',
      {},
      [],
      read: true,
    ),
    _stewardTool('list_binder', 'The pages of the binder this steward reaches, with titles, parents and order. '
        'Without a code_alias: those of the binders the user chose in Noted, never Guarded ones.', {}, [], read: true),
    _stewardTool(
      'read_inbox',
      "This steward's inbox entries (its own, and those the user addressed to it).",
      {'status': _s('Only entries with this status: "open", "filed" or "dismissed".')},
      [],
      read: true,
    ),
    _stewardTool('add_inbox_entry', 'Adds an entry to the inbox.', {
      'text': _s('The entry (at most 20,000 characters).'),
      'type': _s('decision, roadmap, theorycraft, question, run_log, finding or reference.'),
      'commitment': _s('decided, planned, considering or none.'),
      'reason': _s('Why it is recorded.'),
      'source': _s('Where it came from.'),
    }, ['text', 'type']),
    _stewardTool('update_inbox_entry', 'Files or dismisses one of this steward\'s entries.', {
      'entry_id': _s('The entry id.'),
      'status': _s('"filed" or "dismissed".'),
      'page_id': _s('Where it was filed (for "filed").'),
      'box_id': _s('The box it was filed into, if any.'),
    }, ['entry_id', 'status']),
    _stewardTool('request_delete', 'Asks the user to delete a page or a box: an inbox entry with a Delete button. Nothing is deleted.', {
      'page_id': _s('The page.'),
      'box_id': _s('The box, to delete only that box.'),
      'reason': _s('Why.'),
    }, ['page_id', 'reason']),
    _stewardTool('create_page', 'Creates a blank page in the binder, last under its parent, with managed layout: boxes placed there never overlap.', {
      'parent_id': _s('The parent page; none for the top of the binder.'),
      'title': _s('The title.'),
    }, ['title']),
    _stewardTool('rename_page', 'Renames a page.', {'page_id': _s('The page.'), 'title': _s('The new title.')}, ['page_id', 'title']),
    _stewardTool(
      'set_page_layout',
      'Switches a page to managed layout, which is how pages this steward creates start. Its boxes this steward may '
          'move ("organize" in them) are placed in the layout: each gets an area (side if it sits at x 784 or more, '
          'full if it is wider than 760, else main) and its place in the flow by its position, and no two of them '
          'overlap. Boxes the user placed (pinned), sealed or encrypted boxes, boxes of other types or without '
          '"organize", and anything with a layout this version can\'t read stay as they are. Only "managed" is '
          'accepted: the user switches a page back to free layout in Noted. A page that is managed already is '
          'unchanged. The answer: "adopted" (boxes placed), "held" (Noted boxes still without a layout), '
          '"unconfirmed" (boxes skipped because the user hasn\'t confirmed your level in them on this computer) and '
          '"held_boxes" (the ids of held boxes move_box with "area" can bring in). While Noted is closed, heights '
          'are estimates until the user opens the page.',
      {'page_id': _s('The page.'), 'layout': _s('"managed".')},
      ['page_id', 'layout'],
    ),
    _stewardTool('move_page', 'Moves a page under another parent in the same binder. Refused if it would open anything to more access.', {
      'page_id': _s('The page.'),
      'parent_id': _s('The new parent; none for the top of the binder.'),
    }, ['page_id']),
    _stewardTool(
      'create_box',
      'Creates a box on a page, owned by this steward at "organize": a note box from markdown (content), a flow box from '
          'flow ops (type "flow", ops), shown as a roadmap by default, or an empty AI box (type "ai"; it takes no content: '
          'ask the user for access to it with request_writer_code). One call can hold a whole roadmap: '
          'supply ids, and later ops may name ids from earlier ones (phases are top-level items, steps their '
          'children). A flow box is laid out by Noted: send items, links, lanes (groups) and an optional direction, never positions. '
          'A lost answer may mean the box was made: check with read_page before creating it again.',
      {
        'page_id': _s('The page.'),
        'type': _s('"note" (the default), "flow" or "ai".'),
        'content': _s('Markdown, for a note box.'),
        'ops': _ops,
        'view': _s('A flow box\'s view: "roadmap" (the default), "timeline", "flow" or "org".'),
        'x': _s('Left edge, a number (optional; ignored on a managed-layout page).'),
        'y': _s('Top edge, a number (optional; default below the lowest box). On a managed-layout page it only hints at the place in the flow.'),
        'width': _s('Width, a number (optional; ignored on a managed-layout page).'),
        'height': _s('Height, a number (optional; a flow or AI box only).'),
        'area': _s('Managed-layout pages only: "main" (the default), "side" or "full".'),
        'label': _label,
      },
      ['page_id'],
    ),
    _stewardTool(
      'edit_box',
      'Writes to a box the user gave this steward "write" or "organize" (steward_info lists them). A note box takes '
          'markdown: "append", or "replace" while its text is still what this steward last wrote. Where steward_info says '
          'replace_others, "replace" also takes other text: read the box and send its revision as expect_revision. '
          'If the box changed since, nothing is written and the answer is stale. That needs Noted open. A flow box '
          'takes ops: "write" adds items, links, statuses and lanes, changes item fields and sets the direction; "organize" also moves '
          'items (parent, lane, order) and changes links, statuses and lanes. A flow box lays itself out: send items, '
          'links, lanes (groups) and an optional direction, never positions. Every change to an existing '
          'item needs "expect" with the values read. Nothing is ever removed. The whole list applies or none of it. '
          '"id in use" on a retry means the earlier call went through. In a tracker, {op: "propose", reason, ops} files '
          'the ops as a proposal for the user to approve in Noted instead of applying them (needs Noted running).',
      {
        'page_id': _s('The page.'),
        'box_id': _s('The box.'),
        'content': _s('Markdown, for a note box.'),
        'mode': _s('"append" or "replace" for a note box; none (or "ops") for a flow box.'),
        'expect_revision': _s(
          'With "replace": the box\'s revision from your last read (16 hex characters). Required for text this steward '
          'didn\'t write last; otherwise optional.',
        ),
        'ops': _ops,
        'label': _label,
      },
      ['page_id', 'box_id'],
    ),
    _stewardTool(
      'move_box',
      'Moves or resizes a box on its page (needs "organize" in the box). A box the managed layout places '
          '(a layout page) keeps its layout: "area" sets its column area and "y" its place in the flow, "x", "width" '
          'and "height" are ignored. On a managed page, "area" also brings a box with no layout (one the user dragged '
          'out, or one set_page_layout skipped; set_page_layout lists them as "held_boxes") back into the layout: it '
          'goes into that area at "y" (else where it is) and stays there, and the user can pin or drag it again. '
          'Only the box you name is brought back.',
      {
        'page_id': _s('The page.'),
        'box_id': _s('The box.'),
        'x': _s('Left edge, a number (not for a box the layout places).'),
        'y': _s('Top edge, a number; for a box the layout places, its place in the flow.'),
        'width': _s('Width, a number (optional).'),
        'height': _s('Height, a number (optional).'),
        'area': _s('A box the layout places: "main", "side" or "full" (optional).'),
      },
      ['page_id', 'box_id'],
    ),
    _stewardTool(
      'rollover_box',
      'Moves a box\'s entries to a sealed SNAPSHOT copy on an archive page, checks the copy, then clears them from the '
          'live box (needs "organize" in the box, and rollover on in its settings: "steward", or "size" once it is over '
          'its limit; steward_info lists boxes with "rollover_due"). The box\'s id, codes and settings stay; entries '
          'added meanwhile stay. A lost answer may mean it was done: check with read_page before asking again.',
      {
        'page_id': _s('The page of the box.'),
        'box_id': _s('The note or AI box.'),
        'reason': _s('Why now, at most 200 characters (a stage closed, an "archive here" block, a natural break).'),
        'archive_page': _s('The archive page, in this binder.'),
      },
      ['page_id', 'box_id', 'reason', 'archive_page'],
    ),
    _stewardTool(
      'request_writer_code',
      'Asks the user, in Noted, for Writer codes for AI boxes this steward made and may organize (steward_info lists '
          'them). Give one box (page_id, box_id, alias, label, permission, closed_writes) or up to 12 in "boxes": the user '
          'sees one question for all of them and allowing it saves each code on this computer under your alias. Needs Noted running. If the user allows it, the answer holds one entry '
          'per box: its alias, or why that box was refused. You never see a code. Tell the '
          'AI that should write the box the alias, to pass as code_alias. A new code retires the box\'s earlier Writer '
          'code. The user can revoke a code in Noted at any time. timeout: the question was shown and nobody answered '
          'in time; nothing was changed. Ask again; the user may be away.',
      {
        'page_id': _s('The page of the box (one box).'),
        'alias': _s('The name to save the code under on this computer (one box): 1 to 64 letters, digits, spaces, "-", "_" or ".". The user sees it in the question.'),
        'box_id': _s('The AI box (one box).'),
        'label': _s('What the code is for, shown to the user (one box).'),
        'permission': Schema.string(
          description: 'What the code may do (one box): "append", "edit" (also replaces the AI\'s own text) or "full" (also replaces the whole box).',
          enumValues: ['append', 'edit', 'full'],
        ),
        'closed_writes': Schema.bool(description: 'Whether the code may write while Noted is closed (one box).'),
        'boxes': Schema.list(
          description: 'Several boxes in one question (at most 12), each with page_id, box_id, alias, label, permission and closed_writes.',
          items: Schema.object(
            properties: {
              'page_id': _s('The page of the box.'),
              'alias': _s('The name to save the code under on this computer.'),
              'box_id': _s('The AI box.'),
              'label': _s('What the code is for.'),
              'permission': Schema.string(description: '"append", "edit" or "full".', enumValues: ['append', 'edit', 'full']),
              'closed_writes': Schema.bool(description: 'Whether the code may write while Noted is closed.'),
            },
            required: ['page_id', 'box_id', 'alias', 'label', 'permission', 'closed_writes'],
          ),
        ),
      },
      [],
    ),
  ];

  static final describeCodeTool = Tool(
    name: 'describe_code',
    description:
        'Asks Noted what a code (pass its code_alias) covers: a box, a page or a '
        'binder (by id), your role (reader, writer or organize) and when it expires. '
        'Needs Noted running.',
    inputSchema: Schema.object(
      properties: {'code_alias': _aliasProperty, 'code': _codeProperty, 'project_key': _projectKey},
    ),
    annotations: ToolAnnotations(readOnlyHint: true),
  );
}
