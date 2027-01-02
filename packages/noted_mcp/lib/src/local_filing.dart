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

  /// Test hook: called while the log is read without its lock, between the looks.
  void Function()? whileReading;

  /// Test hook: called with every answer made, before what it was made from is
  /// looked at for the last time.
  Future<void> Function()? beforeAnswer;

  /// Test seam: the identity of a folder that also holds a chosen binder.
  String? Function(String path) identityOf = folderIdentity;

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
    _Found? found;
    try {
      // The slow part, before anyone has to wait for the log.
      found = await _find(args['binder'] as String?, phrase);
    } on Object {
      // Looked for again below.
    }
    final writer = ClosedWriter(dataDir: _toolbox.dataDir, folders: const []);
    final hold = await writer.holdLog(within: lockWait);
    if (hold == null) return (status: await _unheld(entryId), data: logBusy);
    try {
      final _Held held;
      try {
        held = await _held(hold, found, args, entryId, label, phrase);
      } finally {
        try {
          await hold.release();
        } on FileSystemException {
          // The answer stands.
        }
      }
      await beforeAnswer?.call();
      final (:status, :data) = held.answer;
      if (_stands(held.basis)) return held.answer;
      // What became of an entry stays true. All else tells of a binder.
      if (status == InboxOutcome.filed.wire || status == InboxOutcome.alreadyFiled.wire) return (status: status, data: null);
      if (status == InboxOutcome.unknown.wire) return (status: status, data: data == InboxFiler.withdrawn ? data : lost);
      return (status: held.unsent, data: InboxFiler.withdrawn);
    } on Object {
      // It may have been written.
      return (status: InboxOutcome.unknown.wire, data: lost);
    }
  }

  DateTime _now() => (clock?.call() ?? DateTime.now()).toUtc();

  String get _logPath => '${_toolbox.dataDir.path}${Platform.pathSeparator}$aiMcpLogFileName';

  // The receipts Noted keeps beside the log while it shortens it, and after a stop
  // meanwhile; mostly there are none. Throws when the file can't be read.
  Future<List<int>> _beside() async {
    final file = File('$_logPath$inboxReceiptsFileSuffix');
    switch (await FileSystemEntity.type(file.path, followLinks: false)) {
      case FileSystemEntityType.notFound:
        return const [];
      case FileSystemEntityType.file:
        return file.readAsBytes();
      default:
        throw FileSystemException('Not a file', file.path);
    }
  }

  // Without the lock nothing is filed. Whether an earlier try may have landed is
  // in the log, if that can be read now.
  Future<String> _unheld(String entryId) async {
    final file = File(_logPath);
    try {
      // Not opened while this process holds it: on POSIX that would end the hold.
      final receipts = await ClosedWriter.readingLog(_toolbox.dataDir, () async {
        Future<List<int>> log() async => await file.exists() ? await file.readAsBytes() : const <int>[];
        // Noted may be shortening it: the log is the same around the look beside it,
        // but for lines added, or neither can be relied on.
        final first = await log();
        whileReading?.call();
        final beside = await _beside();
        final bytes = await log();
        if (bytes.length < first.length || !_same(bytes.sublist(0, first.length), first)) {
          throw FileSystemException('The access log changed', file.path);
        }
        return _Receipts.parse(bytes, beside, _now());
      }, within: Duration.zero);
      return (receipts.mayHold(entryId) ? InboxOutcome.unknown : InboxOutcome.notFiled).wire;
    } on Object {
      return InboxOutcome.unknown.wire;
    }
  }

  // How often a call is looked at anew while what it may do keeps changing.
  static const int _looks = 3;

  // The filing itself, under the hold: [found] was found before it.
  Future<_Held> _held(LogHold hold, _Found? found, Map<String, Object?> args, String entryId, String label, String? phrase) async {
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
    var to = found ?? await _find(args['binder'] as String?, phrase);
    for (var i = 0; i < _looks && !_stands(to.basis); i++) {
      to = await _find(args['binder'] as String?, phrase);
    }
    final _Receipts receipts;
    try {
      receipts = _Receipts.parse(hold.read(), await _beside(), _now());
    } on FileSystemException {
      final status = InboxOutcome.unknown.wire;
      return (answer: (status: status, data: logBusy), unsent: status, basis: to.basis);
    }
    String unsent() => (receipts.mayHold(entryId) ? InboxOutcome.unknown : InboxOutcome.notFiled).wire;
    _Held say(String status, Object? data) => (answer: (status: status, data: data), unsent: unsent(), basis: to.basis);

    if (to is! _Target) {
      final (:status, :data) = switch (to) {
        _Refused(:final answer) => answer,
        _Unclear(:final why) => (status: unsent(), data: why),
        _Target() => throw StateError('a target'),
      };
      return log(status, to.binder) ? say(status, data) : say(unsent(), logFull);
    }
    final binder = to.grant.binderId;
    if (receipts.unreadable.contains(entryId)) {
      log(InboxOutcome.unknown.wire, binder);
      return say(InboxOutcome.unknown.wire, receiptUnread);
    }
    // A filing is logged before it is sent: one that can't be isn't sent.
    if (!log('started', binder)) return say(unsent(), logFull);

    final request = InboxRequest(
      connectionId: localConnectionId,
      binderId: binder,
      folderId: to.grant.identity,
      revision: to.basis.revision!,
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
          if (!_stands(to.basis)) to = await _find(args['binder'] as String?, phrase);
          final now = to;
          if (now is _Unclear) return (place: null, why: now.why);
          if (now is! _Target ||
              now.grant.binderId != binder ||
              now.grant.identity != request.folderId ||
              now.adopted != request.adopted) {
            return (place: null, why: InboxFiler.withdrawn);
          }
          return (place: _LocalPlace(this, now, receipts), why: '');
        },
      );
    } on _NotKept {
      // Its write was not begun.
      answer = filer.unsent(request, logFull);
    }
    log(answer.outcome.wire, binder);
    return say(answer.outcome.wire, answer.why);
  }

  // Which chosen folder a call with [phrase] means by [name] (null: the only one
  // it may file to), looked up anew. A binder that isn't chosen, whose Reader code
  // is gone or that is hidden by its binding is as one that doesn't exist.
  Future<_Found> _find(String? name, String? phrase) async {
    final dir = _toolbox.dataDir;
    final sep = Platform.pathSeparator;
    // Read before what is decided by them.
    final files = <String, List<int>?>{for (final f in ['binders.json', aiAccessFileName]) '${dir.path}$sep$f': bytesNow('${dir.path}$sep$f')};
    final grants = await _grants.read();
    final view = await LocalView.of(grants, phrase, _keys);
    // Each binder file is read once, here: what is decided from it and what the
    // last check expects are the same bytes.
    final library = await NotedLibrary.load(dir, keepSources: true);
    final folders = await view.foldersOf(library);
    final access = _toolbox.quietAccess;
    final basis = _Basis(revision: view.revision, files: files, chosen: {for (final g in view.chosen) g.binderId});

    Future<_Reader> readerOf(LocalGrant grant) async => basis.readers[grant.readerAlias] ??= await _readerOf(grant.readerAlias);

    // Whether a chosen binder can't be told to be here or not, and whether one of
    // those may be filed to.
    var unclear = false, unclearInbox = false;
    if (view.chosen.isNotEmpty) {
      if (await access.storeUnreadable) return _Unclear(basis, storeUnreadableText);
      // None at all, and something that may list them couldn't be read.
      if (library.allAmbiguous && library.binders.isEmpty && library.unusableBinders.isEmpty) return _Unclear(basis, unreadable);
      final listed = [
        for (final u in library.unusableBinders) (path: u.path, binderId: u.binderId, usable: false),
        for (final l in library.binders) (path: l.path, binderId: l.binder!.id, usable: true),
      ];
      for (final l in listed) {
        final at = await normalizedPath(l.path);
        for (final g in view.chosen) {
          if (l.binderId != g.binderId && at != await normalizedPath(g.folderId)) continue;
          // One that can be read is another folder, unless that can't be told.
          if (l.usable && (l.binderId != g.binderId || folders.chosen.containsValue(g) || !_inDoubt(l.path, _folderOf(l.path)))) continue;
          final reader = await readerOf(g);
          if (reader.refusal == AiLinkCode.busy) return _Unclear(basis, storeUnreadableText);
          if (reader.refusal != null) continue;
          unclear = true;
          if (g.permission == LocalGrantPermission.readAndFile && !folders.readOnly.contains(l.path)) unclearInbox = true;
        }
      }
    }

    // Every listed folder, the chosen ones too, whatever became of their Reader.
    final others = {
      for (final l in library.binders) l.path: l.binder!.id,
      for (final u in library.unusableBinders) u.path: u.binderId,
    };
    for (final path in others.keys) {
      basis.others[path] = _holds(path, basis.chosen);
    }

    final open = <_Target>[];
    for (final MapEntry(key: path, value: grant) in folders.chosen.entries) {
      basis.folders[path] = grant.identity;
      final reader = await readerOf(grant);
      if (reader.refusal == AiLinkCode.busy) return _Unclear(basis, storeUnreadableText);
      if (reader.refusal != null || !(await access.homesOf(parseAiToken(reader.code!)!.id, library)).contains(path)) continue;
      final at = NotedLibrary.binderFilePath(path);
      final file = files[at] = library.sources!.files[at]!;
      final held = library.binders.firstWhere((l) => l.path == path);
      // Other folders that hold this binder. One folder can be reached by two paths.
      var hasCopy = false, mayHaveCopy = false;
      for (final MapEntry(key: other, value: wasId) in others.entries) {
        if (other == path) continue;
        final now = basis.others[other];
        if ((now?.binderId ?? wasId) != grant.binderId) continue;
        final folder = now == null ? _folderOf(other) : now.folder;
        if (folder == grant.identity) continue;
        if (_inDoubt(other, folder)) {
          mayHaveCopy = true;
        } else {
          hasCopy = true;
        }
      }
      open.add(
        _Target(
          basis,
          path: path,
          name: held.name,
          grant: grant,
          mayFile: grant.permission == LocalGrantPermission.readAndFile && !folders.readOnly.contains(path),
          hasCopy: hasCopy,
          mayHaveCopy: mayHaveCopy,
          adopted: held.binder!.inboxState.adopted,
          binderFile: file,
        ),
      );
    }

    final _Target to;
    if (name == null) {
      final writable = [
        for (final t in open)
          if (t.mayFile) t,
      ];
      if (unclearInbox) return _Unclear(basis, unreadableOther);
      if (writable.isEmpty) return _Refused(basis, 'no_filing_access');
      if (writable.length > 1) {
        return _Refused(basis, 'choose_binder', data: {'binders': [for (final t in writable) t.name]..sort()});
      }
      to = writable.single;
    } else {
      final named = [
        for (final t in open)
          if (t.name == name) t,
      ];
      if (named.isEmpty) return unclear ? _Unclear(basis, unreadable) : _Refused(basis, 'no_such_binder');
      if (named.length > 1) return _Refused(basis, 'ambiguous_binder');
      if (!named.single.mayFile) return _Refused(basis, 'read_only', binder: named.single.binder);
      to = named.single;
    }
    if (to.hasCopy) return _Refused(basis, 'ambiguous_binder', binder: to.binder);
    return to.mayHaveCopy ? _Unclear(basis, unreadable) : to;
  }

  // The Reader code saved under [name], and why it gives nothing now (null: it does).
  Future<_Reader> _readerOf(String name) async {
    final code = await _aliases.resolve(name);
    if (code == null) return (code: null, expires: null, refusal: AiLinkCode.badCode);
    final (:refusal, :expires) = await _toolbox.quietAccess.readCheck(code);
    return (code: code, expires: expires, refusal: refusal ?? (_isOver(expires) ? AiLinkCode.expired : null));
  }

  bool _isOver(DateTime? expires) => expires != null && !_now().isBefore(expires);

  // The identity of the folder at [path], a link on the way followed; null when it
  // can't be told.
  String? _folderOf(String path) {
    if (identityOf(path) case final own?) return own;
    try {
      return identityOf(Directory(path).resolveSymbolicLinksSync());
    } on FileSystemException {
      return null;
    }
  }

  // Whether [folder], the identity of the folder at [path], leaves open which
  // folder it is. One on a volume without identities is none that was chosen.
  static bool _inDoubt(String path, String? folder) =>
      folder == null && Directory(path).existsSync() && publicationStamp(NotedLibrary.binderFilePath(path)) != noStampsHere;

  // Which of the [chosen] binders the folder at [path] holds now, and which folder
  // that is; null for any other and for one that can't be read.
  _Holds? _holds(String path, Set<String> chosen) {
    final id = NotedLibrary.binderOf(bytesNow(NotedLibrary.binderFilePath(path)))?.id;
    return id == null || !chosen.contains(id) ? null : (binderId: id, folder: _folderOf(path));
  }

  static bool _same(List<int>? a, List<int>? b) {
    if (a == null || b == null) return a == null && b == null;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  // Whether everything a call was found to be allowed by still holds, in one step:
  // asked right before each commit and before each answer that tells of a binder.
  // The bindings, their fallbacks and the permissions are the grants' revision;
  // the phrase is the call's own.
  bool _stands(_Basis basis) =>
      _grants.revisionNow() == basis.revision &&
      basis.folders.entries.every((e) => isFolderOfIdentity(e.key, e.value)) &&
      basis.files.entries.every((e) => _same(bytesNow(e.key), e.value)) &&
      basis.readers.entries.every((e) => _aliases.codeNow(e.key) == e.value.code && (e.value.refusal != null || !_isOver(e.value.expires))) &&
      basis.others.entries.every((e) => _holds(e.key, basis.chosen) == e.value);
}

