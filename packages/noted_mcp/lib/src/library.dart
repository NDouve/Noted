// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import 'package:noted_core/noted_core_read.dart';
// The core's read-only barrel leaves out storage code; the dataless check is
// imported directly (invariant_test.dart allows it).
// ignore: implementation_imports
import 'package:noted_core/src/storage/dataless.dart' show isDataless, stubTargetName;

import 'connection.dart' show BinderFolder;
import 'running_probe.dart';
import 'tools.dart' show boxDataVersions;

/// Where Noted keeps this device's files: `settings.json`, `binders.json`
/// and the default `pages` folder (`%APPDATA%\Noted` on Windows,
/// `~/.noted` elsewhere), as the app finds them.
Directory defaultDataDirectory() {
  final env = Platform.environment;
  final sep = Platform.pathSeparator;
  if (Platform.isWindows && env['APPDATA'] != null) {
    return Directory('${env['APPDATA']}${sep}Noted');
  }
  return Directory('${env['HOME'] ?? '.'}$sep.noted');
}

/// The note box type: always on in the app, so it can't be disallowed.
const String alwaysOnBoxType = 'noted.note';

/// One saved page as read from its file, with where it is and the AI
/// access that applies to it.
final class LibraryPage {
  LibraryPage(
    this.page,
    this.location,
    this.access, {
    this.locked = false,
    this.path,
    this.disallowed = const {},
    this.restrictedBy = const {},
  });

  final NotedPage page;

  /// The switchable box types this page disallows (the page, a page above it
  /// or the binder says so; module availability, 0166). Merge requests
  /// treat such a box as unsupported and never decode it; reads and search
  /// still show it (0111). The note type is always on in the app,
  /// so it is never in the set.
  final Set<String> disallowed;

  /// The ids of the page and of every page above it that [disallowed] was read
  /// from, those the library does not serve included.
  final Set<String> restrictedBy;

  /// The page file this was read from.
  final String? path;

  /// The folder (standalone) or binder it is in.
  final LibraryLocation location;

  /// The AI access that applies (own, inherited or the default), by the
  /// same rules as the app (`effectiveAiAccess`). Guarded whatever the
  /// headers say when the page, or a page above it, has more than one copy
  /// ([NotedLibrary.ambiguous]).
  final AiAccess access;

  /// Whether the page is in a locked binder: hidden from page AI whatever its
  /// access. (An AI box on it can still be reached by its box code.)
  final bool locked;

  String get id => page.id;
  String get title => page.meta.title.trim().isEmpty ? 'Untitled page' : page.meta.title.trim();
}

/// A folder of pages: a standalone folder, or a binder.
final class LibraryLocation {
  LibraryLocation(this.path, {this.binder, this.proposals = const []});

  final String path;

  /// The binder, for a binder folder.
  final Binder? binder;

  /// The tracker proposals of the binder: its file's records merged by id with
  /// those of its counting copies ([NotedLibrary.stewardCopies]), as saved.
  final List<TrackerProposalEntry> proposals;

  String get name => binder == null ? 'Pages' : (binder!.title.trim().isEmpty ? 'Binder' : binder!.title.trim());
}

/// What a folder listing found.
enum FolderState { absent, failed, listed }

/// The page ids a `.canvas` file counts for (see [fileIdsOf]).
final class FileIds {
  const FileIds(this.ids, {this.unknown = false});

  /// The ids the file is, or may be.
  final Set<String> ids;

  /// The file can't be read and its name carries no id: it may be any page.
  final bool unknown;

  @override
  bool operator ==(Object other) =>
      other is FileIds && other.unknown == unknown && other.ids.length == ids.length && other.ids.containsAll(ids);

  @override
  int get hashCode => Object.hash(unknown, ids.length);
}

/// One folder as listed by a library load: its state and, if listed, each
/// `*.canvas` path with the ids it counts for.
final class FolderListing {
  FolderListing(this.state, [Map<String, FileIds>? carried, Map<String, String>? stats])
    : carried = carried ?? const {},
      stats = stats ?? const {};

  final FolderState state;
  final Map<String, FileIds> carried;

  /// Each listed file's size and modified time, as one string.
  final Map<String, String> stats;
}

/// The bytes and listings a load worked from, kept only for a closed write
/// (`keepSources`), so that it can show under its hold that the eligibility
/// inputs did not change. An absent file is recorded as null.
final class LibrarySources {
  final Map<String, List<int>?> files = {};
  final Map<String, FolderListing> listings = {};

  /// Every listed binder's file: whether it could be used (present, readable
  /// and parsing as a binder).
  final Map<String, bool> binderUsable = {};

  /// The binder id `binders.json` records for each listed binder, by the binder
  /// file path, when it records one.
  final Map<String, String> recordedIds = {};

  /// The files refused for a field that is there twice, each with the ids its
  /// headers count for ([fileIdsOf]).
  final Map<String, Set<String>> refused = {};
}

/// Every saved page this device can reach, read from the page files only
/// (never from a running app's screen), with the AI access of each.
///
/// Reading never writes: no folder is created, no file is changed.
final class NotedLibrary {
  NotedLibrary._(this.pages, this.folders, this.standalone, this.sources, this.ambiguous, this.allAmbiguous, [this.binders = const [], this.unusableBinders = const [], this.pageFilesRead = const {}]);

  /// Every listed binder folder whose binder file could be used, in listing
  /// order, with or without readable pages.
  final List<LibraryLocation> binders;

  /// Every listed binder folder whose binder file couldn't be used, with the
  /// binder id `binders.json` records for it (null: none recorded).
  final List<({String path, String? binderId})> unusableBinders;

  /// The standalone folders (one tree together).
  final List<String> standalone;

  /// Kept bytes and listings, only after a load with `keepSources`.
  final LibrarySources? sources;

  /// Every page file the load listed, by its [filePathKey]: whether it could be read. One
  /// that couldn't (not downloaded too, and the running lock) counts for its
  /// name's ids only.
  final Map<String, bool> pageFilesRead;

  /// The folders the library listed (standalone folders and binders). The
  /// closed-app writer may replace page files in these folders only.
  final List<String> folders;

