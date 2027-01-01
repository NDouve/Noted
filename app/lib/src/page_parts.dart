// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';

import 'package:noted_core/noted_core.dart';

import 'recovery_store.dart';

/// The hash of [text] that [partsOf] and the unfinished saves compare by.
String textHash(String text) => contentHash(utf8.encode(text));

/// Everything a page holds, a hash for each part: the title and the other page
/// fields, the boxes and the lines between them. Not where a box or the page is
/// placed, nor a box's revision.
Set<String> partsOf(NotedPage page) {
  RawJson content(CanvasNode node) {
    final raw = node.toRaw();
    if (!raw.isObject) return raw; // a foreign one
    var o = RawObject.parse(raw.text);
    for (final place in const ['x', 'y', 'width', 'height']) {
      o = o.remove(place);
    }
    final noted = o['noted'];
    return (noted == null || !noted.isObject ? o : o.set('noted', RawObject.parse(noted.text).remove('rev').toRaw()))
        .toRaw();
  }

  return {
    ..._pagePartsOf(page).values,
    for (final node in page.nodes) textHash('box ${content(node).text}'),
  };
}

// The parts of [partsOf] that are in no box, each with a name of its own.
Map<String, String> _pagePartsOf(NotedPage page) => {
  for (final (key, value) in page.top.entries)
    if (key == 'edges' && value.isArray)
      for (final (i, edge) in (value.decode()! as List).indexed) 'edge $i': textHash('edge ${jsonEncode(edge)}')
    else if (key != 'nodes' && key != 'noted')
      'top $key': textHash('top $key ${value.text}'),
  for (final (key, value) in page.meta.fields.entries)
    if (key != 'parentId' && key != 'order') 'page $key': textHash('page $key ${value.text}'),
};

/// [saved] as a page made beside its page has its boxes: those of the types in
/// [off] are not decoded.
NotedPage asCopied(NotedPage saved, CodecRegistry codecs, Set<String> off) =>
    withoutCopiedSettings(saved, codecs, skipTypes: off, dropTypes: const {stewardBoxTypeId, stewardInboxTypeId});

/// What two saves of a page are compared by: the hash of the whole text, and
/// [textHashWithoutRevs].
({String whole, String bare}) textsOf(NotedPage page) =>
    (whole: textHash(writePage(page)), bare: textHashWithoutRevs(page));

/// [saved] as the entry of Keep both holds it, beside the page that is [page]
/// now (null: there is none). The merge takes one version of a box for older
/// where `rev` and `baseRev` say so, and its text is then gone. So each box not
/// sealed takes those of the page's box that has its content and label, or the
/// `rev` under which the page records those, or one of its own and no base.
NotedPage forKeepBoth(NotedPage saved, NotedPage? page) {
  BoxRecord kept(BoxRecord box) {
    // With its label, which is no content and would go with the version. A save
    // without one loses nothing to a page that has one.
    bool same(BoxRecord other) => sameBoxContent(other, box) && (box.rawLabel == null || other.rawLabel == box.rawLabel);

    final there = page?.node(box.id);
    if (there is BoxRecord) {
      if (same(there)) return _withRevs(box, there.rev, there.baseRev);
      for (final record in there.conflictsAtEveryDepth) {
        final version = _versionOf(record);
        if (version != null && same(version)) return _withRevs(box, version.rev, null);
      }
    }
    // From the whole box: the same save gives the same entry.
    return _withRevs(box, textHash(box.toRaw().text).substring(0, 16), null);
  }

  return NotedPage.fromParts(saved.top, saved.meta, [
    for (final node in saved.nodes) node is BoxRecord && !node.isSealed ? kept(node) : node,
  ]);
}

/// The hash of the whole text of [page] without its boxes' `rev` and `baseRev`,
/// all that [forKeepBoth] changes: what a save and its entry have the same.
String textHashWithoutRevs(NotedPage page) => textHash(
  writePage(
    NotedPage.fromParts(page.top, page.meta, [
      for (final node in page.nodes)
        node is BoxRecord ? node.withLayoutRestored(node.rawLayout, rev: null, baseRev: null) : node,
    ]),
  ),
);

BoxRecord _withRevs(BoxRecord box, String? rev, String? baseRev) =>
    box.rev == rev && box.baseRev == baseRev
    ? box
    : box.withLayoutRestored(box.rawLayout, rev: rev, baseRev: baseRev);

BoxRecord? _versionOf(BoxConflict record) {
  final node = record.node;
  if (node == null || !node.isObject) return null;
  try {
    return BoxRecord.tryRead(RawObject.parse(node.text), node);
  } on FormatException {
    return null;
  }
}

/// Whether [saved] holds a title, a line or another page field that [page] has
/// not. The merge keeps the page's own, and only the AI access of both.
bool hasMoreThanBoxes(NotedPage saved, NotedPage page) {
  final there = _pagePartsOf(page).values.toSet();
  return _pagePartsOf(
    saved,
  ).entries.any((e) => e.key != 'page format' && e.key != 'page $aiAccessKey' && !there.contains(e.value));
}

