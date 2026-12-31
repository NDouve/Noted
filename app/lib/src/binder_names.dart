// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:io';

import 'package:noted_core/noted_core.dart';

import 'binder_folder_name.dart';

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
  final Map<String, String> _fitted = {};
  final Map<String, (String, FolderNameNote)> _notes = {};

  /// The folder [name] fitted the title of the binder [id] until the title was
  /// changed on this device: the folder follows the title while it has that name.
  void fitted(String id, String name) => _fitted[id] = name;

  /// Whether the folder [name] of the binder [id] follows its title.
  bool follows(String id, String name) => _fitted[id] == name;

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
