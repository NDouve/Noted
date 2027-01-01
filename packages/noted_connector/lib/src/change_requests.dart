// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/server.dart' show Schema, SchemaValidation, Tool, ToolAnnotations;
import 'package:noted_core/noted_core_read.dart';
// ignore: implementation_imports
import 'package:noted_core/src/merge/conflict_copy.dart' show conflictCopyOriginalNames;
// ignore: implementation_imports
import 'package:noted_core/src/storage/dataless.dart' show stubTargetName;
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show isFolderOfIdentity;
// ignore: implementation_imports
import 'package:noted_core/src/storage/stored_read.dart' show StoredBytes, readStoredSync;
import 'package:noted_mcp/noted_mcp.dart';

import 'access_log.dart';
import 'derivations.dart';
import 'request_writer.dart';
import 'state.dart';
import 'storage.dart';
import 'store.dart';

/// `request_change` and `request_status`: a connection asks for a change to an AI
/// box, which waits in the binder's folder until Noted applies it. No page is
/// written here. Only with `--change-requests` ([ChangeSwitch]).
///
/// The checks `noted_mcp` has only privately (the grant and phrase steps of
/// [RemoteTools], the AI box's gate) are written here again.
final class ChangeRequests {
  ChangeRequests(
    this._to, {
    required this._store,
    required this._grants,
    required this._storage,
    required Derivations derivations,
    required this._log,
    required DateTime Function() clock,
    required this._isStopping,
  }) : _keys = ProjectKeys(deriveFor: derivations.derive),
       writer = RequestWriter(_to, StoredRequests(_store, now: clock), now: clock);

  final ChangeSwitch _to;
  final ConnectorStore _store;
  final ConnectionGrants _grants;
  final ConnectorStorage _storage;
  final ProjectKeys _keys;
  final AccessLog _log;
  final bool Function() _isStopping;

  final RequestWriter writer;

  /// A test seam for how [_basis] lists a folder. Null in production.
  List<FileSystemEntity> Function(Directory folder)? debugList;

  static const String change = 'request_change';
  static const String status = 'request_status';
  static const Set<String> names = {change, status};

  /// Added to the server's instructions for a connection that is offered these.
  static const String instructions =
      'request_change asks for a change to an AI box: it waits until the user\'s Noted applies it, and request_status says what became of it.';

  static const String onOneDrive = 'Change requests aren\'t sent to OneDrive.';
  static const String unreachable = 'The binder\'s folder can\'t be reached now. Call again later with the same entry_id.';
  static const String contentTooLong = 'The content is too long: 32 KB at most.';
  static const Set<String> _ok = {'queued', 'already_queued', 'waiting', 'applied', 'rejected'};

  static final Schema _key = Schema.string(description: 'The Noted project key, if your project instructions give one.');
  static final Schema _entry = Schema.string(
    description: 'Your own id for this request: 1 to 64 letters, digits, "-" or "_", new for every change.',
  );

  static final List<Tool> tools = List.unmodifiable([
    Tool(
      name: change,
      description:
          'Asks for a change to one AI box. Nothing changes now: the request waits until Noted applies it, and may be refused then. '
          'If the answer is unknown or lost, send the same call again with the same entry_id: it is never queued twice. '
          'append adds content at the end; replace_ai replaces what an AI wrote and replace the whole box, both with '
          'expect_revision, the revision read_page or read_box gave. not_queued means it was not sent.',
      inputSchema: Schema.object(
        properties: {
          'page_id': Schema.string(description: 'The page the box is on.'),
          'box_id': Schema.string(description: 'The AI box.'),
          'mode': Schema.string(description: 'append, replace_ai or replace.'),
          'content': Schema.string(description: 'The text, as markdown.'),
          'expect_revision': Schema.string(description: 'The box\'s revision as you read it. Needed to replace.'),
          'entry_id': _entry,
          'project_key': _key,
        },
        required: const ['page_id', 'box_id', 'mode', 'content', 'entry_id'],
        additionalProperties: false,
      ),
      annotations: ToolAnnotations(readOnlyHint: false, destructiveHint: false),
    ),
    Tool(
      name: status,
      description:
          'What became of a request_change, by its entry_id: waiting, applied (with the box\'s new revision), rejected (with why), '
          'not_queued, or unknown.',
      inputSchema: Schema.object(
        properties: {'entry_id': _entry, 'project_key': _key},
        required: const ['entry_id'],
        additionalProperties: false,
      ),
      annotations: ToolAnnotations(readOnlyHint: true),
    ),
  ]);

