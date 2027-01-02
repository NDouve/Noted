// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:convert';
import 'dart:io';

import '../format/page_format.dart';
import '../merge/conflict_copy.dart';
import '../model/page.dart';
import 'coordination.dart';
import 'dataless.dart';
import 'drop_verified.dart' show definitelyRefused;
import 'exclusive_move.dart';
import 'exclusive_publish.dart';
import 'file_stamp.dart';
import 'replace_if_unchanged.dart';
import 'stored_read.dart';

/// The result of scanning one page file.
sealed class PageEntry {
  const PageEntry(this.path);

  final String path;
}

final class ReadablePage extends PageEntry {
  const ReadablePage(super.path, this.meta, {this.conflicted = false, this.stamp});

  final PageMeta meta;

  /// Some box on the page has an unresolved conflict (0020).
  final bool conflicted;

  /// The file's [FileStamp], taken before and after it was read, when [PageStore.scan]
  /// was asked for stamps and the two were equal. Null otherwise (no stamps asked,
  /// the stamp failed, or the file changed during its read).
  final FileStamp? stamp;
}

/// A sync client's conflict copy of another page file (same page id, a name
/// like `<id>-DESKTOP-4QK2N8L.canvas`). It is not a page of its own: the
/// caller merges it into [originalPath] and then removes it.
final class ConflictCopyPage extends PageEntry {
  const ConflictCopyPage(super.path, this.meta, this.originalPath);

  final PageMeta meta;

  /// The page file this one is a copy of.
  final String originalPath;
}

/// A file that couldn't be read. The store never overwrites it.
final class UnreadablePage extends PageEntry {
  const UnreadablePage(super.path, this.reason, {this.refused, this.duplicateOf});

  /// A readable file that holds the page id [id] of another file.
  const UnreadablePage.duplicate(String path, String id, {String? reason})
    : this(path, reason ?? 'duplicate page id $id', duplicateOf: id);

  final String reason;

  /// The headers of a page refused for a field that is there twice
  /// ([DuplicatePageFieldException.headers], maybe none); null for a file that
  /// can't be read for another reason. The pages under it are held by them.
  final List<PageMeta>? refused;

  /// The page id that the file shares with another one, if that is why it is
  /// listed. What a row is follows from this, never from the words of [reason].
  final String? duplicateOf;
}

/// Page files in one local folder, one `<pageId>.canvas` file per page.
///
/// Prototype 1 has a single local location; sync drivers come later (0007).
class PageStore {
  PageStore(this.directory);

  static const String extension = '.canvas';

  final Directory directory;
  final Map<String, String> _paths = {};
  // Files chosen with [adopt], kept for the life of the store: a scan lists
  // such a file first while it exists and holds that id.
  final Map<String, String> _adopted = {};
  // Adopted files the last scan read as a valid page with another id.
  Map<String, String> _released = const {};
  // Where [adopt] and [place] last put a page, and the how-manieth call that was: a
  // scan that was reading then may not have seen the file.
  final Map<String, ({int turn, String path})> _put = {};
  int _turn = 0;
  static int _tmpCounter = 0;

  /// The adopted files (page id to path) that the last [scan] read as a valid
  /// page holding another id. They are not ranked for the id they were adopted
  /// for; the choice stays in the store until [unadopt], so the caller decides.
  /// Each scan replaces it.
  Map<String, String> get releasedAdoptions => _released;

