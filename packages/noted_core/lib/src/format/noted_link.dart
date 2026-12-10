// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What a Noted link points at.
enum NotedLinkKind { page, box }

/// A link Noted opens itself: `noted:page/<page id>` or `noted:box/<box id>`,
/// the id being the 16 lowercase hex digits stored in the page file. Links
/// carry ids only, so they survive a move or a rename.
final class NotedLink {
  const NotedLink(this.kind, this.id);

  final NotedLinkKind kind;
  final String id;

  /// The address as stored in a note.
  String get href => 'noted:${kind.name}/$id';

  @override
  bool operator ==(Object other) => other is NotedLink && other.kind == kind && other.id == id;

  @override
  int get hashCode => Object.hash(kind, id);

  @override
  String toString() => href;
}

// The scheme in any case; the kind and the id exactly as stored.
final RegExp _notedLink = RegExp(r'^[nN][oO][tT][eE][dD]:(page|box)/([0-9a-f]{16})$');

/// [href] as a page or box link, or null for anything else: other `noted:`
/// forms, a path, extra text or a malformed id. Strict: the whole text, apart
/// from surrounding white space, must be the link, so no path text or `..`
/// can ride along.
NotedLink? parseNotedLink(String href) {
  final m = _notedLink.firstMatch(href.trim());
  if (m == null) return null;
  return NotedLink(m.group(1) == 'page' ? NotedLinkKind.page : NotedLinkKind.box, m.group(2)!);
}

/// The link to page [id], as stored in a note.
String notedPageLink(String id) => 'noted:page/$id';

/// The link to box [id], as stored in a note.
String notedBoxLink(String id) => 'noted:box/$id';