  /// All readable pages, Privileged, Guarded and locked ones included; the
  /// tools filter them. One entry per id per tree.
  final List<LibraryPage> pages;

  /// The page ids with more than one file across every folder listed (a file
  /// the server can't use counts for the id it may carry). The app's choice
  /// between same-id files is in its memory only (0137), so none of these is
  /// served by page access; they are all Guarded, and so is everything under
  /// them.
  final Set<String> ambiguous;

  /// Something that may hold a copy of any page could not be read or listed:
  /// no id can be trusted for this load.
  final bool allAmbiguous;

  /// Whether [id] has more than one copy, or may have ([allAmbiguous]).
  bool isAmbiguous(String id) => allAmbiguous || ambiguous.contains(id);

  LibraryPage? page(String id) {
    for (final p in pages) {
      if (p.id == id) return p;
    }
    return null;
  }

  /// This library with the page file at [path] at [aside], where it was moved.
  NotedLibrary withPageAt(String path, String aside) => NotedLibrary._(
    [
      for (final p in pages)
        !isSameFilePath(p.path, path)
            ? p
            : LibraryPage(p.page, p.location, p.access, locked: p.locked, path: aside, disallowed: p.disallowed, restrictedBy: p.restrictedBy),
    ],
    folders,
    standalone,
    sources,
    ambiguous,
    allAmbiguous,
    binders,
    unusableBinders,
    pageFilesRead,
  );

  /// This library without the folders at [paths] ([LibraryLocation.path]), as if
  /// they weren't listed; an id with a copy in one stays [ambiguous].
  NotedLibrary without(Set<String> paths) => paths.isEmpty
      ? this
      : NotedLibrary._(
          [for (final p in pages) if (!paths.contains(p.location.path)) p],
          [for (final f in folders) if (!paths.contains(f)) f],
          [for (final f in standalone) if (!paths.contains(f)) f],
          sources,
          ambiguous,
          allAmbiguous,
          [for (final b in binders) if (!paths.contains(b.path)) b],
          [for (final b in unusableBinders) if (!paths.contains(b.path)) b],
          pageFilesRead,
        );

