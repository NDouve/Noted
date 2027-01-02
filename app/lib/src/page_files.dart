// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What the notebook knows of its page files, and what follows from it for the
// pages under a page whose file can't be read (0109).

import 'dart:collection';
import 'dart:io';

import 'package:noted_core/noted_core.dart';

/// A map by path key that tells its owner which key changed, so that the stamp
/// of any file whose text or page changed can be dropped.
class TrackedMap extends MapBase<String, String> {
  TrackedMap(this._changed);
  final void Function(String key) _changed;
  final Map<String, String> _m = {};

  @override
  String? operator [](Object? key) => _m[key];
  @override
  void operator []=(String key, String value) {
    // The same text again is no change: the stamp of the file it describes stays.
    if (_m[key] != value) _changed(key);
    _m[key] = value;
  }

  @override
  void clear() {
    _m.keys.toList().forEach(_changed);
    _m.clear();
  }

  @override
  Iterable<String> get keys => _m.keys;
  @override
  String? remove(Object? key) {
    if (key is String) _changed(key);
    return _m.remove(key);
  }
}

/// The page id of each page file, by path key, which also tells without a
/// search whether a file is registered for a page, and which.
class PagePaths extends TrackedMap {
  PagePaths(super.changed);
  final Map<String, Set<String>> _keys = {};

  void _drop(Object? key) {
    final id = _m[key];
    final keys = _keys[id];
    if (keys != null && keys.remove(key) && keys.isEmpty) _keys.remove(id);
  }

  @override
  void operator []=(String key, String value) {
    _drop(key);
    super[key] = value;
    (_keys[value] ??= {}).add(key);
  }

  @override
  void clear() {
    super.clear();
    _keys.clear();
  }

  @override
  String? remove(Object? key) {
    _drop(key);
    return super.remove(key);
  }

  @override
  bool containsValue(Object? value) => _keys.containsKey(value);

  /// The key [id] is registered at, if any.
  String? keyOf(String id) => _keys[id]?.first;

  /// Every key [id] is registered at.
  Iterable<String> keysOf(String id) => _keys[id] ?? const {};
}

/// The pages that count as unreadable for the pages under them (0109) though a
/// file is registered for them, by id.
///
/// A page whose file could not be read when last looked at is [blocked]. Once
/// the file reads, or the page is closed, it waits until the header in use is
/// the one in its file ([settle]): that is judged when it is asked, so no step
/// that takes the header in has to let go.
class UnreadPages {
  final Map<String, bool> _waits = {}; // by id; false: the file didn't read
  final Map<String, (String, PageMeta?)> _headers = {}; // the last text of each

  // Scans are numbered as they begin to read. By path key: the last scan that had
  // begun when the file was last looked at; and the last scan of each folder.
  int _scans = 0;
  final Map<String, int> _seen = {}, _latest = {};

  Iterable<String> get ids => _waits.keys;
  bool has(String? id) => _waits.containsKey(id);
  bool blocked(String id) => _waits[id] == false;

  /// The file of [id] can't be read, or was not taken in. True if that is new.
  bool block(String id) {
    if (blocked(id)) return false;
    _waits[id] = false;
    return true;
  }

  /// The file of [id] reads, and is taken in.
  void reads(String? id) {
    if (id != null && has(id)) _waits[id] = true;
  }

  /// [id] is closed: what its screen showed may not be what its file says.
  void left(String id) => _waits.putIfAbsent(id, () => true);

  /// [id] is forgotten: the text of its file goes, and its wait too unless
  /// [hold], for a page whose header the screen still has.
  void forget(String id, {required bool hold}) {
    _headers.remove(id);
    if (!hold) _waits.remove(id);
  }

  /// The header in use of the closed page [id] was just taken from its file.
  void release(String id) {
    _waits.remove(id);
    _headers.remove(id);
  }

  /// A scan starts to read the files of the folder at [dir]: its number.
  int scanning(String dir) => _latest[dir] = ++_scans;

  /// A check has looked at the file at [key], and what it saw is applied.
  void seen(String key) => _seen[key] = _scans;

  /// Scan [scan] lists the file at [key]. False if what it read may be older than
  /// what a check or a later scan of the folder saw: also one that found no page
  /// there, or lists nothing.
  bool listing(String key, int scan) {
    if ((_seen[key] ?? 0) >= scan || (_latest[key.substring(0, key.lastIndexOf('/'))] ?? 0) > scan) return false;
    _seen[key] = scan - 1;
    return true;
  }

