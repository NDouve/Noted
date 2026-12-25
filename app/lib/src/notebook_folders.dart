// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'notebook.dart';

// Binder folders: which jobs may still run at a folder, and who may take one.

/// Binder folders: the check of every folder job's turn.
extension NotebookFolders on Notebook {
  // The binder id recorded for [folder] now, captured when a job is queued.
  String? _recordedAt(Directory folder) => _binderIds.isEmpty ? null : _binderIds[Notebook._key(_normalizePath(folder.path))];

  // Runs [job] in its turn at [folder], unless the folder is no longer the one
  // the job was queued for ([queuedFor] is the binder id recorded then):
  //
  // - the binder left it (a rename): nothing may make the old folder again;
  // - another binder is listed there now;
  // - its binder is not listed any more (Remove binder is not queued) and the
  //   file there isn't that binder's: a last save of a removed binder still
  //   lands in its own folder.
  //
  // Asked when the turn starts, never when the job is queued. A refusal is for
  // now only: a save stays pending or kept, as for a held binder.
  Future<T> _inTurn<T>(Directory folder, String? queuedFor, Future<T> Function() job) {
    final key = Notebook._key(_normalizePath(folder.path));
    if (!_leftFolders.containsKey(key) && (queuedFor == null || _binderIds[key] == queuedFor)) return job();
    return _afterTurnCheck(folder, key, queuedFor, job);
  }

  Future<T> _afterTurnCheck<T>(Directory folder, String key, String? queuedFor, Future<T> Function() job) async {
    final now = _binderIds[key];
    if (queuedFor != null && now != null && now != queuedFor) throw const _BinderUnreadableNow();
    final want = _leftFolders[key] ?? queuedFor;
    if (want != null && await _idOnDisk(folder) != want) throw const _BinderUnreadableNow();
    // The same binder is back in a folder it left.
    _leftFolders.remove(key);
    return job();
  }

  // The id of the binder file in [folder], or null when there is none that can
  // be read now.
  Future<String?> _idOnDisk(Directory folder) async {
    final text = (await _readBinderText(_binderStore(folder).file)).text;
    if (text == null) return null;
    try {
      return Binder.parse(text).id;
    } on BinderFormatException {
      return null;
    }
  }

  /// Runs [job] as a folder job at [path], as a page save does ([gate]) or a
  /// binder-file job.
  @visibleForTesting
  Future<T> lockRunForTest<T>(String path, Future<T> Function() job, {bool gate = true}) =>
      _lockRun(Directory(path), job, gate: gate);

  /// Marks [path] as left by binder [id], as a rename does.
  @visibleForTesting
  void leaveFolderForTest(String path, String id) => _leftFolders[Notebook._key(_normalizePath(path))] = id;

  /// Records [id] for [path], as listing a binder there does.
  @visibleForTesting
  void recordBinderIdForTest(String path, String id) => _binderIds[Notebook._key(_normalizePath(path))] = id;
}
