// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What an update asks the notebook. Nothing here saves in its own way: it
// commits drafts and flushes as leaving a page does, and then only looks.
import 'dart:async';

import 'package:flutter/foundation.dart';

import '../notebook.dart';

abstract interface class UpdateDocument {
  Listenable get changes;

  /// The open page and the shown cover's binder folder.
  String? get pageId;
  String? get coverPath;

  Future<void> get loadSucceeded;
  Object? get loadError;

  /// Shows [cover], or opens [page]; one that is gone is skipped.
  Future<void> show({String? page, String? cover});

  /// Commits the open editors' drafts and writes what is unsaved.
  Future<void> commitAndFlush();

  /// Whether nothing is waiting to reach its file.
  Future<bool> allSaved();
}

class NotebookDocument implements UpdateDocument {
  NotebookDocument(this.notebook);

  final Notebook notebook;

  @override
  Listenable get changes => notebook;

  @override
  String? get pageId => notebook.currentId;

  @override
  String? get coverPath => notebook.coverPath;

  @override
  Future<void> get loadSucceeded => notebook.loadSucceeded;

  @override
  Object? get loadError => notebook.loadError;

  @override
  Future<void> show({String? page, String? cover}) async {
    if (cover != null) {
      notebook.showCover(cover);
    } else if (page != null && notebook.folderOfPage(page) != null) {
      await notebook.open(page);
    }
  }

  @override
  Future<void> commitAndFlush() async {
    notebook.current?.commitOpenEditors();
    await notebook.flush().timeout(const Duration(seconds: 30));
  }

  @override
  Future<bool> allSaved() async {
    if (notebook.trouble.isTrouble) return false;
    // A cover change still being written counts, as much as a stuck one.
    if (notebook.binders.any((b) => notebook.coverPendingFor(b.path).isNotEmpty || notebook.coverNotSaved(b.path))) {
      return false;
    }
    try {
      final kept = await notebook.pendingRecovery().timeout(const Duration(seconds: 3));
      return kept.entries.isEmpty;
    } on Object {
      return false; // can't tell
    }
  }
}