  /// Reads every page file in the folder.
  ///
  /// A file that is a sync client's conflict copy of another page file in the
  /// folder (see [conflictCopyOriginalNames]; same page id) is reported as a
  /// [ConflictCopyPage], not as a duplicate.
  ///
  /// It first runs [sweepAsideFiles], which takes the set-aside files of any
  /// [saveIfUnchanged] in flight on this folder: callers must not run `scan`
  /// and `saveIfUnchanged` on the same folder at the same time.
  ///
  /// [createFolder] false never creates the folder: a missing one fails the
  /// listing with a [FileSystemException] (binder discovery reads shared
  /// storage and must not make a folder there). [sweep] false skips the sweep
  /// and leaves set-aside files for the writer that made them (they may belong
  /// to a write still under way on another device); they are listed as files
  /// that can't be opened.
  ///
  /// [stamps] stamps each file listed as a [ReadablePage] before and after its
  /// read (see [ReadablePage.stamp]); [afterFileRead] runs after a file's read,
  /// before the second stamp (a seam for tests).
  ///
  /// [registered] maps a page id to the file of this folder the caller has the
  /// page registered at (a session scan). That file, if it is readable and
  /// holds the id, is ranked after an [adopt]ed file and before `<id>.canvas`,
  /// so the page does not switch files during a session. Only a ranking
  /// preference: it is not remembered, a path outside this folder is ignored, and
  /// a file named as a conflict copy stays a copy.
  Future<List<PageEntry>> scan({
    bool createFolder = true,
    bool sweep = true,
    bool stamps = false,
    void Function(String path)? afterFileRead,
    Map<String, String> registered = const {},
    CoordinationCheck? expect,
    bool Function()? stillAllowed,
  }) async {
    // Before the first await: what is put from here on is newer than [registered].
    final since = _turn;
    // The caller's coordination (see [withCoordination]): the folder create and
    // the sweep ask it again, so a root released since the caller decided
    // sweeps and creates nothing.
    if (createFolder && !await directory.exists()) {
      // One coordinated write on the folder that holds it (N4); a folder that
      // is there costs no call.
      await coordinated(
        CoordinatedWrite([CoordinationIntent(folderOf(directory.path), CoordinationKind.write)]),
        () async {
          await directory.create(recursive: true);
        },
        expect: expect,
      );
    }
    // Put back what a crashed or failed replace left under a set-aside name
    // (see [sweepAsideFiles]); one that can't be moved yet is listed below.
    if (sweep) {
      await sweepAsideFiles(
        directory,
        extension: extension,
        expect: expect,
        stillAllowed: stillAllowed,
      );
    }
    _released = const {};
    final entries = <PageEntry>[];
    final read = <String, (String, NotedPage)>{}; // by file name
    final stamped = <String, FileStamp>{}; // by path
    // File names that are there but not downloaded (a stub is the file).
    final datalessNames = <String>{};
    await for (final listed in directory.list()) {
      // A `.<name>.icloud` stub is listed as `<name>`: present, not downloaded.
      // (With the file itself listed too, the file speaks for itself.)
      var f = listed;
      var stubbed = false;
      if (f is File) {
        final target = stubTargetName(_name(f.path));
        if (target != null) {
          final real = File('${directory.path}${Platform.pathSeparator}$target');
          if (FileSystemEntity.typeSync(real.path, followLinks: false) != FileSystemEntityType.notFound) continue;
          f = real;
          stubbed = true;
        }
      }
      if (f is File && (f.path.endsWith(asideSuffix) || f.path.endsWith(verifiedSuffix))) {
        entries.add(UnreadablePage(f.path, 'left over from a replace; not put back yet'));
        continue;
      }
      if (f is! File || !f.path.endsWith(extension)) continue;
      // Never read a file that is not downloaded (a read would download it).
      if (stubbed) {
        datalessNames.add(_pathKeyName(_name(f.path)));
        entries.add(UnreadablePage(f.path, stillDownloading));
        continue;
      }
      try {
        final before = stamps ? fileStamp(f.path) : null;
        final r = await readStored(f.path);
        if (r is StoredNotDownloaded) {
          datalessNames.add(_pathKeyName(_name(f.path)));
          entries.add(UnreadablePage(f.path, stillDownloading));
          continue;
        }
        if (r is StoredMissing) {
          entries.add(UnreadablePage(f.path, 'Cannot open file; it is gone'));
          continue;
        }
        if (r is StoredFailed) throw r.error;
        final page = readPage((r as StoredBytes).pageText);
        read[_name(f.path)] = (f.path, page);
        if (stamps) {
          afterFileRead?.call(f.path);
          final after = fileStamp(f.path);
          // A link is read through, so the link's own stamp says nothing.
          if (before != null && before == after && rawFileInfo(f.path)?.isLink == false) stamped[f.path] = before;
        }
      } on PageFormatException catch (e) {
        entries.add(UnreadablePage(f.path, e.message, refused: e is DuplicatePageFieldException ? e.headers : null));
      } on FileSystemException catch (e) {
        entries.add(UnreadablePage(f.path, e.message));
      }
    }
    // Only now, with nothing awaited from here on: while the folder is read,
    // [pathFor] still gives the file each page has (an open does not wait for a
    // scan), and never `<id>.canvas` in its place, which may be another file.
    _paths.clear();
    // What was put since this scan was asked for is newer than [registered].
    final put = {
      for (final p in _put.entries)
        if (p.value.turn > since) p.key: p.value.path,
    };
    // Files chosen with [adopt] are listed first, so they are the ones kept.
    bool chosen(MapEntry<String, (String, NotedPage)> e) {
      final a = _adopted[e.value.$2.id];
      if (a == null) return false;
      final x = _name(a), y = e.key;
      return Platform.isWindows ? x.toLowerCase() == y.toLowerCase() : x == y;
    }
    // Names that are conflict copies, with the file each one is a copy of. A
    // chosen file is never a copy, and a chosen file with the copy's id is
    // preferred over a shorter stem (`<id> 2 (1)` roots at a chosen `<id> 2`).
    final copyOf = <String, String>{};
    for (final e in read.entries) {
      if (chosen(e)) continue;
      String? first;
      for (final cand in conflictCopyOriginalNames(e.key, extension: extension)) {
        final o = read[cand];
        if (o == null || o.$2.id != e.value.$2.id) continue;
        if (chosen(MapEntry(cand, o))) {
          first = cand;
          break;
        }
        first ??= cand;
      }
      if (first != null) copyOf[e.key] = first;
    }
    // A copy of a copy belongs to the file at the end of the chain.
    String rootOf(String name) {
      var n = name;
      while (copyOf.containsKey(n)) {
        n = copyOf[n]!;
      }
      return n;
    }

    // A chosen file that was listed as unreadable (locked, half written,
    // damaged) still holds its id: every readable file with that id is a
    // duplicate. One that holds another valid page is reported, not ranked.
    final released = <String, String>{};
    for (final a in _adopted.entries) {
      final name = _name(a.value);
      bool same(String x) => Platform.isWindows ? x.toLowerCase() == name.toLowerCase() : x == name;
      if (entries.any((e) => e is UnreadablePage && same(_name(e.path)))) {
        _paths[a.key] = a.value;
      } else if (read.entries.any((e) => same(e.key) && e.value.$2.id != a.key)) {
        released[a.key] = a.value;
      }
    }
    _released = released;


    bool sameName(String x, String y) => Platform.isWindows ? x.toLowerCase() == y.toLowerCase() : x == y;
    // Then the file the caller has the page registered at, so a session never
    // switches the page to another file.
    bool regd(MapEntry<String, (String, NotedPage)> e) {
      final r = put[e.value.$2.id] ?? registered[e.value.$2.id];
      return !chosen(e) && r != null && sameName(_name(r), e.key) && _pathKey(File(r).parent.path) == _pathKey(directory.path);
    }

    // Then the file named `<id><extension>` for its own id, so which of two
    // same-id files is the page never depends on the listing order; the rest
    // follow in listing order.
    bool named(MapEntry<String, (String, NotedPage)> e) {
      if (chosen(e) || regd(e)) return false;
      return sameName('${e.value.$2.id}$extension', e.key);
    }

    for (final e in [
      ...read.entries.where(chosen),
      ...read.entries.where(regd),
      ...read.entries.where(named),
      ...read.entries.where((e) => !chosen(e) && !regd(e) && !named(e)),
    ]) {
      final (path, page) = e.value;
      // Named as a copy of a file that is there but not downloaded: that file
      // is the original (a stub is the file, R5.5), so this is a copy, never
      // the page, and it waits for the original. A copy of a copy waits for the
      // end of its chain: every candidate name is looked at, before the copy is
      // classified against another copy that is readable.
      if (!chosen(e) &&
          conflictCopyOriginalNames(e.key, extension: extension).any((c) => datalessNames.contains(_pathKeyName(c)))) {
        entries.add(UnreadablePage(path, copyOfDatalessReason));
        continue;
      }
      if (copyOf.containsKey(e.key)) {
        entries.add(ConflictCopyPage(path, page.meta, read[rootOf(e.key)]!.$1));
        continue;
      }
      if (_paths.containsKey(page.id)) {
        entries.add(UnreadablePage.duplicate(path, page.id));
        continue;
      }
      _paths[page.id] = path;
      entries.add(ReadablePage(path, page.meta, conflicted: hasConflicts(page), stamp: stamped[path]));
    }
    // A page put while the folder was read is in its chosen file, else in the last one
    // it was put in, which may not have been listed yet: if that is still there, and
    // was not read as another page.
    for (final p in put.entries) {
      for (final path in [?_adopted[p.key], p.value]) {
        if (read.entries.any((e) => sameName(e.key, _name(path)) && e.value.$2.id != p.key)) continue;
        if (!_isThere(path)) continue;
        _paths[p.key] = path;
        break;
      }
    }
    return entries;
  }

