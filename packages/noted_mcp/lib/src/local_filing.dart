// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:noted_core/noted_core_read.dart';
// ignore: implementation_imports
import 'package:noted_core/src/model/ids.dart' show newId;
// ignore: implementation_imports
import 'package:noted_core/src/storage/dataless.dart' show hasStub, isDataless;
// ignore: implementation_imports
import 'package:noted_core/src/storage/drop_verified.dart' show noStampsHere;
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show folderIdentity, isFolderOfIdentity, publicationStamp;

import 'alias_reader.dart';
import 'closed_access.dart' show storeUnreadableText;
import 'closed_writer.dart';
import 'inbox_append.dart';
import 'inbox_filing.dart';
import 'library.dart';
import 'local_grant_reader.dart';
import 'local_view.dart';
import 'project_keys.dart';
import 'running_probe.dart' show LockIdentity;
import 'toolbox.dart';

/// Files entries to the `Inbox.md` of a binder the user chose for this
/// computer's AI apps, whether or not Noted runs (0294): Noted doesn't write that
/// file after making it.
///
/// One filing runs at a time on this computer. It holds the access log from
/// reading the receipts, which are lines of it, to its last row.
final class LocalFiling {
  LocalFiling(this._grants, this._aliases, this._keys, this._toolbox);

  final LocalGrantReader _grants;
  final AliasReader _aliases;
  final ProjectKeys _keys;
  final NotedToolbox _toolbox;

  /// Test seam: the clock (default: the real one).
  DateTime Function()? clock;

  /// Test seam: how long a call waits for the log, whoever uses it.
  Duration lockWait = const Duration(seconds: 5);

  /// Test seam: makes the writer of one folder.
  ClosedWriter Function(Directory dataDir, List<String> folders) makeWriter = (dataDir, folders) =>
      ClosedWriter(dataDir: dataDir, folders: folders);

  /// Test seam: how a line gets into the log that is held; false when it
  /// couldn't.
  bool Function(LogHold hold, String line) writeLine = (hold, line) => hold.append(line);

  /// Test hook: called with the number of each try, before it looks at the grants.
  Future<void> Function(int attempt)? beforeTry;

  /// Test hook: called after each receipt is on the disk, with its state.
  void Function(AiEntryState state)? afterReceipt;

  static const String logBusy = 'Noted or another AI app is using this computer\'s access log. Call again with the same entry_id.';
  static const String logFull = 'This server can\'t write its access log, so it files nothing. Call again later with the same entry_id.';
  static const String receiptUnread =
      'An earlier call with this entry_id was made by a newer version of Noted. Ask the user to look in the inbox before anything is filed again.';
  static const String unreadable = 'The binder\'s folder can\'t be read now. Call again later with the same entry_id.';
  static const String unreadableOther =
      'A chosen binder can\'t be read now, so it can\'t be told which one is meant. Name the binder, or call again later with the same entry_id.';
  static const String notDownloaded = 'The binder\'s inbox isn\'t downloaded to this computer. The user has to download it first.';
  static const String asides =
      'Earlier changes of the inbox were interrupted: there is no Inbox.md, but more than one file named Inbox-NOTED-MCP-... '
      'The user has to look in the binder\'s folder and rename the right one to Inbox.md.';
  static const String cantWrite = 'The binder\'s inbox can\'t be written now: the file or its folder may be read-only or in use.';
  static const String lost = 'It can\'t be told whether the entry was added. Call again with the same entry_id.';

  /// The tool's answer to checked arguments, for an app named [label], with the
  /// project phrase [phrase]. Never throws.
  Future<InboxAnswer> file(Map<String, Object?> args, {required String label, String? phrase}) async {
    final entryId = args['entry_id']! as String;
    final writer = ClosedWriter(dataDir: _toolbox.dataDir, folders: const []);
    final hold = await writer.holdLog(within: lockWait);
    if (hold == null) return (status: await _unheld(entryId), data: logBusy);
    try {
      return await _held(hold, args, entryId, label, phrase);
    } on Object {
      // It may have been written.
      return (status: InboxOutcome.unknown.wire, data: lost);
    } finally {
      try {
        await hold.release();
      } on FileSystemException {
        // The answer stands.
      }
    }
  }

  DateTime _now() => (clock?.call() ?? DateTime.now()).toUtc();