  /// Reads the folders listed by the app in [dataDir]: its `pages` folder,
  /// the default page folder in `settings.json`, and the standalone folders
  /// and binders in `binders.json`.
  static Future<NotedLibrary> load(Directory dataDir, {bool keepSources = false}) async {
    final sep = Platform.pathSeparator;
    final identity = await LockIdentity.of(dataDir);
    final kept = keepSources ? LibrarySources() : null;
    var allAmbiguous = false;
    Future<Map<String, Object?>> readJson(String name) async {
      final r = await _readJson(identity, '${dataDir.path}$sep$name', kept);
      if (r.unreadable) allAmbiguous = true;
      return r.json;
    }

    final settings = await readJson('settings.json');
    final binders = await readJson('binders.json');

    // Each folder once, whatever its spelling or the lists it is in; the first
    // spelling is used.
    final spelling = <String, String>{};
    Future<List<String>> distinct(Iterable<String> paths) async {
      final out = <String>[];
      for (final p in paths) {
        final s = spelling.putIfAbsent(await normalizedPath(p), () => p);
        if (!out.contains(s)) out.add(s);
      }
      return out;
    }

    final standalone = await distinct([
      '${dataDir.path}${sep}pages',
      if (settings['defaultPageFolder'] case final String p when p.isNotEmpty) p,
      for (final p in _strings(binders['standaloneFolders'])) p,
    ]);
    final binderPaths = await distinct(_strings(binders['binders']));
    // The binder id each listed folder held when the app last wrote the list
    // (`binderIds`, keyed by the folder path as written in `binders`), by the
    // folder's normal form. The app writes desktop paths absolute, so the keys
    // resolve as the `binders` strings do.
    final recorded = <String, String>{};
    if (binders['binderIds'] case final Map<Object?, Object?> ids) {
      for (final e in ids.entries) {
        if (e.key case final String k when e.value is String && (e.value as String).isNotEmpty) {
          recorded[await normalizedPath(k)] = e.value as String;
        }
      }
    }

    // Every listed folder is listed and counted first, whatever its binder
    // file says; a file is counted once however it is reached.
    final scans = <String, _FolderScan>{};
    final bySpelling = <String, _FolderScan>{};
    final counts = <String, Set<String>>{};
    for (final path in [...standalone, ...binderPaths]) {
      final key = await normalizedPath(path);
      final done = scans[key];
      if (done != null) {
        bySpelling[path] = done;
        continue;
      }
      final s = await _scanFolder(identity, path, kept);
      scans[key] = s;
      bySpelling[path] = s;
      if (s.state == FolderState.failed) allAmbiguous = true;
      for (final e in s.carried.entries) {
        if (e.value.unknown) allAmbiguous = true;
        final name = e.key.split(RegExp(r'[\\/]')).last;
        final fileKey = '$key/${Platform.isWindows ? name.toLowerCase() : name}';
        for (final id in e.value.ids) {
          counts.putIfAbsent(id, () => {}).add(fileKey);
        }
      }
    }
    final ambiguous = {
      for (final e in counts.entries)
        if (e.value.length > 1) e.key,
    };
    // A page refused for a field that is there twice holds the pages under it
    // as an ambiguous one does.
    final refused = {for (final s in scans.values) ...s.refused.keys};
    bool isAmb(String id) => allAmbiguous || ambiguous.contains(id) || refused.contains(id);
    // By the spelling `distinct` fixed for each folder.
    _FolderScan scanOf(String path) => bySpelling[path] ?? _FolderScan(FolderState.failed, const [], const {});

    final pages = <LibraryPage>[];
    // Standalone folders share one tree, as in the app.
    final loose = <(NotedPage, LibraryLocation, String)>[];
    // Every header found, copies [choosePages] drops included: they count for
    // the box type rules (strict reading), though they are not served. So do
    // those of a page refused for a field that is there twice.
    final looseHeaders = <PageMeta>[];
    final looseRefused = <String, List<PageMeta>>{};
    for (final path in standalone) {
      final loc = LibraryLocation(path);
      for (final e in scanOf(path).refused.entries) {
        (looseRefused[e.key] ??= []).addAll(e.value);
      }
      for (final (p, _) in scanOf(path).found) {
        looseHeaders.add(p.meta);
      }
      for (final (p, file) in choosePages(scanOf(path).found)) {
        loose.add((p, loc, file));
      }
    }
    pages.addAll(_withAccess(loose, binder: null, locked: false, isAmb: isAmb, allHeaders: looseHeaders, refused: looseRefused));
    final standaloneCount = pages.length;
    // The binder entries of a folder that is listed as standalone too.
    final alsoStandalone = <String, int>{};
    final unusableShared = <String>{};
    final binderLocations = <LibraryLocation>[];
    final unusableBinders = <({String path, String? binderId})>[];
    for (final path in binderPaths) {
      final binder = await _readBinder(
        identity,
        Directory(path),
        kept,
        recorded[await normalizedPath(path)],
      );
      // A binder that is missing, can't be read or doesn't parse is left out
      // whole. A locked one is kept, marked: page AI never sees its pages, but
      // its AI boxes stay reachable by their codes.
      if (binder == null) {
        unusableBinders.add((path: path, binderId: recorded[await normalizedPath(path)]));
        // Its folder also listed as standalone: the binder's rules are unknown,
        // so those pages are served Guarded and locked (the stricter of the two).
        if (standalone.contains(path)) unusableShared.add(path);
        continue;
      }
      final copies = await stewardCopies(identity, path);
      final proposals = mergeTrackerProposals(binder.trackerProposalEntries ?? const [], [
        for (final c in copies)
          if (c.binder != null && c.binder!.id == binder.id) ...[?c.binder!.trackerProposalEntries],
      ]).entries;
      final loc = LibraryLocation(path, binder: binder, proposals: proposals);
      binderLocations.add(loc);
      final own = [for (final (p, file) in choosePages(scanOf(path).found)) (p, loc, file)];
      final made = _withAccess(
        own,
        binder: binder,
        locked: isLockedBinder(binder),
        isAmb: isAmb,
        allHeaders: [for (final (p, _) in scanOf(path).found) p.meta],
        refused: scanOf(path).refused,
      );
      for (final p in made) {
        if (standalone.contains(path) && p.path != null) alsoStandalone[p.path!] = pages.length;
        pages.add(p);
      }
    }
    for (var i = 0; i < standaloneCount; i++) {
      final a = pages[i];
      if (unusableShared.contains(a.location.path)) {
        pages[i] = LibraryPage(
          a.page,
          a.location,
          AiAccess.guarded,
          locked: true,
          path: a.path,
          // The binder's choices are unknown: every switchable type is off.
          disallowed: {...a.disallowed, for (final t in boxDataVersions.keys) if (t != alwaysOnBoxType) t},
          restrictedBy: a.restrictedBy,
        );
      }
    }
    // A folder listed both as standalone and as a binder is served with the
    // stricter of its two accesses, in both trees (nothing more openly than
    // either list alone would), and the reconciled access reaches every page
    // under a reconciled page in its own tree (a page is never looser than any
    // ancestor's, and a locked page locks the pages under it). A child's other
    // entry, in another shared folder, is then tightened in turn, so both steps
    // repeat until nothing changes. They only tighten, so the loop ends (also
    // for parents that loop).
    if (alsoStandalone.isNotEmpty || unusableShared.isNotEmpty) {
      final byFile = <String, List<int>>{};
      final trees = <String?, List<int>>{};
      for (var i = 0; i < pages.length; i++) {
        final p = pages[i];
        if (p.path != null) byFile.putIfAbsent(p.path!, () => []).add(i);
        trees.putIfAbsent(p.location.binder == null ? null : p.location.path, () => []).add(i);
      }
      var changed = true;
      while (changed) {
        changed = false;
        void set(int i, AiAccess a, bool l, [Set<String>? off]) {
          final p = pages[i];
          final o = off ?? p.disallowed;
          if (a == p.access && l == p.locked && o.length == p.disallowed.length) return;
          pages[i] = LibraryPage(p.page, p.location, a, locked: l, path: p.path, disallowed: o, restrictedBy: p.restrictedBy);
          changed = true;
        }

        // The entries of one file share the strictest access, any lock and every
        // disallowed type.
        for (final idx in byFile.values) {
          if (idx.length < 2) continue;
          var a = pages[idx.first].access;
          var l = false;
          final off = <String>{};
          for (final i in idx) {
            a = AiAccess.strictest(a, pages[i].access);
            l = l || pages[i].locked;
            off.addAll(pages[i].disallowed);
          }
          for (final i in idx) {
            set(i, a, l, off);
          }
        }
        for (final idx in trees.values) {
          final at = {for (final i in idx) pages[i].id: i};
          final base = {for (final i in idx) pages[i].id: pages[i].access};
          for (final i in idx) {
            var a = base[pages[i].id]!;
            final seen = <String>{pages[i].id};
            var up = pages[i].page.meta.parentId;
            while (up != null && seen.add(up)) {
              final k = at[up];
              if (k == null) break;
              a = AiAccess.strictest(a, base[up]!);
              up = pages[k].page.meta.parentId;
            }
            final p = pages[i];
            var l = p.locked;
            final seenL = <String>{p.id};
            var upL = p.page.meta.parentId;
            while (!l && upL != null && seenL.add(upL)) {
              final k = at[upL];
              if (k == null) break;
              l = pages[k].locked;
              upL = pages[k].page.meta.parentId;
            }
            // Every disallowed type of a page above reaches the page too.
            final o = {...p.disallowed};
            final seenO = <String>{p.id};
            var upO = p.page.meta.parentId;
            while (upO != null && seenO.add(upO)) {
              final k = at[upO];
              if (k == null) break;
              o.addAll(pages[k].disallowed);
              upO = pages[k].page.meta.parentId;
            }
            set(i, a, l, o);
          }
        }
      }
    }
    return NotedLibrary._(pages, [...standalone, ...binderPaths], standalone, kept, ambiguous, allAmbiguous, binderLocations, unusableBinders, {for (final s in scans.values) ...s.read});
  }