  /// The file that [copyPath] (holding [copy]) is a conflict copy of: a file
  /// in the same folder whose name is [copyPath]'s name without one or more
  /// provider suffixes (see [conflictCopyOriginalNames]), and that holds the
  /// same page id. Null if there is none, so the file is not a conflict copy.
  ///
  /// [preferred] is the file chosen for the page (see [adopt]), if any. It is
  /// never a copy (null if it is [copyPath]), and when it is among the
  /// candidates it is the original, ahead of a shorter stem. Paths are
  /// compared as absolute paths with either separator (and without case on
  /// Windows).
  static Future<String?> findConflictOriginal(String copyPath, NotedPage copy, {String? preferred}) async {
    final r = await _lookup(copyPath, copy, preferred, strict: false);
    return r is OriginalFound ? r.path : null;
  }

  /// Like [findConflictOriginal], but says which of three it is: the original
  /// ([OriginalFound]), no original ([NoOriginal]: no candidate file, or one
  /// holding another page), or a candidate that is there but can't be told
  /// ([OriginalUncertain]: its read failed, it isn't downloaded, or its bytes
  /// don't parse). The preferred file uncertain gives uncertain. With no
  /// preferred file found, an uncertain candidate ahead of the first found one
  /// gives uncertain too (it may be the true end of the chain). A deeper link
  /// of the chain that is uncertain keeps the one found.
  static Future<ConflictOriginal> lookupConflictOriginal(String copyPath, NotedPage copy, {String? preferred}) =>
      _lookup(copyPath, copy, preferred, strict: true);

