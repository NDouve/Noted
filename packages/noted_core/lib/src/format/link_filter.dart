// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// [text] with the address of each markdown link (`[label](address)`) passed
/// through [target]: the same address keeps the link as written, another one
/// replaces it, and null leaves only the label.
///
/// The links are those of `\[([^\]\n]*)\]\(([^)\s]+)\)`, found by hand: that
/// expression takes most of a minute on a line of 256 Ki `[`, which a box may
/// hold. Linear in the length of [text].
String filterMarkdownLinks(String text, String? Function(String address) target) {
  final out = StringBuffer();
  var copied = 0;
  var unclosed = 0; // an address that starts before this isn't closed by `)`
  var open = _find(text, '[', 0);
  while (open >= 0) {
    final end = _find(text, _labelEnd, open + 1);
    if (end < 0) break;
    final start = end + 2;
    var next = end;
    if (start >= unclosed && text.startsWith('](', end)) {
      final close = _find(text, _addressEnd, start);
      if (close < 0 || text[close] != ')') {
        unclosed = close < 0 ? text.length : close;
      } else if (close > start) {
        next = close + 1;
        final address = text.substring(start, close);
        final to = target(address);
        if (to != address) {
          final label = text.substring(open + 1, end);
          out
            ..write(text.substring(copied, open))
            ..write(to == null ? label : '[$label]($to)');
          copied = next;
        }
      }
    }
    open = _find(text, '[', next);
  }
  out.write(text.substring(copied));
  return out.toString();
}

final RegExp _labelEnd = RegExp(r'[\]\n]');
final RegExp _addressEnd = RegExp(r'[)\s]');

/// How many characters [filterMarkdownLinks] has looked at. For tests only.
int get linkFilterSteps => _linkFilterSteps;
int _linkFilterSteps = 0;

/// Sets [linkFilterSteps] back to zero. For tests only.
void resetLinkFilterSteps() => _linkFilterSteps = 0;

// `indexOf`, counted.
int _find(String text, Pattern pattern, int from) {
  final at = text.indexOf(pattern, from);
  _linkFilterSteps += (at < 0 ? text.length : at + 1) - from;
  return at;
}