  // Without the lock nothing is filed. Whether an earlier try may have landed is
  // in the log, if that can be read now.
  Future<String> _unheld(String entryId) async {
    final file = File('${_toolbox.dataDir.path}${Platform.pathSeparator}$aiMcpLogFileName');
    try {
      // Not opened while this process holds it: on POSIX that would end the hold.
      final bytes = await ClosedWriter.readingLog(
        _toolbox.dataDir,
        () async => await file.exists() ? await file.readAsBytes() : const <int>[],
        within: Duration.zero,
      );
      final receipts = _Receipts.parse(bytes, _now());
      return (receipts.mayHold(entryId) ? InboxOutcome.unknown : InboxOutcome.notFiled).wire;
    } on Object {
      return InboxOutcome.unknown.wire;
    }
  }

  Future<InboxAnswer> _held(LogHold hold, Map<String, Object?> args, String entryId, String label, String? phrase) async {
    bool log(String result, String binder) => writeLine(
      hold,
      AiMcpLogEntry(
        time: _now(),
        code: localConnectionId,
        target: AiCodeTarget.binder(binder),
        op: 'file_to_inbox',
        result: result,
      ).encode(),
    );
    final _Receipts receipts;
    try {
      receipts = _Receipts.parse(hold.read(), _now());
    } on FileSystemException {
      return (status: InboxOutcome.unknown.wire, data: logBusy);
    }
    InboxAnswer unsent(String why) =>
        (status: (receipts.mayHold(entryId) ? InboxOutcome.unknown : InboxOutcome.notFiled).wire, data: why);

    final to = await _find(args['binder'] as String?, phrase);
    if (to is! _Target) {
      final answer = to is _Unclear ? unsent(to.why) : (to as _Refused).answer;
      return log(answer.status, to.binder) ? answer : unsent(logFull);
    }
    final binder = to.grant.binderId;
    if (receipts.unreadable.contains(entryId)) {
      log(InboxOutcome.unknown.wire, binder);
      return (status: InboxOutcome.unknown.wire, data: receiptUnread);
    }
    // A filing is logged before it is sent: one that can't be isn't sent.
    if (!log('started', binder)) return unsent(logFull);

    final request = InboxRequest(
      connectionId: localConnectionId,
      binderId: binder,
      folderId: to.grant.identity,
      revision: to.revision,
      entryId: entryId,
      label: label,
      text: args['text']! as String,
      title: args['title'] as String?,
      adopted: to.adopted,
      binderFile: to.binderFile,
    );
    receipts
      ..request = request
      ..append = (row) {
        if (!writeLine(hold, row.encode())) return false;
        afterReceipt?.call(row.state);
        return true;
      }
      ..now = _now;
    final filer = InboxFiler(receipts: receipts, now: _now, lost: lost);
    var attempt = 0;
    FilingAnswer answer;
    try {
      answer = await filer.file(
        request,
        placeNow: () async {
          await beforeTry?.call(attempt++);
          final now = await _find(args['binder'] as String?, phrase);
          if (now is _Unclear) return (place: null, why: now.why);
          if (now is! _Target ||
              now.grant.binderId != binder ||
              now.grant.identity != request.folderId ||
              now.adopted != request.adopted) {
            return (place: null, why: InboxFiler.withdrawn);
          }
          return (place: _LocalPlace(this, now), why: '');
        },
      );
    } on _NotKept {
      // Its write was not begun.
      answer = filer.unsent(request, logFull);
    }
    log(answer.outcome.wire, binder);
    return (status: answer.outcome.wire, data: answer.why);
  }

