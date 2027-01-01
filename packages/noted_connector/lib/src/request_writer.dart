// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:noted_core/noted_core_read.dart';
// ignore: implementation_imports
import 'package:noted_core/src/merge/conflict_copy.dart' show conflictCopyName;
// ignore: implementation_imports
import 'package:noted_core/src/model/ids.dart' show newId;
// ignore: implementation_imports
import 'package:noted_core/src/storage/dataless.dart' show hasStub, isDataless, stubTargetName;
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show isFolderOfIdentity;
// ignore: implementation_imports
import 'package:noted_core/src/storage/replace_if_unchanged.dart';
// ignore: implementation_imports
import 'package:noted_core/src/storage/stored_read.dart' show StoredBytes, StoredFailed, StoredMissing, readStored;
import 'package:noted_mcp/noted_mcp.dart' show LockClass, LockGate, LockIdentity;

import 'storage.dart';

// The one library of the connector that writes outside its data folder (0283):
// a month's queue file of change requests in a binder folder, and the temporary,
// set-aside and copy names that go with it. It never writes a page, a binder
// file, `Inbox.md` or a results file.

/// What a request's tool answers.
typedef RequestAnswer = ({String status, Object? data});

/// What the connector keeps of a request it sends, by connection and request id,
/// on the disk before anything is sent. Never the content.
final class RequestReceipt {
  const RequestReceipt({
    required this.binderId,
    required this.folderId,
    required this.page,
    required this.box,
    required this.hash,
    required this.at,
    required this.label,
    this.file,
    this.base,
    this.isLanded = false,
    this.done,
  });

  final String binderId;
  final String folderId;
  final String page;
  final String box;

  /// [requestHash] of what was asked for.
  final String hash;

  /// The line's time and label: a retry builds the same line from them.
  final String at;
  final String label;

  /// The month's file a publication was about to replace, and the hash of its
  /// bytes. Null before that, and where it is known not to have happened.
  final String? file;
  final String? base;

  /// Whether the line was seen in the file.
  final bool isLanded;

  /// When a result for it was first seen, in milliseconds since the epoch; null
  /// while it is unfinished.
  final int? done;

  RequestReceipt replacing(String? file, String? base) =>
      RequestReceipt(binderId: binderId, folderId: folderId, page: page, box: box, hash: hash, at: at, label: label, file: file, base: base);

  RequestReceipt landed([int? done]) =>
      RequestReceipt(binderId: binderId, folderId: folderId, page: page, box: box, hash: hash, at: at, label: label, isLanded: true, done: done);
}

/// The receipts, which outlast a restart.
abstract interface class RequestReceipts {
  RequestReceipt? of(String connectionId, String requestId);

  /// Keeps [receipt]; it is on the disk when this returns. Throws when it can't
  /// be kept.
  void keep(String connectionId, String requestId, RequestReceipt receipt);
}

/// What section 2 says of a request, on files read now: why it may not be sent,
/// or what is asked again before a write, and in the same uninterrupted step as a
/// publication ([RequestCheck.unchanged] reads the files again: only there).
typedef RequestCheck = ({RequestAnswer? refusal, bool Function() stands, bool Function() unchanged});

/// One request to send.
final class RequestOrder {
  const RequestOrder({
    required this.connectionId,
    required this.requestId,
    required this.binderId,
    required this.folderId,
    required this.identity,
    required this.page,
    required this.box,
    required this.hash,
    required this.label,
    required this.line,
    required this.check,
  });

  final String connectionId;
  final String requestId;
  final String binderId;
  final String folderId;

  /// The identity the allowed folder had when it was allowed.
  final String identity;
  final String page;
  final String box;
  final String hash;

  /// The connection's name now.
  final String label;

  /// The request as a line with this time and label.
  final ChangeRequest Function(String at, String label) line;
  final Future<RequestCheck> Function() check;
}

/// The queue files of a folder, as read at one time.
final class QueueView {
  QueueView._(this.requests, this.results, this.months, this.setAside, this.leftovers, this.unreadable, this.unjudged, {this.isHeld = false});

  final Map<String, QueuedRequest> requests;
  final Map<String, RequestResult> results;

  /// The month files that are there, by name.
  final Map<String, ({Uint8List bytes, QueueFile<ChangeRequest> file})> months;

