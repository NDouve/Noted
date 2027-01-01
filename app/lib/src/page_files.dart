// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What the notebook knows of its page files, and what follows from it for the
// pages under a page whose file can't be read (0109).

import 'dart:collection';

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