// A Reader code by its saved name: the code (null: none), when it ends, and why
// it gives nothing.
typedef _Reader = ({String? code, DateTime? expires, AiLinkCode? refusal});

// The chosen binder a listed folder holds, and the folder's identity.
typedef _Holds = ({String binderId, String? folder});

// An answer with what it was made from, and the status if that no longer holds.
typedef _Held = ({InboxAnswer answer, String unsent, _Basis basis});

// What was read to find out what a call may do ([LocalFiling._stands]).
final class _Basis {
  _Basis({required this.revision, required this.files, required this.chosen});

  // Of the grants; null: none.
  final String? revision;

  // The list of folders, the codes and the chosen binders' files by path, with
  // what they held (null: not there).
  final Map<String, List<int>?> files;

  // The ids of the binders the grants give this call.
  final Set<String> chosen;

  // The chosen folders by path, with their identity.
  final Map<String, String> folders = {};

  // By saved name.
  final Map<String, _Reader> readers = {};

  // Every listed binder folder by path, also one that couldn't be read.
  final Map<String, _Holds?> others = {};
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
  const _Found(this.basis);

  final _Basis basis;

  /// The binder's id for the log.
  String get binder => '-';
}

// No binder to file to, whatever the entry.
final class _Refused extends _Found {
  const _Refused(super.basis, this.status, {this.data, this.binder = '-'});