  /// Whether [connectionId] is offered the tools: it may ask for changes
  /// somewhere.
  bool offers(String connectionId) => _store.state.connections[connectionId]?.requests.isNotEmpty ?? false;

  /// As [RemoteTools.call]: never throws, and no answer repeats the content.
  Future<RemoteOutput> call(String connectionId, String tool, Map<String, Object?> arguments, {required String revision}) async {
    try {
      final snapshot = await _grants.read(connectionId);
      if (snapshot == null || !snapshot.isValid) return await _refused(connectionId, tool, 'not_connected');
      if (snapshot.revision != revision) return await _refused(connectionId, tool, 'try_again');
      final key = arguments['project_key'];
      final args = {...arguments}..remove('project_key');
      final problem = _problem(tools.singleWhere((t) => t.name == tool), key, args);
      if (problem != null) return await _refused(connectionId, tool, 'invalid_arguments', problem);
      final asking = _Asking(snapshot, await _keys.opener(connectionId, key as String?, snapshot.salt));
      return await (tool == change ? _change(asking, args) : _status(asking, args));
    } on Object {
      return await _refused(connectionId, tool, 'unavailable');
    }
  }

  static String? _problem(Tool tool, Object? key, Map<String, Object?> args) {
    if (key != null && key is! String) return 'project_key must be text.';
    // Neither a value nor an unknown name is repeated: either may be a key.
    if (tool.inputSchema.validate(args).isNotEmpty) return 'The arguments don\'t fit the tool. See its schema.';
    if (!isAiEntryId(args['entry_id']! as String)) return 'entry_id must be 1 to 64 letters, digits, "-" or "_".';
    if (tool.name != change) return null;
    final mode = AiLinkMode.fromWire(args['mode']);
    if (mode == null) return 'mode must be append, replace_ai or replace.';
    if (mode != AiLinkMode.append && args['expect_revision'] == null) return 'A replace needs expect_revision.';
    if (!isWellFormedText(args['content']! as String)) return 'The content holds half a character.';
    return null;
  }

  static RemoteOutput _answer(String status, [Object? data]) =>
      (text: jsonEncode({'status': status, 'data': ?data}), isError: !_ok.contains(status), boxes: const []);

  // The one line of the log, and the answer. What can't be logged isn't
  // answered, except what was [sent].
  Future<RemoteOutput> _done(
    String connectionId,
    String tool,
    RequestAnswer answer, {
    ({String binderId, String page, String box})? at,
    bool sent = false,
  }) async {
    final logged = _logged(connectionId, tool, answer.status, at);
    return logged || sent ? _answer(answer.status, answer.data) : _answer('unavailable');
  }

  Future<RemoteOutput> _refused(String connectionId, String tool, String status, [String? problem]) =>
      _done(connectionId, tool, (status: status, data: problem));

  bool _logged(String connectionId, String tool, String outcome, ({String binderId, String page, String box})? at) {
    try {
      _log.request(connectionId, tool, box: at?.box, binderId: at?.binderId, outcome: outcome);
      return true;
    } on Object {
      return false;
    }
  }

  // The binders the call may ask for changes in: a grant to ask, beside one to
  // read, and the binder's phrase where it has one. A binding that only leaves
  // reading leaves no requests.
  Map<String, RequestGrant> _asked(_Asking asking) {
    final record = _store.state.connections[asking.connectionId];
    if (record == null) return const {};
    final out = <String, RequestGrant>{};
    for (final g in asking.snapshot.grants) {
      final asked = record.requests[g.binderId];
      if (asked == null || asked.folderId != g.folderId) continue;
      if (g.binding case final b? when !asking.opens(salt: b.salt, hash: b.hash)) continue;
      out[g.binderId] = asked;
    }
    return out;
  }

  // The binders the call may read, as for a read.
  Set<String> _readable(_Asking asking) => {
    for (final g in asking.snapshot.grants)
      if (g.binding == null || g.binding!.fallback == Fallback.readOnly || asking.opens(salt: g.binding!.salt, hash: g.binding!.hash)) g.binderId,
  };

  // The grant still names [folderId] of [binderId], and the folder is the one it
  // was given for.
  bool _folderStands(RequestGrant grant) =>
      FileSystemEntity.typeSync(_to.pathOf(grant.folderId), followLinks: false) == FileSystemEntityType.directory &&
      isFolderOfIdentity(_to.pathOf(grant.folderId), grant.identity);