/// Why an edit of [mine] (relative to [base]) is not in [result], or null if
/// each one is: a box it added or changed is there (with its content, or
/// conflicted, or changed again since: all fine) and not back as in [base];
/// a box it deleted is not back exactly as in [base]; a title it changed is
/// not [base]'s again. What [mine] didn't touch isn't looked at, so what
/// another writer deleted of those doesn't count.
String? ownEditsMissing(NotedPage base, NotedPage mine, NotedPage result) {
  final baseById = {for (final n in base.nodes) n.id: n};
  final mineIds = {for (final n in mine.nodes) n.id};
  for (final m in mine.nodes) {
    final b = baseById[m.id];
    if (b != null && b.toRaw() == m.toRaw()) continue;
    final x = result.node(m.id);
    if (x == null) return 'box ${m.id} is missing';
    if (b != null && x.toRaw() == b.toRaw()) return 'the edit of box ${m.id} was undone';
  }
  for (final b in base.nodes) {
    if (mineIds.contains(b.id)) continue;
    final x = result.node(b.id);
    if (x != null && x.toRaw() == b.toRaw()) return 'box ${b.id}, deleted, is back';
  }
  if (mine.meta.title != base.meta.title && result.meta.title == base.meta.title) {
    return 'the title is the old one again';
  }
  return null;
}

/// Whether [made] is a page made of [saved] and as it was made: the same but for
/// the page's id, its place in the tree and its AI access, the ids of the boxes
/// and their revisions. The ends of the lines are compared by the boxes that
/// stand in the same place; all else as it is written, also where it reads like
/// an id. What can't be told apart is not that page.
bool isPageMadeOf(NotedPage made, NotedPage saved) {
  try {
    if (made.nodes.length != saved.nodes.length) return false;
    if (_without(made.meta.fields, _ownOfPage) != _without(saved.meta.fields, _ownOfPage)) return false;
    if (_without(made.top, _split) != _without(saved.top, _split)) return false;
    final madeIds = <String, String>{}; // by the id in [saved]
    for (final (i, s) in saved.nodes.indexed) {
      final m = made.nodes[i];
      if (!_isSameNode(m, s) || madeIds.containsKey(s.id)) return false;
      madeIds[s.id] = m.id;
    }
    final inMade = madeIds.values.toSet();
    return inMade.length == madeIds.length && _areSameLines(made.top['edges'], saved.top['edges'], madeIds, inMade);
  } on FormatException {
    return false;
  }
}

const _ownOfPage = ['pageId', 'parentId', 'order', aiAccessKey];
const _split = ['nodes', 'edges', 'noted'];
const _ends = ['fromNode', 'toNode'];

String _without(RawObject o, List<String> keys) => keys.fold(o, (o, key) => o.remove(key)).toRaw().text;

bool _isSameNode(CanvasNode made, CanvasNode saved) {
  final a = made.toRaw(), b = saved.toRaw();
  if (!a.isObject || !b.isObject) return a.text == b.text;
  final m = RawObject.parse(a.text), s = RawObject.parse(b.text);
  // An id that is no text is not one a page made of it changes.
  if ((m.string('id') == null || s.string('id') == null) && m['id']?.text != s['id']?.text) return false;
  if (made is! BoxRecord || saved is! BoxRecord) {
    return made is! BoxRecord && saved is! BoxRecord && _without(m, const ['id']) == _without(s, const ['id']);
  }
  return (made.rev == null) == (saved.rev == null) &&
      _without(m, const ['id', 'noted']) == _without(s, const ['id', 'noted']) &&
      // A page made of a box leaves what it was edited from behind.
      _without(made.noted, const ['rev']) == _without(saved.noted, const ['rev', 'baseRev', 'conflicts']);
}

bool _areSameLines(RawJson? made, RawJson? saved, Map<String, String> madeIds, Set<String> inMade) {
  if (made == null || saved == null || !made.isArray || !saved.isArray) return made?.text == saved?.text;
  final a = JsonSpanReader.readArray(made.text).toList(), b = JsonSpanReader.readArray(saved.text).toList();
  if (a.length != b.length) return false;
  for (final (i, line) in b.indexed) {
    if (!line.isObject || !a[i].isObject) {
      if (line.text != a[i].text) return false;
      continue;
    }
    final m = RawObject.parse(a[i].text), s = RawObject.parse(line.text);
    if (_without(m, _ends) != _without(s, _ends)) return false;
    for (final end in _ends) {
      final to = madeIds[s.string(end)];
      // An end at no box is as it is written, and at no box in [made] either.
      if (to != null ? m.string(end) != to : m[end]?.text != s[end]?.text || inMade.contains(m.string(end))) return false;
    }
  }
  return true;
}

/// Whether the file of [e] is still that generation, by folder, page, time, base
/// and text, and holds no `landed`, `ai` or `consumed` key: another one may not be
/// replayed with all of a save's boxes. Read right before a save is deleted for
/// it.
bool entryStands(RecoveryEntry e) {
  final read = readStoredSync(e.file.path);
  if (read is! StoredBytes) return false;
  try {
    final now = jsonDecode(read.pageText) as Map;
    return !const ['landed', 'ai', 'consumed'].any(now.containsKey) &&
        now['folder'] == e.storedFolder &&
        now['pageId'] == e.pageId &&
        DateTime.parse(now['time'] as String).microsecondsSinceEpoch == e.time.microsecondsSinceEpoch &&
        now['base'] == e.baseText &&
        now['page'] == e.pageText;
  } on Object {
    return false;
  }
}

/// Whether a save of the file whose names are [names], one that is listed as no
/// page, may be page [id]'s: a file with a name of its own that is gone or
/// damaged names no page, so the save's text does. One that can't be read now,
/// or is from a newer version, may be another page's.
bool namesNoOtherPage(List<String> names, String id, StoredRead Function() read) {
  final idName = RegExp(r'^[0-9a-f]{16}\.canvas$');
  if (names.any(idName.hasMatch)) return false;
  switch (read()) {
    case StoredMissing():
      return true;
    case StoredBytes(:final pageText):
      try {
        return readPage(pageText).id == id;
      } on UnsupportedPageFormatException {
        return false;
      } on Object {
        return true;
      }
    default:
      return false;
  }
}