  final String status;
  final Object? data;

  @override
  final String binder;

  InboxAnswer get answer => (status: status, data: data);
}

// Something can't be read now.
final class _Unclear extends _Found {
  const _Unclear(super.basis, this.why);

  final String why;
}

final class _Target extends _Found {
  const _Target(
    super.basis, {
    required this.path,
    required this.name,
    required this.grant,
    required this.mayFile,
    required this.hasCopy,
    required this.mayHaveCopy,
    required this.adopted,
    required this.binderFile,
  });

  final String path;
  final String name;
  final LocalGrant grant;
  final bool mayFile;

  // Whether another listed folder holds the binder, or that can't be told.
  final bool hasCopy;
  final bool mayHaveCopy;
  final bool adopted;
  final List<int> binderFile;

  @override
  String get binder => grant.binderId;
}

// One binder's `Inbox.md` in its folder, for one try.
final class _LocalPlace implements InboxPlace {
  _LocalPlace(this._filing, this._to, this._receipts)
    : _writer = _filing.makeWriter(_filing._toolbox.dataDir, [_to.path])
        ..isGranted = ((folder) => isFolderOfIdentity(folder, _to.grant.identity));

  final LocalFiling _filing;
  final _Target _to;
  final _Receipts _receipts;
  final ClosedWriter _writer;

