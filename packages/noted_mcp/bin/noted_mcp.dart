// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Noted's MCP server, over stdio. See docs/mcp.md.
//
//   noted_mcp [--data-dir <folder with settings.json and binders.json>]
//             [--alias-dir <the alias store's folder>]
//
// An AI passes a code's alias (`code_alias`) on each call; the server reads
// the alias store and never writes it. There is no token or other secret in
// the environment or the command line.

import 'dart:io';

import 'package:dart_mcp/stdio.dart';
import 'package:noted_mcp/noted_mcp.dart';

void main(List<String> args) {
  Directory? flag(String name) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? Directory(args[i + 1]) : null;
  }

  NotedMcpServer(
    stdioChannel(input: stdin, output: stdout),
    dataDir: flag('--data-dir') ?? defaultDataDirectory(),
    aliasDir: flag('--alias-dir') ?? defaultAliasDirectory(),
  );
}
