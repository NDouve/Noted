// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import '../ai/ai_access.dart' show AiAccess;

// What a steward reaches and how its page moves stay within reach (0237,
// 0109): helpers over the tree each caller already has (the app's page tree,
// the MCP server's library), so both decide the same way.

/// Whether an Organize code reaches a page whose effective AI access is
/// [access]: Open or Privileged, as 0110 grants a binder Reader code. A Guarded
/// page, or one tightened to Guarded, and everything under it, is never read,
/// listed, written, moved or created under.
bool stewardReaches(AiAccess access) => access != AiAccess.guarded;

/// The order of a page a steward creates or moves under a parent: one past
/// the highest order among every sibling there (N6), including pages the
/// steward can't read. Siblings whose files can't be read are left out by the
/// caller, so ties are possible; they sort as the tree sorts them.
int stewardNextOrder(Iterable<int> siblingOrders) {
  var max = -1;
  for (final o in siblingOrders) {
    if (o > max) max = o;
  }
  return max + 1;
}

/// Whether making [newParent] the parent of [pageId] forms a loop: the new
/// parent is the page itself or one of its descendants. [parentOf] gives each
/// page's current parent (null at the top); a loop already in the tree counts
/// as one.
bool stewardMoveCycles(String pageId, String? newParent, String? Function(String id) parentOf) {
  final seen = <String>{};
  for (String? at = newParent; at != null; at = parentOf(at)) {
    if (at == pageId || !seen.add(at)) return true;
  }
  return false;
}

/// The descendants of [pageId], at every level, given each page's children.
/// A loop is cut where it repeats.
List<String> stewardDescendants(String pageId, Iterable<String> Function(String id) childrenOf) {
  final out = <String>[];
  final seen = <String>{pageId};
  void walk(String id) {
    for (final c in childrenOf(id)) {
      if (!seen.add(c)) continue;
      out.add(c);
      walk(c);
    }
  }

  walk(pageId);
  return out;
}

/// Whether a move would loosen anything for one of [pages] (the moved page
/// and its descendants): a looser effective AI access after the move than
/// before, or a box type disallowed before that is allowed after. A steward
/// move never loosens.
bool stewardMoveLoosens({
  required Iterable<String> pages,
  required AiAccess Function(String id) accessBefore,
  required AiAccess Function(String id) accessAfter,
  required Set<String> Function(String id) disallowedBefore,
  required Set<String> Function(String id) disallowedAfter,
}) {
  for (final id in pages) {
    if (accessAfter(id).strictness < accessBefore(id).strictness) return true;
    if (!disallowedAfter(id).containsAll(disallowedBefore(id))) return true;
  }
  return false;
}
