// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/widgets.dart';

/// Remembers a focus node without keeping it. The node of a box's editor leads
/// to the editor and its text, which must go when an encrypted box locks
/// (invariant 3), also while nothing on the page has the keyboard.
///
/// A node has one [FocusRef]: two are equal when they are of the same node, also
/// once it is gone.
class FocusRef {
  FocusRef._(FocusNode node) : _node = WeakReference(node);

  static final Expando<FocusRef> _refs = Expando('focus refs');

  static FocusRef? of(FocusNode? node) => node == null ? null : _refs[node] ??= FocusRef._(node);

  final WeakReference<FocusNode> _node;

  /// Null once the node is gone.
  FocusNode? get node => _node.target;
}