  /// The library of a remote connector: the binder folders it serves, as read
  /// into [folders], without this device's data folder, a standalone folder or a
  /// file access. As strict as [load]: every folder's files are counted, those
  /// of a locked, unusable or not granted binder too, and a folder that couldn't
  /// be listed makes every id ambiguous. Only granted binders give [binders] and
  /// [pages]. Throws a [FormatException] that names nothing if [folders] can't
  /// be what a source read.
  static NotedLibrary fromFolders(List<BinderFolder> folders) {
    final ids = <String>{}, grantedIds = <String>{};
    final scans = <String, _FolderScan>{};
    final counts = <String, Set<String>>{};
    var allAmbiguous = false;
    for (final f in folders) {
      if (f.folderId.isEmpty || f.binderId.isEmpty || !ids.add(f.folderId)) throw const FormatException('A folder is there twice.');
      if (f.granted && !grantedIds.add(f.binderId)) throw const FormatException('A binder is there twice.');
      if (f.state != FolderState.listed && f.files.isNotEmpty) throw const FormatException('Files in a folder that was not listed.');
      final s = scans[f.folderId] = _scanFiles(f);
      if (s.state == FolderState.failed) allAmbiguous = true;
      for (final e in s.carried.entries) {
        if (e.value.unknown) allAmbiguous = true;
        for (final id in e.value.ids) {
          (counts[id] ??= {}).add(e.key);
        }
      }
    }
    final ambiguous = {
      for (final e in counts.entries)
        if (e.value.length > 1) e.key,
    };
    final refused = {for (final s in scans.values) ...s.refused.keys};
    bool isAmb(String id) => allAmbiguous || ambiguous.contains(id) || refused.contains(id);
    final pages = <LibraryPage>[];
    final binders = <LibraryLocation>[];
    final unusable = <({String path, String? binderId})>[];
    for (final f in folders) {
      if (!f.granted) continue;
      final binder = usableBinder(f.files[binderFileName], f.binderId);
      if (binder == null) {
        unusable.add((path: f.folderId, binderId: f.binderId));
        continue;
      }
      final proposals = mergeTrackerProposals(binder.trackerProposalEntries ?? const [], [
        for (final e in f.files.entries)
          if (isStewardCopyName(e.key))
            if (stewardCopyOf(e.key, e.value).binder case final copy? when copy.id == binder.id) ...[?copy.trackerProposalEntries],
      ]).entries;
      final loc = LibraryLocation(f.folderId, binder: binder, proposals: proposals);
      binders.add(loc);
      final scan = scans[f.folderId]!;
      pages.addAll(
        _withAccess(
          [for (final (p, file) in choosePages(scan.found)) (p, loc, file)],
          binder: binder,
          locked: isLockedBinder(binder),
          isAmb: isAmb,
          allHeaders: [for (final (p, _) in scan.found) p.meta],
          refused: scan.refused,
        ),
      );
    }
    return NotedLibrary._(pages, const [], const [], null, ambiguous, allAmbiguous, binders, unusable);
  }

  // [_scanFolder] over files already read. A path is <folder id>/<name>.
  static _FolderScan _scanFiles(BinderFolder folder) {
    final found = <(NotedPage, String)>[];
    final refused = <String, List<PageMeta>>{};
    final carried = <String, FileIds>{};
    for (final e in folder.files.entries) {
      final name = e.key;
      if (name.isEmpty || name == '.' || name == '..' || name.contains(RegExp(r'[\\/\x00]'))) {
        throw const FormatException('Not a file name.');
      }
      final target = stubTargetName(name);
      if (target != null) {
        // Not downloaded: a page that is there and can't be read.
        if (target.endsWith('.canvas') && !folder.files.containsKey(target)) {
          carried['${folder.folderId}/$target'] = fileIdsOf(target, null);
        }
        continue;
      }
      if (!name.endsWith('.canvas')) continue;
      final path = '${folder.folderId}/$name';
      final bytes = e.value;
      carried[path] = bytes == null ? fileIdsOf(path, null) : _readFound(path, bytes, found, refused);
    }
    return _FolderScan(folder.state, found, carried, refused: refused);
  }

  // Reads the page file [path] into [found], or if it is refused for a field
  // that is there twice, its headers into [refused] by every id it may carry.
  // Returns the ids it counts for, as [fileIdsOf] would, from this one parse.
  static FileIds _readFound(
    String path,
    List<int> bytes,
    List<(NotedPage, String)> found,
    Map<String, List<PageMeta>> refused, [
    LibrarySources? kept,
  ]) {
    try {
      final page = readPage(decodePageBytes(bytes));
      found.add((page, path));
      return FileIds({page.id});
    } on DuplicatePageFieldException catch (ex) {
      final ids = {..._unusableIds(path, bytes), ..._refusedIds(path, ex.headers)};
      kept?.refused[path] = ids;
      for (final id in ids) {
        (refused[id] ??= []).addAll(ex.headers);
      }
      return FileIds(ids);
    } on Object {
      // Doesn't parse: not given out, but it may be a copy.
      return FileIds(_unusableIds(path, bytes));
    }
  }