  // [strict] false skips a candidate that can't be told, as before the three
  // answers (see [findConflictOriginal]).
  static Future<ConflictOriginal> _lookup(String copyPath, NotedPage copy, String? preferred, {required bool strict}) async {
    final file = File(copyPath);
    final dir = file.parent.path;
    final prefKey = preferred == null ? null : _pathKey(preferred);
    if (prefKey != null && prefKey == _pathKey(copyPath)) return const NoOriginal();
    String? firstOk;
    OriginalUncertain? uncertain;
    var blocked = false; // an uncertain candidate came before the first found one
    for (final cand in conflictCopyOriginalNames(_name(copyPath))) {
      final other = File('$dir${Platform.pathSeparator}$cand');
      final isPref = prefKey != null && prefKey == _pathKey(other.path);
      OriginalUncertain? doubt;
      try {
        final r = await readStored(other.path);
        switch (r) {
          case StoredMissing():
            continue;
          case StoredFailed(:final error):
            doubt = OriginalUncertain(other.path, error);
          case StoredNotDownloaded():
            doubt = OriginalUncertain(other.path, FileSystemException('not downloaded', other.path));
          case StoredBytes():
            if (readPage(r.pageText).id != copy.id) continue;
        }
      } on PageFormatException catch (e) {
        doubt = OriginalUncertain(other.path, e);
      } on FileSystemException catch (e) {
        doubt = OriginalUncertain(other.path, e);
      }
      if (doubt != null) {
        if (!strict) continue;
        if (isPref) return doubt;
        if (firstOk == null) uncertain ??= doubt;
        continue;
      }
      if (isPref) return OriginalFound(other.path);
      if (firstOk == null) {
        if (uncertain != null) {
          // Without a preferred file that is the answer; with one, the scan goes
          // on, so a readable preferred candidate is still found.
          if (prefKey == null) return uncertain;
          blocked = true;
        }
        firstOk = other.path;
      }
      if (prefKey == null) break;
    }
    if (blocked) return uncertain!;
    if (firstOk == null) return uncertain ?? const NoOriginal();
    // Prefer the end of a chain of copies; a deeper link that can't be told
    // keeps the one found.
    final deeper = await _lookup(firstOk, copy, preferred, strict: strict);
    return deeper is OriginalFound ? deeper : OriginalFound(firstOk);
  }