  // Points 1 to 4 for the box [boxId] of the page [pageId], on the folders
  // [read], and what is needed for 5 to 7. Null: they don't hold.
  _Box? _look(_Asking asking, List<BinderFolder> read, NotedLibrary library, String pageId, String boxId) {
    final page = library.page(pageId);
    final binderId = page?.location.binder?.id;
    // 1 and 2.
    final grant = binderId == null ? null : _asked(asking)[binderId];
    if (page == null || grant == null || !_folderStands(grant)) return null;
    final folders = [
      for (final f in read)
        if (f.binderId == binderId) f,
    ];
    if (folders.length != 1) return null;
    final folder = folders.single;
    if (!folder.granted || folder.isElsewhere || folder.folderId != grant.folderId) return null;
    final binder = page.location.binder!;
    if (isLockedBinder(binder) || !_readable(asking).contains(binderId)) return null;
    // 3.
    if (page.access == AiAccess.guarded || page.locked || library.isAmbiguous(pageId)) return null;
    final chain = <LibraryPage>[page];
    final seen = {pageId};
    for (var up = page.page.meta.parentId; up != null && seen.add(up); up = chain.last.page.meta.parentId) {
      if (library.isAmbiguous(up)) return null;
      final parent = library.page(up);
      if (parent == null) break;
      chain.add(parent);
    }
    final file = page.path?.split(RegExp(r'[\\/]')).last;
    if (file == null) return null;
    for (final name in folder.files.keys) {
      if (name != file && conflictCopyOriginalNames(name, extension: '.canvas').contains(file)) return null;
    }
    // 4, before anything of the box is decoded.
    bool allowed(String type, List<PageMeta> metas) => effectiveBoxTypeAllowed(type, metas, binder: binder).allowed;
    if (page.disallowed.contains(aiBoxTypeId) || !allowed(aiBoxTypeId, [for (final p in chain) p.page.meta])) return null;
    final box = page.page.node(boxId);
    if (box is! BoxRecord || box.typeId != aiBoxTypeId || box.dataVersion != aiWriteVersion) return null;
    if (stewardBoxIsEncrypted(box) || _isSealedAnywhere(box) || blocksAiWrite(box)) return null;
    final Object? data;
    try {
      data = box.data?.decode();
    } on Object {
      return null;
    }
    if (data is! Map<String, Object?>) return null;
    return _Box(grant, binder, folder, library, box, data);
  }

  static bool _isSealedAnywhere(BoxRecord box) {
    if (box.isSealed) return true;
    for (final c in box.conflictsAtEveryDepth) {
      final raw = c.node;
      if (raw == null) continue;
      if (readNode(raw, fallbackId: box.id) case final BoxRecord other when other.isSealed) return true;
    }
    return false;
  }

  // 5: the binder's switch, which is its steward's, and the box's own.
  static bool _allowsClosed(_Box b) {
    final access = _access(b);
    if (access == null || !access.closedWrites) return false;
    final copies = <StewardCopy>[];
    final files = <StewardPageFile>[];
    final path = b.folder.folderId;
    for (final e in b.folder.files.entries) {
      final name = stubTargetName(e.key) ?? e.key, bytes = name == e.key ? e.value : null;
      if (isStewardCopyName(name)) {
        copies.add(bytes == null ? StewardCopy.unusable('$path/$name') : stewardCopyOf('$path/$name', bytes));
        continue;
      }
      if (!name.endsWith('.canvas')) continue;
      NotedPage? page;
      if (bytes != null) {
        try {
          page = readPage(decodePageBytes(bytes));
        } on Object {
          // Unreadable, below.
        }
      }
      if (page == null) {
        files.add(StewardPageFile.unreadable('$path/$name'));
        continue;
      }
      final listed = b.library.page(page.meta.id);
      final metas = [page.meta];
      final seen = {page.meta.id};
      for (var up = page.meta.parentId; up != null && seen.add(up); up = metas.last.parentId) {
        final parent = b.library.page(up);
        if (parent == null) break;
        metas.add(parent.page.meta);
      }
      files.add(
        StewardPageFile.read(
          '$path/$name',
          page,
          stewardTypeAllowed:
              !(listed?.disallowed.contains(stewardBoxTypeId) ?? false) &&
              effectiveBoxTypeAllowed(stewardBoxTypeId, metas, binder: b.binder).allowed,
        ),
      );
    }
    final effective = effectiveSteward(binder: b.binder, copies: copies, files: files);
    return effective is StewardInBinder && effective.data.closedWrites;
  }

  static AiAccessSettings? _access(_Box b) => BoxSettings.read(grantingSettings(b.box, settingsOfData(b.data)))?.access;

