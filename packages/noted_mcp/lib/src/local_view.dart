// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show Zone;
import 'dart:io' show Directory, File, FileSystemException;
import 'dart:typed_data' show Uint8List;

import 'package:noted_core/noted_core_read.dart';
// ignore: implementation_imports
import 'package:noted_core/src/storage/dataless.dart' show isDataless;
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show folderIdentity, isFolderOfIdentity;

import 'alias_reader.dart';
import 'library.dart';
import 'local_grant_reader.dart';
import 'project_keys.dart';

/// A file's bytes in one step; null when it isn't there, isn't downloaded or
/// can't be read.
Uint8List? bytesNow(String path) {
  try {
    return isDataless(path) ? null : File(path).readAsBytesSync();
  } on FileSystemException {
    return null;
  }
}

/// What the grants of this computer mean for one call: the binders the user
/// chose, and what a bound one still gives a call without its project's phrase.
final class LocalView {
  LocalView._(this.revision, this.chosen, this._hidden, this._readOnly, this._bound);

  /// No grants: a call is answered as before there were any.
  static LocalView get none => LocalView._(null, const [], const [], const [], const []);

  /// Of the grants it was made from; null without any.
  final String? revision;

  /// The grants whose binding (if any) leaves this call at least reads. One
  /// counts where [foldersOf] finds the folder that was chosen.
  final List<LocalGrant> chosen;

  // Where each chosen folder was found: at the path of its grant, or under its
  // new name beside it.
  final Map<LocalGrant, String> _found = {};

  // The bound binders whose phrase the call doesn't have, by what is left. They
  // hold wherever the binder is now: a restriction never ends because its folder
  // was replaced or can't be looked up.
  final List<LocalGrant> _hidden;
  final List<LocalGrant> _readOnly;

  // Every grant with a binding, the opened ones too.
  final List<LocalGrant> _bound;

  /// Whether any binder is bound to a project.
  bool get binds => _bound.isNotEmpty;

  /// Whether a binding takes something from this call.
  bool get restricts => _hidden.isNotEmpty || _readOnly.isNotEmpty;

  /// The view of a call with [phrase] (null: none). With no bound binder the
  /// phrase isn't derived. With [grantsCount] false only the restrictions stay.
  static Future<LocalView> of(LocalGrants? grants, String? phrase, ProjectKeys keys, {bool grantsCount = true}) async {
    if (grants == null) return none;
    final bound = grants.grants.any((g) => g.binding != null);
    final opens = await keys.opener('', bound ? phrase : null, grants.salt);
    final chosen = <LocalGrant>[], hidden = <LocalGrant>[], readOnly = <LocalGrant>[];
    for (final g in grants.grants) {
      if (g.binding case final b? when !opens(salt: b.salt, hash: b.hash)) {
        if (b.fallback == LocalGrantFallback.nothing) {
          hidden.add(g);
          continue;
        }
        readOnly.add(g);
      }
      if (grantsCount) chosen.add(g);
    }
    return LocalView._(grants.revision, chosen, hidden, readOnly, [
      for (final g in grants.grants)
        if (g.binding != null) g,
    ]);
  }

  // Which binder each folder held in the libraries this view was asked about, and
  // whether two of them differed.
  final Map<String, ({String id, bool isLocked})> _held = {};
  bool _differed = false;

  static ({String id, bool isLocked}) _holds(Binder binder) => (id: binder.id, isLocked: isLockedBinder(binder));

  /// Whether the folder of each grant that counted is still the chosen one, and
  /// each folder holds, and held in every library, the binder it was judged by.
  bool get foldersStand =>
      !_differed &&
      _found.entries.every((e) => folderIdentity(e.value) == e.key.identity) &&
      _held.entries.every((e) {
        final now = NotedLibrary.binderOf(bytesNow(NotedLibrary.binderFilePath(e.key)));
        return now != null && _holds(now) == e.value;
      });

  // The path of [g]'s folder, or null: not there, or not the one that was chosen.
  static Future<String?> _find(LocalGrant g, NotedLibrary library) async {
    if (folderIdentity(g.folderId) == g.identity) return g.folderId;
    final named = <({String path, String? binderId, String? identity})>[];
    for (final l in library.binders) {
      if (l.binder!.id != g.binderId) continue;
      var path = l.path;
      try {
        path = await Directory(path).resolveSymbolicLinks();
      } on FileSystemException {
        continue;
      }
      named.add((path: path, binderId: g.binderId, identity: folderIdentity(path)));
    }
    return renamedGrantFolder(g, named);
  }

