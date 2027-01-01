// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:typed_data';

import '../ai/ai_code_format.dart' show aiKeyHash;

// The change-request queue of a binder folder (0278, 0283): what an AI that
// reaches Noted only through a connector asks to have changed in an AI box, and
// what a Noted answered.
//
// ```
// noted-requests-<yyyy-mm>.jsonl          written by connectors, append only
// noted-request-results-<device>.jsonl    written by the Noted of one device
// ```
//
// UTF-8, one JSON object per line, each ended by LF, the first the header. No
// file has two kinds of writers. Pure: nothing here reads or writes a file.
// `docs/file-format.md` describes both.

/// The format version of both files that this build reads and writes.
const int requestQueueFormat = 1;

/// The content of one request, as UTF-8.
const int requestContentMaxBytes = 32 * 1024;

/// One encoded line, its LF included. A longer one is skipped by a reader.
const int requestLineMaxBytes = 64 * 1024;

/// One queue file. A larger one is not read.
const int requestFileMaxBytes = 4 * 1024 * 1024;

/// How many requests of a binder may wait for a result.
const int requestMaxUnfinished = 200;

const String requestOpWrite = 'write_box';

/// Takes an earlier request of the same connection back. Nothing writes it yet.
const String requestOpWithdraw = 'withdraw';

/// Why a Noted rejects a request. Nothing else of a result's text is passed on.
const Set<String> requestRejections = {
  'stale',
  'no_such_box',
  'not_permitted',
  'not_allowed',
  'declined',
  'conflict',
  'not_supported',
  'too_old',
};

const String _requestsKind = 'requests', _resultsKind = 'request-results';

final RegExp _month = RegExp(r'noted-requests-[0-9]{4}-(0[1-9]|1[0-2])');
final RegExp _monthName = RegExp(r'^noted-requests-[0-9]{4}-(0[1-9]|1[0-2])\.jsonl$');
final RegExp _device = RegExp(r'noted-request-results-[0-9a-f]{16}');
final RegExp _id = RegExp(r'^[0-9a-f]{32}$');
final RegExp _revision = RegExp(r'^[0-9a-f]{16}$');

/// The id of the request that [connection] makes under [entryId]: the same call
/// gives the same id, also when the connector lost its own records.
String requestId(String connection, String entryId) => aiKeyHash(jsonEncode(['noted-request', connection, entryId])).substring(0, 32);

/// What tells one request from another with the same id: the page, box, mode,
/// content and revision it asks for.
String requestHash({required String page, required String box, required String mode, required String content, String? revision}) =>
    aiKeyHash(jsonEncode([page, box, mode, content, revision]));

/// The queue file of the month [at] is in, in UTC.
String requestFileName(DateTime at) {
  final utc = at.toUtc();
  return 'noted-requests-${utc.year.toString().padLeft(4, '0')}-${utc.month.toString().padLeft(2, '0')}.jsonl';
}

/// Whether [name] is exactly a month's queue file, the only kind a connector
/// writes.
bool isRequestMonthName(String name) => _monthName.hasMatch(name);

/// Whether requests are read from [name]: a month's file, or a conflict copy of
/// one, which holds the month's name without its ending.
bool isRequestFileName(String name) => name.endsWith('.jsonl') && _month.hasMatch(name);

/// Whether results are read from [name]: a device's file or a conflict copy.
bool isRequestResultsFileName(String name) => name.endsWith('.jsonl') && _device.hasMatch(name);

/// The first line of a month's queue file.
Uint8List requestHeaderBytes(String binderId) => _lineOf({'noted': _requestsKind, 'format': requestQueueFormat, 'binderId': binderId});

Uint8List _lineOf(Map<String, Object?> json) => Uint8List.fromList(utf8.encode('${jsonEncode(json)}\n'));

/// Whether [text] has no half of a character, so that UTF-8 holds it as it is.
bool isWellFormedText(String text) {
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (c < 0xD800 || c > 0xDFFF) continue;
    if (c > 0xDBFF || i + 1 == text.length) return false;
    final next = text.codeUnitAt(++i);
    if (next < 0xDC00 || next > 0xDFFF) return false;
  }
  return true;
}

/// One line of a queue file that reads as a request.
final class ChangeRequest {
  ChangeRequest._(this.json);