  /// Whether every one of the headers [inUse] of [id] lets the pages under it
  /// do no more than [inFile] does. The page is released then.
  bool settle(String id, Iterable<PageMeta> inUse, PageMeta? inFile) {
    if (inFile == null || inUse.isEmpty || !inUse.every((m) => _noLooser(m, inFile))) return false;
    release(id);
    return true;
  }

  static bool _noLooser(PageMeta a, PageMeta b) {
    if (a.parentId != b.parentId || a.rawBoxTypes?.text != b.rawBoxTypes?.text) return false;
    final x = a.aiAccess, y = b.aiAccess;
    return x == y || x != null && y != null && x.strictness > y.strictness;
  }

  /// The header of page [id] in [text], the last its file held; null if it
  /// holds none. Read once for each text.
  PageMeta? headerIn(String id, String? text) {
    if (text == null) return null;
    if (_headers[id] case (final t, final m) when identical(t, text)) return m;
    PageMeta? m;
    try {
      m = readPage(text).meta;
    } on PageFormatException {
      // Not a page: no header.
    }
    _headers[id] = (text, m = m?.id == id ? m : null);
    return m;
  }
}

/// The header that stands for page [id] above another, which isn't listed yet:
/// Guarded, as an unreadable one (0109), with [types] off.
PageMeta unlistedParent(String id, Iterable<String> types) =>
    types.fold(PageMeta.create(id: id, title: '', order: 0).withAiAccess(AiAccess.guarded), (m, t) => m.withBoxType(t, false));

/// Whether [folder] may hold the file of page [id]: always when that can't be
/// told. Only a folder that is there and surely has no such file says no: a page
/// not downloaded (its stub), one that can't be looked at and a folder that
/// can't be looked in (null: one that isn't available) say nothing.
bool mayHoldPage(String? folder, String id) {
  if (folder == null) return true;
  final path = PageStore(Directory(folder)).pathFor(id);
  if (hasStub(path)) return true;
  try {
    File(path).lengthSync();
    return true;
  } on PathNotFoundException {
    return !Directory(folder).existsSync() || FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound;
  } on FileSystemException {
    return true;
  }
}

/// Whether one of [folders] ([mayHoldPage]), by location, may hold page [id];
/// [besides]: a location the caller looks in itself.
bool mayHoldPageIn(Map<String, String?> folders, String id, {String? besides}) =>
    folders.entries.any((f) => f.key != besides && mayHoldPage(f.value, id));

/// The chains that the header first in [known], a page's as just read, counts
/// with: [known], on the chain above the page as listed, and, when it was
/// [moved] (it names another parent than the listed header does), the one
/// [there]. A new parent that isn't [listed] yet allows nothing: [types] are
/// those that can be off. One that surely isn't [inFolder] ends the chain, as in
/// the page tree (0027). They are never joined: only a chain's own last page
/// says whether it is whole (0109).
List<List<PageMeta>> chainsAsRead(
  List<PageMeta> known, {
  required bool moved,
  required bool listed,
  required List<PageMeta> Function() there,
  required bool Function() inFolder,
  required Iterable<String> types,
}) => [
  known,
  if (moved) listed ? there() : [known.first, if (inFolder()) unlistedParent(known.first.parentId!, types)],
];

/// The header [m] of a page that is not the one listed with its id, then those
/// above it in its own folder: the [listed] ones there, else those read ahead
/// ([readAbove]; null: surely no such page, which ends the chain as in the page
/// tree, 0027). One that is neither couldn't be read: [types] are off there.
/// A parent without the shape of a page id ([ids]) is none, and a loop ends at
/// its first repeat.
List<PageMeta> chainBeside(
  PageMeta m, {
  required RegExp ids,
  required PageMeta? Function(String id) listed,
  required Map<String, PageMeta?> above,
  required Iterable<String> types,
}) {
  final chain = [m], seen = {m.id};
  for (var to = m.parentId; to != null && seen.add(to) && ids.hasMatch(to); to = chain.last.parentId) {
    final h = listed(to) ?? above[to];
    if (h == null && above.containsKey(to)) break;
    chain.add(h ?? unlistedParent(to, types));
  }
  return chain;
}

