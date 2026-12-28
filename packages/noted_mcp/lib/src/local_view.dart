// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show Zone;

import 'package:noted_core/noted_core_read.dart';
// ignore: implementation_imports
import 'package:noted_core/src/storage/exclusive_publish.dart' show folderIdentity;

import 'alias_reader.dart';
import 'library.dart';
import 'project_keys.dart';

/// What the grants of this computer mean for one call: the binders the user
/// chose, and what a bound one still gives a call without its project's phrase.
final class LocalView {
  const LocalView._(this.revision, this.chosen, this._hidden, this._readOnly);

  /// No grants: a call is answered as before there were any.
  static const LocalView none = LocalView._(null, [], [], []);

  /// Of the grants it was made from; null without any.
  final String? revision;

  /// The grants that count: the folder is still the one that was chosen, and
  /// its binding (if any) leaves this call at least reads.
  final List<LocalGrant> chosen;

  // The bound binders whose phrase the call doesn't have, by what is left. They
  // hold wherever the binder is now: a restriction never ends because its folder
  // was replaced or can't be looked up.
  final List<LocalGrant> _hidden;
  final List<LocalGrant> _readOnly;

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
      if (grantsCount && folderIdentity(g.folderId) == g.identity) chosen.add(g);
    }
    return LocalView._(grants.revision, chosen, hidden, readOnly);
  }

  /// Whether the folder of each grant that counted is still the chosen one.
  bool get foldersStand => chosen.every((g) => folderIdentity(g.folderId) == g.identity);

  /// Which folders of [library] this view is about.
  Future<LocalFolders> foldersOf(NotedLibrary library) async {
    if (chosen.isEmpty && !restricts) return const LocalFolders({}, {}, {});
    final paths = {for (final g in {...chosen, ..._hidden, ..._readOnly}) g: await normalizedPath(g.folderId)};
    final usable = {for (final l in library.binders) l.path: l.binder!};
    final recorded = {for (final u in library.unusableBinders) u.path: u.binderId};
    final out = LocalFolders({}, {}, {});
    for (final folder in library.folders) {
      final at = await normalizedPath(folder);
      final binder = usable[folder];
      // A folder whose binder file says nothing is known by where it is too.
      bool isOf(LocalGrant g) =>
          binder != null ? binder.id == g.binderId : recorded[folder] == g.binderId || paths[g] == at;
      if (_hidden.any(isOf)) out.hidden.add(folder);
      if (_readOnly.any(isOf)) out.readOnly.add(folder);
      if (binder == null || isLockedBinder(binder)) continue;
      for (final g in chosen) {
        if (binder.id == g.binderId && paths[g] == at) out.chosen[folder] = g;
      }
    }
    return out;
  }
}

/// The folders of one library a [LocalView] is about, by [LibraryLocation.path].
final class LocalFolders {
  const LocalFolders(this.chosen, this.hidden, this.readOnly);

  final Map<String, LocalGrant> chosen;

  /// Folders that don't exist for the call.
  final Set<String> hidden;

  /// Folders the call may change nothing in.
  final Set<String> readOnly;
}

/// One try to answer a call: its view, and the Reader codes that have granted it
/// something, checked again before the answer leaves.
final class LocalCall {
  LocalCall(this.view, this._aliases);

  final LocalView view;
  final AliasReader _aliases;

  /// By saved name: the code, and whether the running app granted it.
  final Map<String, ({String code, bool byApp})> readers = {};

  /// The code behind [grant]'s Privileged pages, or null.
  Future<String?> readerOf(LocalGrant grant) => _aliases.resolve(grant.readerAlias);

  /// [library] without the folders that don't exist for the call.
  Future<NotedLibrary> visible(NotedLibrary library) async =>
      view.restricts ? library.without((await view.foldersOf(library)).hidden) : library;

  static const Object _zone = #notedLocalCall;

  /// The call being answered; null outside [answer].
  static LocalCall? get current => Zone.current[_zone] as LocalCall?;

  /// The zone values [current] is found by.
  Map<Object, Object> get zoneValues => {_zone: this};
}
