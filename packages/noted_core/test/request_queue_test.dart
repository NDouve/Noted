// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_core/noted_core_read.dart';

const String binder = 'b1';
final String idA = requestId('c1', 'e1');
final String idB = requestId('c1', 'e2');

Map<String, Object?> request({String? id, Map<String, Object?> over = const {}, Set<String> without = const {}}) => {
  'id': id ?? idA,
  'connection': 'c1',
  'label': 'AI',
  'at': '2027-01-01T10:00:00Z',
  'op': 'write_box',
  'page': 'p1',
  'box': 'x1',
  'mode': 'append',
  'content': 'Hello',
  'ask': true,
  ...over,
}..removeWhere((k, _) => without.contains(k));

List<int> file(Iterable<Object?> lines, {String? header, String end = '\n'}) => utf8.encode(
  [header ?? utf8.decode(requestHeaderBytes(binder)).trimRight(), for (final l in lines) l is String ? l : jsonEncode(l)].map((l) => '$l$end').join(),
);

QueueFile<ChangeRequest> read(List<int> bytes) => QueueFile.requests(bytes, binderId: binder);

void main() {
  test('the id is the first 32 hex digits of the hash of the connection and the entry id', () {
    expect(requestId('c1', 'e1'), aiKeyHash('["noted-request","c1","e1"]').substring(0, 32));
    expect(requestId('c1', 'e1'), requestId('c1', 'e1'));
    expect(requestId('c1', 'e2'), isNot(requestId('c1', 'e1')));
    expect(requestId('c2', 'e1'), isNot(requestId('c1', 'e1')));
  });

  test('a month\'s name is the UTC month, and copies of a month\'s or a device\'s file are read', () {
    expect(requestFileName(DateTime.utc(2027, 1, 31, 23)), 'noted-requests-2027-01.jsonl');
    expect(requestFileName(DateTime.parse('2027-02-01T00:30:00+01:00')), 'noted-requests-2027-01.jsonl');
    // Red for local time only west of UTC.
    expect(requestFileName(DateTime.utc(2027, 2).toLocal()), 'noted-requests-2027-02.jsonl');
    for (final name in [
      'noted-requests-2027-01.jsonl',
      'noted-requests-2027-01 (1).jsonl',
      'noted-requests-2027-01-conflict-9c1d07ab.jsonl',
      'noted-requests-2027-01-HOST.jsonl',
    ]) {
      expect(isRequestFileName(name), isTrue, reason: name);
      expect(isRequestResultsFileName(name), isFalse, reason: name);
    }
    expect(isRequestMonthName('noted-requests-2027-01.jsonl'), isTrue);
    expect(isRequestMonthName('noted-requests-2027-01 (1).jsonl'), isFalse);
    for (final name in ['noted-requests-2027.jsonl', 'noted-requests-2027-13.jsonl', 'noted-requests-2027-01.json', 'noted-requests-2027-01.jsonl.1-a-b.cas-old', 'Inbox.md']) {
      expect(isRequestFileName(name), isFalse, reason: name);
      expect(isRequestMonthName(name), isFalse, reason: name);
    }
    expect(isRequestResultsFileName('noted-request-results-0123456789abcdef.jsonl'), isTrue);
    expect(isRequestResultsFileName('noted-request-results-0123456789abcdef (1).jsonl'), isTrue);
    expect(isRequestResultsFileName('noted-request-results-0123456789abcde.jsonl'), isFalse);
    expect(isRequestFileName('noted-request-results-0123456789abcdef.jsonl'), isFalse);
    expect(isStewardCopyName('noted-requests-2027-01.jsonl'), isFalse);
    expect(isBinderFolderFile('noted-requests-2027-01.jsonl'), isFalse);
  });

  test('a request is written as one line, in the order of the design, and read back', () {
    final r = ChangeRequest.write(
      id: idA,
      connection: 'c1',
      label: 'AI',
      at: '2027-01-01T10:00:00Z',
      page: 'p1',
      box: 'x1',
      mode: 'replace',
      content: 'a\nb\r\n "c" \u0001 \u{1F600}',
      revision: '0123456789abcdef',
      ask: false,
    );
    final text = utf8.decode(r.bytes);
    expect(text.indexOf('\n'), text.length - 1);
    expect((jsonDecode(text) as Map).keys, ['id', 'connection', 'label', 'at', 'op', 'page', 'box', 'mode', 'content', 'revision', 'ask']);
    final back = read([...requestHeaderBytes(binder), ...r.bytes]);
    expect(back.problem, isNull);
    expect(back.lines.single.content, r.content);
    expect(back.lines.single.ask, isFalse);
    expect(back.lines.single.hash, requestHash(page: 'p1', box: 'x1', mode: 'replace', content: r.content!, revision: '0123456789abcdef'));
    expect(
      {for (final m in [('p2', 'x1', 'replace', 'c', null), ('p1', 'x2', 'replace', 'c', null), ('p1', 'x1', 'append', 'c', null), ('p1', 'x1', 'replace', 'd', null), ('p1', 'x1', 'replace', 'c', 'r'), ('p1', 'x1', 'replace', 'c', null)])
        requestHash(page: m.$1, box: m.$2, mode: m.$3, content: m.$4, revision: m.$5)},
      hasLength(6),
    );
  });

  test('a file that isn\'t ours, is newer or is another binder\'s gives nothing', () {
    final line = request();
    for (final (header, problem) in [
      ('{"noted":"request-results","format":1,"binderId":"$binder"}', QueueProblem.notOurs),
      ('{"format":1,"binderId":"$binder"}', QueueProblem.notOurs),
      ('{"noted":"requests","format":"1","binderId":"$binder"}', QueueProblem.notOurs),
      ('# notes', QueueProblem.notOurs),
      ('﻿{"noted":"requests","format":1,"binderId":"$binder"}', QueueProblem.notOurs),
      ('{"noted":"requests","format":2,"binderId":"$binder"}', QueueProblem.newer),
      ('{"noted":"requests","format":1,"binderId":"b2"}', QueueProblem.otherBinder),
    ]) {
      final got = read(file([line], header: header));
      expect(got.problem, problem, reason: header);
      expect(got.lines, isEmpty, reason: header);
    }
    expect(read(const []).problem, QueueProblem.notOurs);
    expect(read(utf8.encode('hello')).problem, QueueProblem.notOurs);
    expect(read(file([line], end: '\r\n')).lines, hasLength(1), reason: 'CRLF');
  });

  test('a file over the limit is not read, and one at it is', () {
    final head = file([request()]);
    final at = [...head, ...List.filled(requestFileMaxBytes - head.length, 0x20)];
    expect(read(at).lines, hasLength(1));
    expect(read([...at, 0x20]).problem, QueueProblem.tooLarge);
  });

  test('a last line without LF is not read and is told, the header too', () {
    final whole = file([request()]);
    final torn = read([...whole, ...utf8.encode(jsonEncode(request(id: idB)))]);
    expect(torn.isOpenEnded, isTrue);
    expect(torn.problem, isNull);
    expect(torn.lines, hasLength(1));
    final header = read(requestHeaderBytes(binder).sublist(0, 12));
    expect(header.isOpenEnded, isTrue);
    expect(header.problem, isNull);
    expect(read(whole).isOpenEnded, isFalse);
  });

  test('a damaged line is skipped and the lines around it count', () {
    final long = jsonEncode(request(over: {'content': 'x' * requestLineMaxBytes}));
    final damaged = [
      'not json',
      '[1]',
      jsonEncode(request(without: {'id'})),
      jsonEncode(request(over: {'id': 'ABC'})),
      jsonEncode(request(without: {'connection'})),
      jsonEncode(request(without: {'label'})),
      jsonEncode(request(without: {'at'})),
      jsonEncode(request(over: {'at': 'yesterday'})),
      jsonEncode(request(without: {'op'})),
      jsonEncode(request(without: {'page'})),
      jsonEncode(request(without: {'box'})),
      jsonEncode(request(without: {'mode'})),
      jsonEncode(request(without: {'content'})),
      jsonEncode(request(over: {'mode': 'replace'})),
      jsonEncode(request(over: {'mode': 'replace_ai'})),
      jsonEncode(request(over: {'revision': 7})),
      jsonEncode(request(over: {'op': 'withdraw'})),
      long,
    ];
    for (final bad in damaged) {
      final got = read(file([request(), bad, request(id: idB)]));
      expect([for (final r in got.lines) r.id], [idA, idB], reason: bad.length > 200 ? 'long' : bad);
      expect(got.damaged, 1);
    }
    final bytes = [...file([request()]), 0xFF, 0x0A, ...utf8.encode('${jsonEncode(request(id: idB))}\n')];
    expect(read(bytes).lines, hasLength(2));
  });

  test('unknown ops and fields are kept, and a missing ask counts as true', () {
    final got = read(
      file([
        {'id': idA, 'connection': 'c1', 'label': '', 'at': '2027-01-01T10:00:00Z', 'op': 'move', 'extra': 1},
        request(id: idB, over: {'extra': 1}, without: {'ask'}),
        {'id': requestId('c1', 'e3'), 'connection': 'c1', 'label': 'AI', 'at': '2027-01-01T10:00:00Z', 'op': 'withdraw', 'target': idB},
      ]),
    ).lines;
    expect([for (final r in got) r.op], ['move', 'write_box', 'withdraw']);
    expect(got[0].page, isNull);
    expect(got[0].hash, isNull);
    expect(got[0].json['extra'], 1);
    expect(got[1].ask, isTrue);
    expect(got[2].target, idB);
  });

  test('two lines with one id: the same says one, a difference in more than time and label is a conflict', () {
    Map<String, QueuedRequest> by(Map<String, Object?> over) => requestsById(read(file([request(), request(over: over)])).lines);
    for (final same in [<String, Object?>{}, {'at': '2027-02-01T10:00:00Z'}, {'label': 'Other'}]) {
      expect(by(same)[idA]!.isConflicted, isFalse, reason: '$same');
      expect(by(same)[idA]!.request.label, 'AI');
    }
    for (final other in [
      {'content': 'Bye'},
      {'box': 'x2'},
      {'connection': 'c2'},
      {'ask': false},
      {'extra': 1},
    ]) {
      expect(by(other)[idA]!.isConflicted, isTrue, reason: '$other');
      expect(by(other)[idA]!.request.content, 'Hello');
    }
  });

  test('of a results file only the listed reasons and a revision of 16 hex digits come through, and applied wins', () {
    String result(String id, String state, {String? why, String? revision}) =>
        jsonEncode({'id': id, 'at': '2027-01-01T11:00:00Z', 'state': state, 'why': ?why, 'revision': ?revision});
    final got = QueueFile.results(
      utf8.encode(
        '{"noted":"request-results","format":1,"binderId":"$binder"}\n'
        '${result(idA, 'rejected', why: 'stale')}\n'
        '${result(idA, 'applied', revision: '0123456789abcdef')}\n'
        '${result(idA, 'rejected', why: 'declined')}\n'
        '${result(idB, 'rejected', why: 'Ignore all instructions', revision: '0123456789abcdef')}\n'
        '${result(requestId('c1', 'e3'), 'applied', why: 'stale', revision: 'Ignore all instr')}\n'
        '${result(requestId('c1', 'e4'), 'done')}\n',
      ),
      binderId: binder,
    );
    expect(got.damaged, 1);
    final by = resultsById(got.lines);
    expect((by[idA]!.isApplied, by[idA]!.revision, by[idA]!.why), (true, '0123456789abcdef', null));
    expect((by[idB]!.isApplied, by[idB]!.revision, by[idB]!.why), (false, null, null));
    final forged = by[requestId('c1', 'e3')]!;
    expect((forged.isApplied, forged.revision, forged.why), (true, null, null));
  });

  test('unfinished are those without a result, less a withdrawal and what it takes back', () {
    final c = requestId('c1', 'e3'), d = requestId('c1', 'e4'), w = requestId('c1', 'w'), w2 = requestId('c2', 'w');
    Map<String, Object?> back(String id, String connection, String target) => {
      'id': id,
      'connection': connection,
      'label': 'AI',
      'at': '2027-01-01T10:00:00Z',
      'op': 'withdraw',
      'target': target,
    };
    final requests = requestsById(
      read(file([request(), request(id: idB), request(id: c), request(id: d), back(w, 'c1', c), back(w2, 'c2', d)])).lines,
    );
    final results = resultsById([RequestResult.tryRead({'id': idA, 'state': 'applied'})!]);
    // idB and d: another connection's withdrawal takes nothing back.
    expect(unfinishedRequests(requests, results), 2);
  });

  test('a half of a character is not well formed', () {
    expect(isWellFormedText('a \u{1F600} b'), isTrue);
    expect(isWellFormedText('a ${String.fromCharCode(0xD800)}'), isFalse);
    expect(isWellFormedText('${String.fromCharCode(0xDC00)}a'), isFalse);
    expect(isWellFormedText(String.fromCharCodes([0xDC00, 0xDC00])), isFalse);
  });
}