  /// The month files that aren't there while an interrupted replacement left one
  /// set aside, by name: the asides.
  final Map<String, List<String>> setAside;

  /// The files set aside beside a month file that is there, by its name.
  final Map<String, List<String>> leftovers;

  /// Whether a queue file or the folder can't be read, so that it isn't known
  /// what they hold.
  final bool unreadable;

  /// Whether it is [unreadable] because another program holds a file of it.
  final bool isHeld;

  /// Why a queue file can't be judged, so that a request it holds may not be
  /// seen; null when all were.
  final String? unjudged;

  /// What became of the request [id], or null.
  RequestResult? resultOf(String id) => results[id];
}

/// The places of a send, for a test to put something in.
enum RequestStep { looked, locked, checked, putRight, receipt, header, staged, movingAside, movedAside, publishing, recorded, published }

/// Sends change requests to the queue files of the binder folders in the folder
/// of `--change-requests` ([ChangeSwitch]). One request at a time for each
/// folder.
final class RequestWriter {
  RequestWriter(this._to, this._receipts, {required this._now});

  final ChangeSwitch _to;
  final RequestReceipts _receipts;
  final DateTime Function() _now;

  /// A test seam, called at each place of a send. Where a place is inside a
  /// synchronous step, what it returns isn't waited for.
  FutureOr<void> Function(RequestStep step)? onStep;

  /// How long Noted's lock is held at most (0144).
  Duration lockLimit = const Duration(seconds: 5);

  /// A test seam for how long the lock has been held. Null in production.
  Duration Function()? debugHeldFor;

  /// A test seam, called before each queue file is read. Null in production.
  void Function(String path)? debugBeforeRead;

  /// A test seam, called where a temporary file is made (`stage`) and opened
  /// (`open`), where the drive is probed (`probe`) and where a set-aside file
  /// is put back (`putBack`). Null in production.
  void Function(String place)? debugHold;

  /// A test seam: the exception a send last met. Null in production until then.
  Object? debugError;

  /// The wait before another look at what another program holds.
  Future<void> Function(int attempt) pause = (attempt) => Future.delayed(Duration(milliseconds: 20 << attempt));

  /// How often a request is tried while others change the file.
  static const int tries = 5;

  /// How long a temporary file stays unchanged before it counts as left behind.
  static const Duration sweepAge = Duration(minutes: 10);

  static const String running =
      'Noted is running on that computer, or it can\'t be told, so the request wasn\'t queued. Send the same call again when Noted is closed.';
  static const String usedId = 'This entry_id was used for another request.';
  static const String arriving = 'The queue file is still being written. Call again with the same entry_id.';
  static const String notOurs = 'The binder\'s queue file of this month isn\'t one this server can add to.';
  static const String unreadableQueue = 'The binder\'s queue files can\'t be read now. Call again later with the same entry_id.';
  static const String setAsideStays =
      'An earlier change of the queue file was interrupted and can\'t be undone here. The user has to look in the binder\'s folder.';
  static const String noExclusive = 'The drive of the binder\'s folder can\'t add a file without replacing, so this server writes nothing there.';
  static const String tooManyWaiting = '$requestMaxUnfinished requests wait for Noted in this binder. No more are queued until Noted has answered some.';
  static const String fileFull = 'The binder\'s queue file of this month is full.';
  static const String queuesTooLarge = 'The binder\'s queue files are too large together to be read. The user has to look in the binder\'s folder.';
  static const String unjudgedQueue =
      'One of the binder\'s queue files is too large, newer or not one this server knows, so it can\'t be told whether the request is already there. The user has to look in the binder\'s folder.';

  /// The most that is read from the queue files of one folder.
  static const int queuesMaxBytes = 32 * 1024 * 1024;
  static const String lineTooLong = 'The request is too long: its line may have 64 KB at most.';
  static const String changing = 'The queue file kept changing. Call again with the same entry_id.';
  static const String withdrawn = 'What this server may do, or the binder, changed before the request was sent, so it wasn\'t sent. Call again.';
  static const String cantWrite = 'The binder\'s queue file can\'t be written now. Call again later with the same entry_id.';
  static const String heldByAnother =
      'A queue file is held by another program, or may not be changed now, so the request wasn\'t queued. Calling again with the same entry_id is safe.';
  static const String heldTooLong = 'Sending took longer than Noted\'s lock may be held, so the request wasn\'t sent. Call again with the same entry_id.';
  static const String waiting = 'The change waits for Noted to apply it. No Noted applies requests yet, so it stays waiting until one does.';
  static const String unsure = 'It can\'t be told whether the request was queued. Call again with the same entry_id.';

