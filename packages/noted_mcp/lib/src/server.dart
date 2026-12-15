// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';

import 'package:dart_mcp/server.dart';
import 'package:noted_core/noted_core_read.dart' show aiEntryIdText;

import 'toolbox.dart';
import 'tools.dart';

/// Noted's MCP server (invariant 4): eight tools. It reads the saved page
/// files in [dataDir] afresh on every call, so it never answers from
/// anything a running app has on screen or in memory. While Noted runs, a
/// call with a code is checked by the app ([NotedToolbox]) and a write is a
/// request to that app, which decides. While Noted is closed the server
/// checks the code against the saved store itself, and writes only its access
/// log and an AI box that allows closed-app writes.
///
/// Each process makes a random session id at start and sends it, with the
/// MCP client's name, on every request to the app: the app asks the user to
/// allow a code the first time it is used from a session.
base class NotedMcpServer extends MCPServer with ToolsSupport {
  NotedMcpServer(
    super.channel, {
    required Directory dataDir,
    String? session,
    Duration? connectTimeout,
    Duration? greetingTimeout,
    Duration? responseTimeout,
  }) : toolbox = NotedToolbox(
         dataDir,
         session: session,
         connectTimeout: connectTimeout,
         greetingTimeout: greetingTimeout,
         responseTimeout: responseTimeout,
       ),
       super.fromStreamChannel(
         implementation: Implementation(name: 'noted', version: '0.13.0'),
         instructions:
             'Access to the user\'s Noted pages. Without a code you see only '
             'pages the user set to Open, and boxes only by their id. If the '
             'user gave you a code (it starts with noted_), pass it as "code" '
             'on every call: a page or binder code also lets you read the '
             'Privileged pages it covers, and a box code lets you read (and, '
             'for a Writer code, write) one AI box. Start with list_pages or '
             'search, then read_page. While Noted runs it checks codes; while '
             'it is closed the server checks them against the saved codes, '
             'and the user must have approved the code in Noted once '
             '(otherwise it asks you to have them open Noted). Writes while '
             'Noted is closed work only for a box the user allowed that for. If the '
             'user asks you to help with a Noted sync conflict, call '
             'merge_requests with the page or binder code, merge the two '
             'versions, and send the result with propose_merge.',
       ) {
    registerTool(listPagesTool, (r) => _run(() => toolbox.listPages(code: _opt(r, 'code'))));
    registerTool(readPageTool, (r) => _run(() => toolbox.readPage(_arg(r, 'page_id'), code: _opt(r, 'code'))));
    registerTool(readBoxTool, (r) => _run(() => toolbox.readBox(_arg(r, 'box_id'), code: _opt(r, 'code'), pageId: _opt(r, 'page_id'))));
    registerTool(searchTool, (r) => _run(() => toolbox.search(_arg(r, 'query'), code: _opt(r, 'code'))));
    registerTool(writeBoxTool, _writeBox);
    registerTool(describeCodeTool, (r) => _run(() => toolbox.describeCode(_opt(r, 'code'))));
    registerTool(mergeRequestsTool, (r) => _run(() => toolbox.mergeRequests(_opt(r, 'code'))));
    registerTool(proposeMergeTool, _proposeMerge);
    for (final t in stewardTools) {
      registerTool(t, (r) => _run(() => toolbox.steward(t.name, code: _opt(r, 'code'), args: {...?r.arguments}..remove('code'))));
    }
  }

  /// The tools' implementation, with this process's session id.
  final NotedToolbox toolbox;

  @override
  FutureOr<InitializeResult> initialize(InitializeRequest request) {
    toolbox.app = appLabel(request.clientInfo.name, request.clientInfo.version);
    return super.initialize(request);
  }

  static String _arg(CallToolRequest r, String name) => '${r.arguments?[name] ?? ''}';

  static String? _opt(CallToolRequest r, String name) {
    final v = r.arguments?[name];
    return v is String ? v : null;
  }

  Future<CallToolResult> _run(Future<ToolOutput> Function() tool) async {
    final out = await tool();
    return CallToolResult(content: [TextContent(text: out.text)], isError: out.isError);
  }

  Future<CallToolResult> _writeBox(CallToolRequest r) {
    final content = r.arguments?['content'];
    final expect = r.arguments?['expect_revision'];
    final entry = r.arguments?['entry_id'];
    return _run(
      () async => content is! String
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
              code: _opt(r, 'code'),
              mode: _arg(r, 'mode'),
              content: content,
              expectRevision: _opt(r, 'expect_revision'),
              entryId: entry as String?,
            ),
    );
  }

  Future<CallToolResult> _proposeMerge(CallToolRequest r) {
    final content = r.arguments?['content'];
    return _run(
      () async => content is! String
          ? (text: 'content is required (the merged markdown).', isError: true)
          : toolbox.proposeMerge(code: _opt(r, 'code'), requestId: _arg(r, 'request_id'), content: content),
    );
  }

  static final Schema _codeProperty = Schema.string(
    description:
        'The code the user gave you (starts with noted_). Pass it on every call '
        'you were given one for.',
  );

  static final listPagesTool = Tool(
    name: 'list_pages',
    description:
        'Lists the Noted pages you may see, as JSON: id, title, parent page id, '
        'access (open or privileged) and folder or binder. Without a code that '
        'is the Open pages; with the code the user gave you for a page or '
        'binder, also the pages it covers. A box code does not list pages.',
    inputSchema: Schema.object(properties: {'code': _codeProperty}),
    annotations: ToolAnnotations(readOnlyHint: true),
  );

  static final readPageTool = Tool(
    name: 'read_page',
    description:
        'Reads a page as markdown: its title, then each box top to bottom and '
        'left to right, each with its type and box id. Notes are markdown; '
        'drawings, images and files are [drawing], [image: alt text], [file: '
        'name]. A flow box is an outline of its items, statuses and links, '
        'then its data as JSON. AI boxes are markdown too, and what an AI wrote is marked '
        '<ai-written>. Pass the code the user gave you for a Privileged page '
        'or its binder. You see boxes only by their id.',
    inputSchema: Schema.object(
      properties: {
        'page_id': Schema.string(description: 'The page id from list_pages or search.'),
        'code': _codeProperty,
      },
      required: ['page_id'],
    ),
    annotations: ToolAnnotations(readOnlyHint: true),
  );

  static final readBoxTool = Tool(
    name: 'read_box',
    description:
        'Reads one box by its id, as read_page shows it. With a box code the '
        'user gave you (a Reader or Writer code) this reads that AI box and '
        'tells you nothing about its page. Without a code it reads a box on '
        'an Open page.',
    inputSchema: Schema.object(
      properties: {
        'box_id': Schema.string(description: 'The box id.'),
        'page_id': Schema.string(
          description: 'The page the box is on (box ids are only unique per page). Optional; a box code ignores it.',
        ),
        'code': _codeProperty,
      },
      required: ['box_id'],
    ),
    annotations: ToolAnnotations(readOnlyHint: true),
  );

  static final searchTool = Tool(
    name: 'search',
    description:
        'Finds pages whose title or text holds every word (put a phrase in '
        'quotes). Returns JSON with page ids and a snippet of each match. It '
        'looks only at the pages you can read: the Open ones, and with a page '
        'or binder code the pages it covers.',
    inputSchema: Schema.object(
      properties: {'query': Schema.string(description: 'Words to find.'), 'code': _codeProperty},
      required: ['query'],
    ),
    annotations: ToolAnnotations(readOnlyHint: true),
  );

  static final writeBoxTool = Tool(
    name: 'write_box',
    description:
        'Writes markdown to an AI box with the Writer code the user gave you '
        'for it. While Noted runs it decides (the user may have to allow this '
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
        'with "replace" or "replace_ai": if the box has changed since (the user '
        'typed, or another AI wrote), nothing is written and the answer is '
        'stale, with the box\'s current revision. Read it again, then write. '
        'An append ignores expect_revision, and the revision it answers with '
        'also covers text that was already in the box: read the box again '
        'before a replace. '
        'Give each "append" an entry_id of your own, new for every entry. If '
        'the answer is lost, times out or fails, send the same append again '
        'with the same entry_id: it lands at most once, and one that had '
        'landed answers "Already written." with the revision it landed at. '
        'Noted remembers an entry_id for 24 hours on this computer. It is not '
        'the id of an inbox entry.',
    inputSchema: Schema.object(
      properties: {
        'box_id': Schema.string(description: 'The id of the AI box.'),
        'code': Schema.string(description: 'The Writer code the user gave you for this box.'),
        'content': Schema.string(description: 'The markdown to write.'),
        'mode': Schema.string(
          description:
              '"append" (add to the end), "replace_ai" (replace only your own earlier text; needs Edit or '
              'Full permission) or "replace" (replace the whole box; needs Full permission).',
          enumValues: ['append', 'replace_ai', 'replace'],
        ),
        'expect_revision': Schema.string(
          description:
              'Optional, for "replace" and "replace_ai": the revision of the box as you read it. The write is '
              'refused as stale if the box has changed since.',
        ),
        'entry_id': Schema.string(
          description:
              'Optional, for "append" only: your own id for this entry, 1 to 64 letters, digits, "-" or "_", used for '
              'no other entry of this code and box. Send it again with the same content to retry safely.',
        ),
      },
      required: ['box_id', 'code', 'content', 'mode'],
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
        'code': Schema.string(description: 'The page or binder code the user gave you.'),
      },
      required: ['code'],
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
        'code': Schema.string(description: 'The page or binder code the user gave you.'),
        'request_id': Schema.string(description: 'The request id from merge_requests.'),
        'content': Schema.string(description: 'The merged box content, as markdown.'),
      },
      required: ['code', 'request_id', 'content'],
    ),
    annotations: ToolAnnotations(readOnlyHint: false, destructiveHint: false),
  );

  static Schema _s(String d) => Schema.string(description: d);

  static final Schema _stewardCode = Schema.string(description: 'The steward code the user gave you for this binder.');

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
        inputSchema: Schema.object(properties: {'code': _stewardCode, ...props}, required: ['code', ...required]),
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
    _stewardTool('list_binder', 'The pages of the binder this steward reaches, with titles, parents and order.', {}, [], read: true),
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
          'ask the user for its Writer code with request_writer_code). One call can hold a whole roadmap: '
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
          'markdown: "append", or "replace" only while its text is still what this steward last wrote. A flow box '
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
          'them). Give one box (page_id, box_id, label, permission, closed_writes) or up to 12 in "boxes": the user '
          'sees one question for all of them. Needs Noted running. If the user allows it, the answer holds one entry '
          'per box: its new code, or why that box was refused. A code is shown only in this answer: hand it to the '
          'AI that should write the box, and never log or store it. A new code retires the box\'s earlier Writer '
          'code. The user can revoke a code in Noted at any time. timeout: the question was shown and nobody answered '
          'in time; nothing was changed. Ask again; the user may be away.',
      {
        'page_id': _s('The page of the box (one box).'),
        'box_id': _s('The AI box (one box).'),
        'label': _s('What the code is for, shown to the user (one box).'),
        'permission': Schema.string(
          description: 'What the code may do (one box): "append", "edit" (also replaces the AI\'s own text) or "full" (also replaces the whole box).',
          enumValues: ['append', 'edit', 'full'],
        ),
        'closed_writes': Schema.bool(description: 'Whether the code may write while Noted is closed (one box).'),
        'boxes': Schema.list(
          description: 'Several boxes in one question (at most 12), each with page_id, box_id, label, permission and closed_writes.',
          items: Schema.object(
            properties: {
              'page_id': _s('The page of the box.'),
              'box_id': _s('The AI box.'),
              'label': _s('What the code is for.'),
              'permission': Schema.string(description: '"append", "edit" or "full".', enumValues: ['append', 'edit', 'full']),
              'closed_writes': Schema.bool(description: 'Whether the code may write while Noted is closed.'),
            },
            required: ['page_id', 'box_id', 'label', 'permission', 'closed_writes'],
          ),
        ),
      },
      [],
    ),
  ];

  static final describeCodeTool = Tool(
    name: 'describe_code',
    description:
        'Asks Noted what a code the user gave you covers: a box, a page or a '
        'binder (by id), your role (reader or writer) and when it expires. '
        'Needs Noted running.',
    inputSchema: Schema.object(
      properties: {'code': Schema.string(description: 'The code the user gave you.')},
      required: ['code'],
    ),
    annotations: ToolAnnotations(readOnlyHint: true),
  );
}