  static List<LibraryPage> _withAccess(
    List<(NotedPage, LibraryLocation, String)> pages, {
    required Binder? binder,
    required bool locked,
    required bool Function(String id) isAmb,
    Iterable<PageMeta> allHeaders = const [],
    Map<String, List<PageMeta>> refused = const {},
  }) {
    // One entry per page id (the first copy is kept). If copies of an id
    // disagree, the strictest access of any copy applies.
    final metas = <String, PageMeta>{};
    final first = <String, (NotedPage, LibraryLocation, String)>{};
    // Every header found for the box type rules (copies not served included).
    final copies = <String, List<PageMeta>>{};
    for (final m in allHeaders) {
      copies.putIfAbsent(m.id, () => []).add(m);
    }
    // Every header of a refused file counts for every id that file may carry.
    for (final e in refused.entries) {
      copies.putIfAbsent(e.key, () => []).addAll(e.value);
    }
    for (final e in pages) {
      if (allHeaders.isEmpty) copies.putIfAbsent(e.$1.id, () => []).add(e.$1.meta);
      metas.putIfAbsent(e.$1.id, () => e.$1.meta);
      first.putIfAbsent(e.$1.id, () => e);
    }
    final access = <String, AiAccess>{};
    final off = <String, Set<String>>{};
    final from = <String, Set<String>>{};
    for (final (p, _, _) in pages) {
      // Each copy starts its chain from its own header. A parent that is
      // missing, unreadable or looping ends the chain, and the core then
      // starts from the app default (the page is not the top).
      final chain = <PageMeta>[p.meta];
      final seen = <String>{p.id};
      var at = p.meta.parentId;
      // A page with more than one copy, or under such a page, can't take its
      // access from either copy: Guarded.
      var unsure = isAmb(p.id);
      while (at != null && seen.add(at)) {
        if (isAmb(at)) unsure = true;
        final m = metas[at];
        if (m == null) break;
        chain.add(m);
        at = m.parentId;
      }
      final a = unsure ? AiAccess.guarded : effectiveAiAccess(chain, binder: binder).value;
      final before = access[p.id];
      access[p.id] = before == null ? a : AiAccess.strictest(before, a);
      // Module availability by the core's rule, read strictly: every copy of
      // the page and of every page above it counts, so a type any of them
      // disallows is off for the page (never decoded when unsure).
      final all = <PageMeta>[];
      final walked = <String>{};
      final queue = <String>[p.id];
      while (queue.isNotEmpty) {
        final id = queue.removeLast();
        if (!walked.add(id)) continue;
        for (final m in copies[id] ?? const <PageMeta>[]) {
          all.add(m);
          if (m.parentId != null) queue.add(m.parentId!);
        }
      }
      (from[p.id] ??= {}).addAll(walked);
      final types = <String>{
        if (binder != null) ...binder.boxTypeChoices.keys,
        for (final m in all) ...m.boxTypeChoices.keys,
      };
      (off[p.id] ??= {}).addAll([
        for (final t in types)
          if (t != alwaysOnBoxType && !effectiveBoxTypeAllowed(t, [p.meta, ...all], binder: binder).allowed) t,
      ]);
    }
    return [
      for (final (p, loc, file) in first.values)
        LibraryPage(p, loc, access[p.id]!, locked: locked, path: file, disallowed: Set.unmodifiable(off[p.id]!), restrictedBy: Set.unmodifiable(from[p.id]!)),
    ];
  }

  static Iterable<String> _strings(Object? list) =>
      list is List ? list.whereType<String>().where((s) => s.isNotEmpty) : const [];

  static String _decode(List<int> bytes) => utf8.decode(bytes);

  /// The page id [bytes] read as, or null if they don't read as a page.
  static String? pageIdOf(List<int> bytes) {
    try {
      return readPage(decodePageBytes(bytes)).id;
    } on Object {
      return null;
    }
  }

  // The JSON file's content (empty if absent or damaged). [unreadable]: it is
  // there but its bytes can't be read (`readBytes` says null for both).
  static Future<({Map<String, Object?> json, bool unreadable})> _readJson(
    LockIdentity identity,
    String path,
    LibrarySources? kept,
  ) async {
    final bytes = await identity.readBytes(path);
    kept?.files[path] = bytes;
    if (bytes == null) return (json: const <String, Object?>{}, unreadable: await _exists(path));
    try {
      final json = jsonDecode(_decode(bytes));
      return (json: json is Map<String, Object?> ? json : const <String, Object?>{}, unreadable: false);
    } on Object {
      return (json: const <String, Object?>{}, unreadable: false);
    }
  }

  static Future<bool> _exists(String path) async {
    try {
      return await File(path).exists();
    } on Object {
      return true;
    }
  }

  /// The bytes of [path] as [identity] reads them, or null when the file is
  /// not downloaded (it is not read: a read would download it) or can't be
  /// read. The re-check of recorded sources reads only through this.
  static Future<List<int>?> readSource(LockIdentity identity, String path) async =>
      isDataless(path) ? null : await identity.readBytes(path);

  static Future<Binder?> _readBinder(
    LockIdentity identity,
    Directory dir,
    LibrarySources? kept,
    String? recordedId,
  ) async {
    // Not downloaded: not read, like a binder file that can't be read.
    final bytes = isDataless(binderFilePath(dir.path))
        ? null
        : await identity.readBytes(binderFilePath(dir.path));
    kept?.files[binderFilePath(dir.path)] = bytes;
    final binder = usableBinder(bytes, recordedId);
    kept?.binderUsable[binderFilePath(dir.path)] = binder != null;
    if (recordedId != null) kept?.recordedIds[binderFilePath(dir.path)] = recordedId;
    return binder;
  }

  /// The binder [bytes] read as, or null if it can't be used: the bytes don't
  /// parse (as [binderOf]), or [recordedId] is given and the binder's id is
  /// another. A folder that holds another binder than `binders.json` records
  /// is unusable here as a damaged one is: its rules are unknown. Used at load
  /// and again at a closed write's hold-time recheck.
  static Binder? usableBinder(List<int>? bytes, String? recordedId) {
    final binder = binderOf(bytes);
    if (binder == null) return null;
    if (recordedId != null && binder.id != recordedId) return null;
    return binder;
  }

  /// The binder [bytes] read as, or null if there are none, they aren't text
  /// or they don't parse (damaged, or a newer format).
  static Binder? binderOf(List<int>? bytes) {
    if (bytes == null) return null;
    try {
      return Binder.parse(_decode(bytes));
    } on Object {
      return null;
    }
  }

  /// The binder file of the binder folder [folder].
  static String binderFilePath(String folder) => '$folder${Platform.pathSeparator}$binderFileName';