  /// A request to write the box [box] of page [page].
  factory ChangeRequest.write({
    required String id,
    required String connection,
    required String label,
    required String at,
    required String page,
    required String box,
    required String mode,
    required String content,
    String? revision,
    required bool ask,
  }) => ChangeRequest._({
    'id': id,
    'connection': connection,
    'label': label,
    'at': at,
    'op': requestOpWrite,
    'page': page,
    'box': box,
    'mode': mode,
    'content': content,
    'revision': ?revision,
    'ask': ask,
  });

  /// The line as read, unknown fields included.
  final Map<String, Object?> json;

  static ChangeRequest? tryRead(Map<String, Object?> j) {
    bool text(String key) => switch (j[key]) {
      final String s => s.isNotEmpty,
      _ => false,
    };
    final id = j['id'], at = j['at'];
    if (id is! String || !_id.hasMatch(id) || !text('connection') || j['label'] is! String) return null;
    if (at is! String || DateTime.tryParse(at) == null || !text('op')) return null;
    switch (j['op']) {
      case requestOpWrite:
        if (!text('page') || !text('box') || !text('mode') || j['content'] is! String) return null;
        // Both replaces need the revision the AI read.
        if (j['revision'] == null ? j['mode'] != 'append' : j['revision'] is! String) return null;
      case requestOpWithdraw:
        final target = j['target'];
        if (target is! String || !_id.hasMatch(target)) return null;
    }
    return ChangeRequest._(j);
  }

  String get id => json['id']! as String;
  String get connection => json['connection']! as String;

  /// What the connector says the connection is called: a claim.
  String get label => json['label']! as String;
  String get at => json['at']! as String;

  /// [requestOpWrite] or [requestOpWithdraw]; another value is kept and rejected.
  String get op => json['op']! as String;

  /// Null where [op] is not [requestOpWrite], as are [box], [mode] and [content].
  String? get page => op == requestOpWrite ? json['page'] as String? : null;
  String? get box => op == requestOpWrite ? json['box'] as String? : null;
  String? get mode => op == requestOpWrite ? json['mode'] as String? : null;
  String? get content => op == requestOpWrite ? json['content'] as String? : null;
  String? get revision => op == requestOpWrite ? json['revision'] as String? : null;

  /// The request a [requestOpWithdraw] takes back.
  String? get target => op == requestOpWithdraw ? json['target'] as String? : null;

  /// Whether the grant wants a question for each change. Missing counts as true.
  bool get ask => json['ask'] != false;

  /// [requestHash] of what it asks for; null where [op] is not [requestOpWrite].
  String? get hash => op != requestOpWrite ? null : requestHash(page: page!, box: box!, mode: mode!, content: content!, revision: revision);

  /// The line, LF included.
  Uint8List get bytes => _lineOf(json);

  // What two lines with one id must agree in: all but the time and the label.
  String get _said {
    Object? sorted(Object? x) {
      if (x is Map) return {for (final k in [for (final k in x.keys) '$k']..sort()) k: sorted(x[k])};
      if (x is List) return [for (final e in x) sorted(e)];
      return x;
    }

    return jsonEncode(sorted({...json}..remove('at')..remove('label')));
  }
}

/// What a Noted did with a request.
final class RequestResult {
  const RequestResult._({required this.id, required this.isApplied, this.revision, this.why});

  final String id;
  final bool isApplied;

  /// The box's revision after it; only when applied, and 16 hex digits.
  final String? revision;

  /// One of [requestRejections]; only when rejected.
  final String? why;

  /// The text of a results file is anyone's: a reason that isn't listed and a
  /// revision of another shape are left out.
  static RequestResult? tryRead(Map<String, Object?> j) {
    final id = j['id'], state = j['state'], revision = j['revision'], why = j['why'];
    if (id is! String || !_id.hasMatch(id) || (state != 'applied' && state != 'rejected')) return null;
    final isApplied = state == 'applied';
    return RequestResult._(
      id: id,
      isApplied: isApplied,
      revision: isApplied && revision is String && _revision.hasMatch(revision) ? revision : null,
      why: !isApplied && why is String && requestRejections.contains(why) ? why : null,
    );
  }
}

/// Why nothing is read from a file or appended to it.
enum QueueProblem {
  /// It doesn't start with the header of its kind.
  notOurs,

  /// It is of a newer format.
  newer,

  /// Its header names another binder.
  otherBinder,

  /// Over [requestFileMaxBytes].
  tooLarge,
}

