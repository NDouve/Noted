// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show Completer;
import 'dart:convert' show utf8;
import 'dart:io';
import 'dart:math' show max;

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:noted_core/noted_core.dart';

import 'binder_folder_name.dart';

/// Why a binder's folder keeps its name, and what to do about it.
abstract final class KeepsName {
  static const inUse = 'The folder is in use. Try again.';
  static const noAnswer = "The drive isn't responding. Try again.";
  static const mayBeRenamed = 'The folder may have been renamed, but another one is there now. Check the folder before trying again.';
  static const cantRename = "The drive or network folder it is on doesn't let Noted rename this folder, so it keeps its name.";
  static const keptHere = "This binder has kept edits, so its folder can't be renamed yet. Try again once they are saved in their pages.";
  static const changesHere = 'This binder has unsaved changes. Try again.';
  static const hasTitle = "The folder has the binder's title.";
  static const gitHere = 'This folder is a Git repository, so it keeps its name.';
  static const twinHere = 'Another folder beside it holds this binder too, so it keeps its name. Move the copy somewhere else, then try again.';
  static const noAccess =
      'Noted has no access to the folder it is in, so it keeps its name. To rename it, remove the binder from the sidebar, '
      'rename its folder in Finder or Files, then open it again.';
  static const fileChanged = "The binder's file changed. Try again.";

  /// Why a folder whose binder file reads as [read] isn't renamed to [title] for the
  /// binder [id], or null: it isn't that binder's any more, or has another title.
  static String? changedSince(StoredRead read, String id, String title) {
    if (read is! StoredBytes) return fileChanged;
    final now = BinderCandidate.of(read.bytes);
    return now.id == id && now.title == title ? null : fileChanged;
  }
}

/// How a rename of a binder's folder ended: why it kept its name, or null.
typedef RenameEnd = ({String? reason, bool again});

/// The rename, or the listing at another folder, that runs now.
class FolderRename {
  FolderRename(this.from, this.to, this.pages);

  final String from, to;

  /// The binder's pages: they are not listed for a moment.
  final Set<String> pages;
  final Completer<void> done = Completer<void>();

  /// Past the move: the folder may be watched again.
  bool over = false;
}

/// When the folder [path] is in last had an entry added, removed or renamed; -1 when
/// it isn't there.
Future<int> parentTimeOf(String path) async {
  final s = await File(path).parent.stat();
  return s.type == FileSystemEntityType.notFound ? -1 : s.modified.microsecondsSinceEpoch;
}

/// What reading one candidate folder's binder file gave.
class BinderCandidate {
  const BinderCandidate._(this.id, this.title) : failed = false;
  const BinderCandidate.failed() : id = null, title = null, failed = true;

  /// What [bytes] are: a binder with an id of this form, or a settled "not one".
  factory BinderCandidate.of(List<int> bytes) {
    try {
      final binder = Binder.parse(utf8.decode(bytes));
      if (_binderId.hasMatch(binder.id)) return BinderCandidate._(binder.id, binder.title);
    } on BinderFormatException {
      // Not a binder.
    } on FormatException {
      // Not text.
    }
    return const BinderCandidate._(null, null);
  }

  static final RegExp _binderId = RegExp(r'^[0-9a-f]{16}$');

  final String? id;
  final String? title;

  /// An I/O failure (a lock, an offline placeholder): says nothing about the file.
  final bool failed;
}