  /// Which folders of [library] this view is about.
  Future<LocalFolders> foldersOf(NotedLibrary library) async {
    if (chosen.isEmpty && !binds) return const LocalFolders({}, {}, {}, {});
    final paths = {for (final g in _bound) g: await normalizedPath(g.folderId)};
    final places = <LocalGrant, String>{};
    for (final g in chosen) {
      final at = await _find(g, library);
      if (at == null) continue;
      _found[g] = at;
      places[g] = await normalizedPath(at);
    }
    final usable = {for (final l in library.binders) l.path: l.binder!};
    final recorded = {for (final u in library.unusableBinders) u.path: u.binderId};
    final out = LocalFolders({}, {}, {}, {});
    for (final folder in library.folders) {
      final at = await normalizedPath(folder);
      final binder = usable[folder];
      if (binder != null && _held.putIfAbsent(folder, () => _holds(binder)) != _holds(binder)) _differed = true;
      // A folder whose binder file says nothing is known by where it is too.
      bool isOf(LocalGrant g) =>
          binder != null ? binder.id == g.binderId : recorded[folder] == g.binderId || paths[g] == at;
      if (_hidden.any(isOf)) out.hidden.add(folder);
      if (_readOnly.any(isOf)) out.readOnly.add(folder);
      if (_bound.any(isOf)) out.bound.add(folder);
      if (binder == null || isLockedBinder(binder)) continue;
      for (final g in chosen) {
        if (binder.id == g.binderId && places[g] == at) out.chosen[folder] = g;
      }
    }
    return out;
  }
}

/// The folders of one library a [LocalView] is about, by [LibraryLocation.path].
final class LocalFolders {
  const LocalFolders(this.chosen, this.hidden, this.readOnly, this.bound);

  final Map<String, LocalGrant> chosen;

  /// Folders that don't exist for the call.
  final Set<String> hidden;

  /// Folders the call may change nothing in.
  final Set<String> readOnly;

  /// Folders of a binder bound to a project, with or without its phrase.
  final Set<String> bound;
}

/// One try to answer a call: its view, and the Reader codes that have granted it
/// something, checked again before the answer leaves.
final class LocalCall {
  LocalCall(this.view, this._aliases, this._grants);

  final LocalView view;
  final AliasReader _aliases;
  final LocalGrantReader _grants;

  /// Whether the change this call makes rests on the grants: they gave it its
  /// code, or a binding applies to where the code belongs.
  bool restsOnGrants = false;

  /// The grant that gave such a change its code: it is made in the folder that
  /// was chosen and in no other. Null for a code the call brought itself: a
  /// binding holds wherever its binder is.
  LocalGrant? from;

  /// What goes with such a change: the revision it was allowed by, and the folder.
  String? get grantsRevision => restsOnGrants ? view.revision : null;
  String? get grantsFolder => restsOnGrants ? from?.identity : null;

  /// For such a change, whether the file still holds that revision and the folder
  /// written to is still the chosen one, asked in the step before anything is
  /// written; else null.
  bool Function(String folder)? get grantsStandNow {
    if (!restsOnGrants) return null;
    final identity = grantsFolder;
    return (folder) => _grants.revisionNow() == view.revision && (identity == null || isFolderOfIdentity(folder, identity));
  }

  /// By saved name: the code, and whether the running app granted it.
  final Map<String, ({String code, bool byApp})> readers = {};

  /// The pages a Reader code opened for the call, by the path of their folder.
  final Map<String, Set<String>> given = {};

  /// Of [library]'s pages, those that [given] opens.
  Set<String> granted(NotedLibrary library) => {
    for (final p in library.pages)
      if (given[p.location.path]?.contains(p.id) ?? false) p.id,
  };

  /// The code behind [grant]'s Privileged pages, or null.
  Future<String?> readerOf(LocalGrant grant) => _aliases.resolve(grant.readerAlias);

  /// [library] without the folders that don't exist for the call.
  Future<NotedLibrary> visible(NotedLibrary library) async {
    final folders = await view.foldersOf(library);
    return view.restricts ? library.without(folders.hidden) : library;
  }

  static const Object _zone = #notedLocalCall;

  /// The call being answered; null outside [answer].
  static LocalCall? get current => Zone.current[_zone] as LocalCall?;

  /// The zone values [current] is found by.
  Map<Object, Object> get zoneValues => {_zone: this};
}
