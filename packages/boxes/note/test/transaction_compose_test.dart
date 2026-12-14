// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// The editor package's text transactions collect their edits until they are
// composed. That store was one static map for the whole app, so a transaction
// that was never applied kept its text there (for an encrypted box, plaintext
// held after a lock) and another transaction composed it by mistake. It is
// now the transaction's own (PATCHES.md, 7).

import 'package:appflowy_editor/appflowy_editor.dart';
import 'package:flutter_test/flutter_test.dart';

Document _doc(List<String> lines) => Document.fromJson({
  'document': {
    'type': 'page',
    'children': [
      for (final line in lines)
        {
          'type': 'paragraph',
          'data': {
            'delta': [
              {'insert': line},
            ],
          },
        },
    ],
  },
});

void main() {
  test('a transaction composes only its own edits', () {
    final doc = _doc(['first', 'second']);
    final a = doc.root.children[0];
    final b = doc.root.children[1];
    final one = Transaction(document: doc)..insertText(a, 0, 'ONE ');
    final two = Transaction(document: doc)..insertText(b, 0, 'TWO ');
    // Composing the second must not take the first one's pending edit.
    final twoOps = two.operations;
    expect(twoOps, hasLength(1));
    expect(twoOps.single.path, [1]);
    final oneOps = one.operations;
    expect(oneOps, hasLength(1));
    expect(oneOps.single.path, [0]);
  });

  test('a transaction that is never applied leaves nothing for the next one', () {
    final doc = _doc(['SECRET words']);
    final node = doc.root.children.single;
    // The edit of a transaction that is dropped (a lock, a closed dialog).
    Transaction(document: doc).insertText(node, 0, 'TYPED SECRET ');
    final next = Transaction(document: doc)..markNeedsComposing = true;
    expect(next.operations, isEmpty);
  });

  test('chained edits on one transaction still compose in order', () {
    final doc = _doc(['hello world']);
    final node = doc.root.children.single;
    final tx = Transaction(document: doc)
      ..deleteText(node, 0, 6)
      ..insertText(node, 0, 'big ');
    final ops = tx.operations;
    expect(ops, hasLength(1));
    final op = ops.single as UpdateOperation;
    expect(op.attributes['delta'], isNotNull);
    final composed = Delta.fromJson(op.attributes['delta'] as List<dynamic>);
    expect(composed.toPlainText(), 'big world');
  });
}
