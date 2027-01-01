// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart' show addTearDown;
import 'package:noted_core/noted_core_read.dart';
import 'package:noted_mcp/noted_mcp.dart';

import 'local_bench.dart';

/// An inbox that holds one entry already.
final String before = '${utf8.decode(inboxNewFileBytes())}\n## 2026-01-01T00:00:00.000Z · someone\n\nkept\n';

/// A [LocalBench] whose binder Trips may be filed to, and what is in its folder.
final class FilingBench {
  FilingBench() {
    bench.choose([bench.grant('Trips', file: true)]);
  }

  final LocalBench bench = LocalBench();

  /// Sets the seams of each writer.
  void Function(ClosedWriter w)? hook;

  /// Stands in for the exclusive publisher.
  Future<bool> Function(File tmp, String target)? publish;

  /// The clock; null: the real one.
  DateTime? now;

  File get inbox => File('${bench.folder('Trips')}${Platform.pathSeparator}$inboxFileName');

  Iterable<File> get _files => Directory(
    bench.folder('Trips'),
  ).listSync().whereType<File>().where((x) => RegExp(r'^\.?inbox', caseSensitive: false).hasMatch(x.uri.pathSegments.last));

  /// Every file of the inbox's in the folder, temporary ones too.
  List<String> get names => [for (final x in _files) x.uri.pathSegments.last]..sort();

  /// What the files moved aside hold.
  List<String> get copies => [
    for (final x in _files)
      if (x.path.contains('-NOTED-MCP-')) x.readAsStringSync(),
  ];

  List<String> get _lines => const LineSplitter().convert(inbox.readAsStringSync());

  /// The text of each entry.
  List<String> get entries => [for (final l in _lines) if (l == 'kept' || l.startsWith('text of ')) l];

  List<String> get headings => [for (final l in _lines) if (l.startsWith('## ')) l];

  List<InboxReceiptRow> get receipts => [
    for (final l in const LineSplitter().convert(bench.rawLog)) ...parseInboxReceipts(l).rows.values,
  ];

  /// The last line of the log, without its time and [entryId].
  Map<String, Object?> lastLog(String entryId) =>
      (jsonDecode(const LineSplitter().convert(bench.rawLog).last) as Map<String, Object?>)..remove('time')..remove('t');

  /// A filing server of its own on the same data, as another AI app's.
  LocalFiling server() => _seams(
    LocalAccess(
      bench.aliasDir,
      AliasReader(bench.aliasDir),
      NotedToolbox(bench.data, session: 'other'),
      deriveKey: (phrase, salt) async => deriveProjectKey(phrase, salt, iterations: 1),
    ).filing,
  );

  LocalFiling _seams(LocalFiling filing) => filing
    ..clock = (() => now ?? DateTime.now())
    ..makeWriter = (data, folders) {
      final w = ClosedWriter(dataDir: data, folders: folders, publish: publish);
      hook?.call(w);
      return w;
    };

  /// The connected server's.
  late final LocalFiling filing = _seams(bench.server.local.filing);

  /// One call of the tool: its status and data.
  Future<(String, Object?)> file(String id, {String? binder = 'Trips', String? text, String? title, String? phrase}) async {
    await bench.connect();
    filing;
    final r = await bench.call('file_to_inbox', {
      'binder': ?binder,
      'entry_id': id,
      'text': text ?? 'text of $id',
      'title': ?title,
      'project_key': ?phrase,
    });
    final json = jsonDecode(r.text) as Map<String, Object?>;
    return (json['status']! as String, json['data']);
  }

  /// The same from another server, as after a restart.
  Future<(String, Object?)> elsewhere(String id, {String label = 'test client', LocalFiling? of}) async {
    final (:status, :data) = await (of ?? server()).file({'binder': 'Trips', 'entry_id': id, 'text': 'text of $id'}, label: label);
    return (status, data);
  }

  static Future<String>? _compiled;

  static Future<String> _kernel() => _compiled ??= () async {
    final out = Directory.systemTemp.createTempSync('noted_mcp_filing_child');
    final dill = '${out.path}/filing_child.dill';
    final r = await Process.run('dart', ['compile', 'kernel', 'test/support/filing_child.dart', '-o', dill], runInShell: true);
    if (r.exitCode != 0) throw StateError('could not compile the filing helper: ${r.stderr}');
    return dill;
  }();

  /// A server in its own process that files [ids] when told to, and ends at [step].
  Future<FilingChild> child(String label, List<String> ids, {String? step}) async {
    final p = await Process.start(
      Platform.resolvedExecutable.contains('flutter_tester') ? 'dart' : Platform.resolvedExecutable,
      [await _kernel(), bench.data.path, bench.aliasDir.path, label, ids.join(','), ?step],
      runInShell: true,
    );
    final child = FilingChild._(p);
    addTearDown(child._end);
    await child._ready.future.timeout(const Duration(seconds: 30));
    return child;
  }

  /// What the inbox held when a server last ended.
  String? lastCrash;

  /// A server that is killed at [step] while it files [id]; null, for the answer
  /// it never gave.
  Future<String?> crash(String id, String step, {String label = 'child'}) async {
    final c = await child(label, [id], step: step);
    c.go();
    final said = await c.lines;
    if (await c._process.exitCode != 9) throw StateError('the server did not end at $step: $said');
    lastCrash = inbox.existsSync() ? inbox.readAsStringSync() : null;
    return said.isEmpty ? null : said.single;
  }
}

final class FilingChild {
  FilingChild._(this._process) {
    _process.stdout.transform(utf8.decoder).transform(const LineSplitter()).listen(
      (l) => l == 'ready' ? _ready.complete() : _said.add(l),
      onDone: () => _done.complete(_said),
    );
    _process.stderr.transform(utf8.decoder).listen((t) => _said.add('stderr: $t'));
  }

  final Process _process;
  final Completer<void> _ready = Completer();
  final Completer<List<String>> _done = Completer();
  final List<String> _said = [];

  void go() => _process.stdin.writeln('go');

  /// Everything it said, once it has ended.
  Future<List<String>> get lines => _done.future.timeout(const Duration(seconds: 60));

  Future<void> _end() async {
    if (_done.isCompleted) return;
    _process.kill();
    await _process.exitCode;
  }
}