  // How often a file whose identity can't be had is looked at, and the time between.
  static const int _stampTries = 5;
  static const Duration _stampWait = Duration(milliseconds: 50);

  String get _path => '${_to.path}${Platform.pathSeparator}$inboxFileName';

  @override
  bool mayGo() => _filing._stands(_to.basis);

  @override
  Future<InboxLook> look() async {
    try {
      final names = await ClosedWriter.inboxNames(_to.path);
      if (names.isMissing) {
        if (hasStub(_path)) return const InboxUnread(LocalFiling.notDownloaded);
        if (names.asides.isEmpty) return const InboxAbsent();
        // What was in the inbox that is gone can't be told from an older file, whether
        // this server or the user puts it back.
        if (!_receipts.lose(_to.binder)) return const InboxUnread(LocalFiling.logFull);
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
      for (var i = 0; i < _stampTries; i++) {
        if (i > 0) await Future<void>.delayed(_stampWait);
        final before = stampOf(_path);
        if (before == null) continue;
        final bytes = await file.readAsBytes();
        final after = stampOf(_path);
        if (after == null) continue;
        if (after != before) return const InboxUnread(null);
        // In the chosen folder, not in one put in its place.
        if (!isFolderOfIdentity(_to.path, _to.grant.identity)) break;
        return InboxSeen((bytes: bytes, version: _versionOf(before, bytes)));
      }
      return const InboxUnread(LocalFiling.unreadable);
    } on FileSystemException {
      return InboxUnread(await Directory(_to.path).exists() && !await File(_path).exists() ? null : LocalFiling.unreadable);
    }
  }

  // Never the same for later contents: which file it is and when it was written,
  // with what it holds. Where the volume doesn't say, no two looks agree, and an
  // entry whose fate isn't known is looked for but not sent again.
  static String _versionOf(Object stamp, Uint8List bytes) =>
      stamp == noStampsHere ? 'once ${newId()}' : aiKeyHash('$stamp\n${latin1.decode(bytes)}');

  @override
  Future<String?> make(Uint8List header) async => switch (await _writer.createInbox(_to.path, header, mayCommit: mayGo)) {
    // Taken or withdrawn: the next try looks.
    // Not confirmed: the next try sees whether it is there.
    PageCreate.done || PageCreate.taken || PageCreate.busy || PageCreate.unconfirmed => null,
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

/// The receipts in the access log and beside it, for the one filing that holds
/// the log.
final class _Receipts implements InboxReceipts {
  _Receipts._(this._rows, this.unreadable);

  factory _Receipts.parse(List<int> log, List<int> beside, DateTime now) {
    final (:rows, :unreadable) = parseInboxReceipts(
      utf8.decode(log, allowMalformed: true),
      beside: utf8.decode(beside, allowMalformed: true),
    );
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

  // The time of a new row of [entry]: never before that of its last one, also when
  // the clock was set back: between the log and the file beside it the time decides.
  DateTime _timeOf(String entry) {
    final time = now(), last = _rows[entry]?.time;
    return last != null && last.isAfter(time) ? last : time;
  }

  /// Whether an earlier call with [entry] may have put its entry in an inbox.
  bool mayHold(String entry) =>
      unreadable.contains(entry) || (_rows[entry]?.state ?? AiEntryState.voided) != AiEntryState.voided;

  // The version of an entry that may have been in an inbox that is gone: no file
  // has it, so the entry is looked for and never sent again.
  static const String _lost = 'lost ';

  /// Notes that the inbox of [binder] is gone, for every entry that may have been
  /// in it. False when that can't be written.
  bool lose(String binder) {
    for (final row in [..._rows.values]) {
      if (row.binder != binder || row.isFinished || row.version.startsWith(_lost)) continue;
      final lost = InboxReceiptRow(
        time: _timeOf(row.entry),
        connection: row.connection,
        binder: row.binder,
        folder: row.folder,
        entry: row.entry,
        content: row.content,
        made: row.made,
        label: row.label,
        eol: row.eol,
        version: '$_lost${newId()}',
        state: row.state,
      );
      if (!append(lost)) return false;
      _rows[row.entry] = lost;
    }
    return true;
  }

  // Whether [row] is of this binder in a folder another one took the place of.
  bool _isMoved(InboxReceiptRow row) => row.binder == request.binderId && row.folder != request.folderId;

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

  // The folder now chosen for a binder may be a copy of the one an entry was filed
  // to: whether the entry is in it is what its inbox shows.
  InboxReceipt _receipt(InboxReceiptRow row, Uint8List entry) {
    final moved = _isMoved(row);
    return InboxReceipt(
      binderId: row.binder,
      folderId: moved ? request.folderId : row.folder,
      content: row.content,
      entry: entry,
      version: moved ? '$_lost${row.folder}' : row.version,
      progress: switch (row.state) {
        AiEntryState.voided => InboxProgress.refused,
        AiEntryState.landed when !moved => InboxProgress.landed,
        _ => InboxProgress.pending,
      },
    );
  }

  @override
  void keep(String connectionId, String entryId, InboxReceipt receipt) {
    final (:made, :label, :eol) = _partsOf(receipt.entry);
    final row = InboxReceiptRow(
      time: _timeOf(entryId),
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