  // Which chosen folder a call with [phrase] means by [name] (null: the only one
  // it may file to), looked up anew. A binder that isn't chosen, whose Reader code
  // is gone or that is hidden by its binding is as one that doesn't exist.
  Future<_Found> _find(String? name, String? phrase) async {
    final dir = _toolbox.dataDir;
    final sep = Platform.pathSeparator;
    // Read before what is decided by them, and compared again before a commit.
    final watched = {for (final f in ['binders.json', aiAccessFileName]) '${dir.path}$sep$f': _bytesNow('${dir.path}$sep$f')};
    final grants = await _grants.read();
    final view = await LocalView.of(grants, phrase, _keys);
    final library = await NotedLibrary.load(dir);
    final folders = await view.foldersOf(library);
    final access = _toolbox.quietAccess;

    // A chosen folder that is listed and whose binder file can't be used now, and
    // whether one of those may be filed to.
    var unclear = false, unclearInbox = false;
    if (view.chosen.isNotEmpty) {
      if (await access.storeUnreadable) return const _Unclear(storeUnreadableText);
      // None at all, and something that may list them couldn't be read.
      if (library.allAmbiguous && library.binders.isEmpty && library.unusableBinders.isEmpty) return const _Unclear(unreadable);
      for (final u in library.unusableBinders) {
        final at = await normalizedPath(u.path);
        for (final g in view.chosen) {
          if (u.binderId != g.binderId && at != await normalizedPath(g.folderId)) continue;
          unclear = true;
          if (g.permission == LocalGrantPermission.readAndFile) unclearInbox = true;
        }
      }
    }

    final open = <_Target>[];
    for (final MapEntry(key: path, value: grant) in folders.chosen.entries) {
      final code = await _aliases.resolve(grant.readerAlias);
      final id = code == null ? null : parseAiToken(code)?.id;
      if (code == null || id == null) continue;
      final refusal = await access.readRefusal(code);
      if (refusal == AiLinkCode.busy) return const _Unclear(storeUnreadableText);
      if (refusal != null || !(await access.homesOf(id, library)).contains(path)) continue;
      final binder = library.binders.firstWhere((l) => l.path == path);
      final file = _bytesNow(NotedLibrary.binderFilePath(path));
      final read = NotedLibrary.binderOf(file);
      if (file == null || read == null || read.id != grant.binderId) return const _Unclear(unreadable);
      // Other folders that hold this binder. One folder can be reached by two paths.
      var copies = library.unusableBinders.where((u) => u.binderId == grant.binderId && folderIdentity(u.path) != grant.identity).length;
      final others = <String>[];
      for (final l in library.binders) {
        if (l.path == path || folderIdentity(l.path) == grant.identity) continue;
        others.add(l.path);
        if (l.binder!.id == grant.binderId) copies++;
      }
      open.add(
        _Target(
          path: path,
          name: binder.name,
          grant: grant,
          mayFile: grant.permission == LocalGrantPermission.readAndFile && !folders.readOnly.contains(path),
          hasCopy: copies > 0,
          adopted: read.inboxState.adopted,
          binderFile: file,
          revision: view.revision!,
          watched: watched,
          others: others,
        ),
      );
    }

    final _Target to;
    if (name == null) {
      final writable = [
        for (final t in open)
          if (t.mayFile) t,
      ];
      if (unclearInbox) return const _Unclear(unreadableOther);
      if (writable.isEmpty) return const _Refused('no_filing_access');
      if (writable.length > 1) {
        return _Refused('choose_binder', data: {'binders': [for (final t in writable) t.name]..sort()});
      }
      to = writable.single;
    } else {
      final named = [
        for (final t in open)
          if (t.name == name) t,
      ];
      if (named.isEmpty) return unclear ? const _Unclear(unreadable) : const _Refused('no_such_binder');
      if (named.length > 1) return const _Refused('ambiguous_binder');
      if (!named.single.mayFile) return _Refused('read_only', binder: named.single.binder);
      to = named.single;
    }
    return to.hasCopy ? _Refused('ambiguous_binder', binder: to.binder) : to;
  }

  // A file's bytes in one step; null when it isn't there, isn't downloaded or
  // can't be read.
  static Uint8List? _bytesNow(String path) {
    try {
      return isDataless(path) ? null : File(path).readAsBytesSync();
    } on FileSystemException {
      return null;
    }
  }

  static bool _same(List<int>? a, List<int>? b) {
    if (a == null || b == null) return a == null && b == null;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // Whether everything [to] was found by still holds, asked in the step of a
  // commit: the grants, the folder, the binder file, the codes, and that no other
  // listed folder holds the binder.
  bool _stands(_Target to) =>
      _grants.revisionNow() == to.revision &&
      isFolderOfIdentity(to.path, to.grant.identity) &&
      _same(_bytesNow(NotedLibrary.binderFilePath(to.path)), to.binderFile) &&
      to.watched.entries.every((e) => _same(_bytesNow(e.key), e.value)) &&
      to.others.every((p) => NotedLibrary.binderOf(_bytesNow(NotedLibrary.binderFilePath(p)))?.id != to.grant.binderId);
}

/// The label of an entry whose app gives no name.
const String fallbackInboxLabel = 'Local AI';

/// The label of the entries an MCP client named [name] files: one line of plain
/// text.
String inboxLabel(String name) {
  final clean = StringBuffer();
  var length = 0;
  for (final rune in name.runes) {
    // A line break or another control, and half of a character.
    final gap = rune < 0x20 || rune >= 0x7F && rune <= 0x9F || rune == 0x2028 || rune == 0x2029;
    if (rune >= 0xD800 && rune <= 0xDFFF) continue;
    length += rune > 0xFFFF ? 2 : 1;
    if (length > aiLinkMaxAppLength) break;
    clean.writeCharCode(gap ? 0x20 : rune);
  }
  final label = clean.toString().trim();
  return label.isEmpty ? fallbackInboxLabel : label;
}

/// What `file_to_inbox` answers: its status and what goes with it.
typedef InboxAnswer = ({String status, Object? data});

// What a call's binder was found to be.
sealed class _Found {
  const _Found();

