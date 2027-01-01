// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Test helper, run as its own process: a local server's filings, one after
// another, each reported as a line `<entry id> <status>`. It prints "ready" and
// waits for a line on standard input first.
//
// With a step as the last argument it ends there, without any clean-up, as a
// server that is killed: `started` or `landed` (that receipt is on the disk), or
// a seam of the writer (`aside`, `publish`, `drop`, `final`).
//
//   filing_child.dart <data dir> <names dir> <label> <entry ids, by comma> [step]
import 'dart:convert';
import 'dart:io';

import 'package:noted_mcp/noted_mcp.dart';

Future<void> main(List<String> args) async {
  final data = Directory(args[0]), names = Directory(args[1]);
  final step = args.length > 4 ? args[4] : null;
  final filing = LocalAccess(names, AliasReader(names), NotedToolbox(data, session: 'child')).filing;
  Future<void> end(String at) async {
    if (step == at) exit(9);
  }

  filing
    ..lockWait = const Duration(seconds: 50)
    ..afterReceipt = (state) {
      if (step == state.name) exit(9);
    }
    ..makeWriter = (data, folders) => ClosedWriter(dataDir: data, folders: folders)
      ..beforeAside = (() => end('aside'))
      ..beforePublish = (() => end('publish'))
      ..beforeAsideDelete = ((_) => end('drop'))
      ..beforeFinalCheck = ((_) => end('final'));
  stdout.writeln('ready');
  await stdout.flush();
  await stdin.transform(utf8.decoder).transform(const LineSplitter()).first;
  for (final id in args[3].split(',')) {
    final answer = await filing.file({'binder': 'Trips', 'entry_id': id, 'text': 'text of $id'}, label: args[2]);
    stdout.writeln('$id ${answer.status}');
  }
  await stdout.flush();
  exit(0);
}