  // Every grant's folders, and the library of them.
  Future<({List<BinderFolder> read, NotedLibrary library})> _library(_Asking asking) async {
    final read = await _storage.read(asking.snapshot.grants);
    return (read: read, library: NotedLibrary.fromFolders(read));
  }

  Future<RemoteOutput> _change(_Asking asking, Map<String, Object?> args) async {
    final connectionId = asking.connectionId;
    final pageId = args['page_id']! as String, boxId = args['box_id']! as String;
    final mode = AiLinkMode.fromWire(args['mode'])!, content = args['content']! as String;
    final expect = args['expect_revision'] as String?;
    final id = requestId(connectionId, args['entry_id']! as String);
    final hash = requestHash(page: pageId, box: boxId, mode: mode.wire, content: content, revision: expect);
    // A refusal given here, not by the writer. A call that overlaps this one may
    // be landing the line: what is under way is waited for, and the receipt is
    // read at that moment. A retry is never told that the box isn't there.
    Future<RemoteOutput> refuse(String status, [String? why, ({String binderId, String page, String box})? at]) async {
      await writer.idle;
      final receipt = _store.state.asked[connectionId]?[id];
      final said = receipt != null && status == 'no_such_box' ? 'unknown' : status;
      return _done(connectionId, change, RequestWriter.settled(receipt, hash, (status: said, data: why)), at: at);
    }

    if (_storage.kind != 'local') return refuse('not_queued', onOneDrive);
    final List<BinderFolder> read;
    final NotedLibrary library;
    try {
      (:read, :library) = await _library(asking);
    } on StorageUnavailable {
      return refuse('not_queued', unreachable);
    }
    // 1 to 4 first, a retry too.
    final first = _look(asking, read, library, pageId, boxId);
    if (first == null) return refuse('no_such_box');
    final at = (binderId: first.binder.id, page: pageId, box: boxId);
    if (utf8.encode(content).length > requestContentMaxBytes) return refuse('not_queued', contentTooLong, at);
    // Logged before it is sent: one that can't be isn't sent.
    if (!_logged(connectionId, change, 'started', at)) return _answer('unavailable');
    final answer = await writer.send(
      RequestOrder(
        connectionId: connectionId,
        requestId: id,
        binderId: first.binder.id,
        folderId: first.grant.folderId,
        identity: first.grant.identity,
        page: pageId,
        box: boxId,
        hash: hash,
        label: asking.snapshot.connection.label,
        line: (time, label) => ChangeRequest.write(
          id: id,
          connection: connectionId,
          label: label,
          at: time,
          page: pageId,
          box: boxId,
          mode: mode.wire,
          content: content,
          revision: expect,
          ask: first.grant.ask,
        ),
        check: () => _check(asking, first, pageId, boxId, mode, expect),
      ),
    );
    return _done(connectionId, change, answer, at: at, sent: true);
  }

  // All of section 2, read now, and what is asked again in the same
  // uninterrupted step as the write.
  Future<RequestCheck> _check(_Asking asking, _Box first, String pageId, String boxId, AiLinkMode mode, String? expect) async {
    RequestCheck not(String status, [String? why]) => (refusal: (status: status, data: why), stands: () => false, unchanged: () => false);
    final String basis;
    final _Box? now;
    try {
      // Taken before the read: anything changed since is seen.
      basis = _basis(first.grant.folderId);
      final (:read, :library) = await _library(asking);
      now = _look(asking, read, library, pageId, boxId);
    } on StorageUnavailable {
      return not('not_queued', unreachable);
    } on FileSystemException {
      return not('not_queued', unreachable);
    }
    if (now == null || now.grant != first.grant) return not('no_such_box');
    if (!_allowsClosed(now)) return not('not_allowed');
    final permitted = (now.grant.level == RequestLevel.change || mode == AiLinkMode.append) && _access(now)!.writerPermission.allows(mode);
    if (!permitted) return not('not_permitted');
    if (expect != null && expect != boxContentRevision(now.data)) return not('stale');
    return (
      refusal: null,
      stands: () =>
          !_isStopping() &&
          _store.state.storage == 'local' &&
          _grants.revisionOf(asking.connectionId) == asking.snapshot.revision &&
          _folderStands(first.grant),
      unchanged: () => _basis(first.grant.folderId) == basis,
    );
  }