  /// The binder-file copies beside [folder]'s binder file that the steward
  /// counts (rule 2 of the curator stage 1 design): each `noted-binder*.json`
  /// other than the binder file, read now. One not downloaded, or that can't
  /// be read, is unusable; a folder that can't be listed gives one unusable
  /// entry for itself.
  static Future<List<StewardCopy>> stewardCopies(LockIdentity identity, String folder) async {
    final out = <StewardCopy>[];
    try {
      await for (final e in Directory(folder).list(followLinks: false)) {
        if (e is! File) continue;
        final name = e.path.split(RegExp(r'[\\/]')).last;
        final target = stubTargetName(name);
        if (target != null) {
          if (!isStewardCopyName(target)) continue;
          final real = '$folder${Platform.pathSeparator}$target';
          if (FileSystemEntity.typeSync(real, followLinks: false) != FileSystemEntityType.notFound) continue;
          out.add(StewardCopy.unusable(real));
          continue;
        }
        if (!isStewardCopyName(name)) continue;
        out.add(stewardCopyOf(e.path, await readSource(identity, e.path)));
      }
    } on FileSystemException {
      out.add(StewardCopy.unusable(folder));
    }
    out.sort((a, b) => a.path.compareTo(b.path));
    return out;
  }

  /// Every `*.canvas` file in [folder] as the steward reads it (rule 3), read
  /// now: parsed pages, and files that can't be read with the page ids their
  /// names carry. [typeAllowed] says whether a parsed page's chain allows the
  /// steward box type. A folder that can't be listed gives one unreadable
  /// entry that may hold any page.
  static Future<List<StewardPageFile>> stewardPageFiles(
    LockIdentity identity,
    String folder,
    bool Function(NotedPage page) typeAllowed,
  ) async {
    final out = <StewardPageFile>[];
    try {
      // A page being replaced is briefly absent (set aside, its new bytes
      // still a temporary file): listed again shortly, and if still so it
      // counts as unreadable, never as a page without the box (rule 4).
      var listed = <FileSystemEntity>[];
      var replacing = <String>{};
      // Every page name a listing showed: one that the last listing no longer
      // shows is unreadable too, never no page.
      final shown = <String>{};
      for (var tries = 0; ; tries++) {
        listed = await Directory(folder).list(followLinks: false).toList();
        replacing = pagesBeingReplaced(listed);
        shown
          ..addAll(_pageNames(listed))
          ..addAll(replacing);
        await listedHookForTest?.call(folder, tries);
        if (replacing.isEmpty || tries == 4) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      for (final name in {...replacing, ...shown.difference(_pageNames(listed))}) {
        final path = '$folder${Platform.pathSeparator}$name';
        out.add(StewardPageFile.unreadable(path, mayBe: nameIds(path)));
      }
      await filesListedHookForTest?.call(folder);
      for (final e in listed) {
        if (e is! File) continue;
        final real = stubbedPagePath(e.path);
        if (real != null) {
          out.add(StewardPageFile.unreadable(real, mayBe: nameIds(real)));
          continue;
        }
        if (!e.path.endsWith('.canvas')) continue;
        final bytes = await readSource(identity, e.path);
        if (bytes == null) {
          if (await identity.isLockFile(e.path)) continue;
          out.add(StewardPageFile.unreadable(e.path, mayBe: nameIds(e.path)));
          continue;
        }
        try {
          final page = readPage(decodePageBytes(bytes));
          out.add(StewardPageFile.read(e.path, page, stewardTypeAllowed: typeAllowed(page)));
        } on Object {
          out.add(StewardPageFile.unreadable(e.path, mayBe: fileIdsOf(e.path, bytes).ids));
        }
      }
    } on FileSystemException {
      out.add(StewardPageFile.unreadable(folder));
    }
    return out;
  }

  // The page names [listed] shows: each `*.canvas` file, a cloud stub as the
  // page it stands for.
  static Set<String> _pageNames(List<FileSystemEntity> listed) => {
    for (final e in listed)
      if (e is File)
        if (e.path.split(RegExp(r'[\\/]')).last case final name)
          if (stubTargetName(name) ?? name case final real)
            if (real.endsWith('.canvas')) real,
  };

  /// Test seam: awaited after each of [stewardPageFiles]'s listings of a folder
  /// ([tries] counts them from 0).
  static Future<void> Function(String folder, int tries)? listedHookForTest;

  /// Test seam: awaited after [stewardPageFiles] lists a folder, before it
  /// reads the files.
  static Future<void> Function(String folder)? filesListedHookForTest;

  /// The `*.canvas` names in [listed] that are absent while a replace's aside
  /// (`.cas-old`, `.cas-verified`) is there. A replace moves the page aside
  /// before it is absent; a lone `.tmp` is a crashed save's, never swept, and
  /// says nothing about the page.
  static Set<String> pagesBeingReplaced(List<FileSystemEntity> listed) {
    final names = {for (final e in listed) e.path.split(RegExp(r'[\\/]')).last};
    final leftover = RegExp(r'^(.+\.canvas)\..+\.(cas-old|cas-verified)$');
    return {
      for (final n in names)
        if (leftover.firstMatch(n)?.group(1) case final page?)
          if (!names.contains(page)) page,
    };
  }

  /// The page path a `.<name>.icloud` stub at [path] stands for, when it is a
  /// page's stub and the page file itself is not there; else null. The library
  /// and the closed write's recheck list a stub as that path, so both count it
  /// the same way.
  static String? stubbedPagePath(String path) {
    final cut = path.lastIndexOf(RegExp(r'[\\/]'));
    final target = stubTargetName(path.substring(cut + 1));
    if (target == null || !target.endsWith('.canvas')) return null;
    final real = '${path.substring(0, cut + 1)}$target';
    return FileSystemEntity.typeSync(real, followLinks: false) == FileSystemEntityType.notFound ? real : null;
  }

  /// The page file that the listed file [path] stands for: itself, or for a
  /// `.<name>.icloud` stub the page `<name>`, a file that is there and can't be
  /// read (the page file itself, if it is there too, speaks for itself). Null
  /// when it is none.
  static String? pageFileOf(String path) =>
      stubTargetName(path.split(RegExp(r'[\\/]')).last) != null ? stubbedPagePath(path) : (path.endsWith('.canvas') ? path : null);

  /// The page files of the folder [path] as a load lists them ([pageFileOf]),
  /// none when it isn't there. Throws when it can't be listed.
  static List<String> pageFilesNow(String path) {
    final folder = Directory(path);
    return [
      if (folder.existsSync())
        for (final e in folder.listSync())
          if (e is File) ?pageFileOf(e.path),
    ];
  }

  /// The page files in [dir], as a load lists them ([pageFileOf]), each with its
  /// [fileSignature], and the listing's state.
  static Future<(FolderState, List<(String, String)>)> listPages(Directory dir) async {
    final names = <(String, String)>[];
    try {
      if (!await dir.exists()) return (FolderState.absent, names);
      await for (final e in dir.list()) {
        if (e is! File) continue;
        final path = pageFileOf(e.path);
        if (path != null) names.add((path, await fileSignature(e.path)));
      }
    } on FileSystemException {
      return (FolderState.failed, const <(String, String)>[]);
    }
    return (FolderState.listed, names);
  }

  /// The ids the page file [path] with [bytes] (null: can't be read) counts for
  /// ([fileIdsOf]).
  static FileIds idsOf(String path, List<int>? bytes) => fileIdsOf(path, bytes, parsedId: bytes == null ? null : pageIdOf(bytes));

  /// The `*.canvas` files in [path]: each that reads as a page, and the ids
  /// every file counts for.
  static Future<_FolderScan> _scanFolder(LockIdentity identity, String path, LibrarySources? kept) async {
    final dir = Directory(path);
    final found = <(NotedPage, String)>[];
    final refused = <String, List<PageMeta>>{};
    final carried = <String, FileIds>{};
    final stats = <String, String>{};
    final read = <String, bool>{};
    try {
      if (!await dir.exists()) {
        kept?.listings[dir.path] = FolderListing(FolderState.absent);
        return _FolderScan(FolderState.absent, const [], const {});
      }
      await for (final e in dir.list()) {
        if (e is! File) continue;
        final real = pageFileOf(e.path);
        if (real == null) continue;
        stats[real] = await fileSignature(e.path);
        // A stub, or a page that is not downloaded, is never read: it counts like
        // an unreadable one (its name's ids, or any page without them).
        if (real != e.path || isDataless(real)) {
          carried[real] = fileIdsOf(real, null);
          read[filePathKey(real)] = false;
          continue;
        }
        final bytes = await identity.readBytes(e.path);
        kept?.files[e.path] = bytes;
        read[filePathKey(e.path)] = bytes != null;
        if (bytes != null) {
          carried[e.path] = _readFound(e.path, bytes, found, refused, kept);
          continue;
        }
        // The lock file (or a link to it) is not a page file: it counts for nothing.
        carried[e.path] = await identity.isLockFile(e.path) ? const FileIds({}) : fileIdsOf(e.path, null);
      }
    } on FileSystemException {
      kept?.listings[dir.path] = FolderListing(FolderState.failed);
      return _FolderScan(FolderState.failed, const [], const {});
    }
    kept?.listings[dir.path] = FolderListing(FolderState.listed, carried, stats);
    return _FolderScan(FolderState.listed, found, carried, refused: refused, read: read);
  }
}

/// What listing one folder found.
final class _FolderScan {
  _FolderScan(this.state, this.found, this.carried, {this.refused = const {}, this.read = const {}});