  static final String _sep = Platform.pathSeparator;
  static final RegExp _aside = RegExp(r'^(noted-requests-[0-9]{4}-[0-9]{2}\.jsonl)(\.[0-9]+-[0-9a-f]+-[0-9a-f]+\.cas-(old|verified))+$');
  static final RegExp _temporary = RegExp(
    r'^\.noted-requests(-[0-9]{4}-[0-9]{2}\.jsonl)?\.noted_connector-[0-9]+-[0-9a-f]{16}(-probe)?\.tmp$',
  );

  // The temporary files this process is writing.
  static final Set<String> _inUse = {};

  final Map<String, Future<void>> _turns = {};

  Future<void> _step(RequestStep step) async => await onStep?.call(step);

  /// Whether [path], a file that is no link, is Noted's lock under another name:
  /// opening and closing it would let go of the lock (not on Windows).
  bool isLock(String path) {
    final data = _to.notedData;
    if (data == null || Platform.isWindows) return false;
    try {
      final lock = LockGate.lockPath(data);
      if (FileSystemEntity.typeSync(lock) == FileSystemEntityType.notFound) return false;
      return FileSystemEntity.identicalSync(path, File(lock).resolveSymbolicLinksSync());
    } on FileSystemException {
      return true;
    }
  }

  /// What may be said of a request that was seen landed, or may have landed:
  /// never that it wasn't sent, nor why it wouldn't be now. Every answer to a
  /// request_change goes through here. [hash] is the call's.
  static RequestAnswer settled(RequestReceipt? receipt, String hash, RequestAnswer answer) {
    final isSeen = receipt != null && receipt.hash == hash && (receipt.isLanded || receipt.base != null);
    const told = {'queued', 'already_queued', 'unknown'};
    return isSeen && !told.contains(answer.status) ? (status: 'unknown', data: unsure) : answer;
  }

  // Why a request that was on its way isn't sent.
  static String _gone(_Send send) => send.isExpired ? heldTooLong : withdrawn;

  /// Completes when nothing is sent any more.
  Future<void> get idle => Future.wait(_turns.values.toList());

  static RequestAnswer _not(String why) => (status: 'not_queued', data: why);

  /// What an answer says of a request that is there, or was.
  static RequestAnswer already(RequestResult? result) => (
    status: 'already_queued',
    data: result == null ? waiting : resultData(result),
  );

  static Map<String, Object?> resultData(RequestResult r) =>
      r.isApplied ? {'state': 'applied', 'revision': ?r.revision} : {'state': 'rejected', 'why': ?r.why};

  /// Reads the queue files of the folder [folder] for the binder [binderId].
  /// Nothing is written.
  Future<QueueView> read(String folder, String binderId) async {
    // A file gone between the listing and the read, or held by another, is
    // another writer's work.
    var isHeld = false;
    for (var i = 0; i < tries; i++) {
      try {
        return await _readOnce(folder, binderId);
      } on FileSystemException catch (e) {
        debugError = e;
        isHeld = _isHeld(e);
        if (isHeld) await pause(i);
      }
    }
    return QueueView._(const {}, const {}, const {}, const {}, const {}, true, null, isHeld: isHeld);
  }

