// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:noted_mcp/noted_mcp.dart' show RemoteOutput, RemoteTools;

/// The longest answer of a tool: Claude takes about 150,000 characters.
const int maxAnswer = 140000;

/// The text of [output], a [RemoteTools] answer of [tool], cut to [maxAnswer]
/// characters when it is longer: still one JSON object with its status, and a
/// `note` that says it was cut and how to read the rest.
String cutAnswer(String tool, RemoteOutput output) {
  final answer = output.text;
  if (answer.length <= maxAnswer) return answer;
  final json = jsonDecode(answer) as Map<String, Object?>;
  final data = json['data'];
  String made(Object? part, String note, [List<String>? boxes]) =>
      jsonEncode({'status': json['status'], 'warning': ?json['warning'], 'note': note, 'boxes': ?boxes, 'data': part});
  if (data is List<Object?>) {
    const note = 'Cut: only the first entries are here. Use search with more words to find the others.';
    return made(data.sublist(0, _most(data.length, (n) => made(data.sublist(0, n), note))), note);
  }
  if (data is! String) return jsonEncode({'status': json['status'], 'warning': ?json['warning'], 'note': 'Cut: the answer is too long to give.'});
  if (tool != 'read_page') {
    const note = 'Cut: this is the start of the box. The rest is too long to read here; the user can open it in Noted.';
    return made(data.substring(0, _most(data.length, (n) => made(data.substring(0, n), note))), note);
  }
  const note = 'Cut: this is the start of the page. Read the boxes that are cut or missing with read_box: `boxes` has ';
  // Room for the ids first, then what is left for the text.
  String page(int n) {
    final ids = <String>[];
    var room = _mostOfIds, all = true;
    for (final b in output.boxes) {
      if (b.end <= n) continue;
      final length = jsonEncode(b.id).length + 1;
      if (length > room || ids.length == _mostBoxes) {
        all = false;
        if (ids.length == _mostBoxes) break;
        continue;
      }
      room -= length;
      ids.add(b.id);
    }
    return made(data.substring(0, n), '$note${all ? 'their ids.' : 'the ids of some of them, and there are more.'}', ids);
  }

  return page(_most(data.length, page));
}

// What the ids of the boxes may take of an answer: how many, and their length
// as JSON. An id is as long as the page file has it.
const int _mostBoxes = 500;
const int _mostOfIds = maxAnswer ~/ 2;

// The largest n up to [length] whose answer fits. A text is never cut inside
// a character: JSON writes half of one as six characters, so the whole one fits too.
int _most(int length, String Function(int n) made) {
  var fits = 0, over = length + 1;
  while (over - fits > 1) {
    final n = (fits + over) ~/ 2;
    if (n <= maxAnswer && made(n).length <= maxAnswer) {
      fits = n;
    } else {
      over = n;
    }
  }
  return fits;
}