  /// Why a conflict copy is listed as unreadable while the file it is a copy of
  /// is not downloaded.
  static const String copyOfDatalessReason = 'A copy; its page is still downloading';

  /// Whether a file named as a conflict copy of [copyPath]'s name is in the
  /// folder but not downloaded (a stub, or a dataless file). Such a file is the
  /// original: the copy is not a page of its own.
  static bool hasDatalessOriginal(String copyPath) {
    final dir = File(copyPath).parent.path;
    for (final cand in conflictCopyOriginalNames(_name(copyPath))) {
      if (isDataless('$dir${Platform.pathSeparator}$cand')) return true;
    }
    return false;
  }

  static String _pathKeyName(String name) => Platform.isWindows ? name.toLowerCase() : name;

  static String _name(String path) => path.split(RegExp(r'[\\/]')).last;

  // An absolute path with one separator, and lower case on Windows, so two
  // spellings of one file compare equal.
  static String _pathKey(String path) {
    // "." and ".." segments are collapsed, so two spellings of one file match.
    final p = File(path).absolute.uri.normalizePath().toFilePath().replaceAll(r'\', '/');
    return Platform.isWindows ? p.toLowerCase() : p;
  }

  /// Reads the page's file. Throws [PageFormatException] if the file holds a
  /// different page, so one page's content is never served under another id.
  Future<NotedPage> load(String pageId) async {
    final page = readPage(await readText(pageId));
    if (page.id != pageId) throw const PageFormatException('the page file holds a different page');
    return page;
  }

  /// The exact text of the page's file, a byte order mark included
  /// ([decodePageBytes]).
  ///
  /// Throws [StorageBusy] (`dataless`), reading nothing, when the file is not
  /// downloaded.
  Future<String> readText(String pageId) async {
    final path = _pathFor(pageId);
    switch (await readStored(path)) {
      case StoredBytes(:final pageText):
        return pageText;
      case StoredNotDownloaded():
        throw StorageBusy(StorageBusyReason.dataless, [path]);
      case StoredMissing():
        throw PathNotFoundException(path, const OSError('No such file or directory', 2));
      case StoredFailed(:final error):
        throw error;
    }
  }

  /// Writes [page] as a new file, and only if no file is at its path at the
  /// moment of publishing (see [publishExclusive]). Returns false, leaving the
  /// existing file untouched and removing the temporary file, when one is.
  ///
  /// The temporary name is unique per call, so a leftover hard link (see
  /// [publishExclusive]) is never reopened by a later [save].
  ///
  /// [beforePublish] runs after the temporary file is written and before it is
  /// published; it is a seam for tests.
  ///
  /// [onPublishStamp] is called, only when the publish landed, with the
  /// temporary file's [FileStamp] taken right before the publish (a rename keeps
  /// it, so it is the stamp of the published file). Null if the stamp failed.
  ///
  /// [at] publishes at that file of this folder instead of the page's own path
  /// (host-only): an [ArgumentError], with nothing written, unless it is a file
  /// of the store's folder; the store's path for the page is set to it only
  /// when the publish landed.
  ///
  /// [stillAllowed], when given, is asked synchronously right before the
  /// OS call of the exclusive publish, after any coordination wait (an
  /// authority withdrawn meanwhile, 0229, 0239): false
  /// publishes nothing and returns false, as a taken name does; the caller asks
  /// it again to tell the two apart.
  ///
  /// Throws [PublicationUnconfirmed] when the page may have been published and
  /// another file is there now: not to be written again, under this name or
  /// another.
  Future<bool> saveNew(
    NotedPage page, {
    Future<void> Function()? beforePublish,
    void Function(FileStamp?)? onPublishStamp,
    String? at,
    bool Function()? stillAllowed,
    CoordinationCheck? expect,
  }) => saveNewText(
    page,
    writePage(page),
    beforePublish: beforePublish,
    onPublishStamp: onPublishStamp,
    at: at,
    stillAllowed: stillAllowed,
    expect: expect,
  );

  /// As [saveNew], but writes [text] (the page's file text, for putting back a
  /// file byte for byte); [page] is the page [text] holds. Both throw a
  /// [PublishNotInstalled] when the system refused the file for certain and
  /// nothing is at its path.
  Future<bool> saveNewText(
    NotedPage page,
    String text, {
    Future<void> Function()? beforePublish,
    void Function(FileStamp?)? onPublishStamp,
    String? at,
    bool Function()? stillAllowed,
    CoordinationCheck? expect,
  }) async {
    final path = at == null ? _pathFor(page.id) : _checkedAt(at);
    final tmp = File('$path.${DateTime.now().microsecondsSinceEpoch}-${_tmpCounter++}.tmp');
    final bool published;
    FileStamp? stamp;
    try {
      await tmp.writeAsString(text, flush: true);
      if (beforePublish != null) await beforePublish();
      if (onPublishStamp != null) stamp = fileStamp(tmp.path);
      // The guard is asked inside the coordinated body, right before the OS
      // call, so a coordination wait can't outlive the authority.
      published = stillAllowed == null
          ? await publishNew(tmp, path, expect: expect)
          : switch (await publishExclusiveIf(tmp, path, stillAllowed: stillAllowed, expect: expect)) {
              ExclusivePublish.published => true,
              ExclusivePublish.exists || ExclusivePublish.refused => false,
              ExclusivePublish.unknown => throw PublicationUnconfirmed(path),
            };
    } catch (e) {
      if (await tmp.exists()) await tmp.delete();
      if (e is FileSystemException && definitelyRefused(e) && FileSystemEntity.typeSync(path, followLinks: false) == FileSystemEntityType.notFound) {
        throw PublishNotInstalled(e.message, e.path, e.osError);
      }
      rethrow;
    }
    if (!published) {
      if (await tmp.exists()) await tmp.delete();
      return false;
    }
    _paths[page.id] = path;
    onPublishStamp?.call(stamp);
    return true;
  }

  /// Writes [page] over the page's file ([pageFileText]: a byte order mark in
  /// [expectedText] is kept) only if the file still holds exactly
  /// [expectedText] (null: no file expected) at the moment of replacing; see
  /// [replaceIfUnchanged]. On [ReplaceOutcome.changed] and the `Kept` outcomes
  /// the file on disk is not what the caller merged against: reread, merge
  /// again and retry. The temporary file is always removed. On
  /// [ReplaceOutcome.supersededKept] the replaced version stays as a conflict
  /// copy at [ReplaceResult.keptPath]; it is never deleted here, even when it
  /// equals [expectedText], because it may be the only durable copy. On
  /// [ReplaceOutcome.publishedUnconfirmed] the page may or may not hold [page]:
  /// the store's path for the page is not changed and no stamp is reported; the
  /// caller reads the file again before deciding anything.
  ///
  /// Callers must serialise this with [scan] on the same folder (see [scan]).
  ///
  /// The hooks are seams for tests (see [replaceIfUnchanged]).
  ///
  /// [onPublishStamp] is called, only when the new file replaced the old one,
  /// with the temporary file's [FileStamp] taken right before the publish (see
  /// [saveNew]).
  ///
  /// [stillAllowed] (host only) is asked right before the publish, with no await
  /// between; false publishes nothing and the result is [ReplaceResult.refused]
  /// (see [replaceIfUnchanged]); the file stays as it was. Also taken by
  /// [publishAtIfUnchanged].
  Future<ReplaceResult> saveIfUnchanged(
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    void Function(FileStamp?)? onPublishStamp,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) async {
    final path = _pathFor(page.id);
    final result = await _replaceAt(
      path,
      page,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforePublish: beforePublish,
      beforeRestore: beforeRestore,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: beforeFinalCheck,
      afterFinalRead: afterFinalRead,
      onPublishStamp: onPublishStamp,
      stillAllowed: stillAllowed,
      stillRedundant: stillRedundant,
      expect: expect,
    );
    if (result.replaced) _paths[page.id] = path;
    return result;
  }

  /// As [saveIfUnchanged], but writes [page] at [path], a file of this folder
  /// that may not be the one the store reads and writes for the page, and
  /// never changes which file that is ([pathFor] stays as it was).
  Future<ReplaceResult> publishAtIfUnchanged(
    String path,
    NotedPage page,
    String expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    void Function(FileStamp?)? onPublishStamp,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) {
    assert(_pathKey(File(path).parent.path) == _pathKey(directory.path), 'publishAtIfUnchanged: $path is not in ${directory.path}');
    return _replaceAt(
      path,
      page,
      expectedText,
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforePublish: beforePublish,
      beforeRestore: beforeRestore,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: beforeFinalCheck,
      afterFinalRead: afterFinalRead,
      onPublishStamp: onPublishStamp,
      stillAllowed: stillAllowed,
      stillRedundant: stillRedundant,
      expect: expect,
    );
  }

  Future<ReplaceResult> _replaceAt(
    String path,
    NotedPage page,
    String? expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    void Function()? beforePublish,
    void Function()? beforeRestore,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    void Function(FileStamp?)? onPublishStamp,
    bool Function()? stillAllowed,
    bool Function()? stillRedundant,
    CoordinationCheck? expect,
  }) async {
    final tmp = File('$path.${DateTime.now().microsecondsSinceEpoch}-${_tmpCounter++}.tmp');
    FileStamp? stamp;
    try {
      final written = pageFileText(page, expectedText);
      await tmp.writeAsString(written, flush: true);
      final expected = expectedText == null ? null : utf8.encode(expectedText);
      final result = await replaceIfUnchanged(
        tmp,
        path,
        expected,
        beforeMoveAside: beforeMoveAside,
        afterRead: () {
          storedReadObserver?.call(path);
          afterRead?.call();
        },
        beforePublish: () {
          beforePublish?.call();
          if (onPublishStamp != null) stamp = fileStamp(tmp.path);
        },
        beforeRestore: beforeRestore,
        beforeAsideDelete: beforeAsideDelete,
        beforeFinalCheck: beforeFinalCheck,
        afterFinalRead: afterFinalRead,
        stillAllowed: stillAllowed,
        stillRedundant: stillRedundant,
        expect: expect,
      );
      if (result.replaced) onPublishStamp?.call(stamp);
      return result;
    } finally {
      // A failed cleanup never hides the result: a publication that may have
      // landed ([ReplaceOutcome.publishedUnconfirmed]) or did must reach the
      // caller.
      try {
        if (await tmp.exists()) await tmp.delete();
      } on FileSystemException {
        // Left behind; it is never read as a page.
      }
    }
  }