/// [above] with what [read] finds of the pages above [headers] that [chainBeside]
/// would look for. One it can't tell of (null) is left out.
Future<Map<String, PageMeta?>> readAbove(
  Iterable<PageMeta> headers, {
  required RegExp ids,
  required PageMeta? Function(String id) listed,
  required Map<String, PageMeta?> above,
  required Future<({PageMeta? meta})?> Function(String id) read,
}) async {
  final out = {...above};
  for (final m in headers) {
    final seen = {m.id};
    for (var to = m.parentId; to != null && seen.add(to) && ids.hasMatch(to);) {
      if (listed(to) == null && !out.containsKey(to)) {
        final r = await read(to);
        if (r == null) break;
        out[to] = r.meta;
      }
      to = (listed(to) ?? out[to])?.parentId;
    }
  }
  return out;
}

/// The strictest AI access of a page among its [chains], each judged by itself.
AiAccess strictestAccess(Iterable<List<PageMeta>> chains, Binder? binder) =>
    chains.map((c) => effectiveAiAccess(c, binder: binder).value).reduce(AiAccess.strictest);

/// Whether box type [typeId] is allowed on every one of a page's [chains].
bool allowedOnAll(String typeId, Iterable<List<PageMeta>> chains, Binder? binder) =>
    chains.every((c) => effectiveBoxTypeAllowed(typeId, c, binder: binder).allowed);

/// The pages whose file was refused for a field that is there twice, by id, each
/// with the headers it can be read with (maybe none): those on screen ([shown]), and of
/// [rows] by file path. A refused file beside a page that is [listed], read from
/// another one, is a copy: it holds nothing.
Map<String, List<PageMeta>> refusedPages(
  Map<String, List<PageMeta>> shown,
  Map<String, List<PageMeta>> rows, {
  required bool Function(String id) listed,
}) {
  final out = {...shown};
  for (final MapEntry(key: path, value: headers) in rows.entries) {
    final name = path.split(RegExp(r'[\\/]')).last;
    final ids = {
      for (final h in headers) h.id,
      if (name.endsWith('.canvas')) name.substring(0, name.length - '.canvas'.length),
    };
    for (final id in ids) {
      if (!listed(id)) (out[id] = [...?out[id]]).addAll(headers);
    }
  }
  return out;
}

/// Whether every page of [chain] is the recorded parent of the one before it, and
/// none of those above the first [holds].
bool isWhole(List<PageMeta> chain, bool Function(String id) holds) {
  for (var i = 1; i < chain.length; i++) {
    if (chain[i - 1].parentId != chain[i].id || holds(chain[i].id)) return false;
  }
  return true;
}

/// [chain] of page [id], tightened when a page above it can't be read, or was
/// [refused] (with its own file too) for a field that is there twice: every
/// header that page can be read with counts, as Guarded, so its AI access and
/// the box types it disallows still reach the pages under it.
///
/// A page above that [holds] counts as Guarded with its last header; page
/// [id]'s own file does not count so. [headers]: those in use for a page, none
/// if it isn't listed. The tree ends a chain at a page it doesn't list, so the
/// parents are taken from the headers, and from the tree ([parentOf]) too: where
/// they differ, the strictest of all counts. Page [id] stays first.
List<PageMeta> chainAsRead(
  String id,
  List<PageMeta> chain, {
  required Map<String, List<PageMeta>> refused,
  required bool Function(String id) holds,
  required List<PageMeta> Function(String id) headers,
  required String? Function(String id) parentOf,
}) {
  final out = <PageMeta>[];
  var held = false;
  final seen = <String>{};
  final next = [id];
  while (next.isNotEmpty) {
    final at = next.removeLast();
    if (!seen.add(at)) continue;
    final own = headers(at);
    final readings = refused[at];
    if (at == id) out.addAll(own.take(1));
    if (readings != null || at != id && own.isEmpty) {
      // A page that isn't listed ends the chain, which is Guarded by that.
      if (readings != null) held = true;
      final all = [...own, ...?readings];
      if (all.isEmpty) all.add(PageMeta.create(id: at, title: '', order: 0));
      out.addAll(all.map((m) => m.withAiAccess(AiAccess.guarded)));
    } else if (at != id) {
      final h = holds(at);
      if (h || own.length > 1) held = true;
      out.addAll(h ? own.map((m) => m.withAiAccess(AiAccess.guarded)) : own);
    }
    next.addAll([for (final m in [...own, ...?readings]) m.parentId, parentOf(at)].nonNulls);
  }
  return held ? out : chain;
}