  // What section 2 was read from, read again at once: the binder's files of the
  // allowed folder, and the binder file of every other folder. A file or another
  // folder that can't be read is marked so, and neither stops the other pages of
  // the binder; the allowed folder that can't be listed throws.
  String _basis(String folderId) {
    final out = StringBuffer();
    final folder = folderNameOf(folderId);
    final list = debugList ?? (Directory d) => d.listSync(followLinks: false);
    final folders = list(Directory(_to.binderRoot)).whereType<Directory>().toList()..sort((a, b) => a.path.compareTo(b.path));
    for (final d in folders) {
      final name = d.path.split(Platform.pathSeparator).last;
      final all = name == folder;
      out.write('$name:');
      final List<FileSystemEntity> files;
      try {
        files = list(d)..sort((a, b) => a.path.compareTo(b.path));
      } on FileSystemException {
        if (all) rethrow;
        out.write('!;');
        continue;
      }
      for (final f in files) {
        final listed = f.path.split(Platform.pathSeparator).last, real = stubTargetName(listed) ?? listed;
        if (all ? !(isBinderFolderFile(real) || real.contains('.canvas.')) : real != binderFileName) continue;
        // Noted's lock isn't opened, nor is a file that isn't downloaded.
        final stored = f is File && listed == real && !writer.isLock(f.path) ? readStoredSync(f.path) : null;
        out.write('$listed=${stored is StoredBytes ? aiKeyHash(String.fromCharCodes(stored.bytes)) : '?'};');
      }
    }
    return out.toString();
  }

  Future<RemoteOutput> _status(_Asking asking, Map<String, Object?> args) async {
    final connectionId = asking.connectionId;
    const RequestAnswer unknown = (status: 'unknown', data: null);
    final id = requestId(connectionId, args['entry_id']! as String);
    final receipt = _store.state.asked[connectionId]?[id];
    if (_storage.kind != 'local') return _done(connectionId, status, unknown);
    final List<BinderFolder> read;
    final NotedLibrary library;
    try {
      (:read, :library) = await _library(asking);
    } on StorageUnavailable {
      return _done(connectionId, status, unknown);
    }
    // Where it was sent: the receipt says, or a line in a binder it may ask in.
    var page = receipt?.page, box = receipt?.box;
    if (receipt == null) {
      for (final g in _asked(asking).entries) {
        if (!_folderStands(g.value)) continue;
        final line = (await writer.read(_to.pathOf(g.value.folderId), g.key)).requests[id]?.request;
        if (line != null && line.connection == connectionId) (page, box) = (line.page, line.box);
      }
    }
    if (page == null || box == null) return _done(connectionId, status, unknown);
    // 1 to 4 first.
    final now = _look(asking, read, library, page, box);
    if (now == null || receipt != null && receipt.binderId != now.binder.id) return _done(connectionId, status, unknown);
    final at = (binderId: now.binder.id, page: page, box: box);
    final view = await writer.read(_to.pathOf(now.grant.folderId), now.binder.id);
    final result = view.resultOf(id), there = view.requests[id];
    final RequestAnswer answer;
    if (there != null && receipt != null && there.request.hash != receipt.hash) {
      // Another line has this id: what became of it says nothing of this one.
      answer = unknown;
    } else if (result != null) {
      writer.seen(connectionId, id, result);
      answer = result.isApplied
          ? (status: 'applied', data: {'revision': ?result.revision})
          : (status: 'rejected', data: {'why': ?result.why});
    } else if (there != null) {
      writer.seen(connectionId, id, null);
      answer = there.isConflicted ? (status: 'rejected', data: {'why': 'conflict'}) : (status: 'waiting', data: RequestWriter.waiting);
    } else if (receipt == null || receipt.isLanded || view.unreadable || view.setAside.isNotEmpty) {
      answer = unknown;
    } else {
      final month = view.months[receipt.file];
      answer = receipt.base == null || month != null && aiKeyHash(String.fromCharCodes(month.bytes)) == receipt.base
          ? (status: 'not_queued', data: 'It wasn\'t sent. Send the same request_change again.')
          : unknown;
    }
    return _done(connectionId, status, answer, at: at);
  }
}

// A call: the grants it was authenticated with, and what its key opens.
final class _Asking {
  _Asking(this.snapshot, this.opens);

  final GrantSnapshot snapshot;
  final bool Function({required String salt, required String hash}) opens;

  String get connectionId => snapshot.connection.id;
}

// A box that meets points 1 to 4.
final class _Box {
  _Box(this.grant, this.binder, this.folder, this.library, this.box, this.data);

  final RequestGrant grant;
  final Binder binder;
  final BinderFolder folder;
  final NotedLibrary library;
  final BoxRecord box;
  final Map<String, Object?> data;
}
