// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

/// The longest answer of a tool: Claude takes about 150,000 characters.
const int maxAnswer = 140000;

/// [answer], a [RemoteTools] answer of [tool], cut to [maxAnswer] characters
/// when it is longer: still one JSON object with its status, and a `note` that
/// says it was cut and how to read the rest.
String cutAnswer(String tool, String answer) {
  if (answer.length <= maxAnswer) return answer;
  final json = jsonDecode(answer) as Map<String, Object?>;
  final data = json['data'];
  String made(Object? part, String note, [List<String>? boxes]) =>
      jsonEncode({'status': json['status'], 'note': note, 'boxes': ?boxes, 'data': part});
  if (data is List<Object?>) {
    const note = 'Cut: only the first entries are here. Use search with more words to find the others.';
    return made(data.sublist(0, _most(data.length, (n) => made(data.sublist(0, n), note))), note);
  }
  if (data is! String) return jsonEncode({'status': json['status'], 'note': 'Cut: the answer is too long to give.'});
  if (tool != 'read_page') {
    const note = 'Cut: this is the start of the box. The rest is too long to read here; the user can open it in Noted.';
    return made(_start(data, _most(data.length, (n) => made(_start(data, n), note))), note);
  }
  const note =
      'Cut: this is the start of the page. Read the boxes that are cut or missing with read_box: `boxes` has their ids, '
      'the first ones if there are many.';
  // Room for the ids first, then what is left for the text.
  final heads = _boxHead.allMatches(data).toList();
  List<String> after(int length) => [
    for (final (i, h) in heads.indexed)
      if ((i + 1 < heads.length ? heads[i + 1].start : data.length) > length) h[1]!,
  ].take(_mostBoxes).toList();
  String page(int n) => made(_start(data, n), note, after(n));
  return page(_most(data.length, page));
}

const int _mostBoxes = 500;

// How read_page heads each box.
final RegExp _boxHead = RegExp(r'^\*\*[^\n]*\*\* · box `([^`\n]{1,100})`', multiLine: true);

// The largest n up to [length] whose answer fits.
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

// The first [length] code units of [text], less one that would be half a character.
String _start(String text, int length) {
  if (length >= text.length) return text;
  final half = length > 0 && (text.codeUnitAt(length - 1) & 0xfc00) == 0xd800;
  return text.substring(0, half ? length - 1 : length);
}