  /// Deletes the page's file only if it still holds exactly [expectedText]; see
  /// [deleteFileIfUnchanged]. Like [saveIfUnchanged], serialise it with [scan].
  Future<DeleteResult> deleteIfUnchanged(
    String pageId,
    String expectedText, {
    void Function()? beforeMoveAside,
    void Function()? afterRead,
    Future<void> Function()? beforeDelete,
    void Function()? beforeRestore,
    Future<void> Function(String path)? beforeAsideDelete,
    Future<void> Function(String path)? beforeFinalCheck,
    Future<void> Function(String path)? afterFinalRead,
    CoordinationCheck? expect,
  }) async {
    final r = await deleteFileIfUnchanged(
      _pathFor(pageId),
      utf8.encode(expectedText),
      beforeMoveAside: beforeMoveAside,
      afterRead: afterRead,
      beforeDelete: beforeDelete,
      beforeRestore: beforeRestore,
      beforeAsideDelete: beforeAsideDelete,
      beforeFinalCheck: beforeFinalCheck,
      afterFinalRead: afterFinalRead,
      expect: expect,
    );
    if (r.deleted || r.outcome == DeleteOutcome.absent) _paths.remove(pageId);
    return r;
  }

  /// Moves the page's file to [to]'s folder under the same file name, with
  /// [moveExclusive]: it never replaces a file and never deletes one, and it
  /// never reads the file. The source's path and adoption are dropped on
  /// [MoveOutcome.moved] and [MoveOutcome.unknown] (the page is not at the
  /// source any more), and [to] then reads and writes the page at the new
  /// path; an adoption [to] holds for this page that names another file is
  /// dropped (the moved file is not adopted there, a scan ranks it). Other
  /// outcomes change nothing. Throws as [moveExclusive] does, and a
  /// [FileSystemException] if the source file is missing.
  ///
  /// The caller serialises it with scans and saves of both folders.
  /// [beforeOsCall] is a seam for tests.
  Future<MoveOutcome> moveTo(String pageId, PageStore to, {void Function()? beforeOsCall, CoordinationCheck? expect}) async {
    final from = _pathFor(pageId);
    final target = '${to.directory.path}${Platform.pathSeparator}${_name(from)}';
    final outcome = await moveExclusive(from, target, beforeOsCall: beforeOsCall, expect: expect);
    if (outcome == MoveOutcome.moved || outcome == MoveOutcome.unknown) {
      _paths.remove(pageId);
      _adopted.remove(pageId);
      to._paths[pageId] = target;
      // A choice recorded in [to] for this id, of another file, no longer holds.
      if (to._adopted[pageId] != target) to._adopted.remove(pageId);
    }
    return outcome;
  }

