// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// Pure Dart: the text the MCP server shows for a Plan box (`noted.plan`),
// version 1. It is made from the box's stored snapshot, never from its data:
// the data holds what pins point at and the tracing image's name, which a
// reader may not be allowed to know (0253).

import 'dart:convert';

import 'byte_size.dart';
import 'code_box_text.dart' show codeFenceFor;
import 'note_blocks_build.dart' show cutUtf8;

/// The most of a plan's snapshot shown: 16 KiB of UTF-8, the plan module's own
/// cap. Only another program writes a longer one.
const int planReadMaxBytes = 16 * 1024;

// Control and bidirectional characters, except the line feed and [_spaces].
final RegExp _controls = RegExp(
  r'[\x00-\x08\x0b-\x1f\x7f-\x9f\u061c\u200b-\u200f\u202a-\u202e\u2060-\u2069\ufeff]',
);

final RegExp _spaces = RegExp(r'[\t\u2028\u2029]');

/// The text for AI of a Plan box whose stored snapshot is [snapshot], as a
/// fenced block, or null when it is blank.
///
/// Line breaks become LF, a tab or a Unicode line separator a space, and every
/// other control or bidirectional character a middle dot. [filter] is the
/// caller's link filter, applied to that text before it is cut at
/// [planReadMaxBytes], so no part of a hidden address is left at the cut; a cut
/// adds a line with the size of the whole.
String? planAiText(String snapshot, {String Function(String text)? filter}) {
  if (snapshot.trim().isEmpty) return null;
  final clean = snapshot.replaceAll(RegExp(r'\r\n?'), '\n').replaceAll(_spaces, ' ').replaceAll(_controls, '\u00b7');
  final text = filter == null ? clean : filter(clean);
  final shown = cutUtf8(text, planReadMaxBytes);
  final fence = codeFenceFor(shown);
  final body = '$fence\n$shown\n$fence';
  if (shown.length == text.length) return body;
  return '$body\n… (${formatByteSize(utf8.encode(snapshot).length)} in all)';
}