  // Throws where a listed file was gone when it was to be read, or is held.
  Future<QueueView> _readOnce(String folder, String binderId) async {
    final requests = <ChangeRequest>[], results = <RequestResult>[];
    final months = <String, ({Uint8List bytes, QueueFile<ChangeRequest> file})>{};
    final asides = <String, List<String>>{};
    var unreadable = false, total = 0;
    String? unjudged;
    try {
      final entries = await Directory(folder).list(followLinks: false).toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      final identity = _to.notedData == null ? LockIdentity.none : await LockIdentity.of(_to.notedData!);
      for (final e in entries) {
        final listed = e.path.split(_sep).last, name = stubTargetName(listed) ?? listed;
        // A set-aside file's lines count as read.
        final month = _aside.firstMatch(name)?.group(1);
        final isResults = isRequestResultsFileName(name);
        if (month == null && !isResults && !isRequestFileName(name)) continue;
        if (month != null) (asides[month] ??= []).add(name);
        // Not downloaded, a link or a folder: what it holds isn't known.
        if (listed != name || e is! File || isDataless(e.path) || await identity.isLock(e.path)) {
          unreadable = true;
          continue;
        }
        debugBeforeRead?.call(e.path);
        // One over the limit isn't read at all, nor is any past the total.
        final length = await e.length();
        if (length > requestFileMaxBytes) {
          if (!isResults) unjudged ??= unjudgedQueue;
        } else if ((total += length) > queuesMaxBytes) {
          unjudged = queuesTooLarge;
          continue;
        }
        Uint8List? bytes;
        if (length <= requestFileMaxBytes) {
          final stored = await readStored(e.path);
          if (stored is StoredMissing) throw PathNotFoundException(e.path, const OSError());
          if (stored case StoredFailed(:final error) when _isHeld(error)) throw error;
          if (stored is! StoredBytes) {
            unreadable = true;
            continue;
          }
          bytes = stored.bytes;
        }
        if (isResults) {
          if (bytes != null) {
            final read = QueueFile.results(bytes, binderId: binderId);
            results.addAll(read.lines);
            if (read.problem != null && read.problem != QueueProblem.otherBinder) unjudged ??= unjudgedQueue;
          } else {
            unjudged ??= unjudgedQueue;
          }
          continue;
        }
        final file = bytes == null ? null : QueueFile.requests(bytes, binderId: binderId);
        if (file != null) {
          requests.addAll(file.lines);
          if (file.problem != null && file.problem != QueueProblem.otherBinder) unjudged ??= unjudgedQueue;
        }
        if (month == null && isRequestMonthName(name)) {
          months[name] = (bytes: bytes ?? Uint8List(0), file: file ?? QueueFile.requests(Uint8List(requestFileMaxBytes + 1), binderId: binderId));
        }
      }
    } on FileSystemException catch (e) {
      if (_isOthers(e)) rethrow;
      debugError = e;
      unreadable = true;
    }
    return QueueView._(
      requestsById(requests),
      resultsById(results),
      months,
      {
        for (final a in asides.entries)
          if (!months.containsKey(a.key)) a.key: a.value,
      },
      {
        for (final a in asides.entries)
          if (months.containsKey(a.key)) a.key: a.value,
      },
      unreadable,
      unjudged,
    );
  }

  /// Sends [order], or says why not. Never throws.
  Future<RequestAnswer> send(RequestOrder order) {
    final folder = _to.pathOf(order.folderId);
    final mine = (_turns[folder] ?? Future.value())
        .then((_) => _send(order, folder))
        .then((answer) => settled(_receipts.of(order.connectionId, order.requestId), order.hash, answer));
    final turn = _turns[folder] = mine.then<void>((_) {}, onError: (_) {});
    turn.whenComplete(() {
      if (identical(_turns[folder], turn)) _turns.remove(folder);
    });
    return mine;
  }

  Future<RequestAnswer> _send(RequestOrder o, String folder) async {
    final send = _Send(o, folder);
    try {
      // 1 and 2: a look, and what it answers by itself. Nothing is written.
      final first = await read(folder, o.binderId);
      await _step(RequestStep.looked);
      // A receipt that settles the answer is told whatever the folder or the
      // lock shows now.
      final receipt = _receipts.of(o.connectionId, o.requestId);
      final isSettled = receipt != null && (receipt.hash != o.hash || receipt.binderId != o.binderId || receipt.isLanded);
      if (isSettled || first.setAside.isEmpty && !first.unreadable) {
        if (_known(send, first) case final answer?) return answer;
      }
      // 3: Noted's lock, held through the write.
      Future<void> Function()? release;
      Timer? limit;
      if (_to.notedData case final data?) {
        final hold = await LockGate.instance.take(data);
        release = hold.release;
        send.held.start();
        if (hold.lockClass != LockClass.held) {
          await hold.release();
          return _not(running);
        }
        limit = Timer(lockLimit, () {
          if (send.isCommitted) return;
          send.isExpired = true;
          unawaited(hold.release());
        });
      }
      try {
        await _step(RequestStep.locked);
        var isHeld = false;
        for (var i = 0; i < tries; i++) {
          try {
            final answer = await _try(send);
            if (answer != null) return answer;
            isHeld = false;
          } on FileSystemException catch (e) {
            // Nothing of this try is recorded: it is looked at anew.
            if (!_isOthers(e)) rethrow;
            debugError = e;
            isHeld = _isHeld(e);
            await pause(i);
          }
        }
        return _not(isHeld ? heldByAnother : changing);
      } finally {
        limit?.cancel();
        await release?.call();
      }
    } on Object catch (e) {
      debugError = e;
      return _not(cantWrite);
    }
  }