  /// The file chosen with [adopt] for [pageId], or null (host-only).
  String? adoptionOf(String pageId) => _adopted[pageId];

  // [at] when it is a file of this folder; an [ArgumentError] otherwise.
  String _checkedAt(String at) {
    if (_pathKey(File(at).parent.path) != _pathKey(directory.path)) {
      throw ArgumentError.value(at, 'at', 'not a file of ${directory.path}');
    }
    return at;
  }

  /// Makes [path] (a page file of this folder holding [pageId]) the file this
  /// store reads and writes for that page, when another file with the same id
  /// was listed first. Later scans keep the choice while the file exists and
  /// holds that id. Nothing is saved across restarts. Writes nothing.
  void adopt(String pageId, String path) {
    _paths[pageId] = path;
    _adopted[pageId] = path;
    _put[pageId] = (turn: ++_turn, path: path);
  }

  /// Tells the store that page [pageId] is in the file [path] of this folder now.
  /// Not a choice: one that was made ([adoptionOf]) stays, and while its file is there
  /// it is the page's.
  void place(String pageId, String path) {
    final chosen = _adopted[pageId];
    if (chosen != null && _isThere(chosen)) return;
    _paths[pageId] = path;
    _put[pageId] = (turn: ++_turn, path: path);
  }

  // Also as a stub, whose file is not downloaded.
  static bool _isThere(String path) =>
      hasStub(path) || FileSystemEntity.typeSync(path, followLinks: false) != FileSystemEntityType.notFound;

  /// Forgets the choice made with [adopt] for [pageId].
  void unadopt(String pageId) {
    if (_adopted.remove(pageId) case final path? when _put[pageId]?.path == path) _put.remove(pageId);
  }

  /// The path of the file holding (or that will hold) page [pageId].
  String pathFor(String pageId) => _pathFor(pageId);

  String _pathFor(String pageId) =>
      _paths[pageId] ??
      '${directory.path}${Platform.pathSeparator}$pageId$extension';
}

/// What [PageStore.lookupConflictOriginal] found.
sealed class ConflictOriginal {
  const ConflictOriginal();
}

/// The file the copy is a copy of.
final class OriginalFound extends ConflictOriginal {
  const OriginalFound(this.path);

  final String path;
}

/// There is no original: no candidate file, or none holding the copy's page.
final class NoOriginal extends ConflictOriginal {
  const NoOriginal();
}

/// A candidate is there but can't be told: unreadable, not downloaded or
/// unparsable (a half-written file included).
final class OriginalUncertain extends ConflictOriginal {
  const OriginalUncertain(this.path, this.error);

  final String path;
  final Object error;
}