  /// The binder's id for the log.
  String get binder => '-';
}

// No binder to file to, whatever the entry.
final class _Refused extends _Found {
  const _Refused(this.status, {this.data, this.binder = '-'});

  final String status;
  final Object? data;

  @override
  final String binder;

  InboxAnswer get answer => (status: status, data: data);
}

// Something can't be read now.
final class _Unclear extends _Found {
  const _Unclear(this.why);

  final String why;
}

final class _Target extends _Found {
  const _Target({
    required this.path,
    required this.name,
    required this.grant,
    required this.mayFile,
    required this.hasCopy,
    required this.adopted,
    required this.binderFile,
    required this.revision,
    required this.watched,
    required this.others,
  });

  final String path;
  final String name;
  final LocalGrant grant;
  final bool mayFile;
  final bool hasCopy;
  final bool adopted;
  final Uint8List binderFile;
  final String revision;

  // Files by path, with what they held (null: not there).
  final Map<String, Uint8List?> watched;

  // The other listed binder folders.
  final List<String> others;

  @override
  String get binder => grant.binderId;
}

// One binder's `Inbox.md` in its folder, for one try.
final class _LocalPlace implements InboxPlace {
  _LocalPlace(this._filing, this._to) : _writer = _filing.makeWriter(_filing._toolbox.dataDir, [_to.path]);

  final LocalFiling _filing;
  final _Target _to;
  final ClosedWriter _writer;

  String get _path => '${_to.path}${Platform.pathSeparator}$inboxFileName';

  @override
  bool mayGo() => _filing._stands(_to);

  @override
  Future<InboxLook> look() async {
    try {
      final names = await ClosedWriter.inboxNames(_to.path);
      if (names.isMissing) {
        if (hasStub(_path)) return const InboxUnread(LocalFiling.notDownloaded);
        if (names.asides.isEmpty) return const InboxAbsent();
        if (names.asides.length > 1) return const InboxUnread(LocalFiling.asides);
        // A filer ended between its two steps: its file first.
        await _writer.restoreInbox(_to.path, mayCommit: mayGo);
        return const InboxUnread(null);
      }
      if (!names.isExact) return const InboxUnfit(InboxFiler.otherCase);
      if (await FileSystemEntity.type(_path, followLinks: false) != FileSystemEntityType.file) return const InboxUnfit(InboxFiler.notAFile);
      if (isDataless(_path)) return const InboxUnread(LocalFiling.notDownloaded);
      if (await (await LockIdentity.of(_filing._toolbox.dataDir)).isLock(_path)) return const InboxUnfit(InboxFiler.notAFile);
      final file = File(_path);
      if (await file.length() > inboxFileMaxBytes) return const InboxUnfit(InboxFiler.tooLarge);
      final stampOf = _writer.stampOf ?? publicationStamp;
      final before = stampOf(_path);
      final bytes = await file.readAsBytes();
      if (stampOf(_path) != before) return const InboxUnread(null);
      return InboxSeen((bytes: bytes, version: _versionOf(before, bytes)));
    } on FileSystemException {
      return InboxUnread(await Directory(_to.path).exists() && !await File(_path).exists() ? null : LocalFiling.unreadable);
    }
  }

  // Never the same for later contents: which file it is and when it was written,
  // with what it holds. Where the volume doesn't say, no two looks agree, and an
  // entry whose fate isn't known is looked for but not sent again.
  static String _versionOf(Object? stamp, Uint8List bytes) =>
      stamp == null || stamp == noStampsHere ? 'once ${newId()}' : aiKeyHash('$stamp\n${latin1.decode(bytes)}');

  @override
  Future<String?> make(Uint8List header) async => switch (await _writer.createInbox(_to.path, header, mayCommit: mayGo)) {
    // Taken or withdrawn: the next try looks.
    PageCreate.done || PageCreate.taken || PageCreate.busy => null,
    PageCreate.refused => LocalFiling.cantWrite,
  };

