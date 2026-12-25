// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:noted_box_map/map_model.dart';
import 'package:noted_box_map/src/model/html_text.dart';

void _readHtml((SendPort, String) work) => work.$1.send(textOfHtml(work.$2).length);

void main() {
  const cases = <String, (String, String)>{
    'plain text, its line breaks kept': ('one\r\ntwo  three\n\n\n\nfour ', 'one\ntwo three\n\nfour'),
    'tags': ('<b>bold</b> <a href="https://example.invalid/">link</a>', 'bold link'),
    'block tags': ('a<br/>b<BR>c<p class="x">d</p><div>e</div>', 'a\nb\nc\nd\n\ne'),
    'a table': ('<table><tr><td>Owner</td><td>None</td></tr><tr><td>Area</td></tr></table>', 'Owner None\n\nArea'),
    'scripts and styles': ('a<style>b{}</style><script type="x">if (1 < 2) "</p>"</SCRIPT >c', 'ac'),
    'a script without an end': ('a<script>b', 'a'),
    'comments': ('a<!-- <b> -->b<!-- c', 'ab'),
    'entities, once': ('&lt;b&gt; &amp;lt; &#233;&#xE9;&eacute; a&nbsp;b &rarr;', '<b> &lt; ééé a b →'),
    'entities that aren’t': (
      '&nothing; & &; &#; R&D; &#0; &#xD800; &#9999999;',
      '&nothing; & &; &#; R&D; \uFFFD \uFFFD \uFFFD',
    ),
    'what isn’t a tag': ('1 < 2 > 0 <3 a<', '1 < 2 > 0 <3 a<'),
    'a tag without an end': ('a <b c &amp; d', 'a <b c & d'),
    'a > in a value': ('<a title="x > y">z</a>', 'z'),
    'a quote without an end': ('<a title="x>y</a> z', 'y z'),
    'control characters': ('a\u0007b\u0085c', 'a b c'),
  };
  for (final MapEntry(key: name, value: (html, text)) in cases.entries) {
    test(name, () => expect(textOfHtml(html), text));
  }

  // The meter sees only the steps it is told of, so this is timed. It takes
  // milliseconds; looking for an `&` in all the rest takes most of a minute. The
  // isolate can be stopped, where a loop in the test itself couldn't.
  for (final piece in ['x<b>', 'x< ']) {
    test('640 KB of "$piece" is read in seconds', () async {
      final done = ReceivePort();
      final reader = await Isolate.spawn(_readHtml, (done.sendPort, piece * (640 * 1024 ~/ piece.length)));
      final length = await done.first.timeout(const Duration(seconds: 10), onTimeout: () => null);
      reader.kill(priority: Isolate.immediate);
      expect(length, isNotNull, reason: 'not read in 10 seconds');
    });
  }

  test('the work grows with the text, not faster, whatever is left open', () {
    for (final piece in [
      // Without an `&`, each run between tags must not look for one in the rest.
      'x<b>',
      'x< ',
      'x&amp;<b>',
      '<a ">" ',
      '<a "\'>',
      '<',
      '<b',
      '&',
      '&amp',
      '<!--',
      '<a \'> <a "> ',
      '<script>',
      '<style></style',
    ]) {
      int steps(int count) {
        final meter = MapReadMeter();
        textOfHtml(piece * count, meter: meter);
        return meter.steps;
      }

      expect(steps(4000), lessThan(2.2 * steps(2000) + 10), reason: piece);
      expect(steps(4000), lessThan(4 * 4000 * piece.length), reason: piece);
    }
  });
}