/// The one folder beside [from] that holds the binder [id], or null: none, more
/// than one, or one of them can't be told now (not listed, not read, not
/// downloaded, or more than [cap] of them). `unsure`: the first binder file that
/// couldn't be read. `twin`: one that isn't [from] holds it for certain.
///
/// [folders] are the folders beside it, [away] tells whether a binder file that
/// isn't there is only not downloaded, and [read] gives the id in a binder file.
Future<({String? path, String? unsure, bool twin})> folderHolding(
  String id,
  String from, {
  required int cap,
  required Future<List<String>> Function(Directory parent) folders,
  required Future<bool> Function(String file) away,
  required Future<({String? id, bool failed})> Function(String file) read,
  required bool Function(String a, String b) same,
}) async {
  const none = (path: null, unsure: null, twin: false);
  final parent = File(from).parent;
  final List<String> beside;
  try {
    beside = await folders(parent);
  } on FileSystemException catch (e) {
    debugPrint('Listing ${parent.path} for a renamed binder failed: ${e.message}');
    return none;
  }
  if (beside.length > cap) return none;
  String? found;
  String? unsure;
  for (final path in beside) {
    final file = '$path${Platform.pathSeparator}$binderFileName';
    if (await FileSystemEntity.type(file, followLinks: false) != FileSystemEntityType.file) {
      if (await away(file)) unsure ??= file; // the others are still asked for
      continue;
    }
    final at = await read(file);
    if (at.failed) {
      unsure ??= file;
    } else if (at.id == id) {
      if (found != null) return (path: null, unsure: null, twin: true);
      found = path;
    }
  }
  return (path: unsure == null ? found : null, unsure: unsure, twin: found != null && !same(found, from));
}

/// The longest path in [folder], counted from it.
Future<int> longestPathIn(String folder) async {
  var longest = 0;
  await for (final e in Directory(folder).list(recursive: true, followLinks: false)) {
    longest = max(longest, e.path.length - folder.length - 1);
  }
  return longest;
}

/// Whether the folder name [name] is that of a binder template in [templates], with
/// or without a number. Only reads: as a turn of the template work it would make the
/// rename command say that the folder is in use.
Future<bool> namedLikeBinderTemplate(String name, Directory? templates) async {
  if (templates == null) return false;
  return (await TemplateStore(templates).scan()).any(
    (t) => t is ReadableTemplate && t.template.kind == TemplateKind.binder && folderNameFits(name, t.template.name),
  );
}

/// Why the last try to name a binder's folder after its title left the name.
final class FolderNameNote {
  const FolderNameNote(this.reason, {this.title, this.passes = true, this.waitsFor});

  final String reason;

  /// The title it was about, or null when it holds for any title, until the binder
  /// is opened ([untilOpened]).
  final String? title;

  /// Not tried again by itself before the binder is opened.
  bool get untilOpened => title == null;

  /// The command is worth a try all the same.
  final bool passes;

  /// Not tried again by itself while the time of the parent folder is this one.
  final int? waitsFor;
}

/// What a session remembers about the names of the binders' folders, by binder
/// id (0280). Nothing of it is saved: after a restart a folder that kept its name
/// is renamed only by the command, unless it has a default name.
class BinderNames {
  final Map<String, (String, String)> _fitted = {};
  final Map<String, (String, FolderNameNote)> _notes = {};

  /// The folder [name] fitted the title of the binder [id] until the title was
  /// changed on this device to [title]: the folder follows that title while it has
  /// that name. Another device's title is not followed.
  void fitted(String id, String name, String title) => _fitted[id] = (name, title);

  /// The folder of the binder [id] has the name of its title without a rename: it
  /// follows only a title changed on this device from here on.
  void fits(String id) => _fitted.remove(id);

  /// Whether the folder [name] of the binder [id] follows [title], which this device gave it.
  bool follows(String id, String name, String title) => _fitted[id] == (name, title);

  /// Whether the folder [name] of the binder [id] may be renamed by itself to [title],
  /// wherever it is: it is called "New binder" or like a binder template in [templates],
  /// or it follows the title. Any other folder is the user's to name.
  Future<bool> mayFollow(String id, String name, String title, Directory? templates) async =>
      follows(id, name, title) || folderNameFits(name, 'New binder') || await namedLikeBinderTemplate(name, templates);

  /// Remembers why the folder [name] of the binder [id] kept its name.
  void kept(String id, String name, FolderNameNote note) => _notes[id] = (name, note);

  /// Why the folder [name] kept its name for [title], or null when nothing is known.
  FolderNameNote? noteOf(String id, String name, String title) => switch (_notes[id]) {
    (final n, final note) when n == name && (note.title == null || note.title == title) => note,
    _ => null,
  };

  /// The binder [id] is opened, or its folder is about to be tried: what stopped
  /// the last try is asked again.
  void forgetNote(String id) => _notes.remove(id);

  /// The folder of the binder [id] has the name of its title.
  void renamed(String id) {
    _fitted.remove(id);
    _notes.remove(id);
  }
}