  // What the files and the receipt say of this request without writing; null: it
  // is to be written.
  RequestAnswer? _known(_Send send, QueueView view) {
    final o = send.order;
    final receipt = _receipts.of(o.connectionId, o.requestId);
    if (receipt != null && (receipt.hash != o.hash || receipt.binderId != o.binderId)) return _not(usedId);
    final there = view.requests[o.requestId], result = view.resultOf(o.requestId);
    if (there != null) {
      if (there.isConflicted || there.request.hash != o.hash) return _not(usedId);
      if (receipt != null) _seen(o.connectionId, o.requestId, receipt, result);
      return already(result);
    }
    if (receipt != null && receipt.isLanded || result != null) {
      if (receipt != null && result != null) _seen(o.connectionId, o.requestId, receipt, result);
      return already(result);
    }
    if (receipt == null || receipt.base == null) return null;
    // Written once more only over the very file it was about to replace.
    final month = view.months[receipt.file];
    return month != null && aiKeyHash(String.fromCharCodes(month.bytes)) == receipt.base ? null : (status: 'unknown', data: unsure);
  }

  /// Records that the line of [receipt] is in the file, or was answered by
  /// [result]: the answer stands without the record.
  void seen(String connectionId, String requestId, RequestResult? result) {
    final receipt = _receipts.of(connectionId, requestId);
    if (receipt != null) _seen(connectionId, requestId, receipt, result);
  }

  void _seen(String connectionId, String requestId, RequestReceipt receipt, RequestResult? result) {
    if (receipt.isLanded && (result == null || receipt.done != null)) return;
    try {
      _receipts.keep(connectionId, requestId, receipt.landed(result == null ? receipt.done : _now().millisecondsSinceEpoch));
    } on Object catch (e) {
      debugError = e;
      // The next call finds the line again.
    }
  }

  // A receipt that only records what is known: the answer stands without it.
  void _tryKeep(RequestOrder o, RequestReceipt receipt) {
    try {
      _receipts.keep(o.connectionId, o.requestId, receipt);
    } on Object catch (e) {
      debugError = e;
      // The next call finds the line again.
    }
  }