  final FolderState state;

  /// Every file that reads as a page (before [choosePages] drops copies).
  final List<(NotedPage, String)> found;
  final Map<String, FileIds> carried;

  /// [NotedLibrary.pageFilesRead] of this folder.
  final Map<String, bool> read;

  /// The files refused for a field that is there twice
  /// ([DuplicatePageFieldException]): by each id such a file may carry, every
  /// header it can be read with (maybe none).
  final Map<String, List<PageMeta>> refused;
}

final RegExp _idShape = RegExp(r'^[0-9a-f]{16}$');

/// The ids the `.canvas` file [path] with [bytes] (null: can't be read)
/// counts for, so that a copy the server can't use still makes its id
/// ambiguous:
/// - a file that parses counts only for [parsedId];
/// - one that doesn't, but reads, counts for the id in its header (found by
///   [scanHeaderId]) and for the page ids its name carries ([nameIds]), both;
///   with neither it isn't a page and counts for nothing;
/// - one refused for a field that is there twice counts for the id of every
///   header it can be read with too, and for its whole name without the
///   extension, whatever its shape (as in the app);
/// - one that can't be read counts for its name's ids; with none it may be
///   any page ([FileIds.unknown]).
FileIds fileIdsOf(String path, List<int>? bytes, {String? parsedId}) {
  if (parsedId != null) return FileIds({parsedId});
  if (bytes != null) {
    var refused = const <String>{};
    try {
      readPage(decodePageBytes(bytes));
    } on DuplicatePageFieldException catch (e) {
      refused = _refusedIds(path, e.headers);
    } on Object {
      // Damaged another way.
    }
    return FileIds({..._unusableIds(path, bytes), ...refused});
  }
  final ids = nameIds(path);
  return FileIds(ids, unknown: ids.isEmpty);
}

// The ids a file that reads but doesn't parse counts for: its header's and its
// name's.
Set<String> _unusableIds(String path, List<int> bytes) => {
  ?scanHeaderId(utf8.decode(bytes, allowMalformed: true)),
  ...nameIds(path),
};

// The ids [fileIdsOf] adds for a file refused for a field that is there twice,
// with the [headers] it can be read with.
Set<String> _refusedIds(String path, List<PageMeta> headers) {
  final name = path.split(RegExp(r'[\\/]')).last;
  return {
    for (final h in headers) h.id,
    if (name.endsWith('.canvas')) name.substring(0, name.length - '.canvas'.length),
  };
}

/// The page ids the file name of [path] starts with: `<id>.canvas`, a sync
/// client's copy `<id>-DEVICE.canvas` (and `-1`), or the server's aside file
/// `<id>-NOTED-MCP-<hex>.canvas`, by the rules of core's
/// `conflictCopyOriginalNames` (every hyphen may start the suffix). An id is
/// 16 hex digits.
Set<String> nameIds(String path) {
  final name = path.split(RegExp(r'[\\/]')).last;
  if (!name.endsWith('.canvas')) return const {};
  final stem = name.substring(0, name.length - '.canvas'.length);
  final suffix = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]*$');
  final out = <String>{stem};
  for (var i = 1; i < stem.length - 1; i++) {
    if (stem[i] == '-' && suffix.hasMatch(stem.substring(i + 1))) out.add(stem.substring(0, i));
  }
  return {
    for (final s in out)
      if (_idShape.hasMatch(s)) s,
  };
}