/// A queue file of either kind, as read.
final class QueueFile<T> {
  const QueueFile._({this.problem, this.lines = const [], this.isOpenEnded = false, this.damaged = 0});

  final QueueProblem? problem;

  /// The lines that read, in the file's order. None with a [problem].
  final List<T> lines;

  /// Whether the last line has no LF: a write that is still arriving. It isn't
  /// read yet, and nothing is appended to the file.
  final bool isOpenEnded;

  /// How many whole lines were skipped.
  final int damaged;

  /// The queue file of requests [bytes] of the binder [binderId].
  static QueueFile<ChangeRequest> requests(List<int> bytes, {required String binderId}) =>
      _read(bytes, _requestsKind, binderId, ChangeRequest.tryRead);

  /// The results file [bytes] of the binder [binderId].
  static QueueFile<RequestResult> results(List<int> bytes, {required String binderId}) =>
      _read(bytes, _resultsKind, binderId, RequestResult.tryRead);

  static QueueFile<T> _read<T>(List<int> bytes, String kind, String binderId, T? Function(Map<String, Object?> j) line) {
    if (bytes.length > requestFileMaxBytes) return QueueFile<T>._(problem: QueueProblem.tooLarge);
    Map<String, Object?>? object(int from, int to) {
      if (to - from + 1 > requestLineMaxBytes) return null;
      try {
        final j = jsonDecode(utf8.decode(bytes.sublist(from, to)));
        return j is Map<String, Object?> ? j : null;
      } on FormatException {
        return null;
      }
    }

    var end = bytes.indexOf(0x0A);
    if (end < 0) {
      // The header itself is still arriving.
      final start = utf8.encode('{"noted":"$kind",');
      var isStart = bytes.isNotEmpty;
      for (var i = 0; isStart && i < bytes.length && i < start.length; i++) {
        isStart = bytes[i] == start[i];
      }
      return QueueFile<T>._(problem: isStart ? null : QueueProblem.notOurs, isOpenEnded: isStart);
    }
    // Not decoded first: the decoder would pass over a byte order mark.
    final header = bytes.first == 0x7B ? object(0, end) : null;
    final format = header?['format'];
    if (header == null || header['noted'] != kind || format is! int || format < 1) return QueueFile<T>._(problem: QueueProblem.notOurs);
    if (format > requestQueueFormat) return QueueFile<T>._(problem: QueueProblem.newer);
    if (header['binderId'] != binderId) return QueueFile<T>._(problem: QueueProblem.otherBinder);
    final lines = <T>[];
    var damaged = 0, from = end + 1;
    while ((end = bytes.indexOf(0x0A, from)) >= 0) {
      final json = object(from, end);
      final read = json == null ? null : line(json);
      read == null ? damaged++ : lines.add(read);
      from = end + 1;
    }
    return QueueFile<T>._(lines: lines, isOpenEnded: from < bytes.length, damaged: damaged);
  }
}

/// A request as all the files of a binder show it.
typedef QueuedRequest = ({ChangeRequest request, bool isConflicted});

/// The requests of [lines] by id. The first line of an id counts; where another
/// says something else in more than the time and the label, neither is applied.
Map<String, QueuedRequest> requestsById(Iterable<ChangeRequest> lines) {
  final out = <String, QueuedRequest>{};
  for (final r in lines) {
    final had = out[r.id];
    if (had == null) {
      out[r.id] = (request: r, isConflicted: false);
    } else if (!had.isConflicted && had.request._said != r._said) {
      out[r.id] = (request: had.request, isConflicted: true);
    }
  }
  return out;
}

/// The results of [lines] by id. Of two, `applied` wins.
Map<String, RequestResult> resultsById(Iterable<RequestResult> lines) {
  final out = <String, RequestResult>{};
  for (final r in lines) {
    final had = out[r.id];
    if (had == null || r.isApplied && !had.isApplied) out[r.id] = r;
  }
  return out;
}

/// How many of [requests] wait for a result: a withdrawal and what it takes back
/// don't.
int unfinishedRequests(Map<String, QueuedRequest> requests, Map<String, RequestResult> results) {
  final withdrawn = {
    for (final q in requests.values)
      if (q.request.target case final t? when requests[t]?.request.connection == q.request.connection) t,
  };
  return requests.values.where((q) => q.request.op != requestOpWithdraw && !results.containsKey(q.request.id) && !withdrawn.contains(q.request.id)).length;
}