  // One try, under the lock. Null: the file changed, and it is looked at anew.
  Future<RequestAnswer?> _try(_Send send) async {
    final o = send.order, folder = send.folder;
    final check = await o.check();
    await _step(RequestStep.checked);
    if (check.refusal case final refusal?) return refusal;
    // Whether the lock is still to be held: the timer can't fire inside a
    // synchronous stretch. A replacement under way is finished.
    bool inTime() {
      if (!send.isCommitted && (debugHeldFor?.call() ?? send.held.elapsed) > lockLimit) send.isExpired = true;
      return !send.isExpired;
    }
    // What is asked without reading the binder's files.
    bool holds() {
      try {
        return inTime() && _isChosen(o, folder) && check.stands();
      } on Object {
        return false;
      }
    }

    // What is asked in the same uninterrupted step as a publication.
    bool stands() {
      try {
        return holds() && check.unchanged() && inTime();
      } on Object {
        return false;
      }
    }

    // 4: put right what was left behind, then look again.
    if (!holds()) return _not(_gone(send));
    await _sweep(folder);
    if (!await _canPublish(folder)) return _not(noExclusive);
    var view = await read(folder, o.binderId);
    final found = _asidesOf(view);
    if (view.setAside.isNotEmpty) {
      for (final MapEntry(key: month, value: asides) in view.setAside.entries) {
        if (asides.length == 1) await _putBack(folder, month, asides.single, stands);
      }
      view = await read(folder, o.binderId);
    }
    if (view.leftovers.isNotEmpty) {
      await _tidy(folder, view, stands);
      view = await read(folder, o.binderId);
    }
    await _step(RequestStep.putRight);
    if (view.unreadable) return _not(view.isHeld ? heldByAnother : unreadableQueue);
    // Set-aside files that differ from the first look are another writer's at
    // work: looked at anew.
    if (view.setAside.isNotEmpty) {
      // Nothing was put back for want of the lock or the grant: that is said.
      if (!holds()) return _not(_gone(send));
      return _asidesOf(view) == found ? _not(setAsideStays) : null;
    }
    if (_known(send, view) case final answer?) return answer;

    var receipt = _receipts.of(o.connectionId, o.requestId);
    final at = receipt?.at ?? _now().toUtc().toIso8601String(), label = receipt?.label ?? o.label;
    final line = o.line(at, label).bytes;
    if (line.length > requestLineMaxBytes) return _not(lineTooLong);
    // One written once more goes into the file it was for.
    final name = receipt?.base != null ? receipt!.file! : requestFileName(_now());
    // No other name is ever written.
    if (!isRequestMonthName(name)) return _not(cantWrite);
    var month = view.months[name];
    if (month != null) {
      if (_refusedFile(month.file) case final why?) return _not(why);
    }
    // A file that can't be judged may hold this very request.
    if (view.unjudged case final why?) return _not(why);
    if (unfinishedRequests(view.requests, view.results) >= requestMaxUnfinished) return _not(tooManyWaiting);
    if ((month?.bytes.length ?? requestHeaderBytes(o.binderId).length) + line.length > requestFileMaxBytes) {
      return _not(fileFull);
    }
    // 5: the receipt, before anything is sent.
    if (receipt == null) {
      receipt = RequestReceipt(binderId: o.binderId, folderId: o.folderId, page: o.page, box: o.box, hash: o.hash, at: at, label: label);
      if (!holds()) return _not(_gone(send));
      _receipts.keep(o.connectionId, o.requestId, receipt);
    }
    await _step(RequestStep.receipt);
    final path = '$folder$_sep$name';
    // 6: no file yet.
    if (month == null) {
      if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound || hasStub(path)) return null;
      final tmp = _stage(folder, name, requestHeaderBytes(o.binderId));
      try {
        await _step(RequestStep.header);
        final made = await replaceIfUnchanged(tmp, path, null, stillAllowed: stands);
        if (made.refused) return _not(_gone(send));
      } finally {
        _drop(tmp);
      }
      final made = await read(folder, o.binderId);
      if (made.isHeld) return _not(heldByAnother);
      month = made.months[name];
      if (month == null) return null;
      if (_refusedFile(month.file) case final why?) return _not(why);
    }
    // 7: the file and the line, over the bytes read.
    return _append(send, receipt, name, month.bytes, line, holds, stands);
  }

  // Whether [e] is what another writer's work on a file looks like: the file is
  // gone, or, on Windows, another process holds it (32, 33) or it is being
  // deleted or replaced (5, which is also what a missing permission gives).
  static bool _isOthers(Object e) => _cause(e) is PathNotFoundException || _isHeld(e);

  // A failed put-back carries the system's error apart.
  static Object _cause(Object e) => e is PutBackFailed ? e.cause : e;

  static bool _isHeld(Object e) {
    final cause = _cause(e);
    return cause is FileSystemException &&
        (isSharingViolation(cause, windows: debugSharingAsWindows) || (debugSharingAsWindows ?? Platform.isWindows) && cause.osError?.errorCode == 5);
  }

  static String _asidesOf(QueueView view) => (view.setAside.values.expand((a) => a).toList()..sort()).join('/');

  static String? _refusedFile(QueueFile<ChangeRequest> file) => switch (file.problem) {
    QueueProblem.tooLarge => fileFull,
    QueueProblem() => notOurs,
    null => file.isOpenEnded ? arriving : null,
  };

  Future<RequestAnswer?> _append(
    _Send send,
    RequestReceipt receipt,
    String name,
    Uint8List old,
    Uint8List line,
    bool Function() holds,
    bool Function() stands,
  ) async {
    final o = send.order, path = '${send.folder}$_sep$name';
    // What the receipt records of the file, as the bytes it holds.
    final base = aiKeyHash(String.fromCharCodes(old));
    var isRecorded = false;
    // Back to what the receipt said before this try.
    void unrecord() {
      if (isRecorded) _tryKeep(o, receipt);
      isRecorded = false;
    }

    final tmp = _stage(send.folder, name, Uint8List.fromList([...old, ...line]));
    try {
      await _step(RequestStep.staged);
      final ReplaceResult result;
      try {
        result = await replaceIfUnchanged(
          tmp,
          path,
          old,
          beforeMoveAside: () {
            onStep?.call(RequestStep.movingAside);
            if (!holds()) throw const _Withdrawn();
            send.isCommitted = true;
          },
          afterRead: () => onStep?.call(RequestStep.movedAside),
          beforePublish: () => onStep?.call(RequestStep.publishing),
          // The grant is asked in the same uninterrupted step as the publication.
          stillAllowed: () {
            if (!stands()) return false;
            try {
              _receipts.keep(o.connectionId, o.requestId, receipt.replacing(name, base));
            } on Object {
              return false;
            }
            isRecorded = true;
            onStep?.call(RequestStep.recorded);
            return true;
          },
        );
      } on _Withdrawn {
        return _not(_gone(send));
      } on PublishNotInstalled catch (e) {
        debugError = e;
        unrecord();
        // Never there. Where another program held it, that is looked at anew.
        if (_isHeld(e)) rethrow;
        return _not(cantWrite);
      } on Object catch (e) {
        // Whether it was published is what the file shows.
        debugError = e;
        if (!isRecorded) {
          // Another writer's work: the caller looks again.
          if (_isOthers(e)) rethrow;
          return _not(cantWrite);
        }
        return await _readBack(send, receipt);
      }
      if (result.refused) {
        if (result.mayBeInstalled) return await _readBack(send, receipt);
        unrecord();
        return _not(_gone(send));
      }
      switch (result.outcome) {
        case ReplaceOutcome.replaced || ReplaceOutcome.publishedUnconfirmed:
          await _step(RequestStep.published);
          return await _readBack(send, receipt);
        case ReplaceOutcome.changed || ReplaceOutcome.changedKept || ReplaceOutcome.supersededKept:
          // Not published. Another writer's bytes are at the path or in a copy.
          unrecord();
          return null;
      }
    } finally {
      send.isCommitted = false;
      _drop(tmp);
    }
  }

  // 8: queued only once the line is seen.
  Future<RequestAnswer> _readBack(_Send send, RequestReceipt receipt) async {
    final o = send.order;
    final view = await read(send.folder, o.binderId);
    if (view.requests[o.requestId]?.request.hash != o.hash) return (status: 'unknown', data: unsure);
    _seen(o.connectionId, o.requestId, receipt, view.resultOf(o.requestId));
    return (status: 'queued', data: waiting);
  }

  // Whether [folder] is still the one that was allowed, and no link.
  static bool _isChosen(RequestOrder o, String folder) =>
      FileSystemEntity.typeSync(folder, followLinks: false) == FileSystemEntityType.directory && isFolderOfIdentity(folder, o.identity);

  // A new temporary file for [name] holding [bytes], flushed. Its name is no
  // queue file's.
  File _stage(String folder, String name, Uint8List bytes) {
    debugHold?.call('stage');
    final file = File('$folder$_sep.$name.noted_connector-$pid-${newId()}.tmp')..createSync(exclusive: true);
    _inUse.add(file.path);
    try {
      debugHold?.call('open');
      final raf = file.openSync(mode: FileMode.writeOnlyAppend);
      try {
        raf.writeFromSync(bytes);
        raf.flushSync();
      } finally {
        raf.closeSync();
      }
    } on Object catch (e) {
      debugError = e;
      _drop(file);
      rethrow;
    }
    return file;
  }

  // Removes a temporary file of this library that was not published.
  static void _drop(File tmp) {
    if (!tmp.path.endsWith('.tmp')) throw ArgumentError.value(tmp.path);
    _inUse.remove(tmp.path);
    try {
      if (FileSystemEntity.typeSync(tmp.path, followLinks: false) == FileSystemEntityType.file) tmp.deleteSync();
    } on FileSystemException {
      // Left behind: nothing reads it.
    }
  }

  // Removes what a run that was killed left: this library's temporary names,
  // which hold a request's text, but none that this process is writing.
  static Future<void> _sweep(String folder) async {
    try {
      for (final e in await Directory(folder).list(followLinks: false).toList()) {
        if (e is! File || !_temporary.hasMatch(e.path.split(_sep).last) || _inUse.contains(e.path)) continue;
        // Another server process may be writing a young one.
        if (DateTime.now().difference(e.statSync().modified) > sweepAge) _drop(e);
      }
    } on FileSystemException {
      // The next send tries again.
    }
  }

  // Whether the folder's drive publishes without replacing: asked before
  // anything is moved there.
  Future<bool> _canPublish(String folder) async {
    final tmp = _stage(folder, 'noted-requests', Uint8List(0));
    final probe = File('${tmp.path.substring(0, tmp.path.length - 4)}-probe.tmp');
    _inUse.add(probe.path);
    try {
      debugHold?.call('probe');
      return (await replaceIfUnchanged(tmp, probe.path, null)).replaced;
    } on FileSystemException catch (e) {
      if (_isOthers(e)) rethrow;
      debugError = e;
      return false;
    } finally {
      _drop(tmp);
      _drop(probe);
    }
  }

  // Puts [aside] back as the month file [name], never over a file.
  Future<bool> _putBack(String folder, String name, String aside, bool Function() stands) async {
    if (!isRequestMonthName(name)) return false;
    final from = File('$folder$_sep$aside'), to = '$folder$_sep$name';
    try {
      if (hasStub(to) || !await _isPlain(from.path)) return false;
      debugHold?.call('putBack');
      return (await replaceIfUnchanged(from, to, null, stillAllowed: stands)).replaced;
    } on FileSystemException catch (e) {
      if (_isOthers(e)) rethrow;
      debugError = e;
      return false;
    }
  }

  // A file that is here, and is neither a link nor Noted's lock.
  Future<bool> _isPlain(String path) async {
    if (FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.file || isDataless(path)) return false;
    return _to.notedData == null || !await (await LockIdentity.of(_to.notedData!)).isLock(path);
  }

  // A file set aside beside its month's file is never left to come back with old
  // requests: one whose every line is in the month's file is removed, if it still
  // holds those bytes; another is published, never over a file, under a conflict
  // copy's name, which the readers join.
  Future<void> _tidy(String folder, QueueView view, bool Function() stands) async {
    for (final MapEntry(key: name, value: asides) in view.leftovers.entries) {
      final month = view.months[name]!;
      if (!isRequestMonthName(name) || month.file.problem != null || month.file.isOpenEnded) continue;
      final there = _linesOf(month.bytes).toSet();
      for (final aside in asides) {
        final path = '$folder$_sep$aside';
        try {
          if (!await _isPlain(path)) continue;
          final stored = await readStored(path);
          if (stored is! StoredBytes || !stands()) continue;
          if (stored.bytes.isEmpty || stored.bytes.last == 0x0A && _linesOf(stored.bytes).every(there.contains)) {
            await deleteFileIfMatches(path, bytes: stored.bytes);
          } else {
            final copy = conflictCopyName(name, label: 'recovered', extension: '.jsonl');
            await replaceIfUnchanged(File(path), '$folder$_sep$copy', null, stillAllowed: stands);
          }
        } on FileSystemException {
          // The next send tries again; its lines count as read until then.
        }
      }
    }
  }

  static Iterable<String> _linesOf(Uint8List bytes) => String.fromCharCodes(bytes).split('\n').where((l) => l.isNotEmpty);
}

// One request on its way.
final class _Send {
  _Send(this.order, this.folder);

  final RequestOrder order;
  final String folder;

  // How long Noted's lock has been held; zero where none is taken.
  final Stopwatch held = Stopwatch();

  // The limit of the lock passed before anything was moved.
  bool isExpired = false;

  // The file is being replaced: the lock isn't let go of.
  bool isCommitted = false;
}

final class _Withdrawn implements Exception {
  const _Withdrawn();
}