  @override
  Future<({InboxSent sent, String? why})> replace(InboxSeen found, Uint8List bytes) async =>
      switch (await _writer.replaceInbox(_to.path, expected: found.contents.bytes, text: bytes, mayCommit: mayGo)) {
        // Not confirmed: whether it landed is what the file shows.
        PageReplace.done || PageReplace.unconfirmed => (sent: InboxSent.landed, why: null),
        PageReplace.changed || PageReplace.busy => (sent: InboxSent.not, why: null),
        PageReplace.refused => (sent: InboxSent.not, why: LocalFiling.cantWrite),
      };
}

// A receipt that isn't on the disk: its write isn't begun.
final class _NotKept implements Exception {
  const _NotKept();
}

/// The receipts in the access log, for the one filing that holds it.
final class _Receipts implements InboxReceipts {
  _Receipts._(this._rows, this.unreadable);

  factory _Receipts.parse(List<int> log, DateTime now) {
    final (:rows, :unreadable) = parseInboxReceipts(utf8.decode(log, allowMalformed: true));
    return _Receipts._(
      {
        for (final MapEntry(key: (connection, entry), value: row) in rows.entries)
          if (connection == localConnectionId && row.counts(now)) entry: row,
      },
      {
        for (final (connection, entry) in unreadable)
          if (connection == localConnectionId) entry,
      },
    );
  }

  final Map<String, InboxReceiptRow> _rows;

  /// The entries with a receipt this build can't read.
  final Set<String> unreadable;

  /// The filing these are for, how a row gets on the disk, and the clock.
  late final InboxRequest request;
  late final bool Function(InboxReceiptRow row) append;
  late final DateTime Function() now;

  /// Whether an earlier call with [entry] may have put its entry in an inbox.
  bool mayHold(String entry) =>
      unreadable.contains(entry) || (_rows[entry]?.state ?? AiEntryState.voided) != AiEntryState.voided;

  @override
  InboxReceipt? of(String connectionId, String entryId) {
    final row = _rows[entryId];
    if (row == null) return null;
    // The bytes that were sent, from this call's own text when it is the same.
    final sent = row.content == inboxContentHash(request) ? _entryOf(row) : null;
    return _receipt(row, sent ?? _heading(row));
  }

  @override
  Iterable<InboxReceipt> others(String connectionId, String entryId) => [
    for (final row in _rows.values)
      if (row.entry != entryId) _receipt(row, _heading(row)),
  ];

  Uint8List? _entryOf(InboxReceiptRow row) =>
      inboxEntryBytes(time: row.made, label: row.label, text: request.text, title: request.title, eol: row.eol);

  // The heading alone, all that is known of an entry without its text.
  static Uint8List _heading(InboxReceiptRow row) =>
      utf8.encode('## ${row.made.toIso8601String()}${row.label.isEmpty ? '' : ' · ${row.label}'}\n');

  static InboxReceipt _receipt(InboxReceiptRow row, Uint8List entry) => InboxReceipt(
    binderId: row.binder,
    folderId: row.folder,
    content: row.content,
    entry: entry,
    version: row.version,
    progress: switch (row.state) {
      AiEntryState.landed => InboxProgress.landed,
      AiEntryState.voided => InboxProgress.refused,
      _ => InboxProgress.pending,
    },
  );

  @override
  void keep(String connectionId, String entryId, InboxReceipt receipt) {
    final (:made, :label, :eol) = _partsOf(receipt.entry);
    final row = InboxReceiptRow(
      time: now(),
      connection: connectionId,
      binder: receipt.binderId,
      folder: receipt.folderId,
      entry: entryId,
      content: receipt.content,
      made: made,
      label: label,
      eol: eol,
      version: receipt.version,
      state: switch (receipt.progress) {
        InboxProgress.pending => AiEntryState.started,
        InboxProgress.landed => AiEntryState.landed,
        InboxProgress.refused => AiEntryState.voided,
      },
    );
    // Later the entry is worked out from the row alone.
    final again = _entryOf(row);
    if (again == null || !LocalFiling._same(again, receipt.entry)) throw const _NotKept();
    if (!append(row)) {
      // How a write ended may stay unsaid: the receipt then says it may have landed.
      if (receipt.progress == InboxProgress.pending) throw const _NotKept();
      return;
    }
    _rows[entryId] = row;
  }

  // The time and label in an entry's heading, and its line ending.
  static ({DateTime made, String label, String eol}) _partsOf(Uint8List entry) {
    final text = utf8.decode(entry);
    final end = text.indexOf(RegExp('[\r\n]'));
    final heading = text.substring(3, end), cut = heading.indexOf(' ');
    return (
      made: DateTime.parse(cut < 0 ? heading : heading.substring(0, cut)),
      label: cut < 0 ? '' : heading.substring(cut + 3),
      eol: text.startsWith('\r\n', end) ? '\r\n' : text[end],
    );
  }
}