/// The `pageId` of the page header (the top-level `noted` object) in [text], which
/// may be cut short or damaged elsewhere; null if it isn't reached. Never an
/// `pageId` of any other object (a box's, say).
String? scanHeaderId(String text) {
  var i = text.isNotEmpty && text.codeUnitAt(0) == 0xFEFF ? 1 : 0;
  final n = text.length;
  // Open containers ('{' or '['), and the key each one is the value of.
  final open = <String>[];
  final under = <String?>[];
  String? key; // the key whose value comes next

  // The string that starts at [i] (a quote), or null if the text ends inside
  // it. Leaves [i] after the closing quote.
  String? readString() {
    final start = i;
    i++;
    while (i < n) {
      final c = text[i];
      if (c == r'\') {
        i += 2;
        continue;
      }
      if (c == '"') {
        i++;
        try {
          final v = jsonDecode(text.substring(start, i));
          return v is String ? v : '';
        } on Object {
          return '';
        }
      }
      i++;
    }
    i = n;
    return null;
  }

  void skipSpace() {
    while (i < n && (text[i] == ' ' || text[i] == '\t' || text[i] == '\r' || text[i] == '\n')) {
      i++;
    }
  }

  while (i < n) {
    final c = text[i];
    if (c == '{' || c == '[') {
      open.add(c);
      under.add(key);
      key = null;
      i++;
    } else if (c == '}' || c == ']') {
      if (open.isNotEmpty) {
        open.removeLast();
        under.removeLast();
      }
      key = null;
      i++;
    } else if (c == ',') {
      key = null;
      i++;
    } else if (c == '"') {
      final s = readString();
      if (s == null) return null;
      skipSpace();
      if (open.isNotEmpty && open.last == '{' && i < n && text[i] == ':') {
        i++;
        key = s;
        // The header's own id: the `id` key of the top-level `noted` object.
        if (s == 'pageId' && open.length == 2 && under[1] == 'noted') {
          skipSpace();
          if (i < n && text[i] == '"') {
            final v = readString();
            return v == null || v.isEmpty ? null : v;
          }
          return null;
        }
      } else {
        key = null;
      }
    } else {
      i++;
    }
  }
  return null;
}

/// The path of a file in a listed folder, in one spelling for telling whether two
/// paths are one file: the folder's separators unified, and its case folded on
/// Windows ([windows]: for a test), as [normalizedPath] does. No link is followed.
/// The file's name stays as the folder lists it: two names that differ in case may
/// be two files.
String filePathKey(String path, {bool? windows}) {
  final isWindows = windows ?? Platform.isWindows;
  final p = isWindows ? path.replaceAll(r'\', '/') : path;
  final cut = p.lastIndexOf('/') + 1;
  final folder = p.substring(0, cut).replaceAll(RegExp('/+'), '/');
  // A network path keeps its two separators in front.
  return '${isWindows && p.startsWith('//') ? '/' : ''}${isWindows ? folder.toLowerCase() : folder}${p.substring(cut)}';
}

/// Whether [a] and [b] are one file, by their [filePathKey].
bool isSameFilePath(String? a, String? b) =>
    a == b || a != null && b != null && filePathKey(a) == filePathKey(b);

/// The normal form of the folder path [path] for telling two spellings of one
/// place apart: symbolic links resolved where it exists, separators unified,
/// no `.` or `..` parts, and the case folded on Windows (as the app compares).
Future<String> normalizedPath(String path) async {
  var p = path;
  try {
    final d = Directory(p);
    p = await d.exists() ? await d.resolveSymbolicLinks() : d.absolute.path;
  } on Object {
    p = File(p).absolute.path;
  }
  if (Platform.isWindows) p = p.replaceAll(r'\', '/').toLowerCase();
  final out = <String>[];
  for (final part in p.split('/')) {
    if (part.isEmpty || part == '.') continue;
    if (part == '..') {
      if (out.isNotEmpty) out.removeLast();
      continue;
    }
    out.add(part);
  }
  return '${p.startsWith('/') ? '/' : ''}${out.join('/')}';
}

/// Whether [binder] is locked (binder passwords, a later phase): a binder
/// file that says it is locked or encrypted. Its pages are invisible to page
/// AI.
bool isLockedBinder(Binder binder) {
  final f = binder.fields;
  return f['locked']?.text == 'true' || f.containsKey('encryption') || f.containsKey('password');
}

/// A file's size and modified time as one string, for telling a rewritten file
/// from one left alone ('-' if it can't be examined).
Future<String> fileSignature(String path) async {
  try {
    final s = await File(path).stat();
    return '${s.size}/${s.modified.microsecondsSinceEpoch}';
  } on Object {
    return '-';
  }
}

/// One entry per page id from the page files found in a folder, in any order: a
/// conflict copy (another file with the same page id) is skipped in favour of
/// `<id>.canvas`; otherwise the first found is kept.
List<(NotedPage, String)> choosePages(Iterable<(NotedPage, String)> found) {
  final byId = <String, (NotedPage, bool, String)>{};
  for (final (page, path) in found) {
    final name = path.split(RegExp(r'[\\/]')).last;
    final exact = name == '${page.id}.canvas';
    final seen = byId[page.id];
    if (seen == null || (exact && !seen.$2)) byId[page.id] = (page, exact, path);
  }
  return [for (final (p, _, path) in byId.values) (p, path)];
}
