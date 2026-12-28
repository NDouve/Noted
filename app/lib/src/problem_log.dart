// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The problem log: the last problems of this run, for a problem report the
/// user reads and sends. Safe by construction: an entry holds only text from
/// the fixed lists here, numbers, and frames of Noted's and Flutter's own
/// source. Never an exception's message, a log line, a path or other free text.
library;

import 'dart:collection';
import 'dart:io' show FileSystemException, OSError;

import 'package:flutter/foundation.dart';

/// The most problems kept.
const int problemLogLimit = 30;

/// The most stack frames kept of one error.
const int problemFrameLimit = 6;

/// One problem: what it was, when, and nothing that could be the user's.
class Problem {
  const Problem(this.at, this.what, {this.osError, this.frames = const []});

  /// UTC, to the second.
  final DateTime at;

  /// A name of [knownErrorTypes], [otherError], or "log: " and a listed phrase.
  final String what;

  /// The operating system's error number.
  final int? osError;

  /// `package:…/file.dart:line`, at most [problemFrameLimit].
  final List<String> frames;
}

/// What stands for an error type that isn't listed.
const String otherError = 'other error';

/// The error types named in a report.
const Set<String> knownErrorTypes = {
  'ArgumentError',
  'AssertionError',
  '_AssertionError',
  'ConcurrentModificationError',
  'Exception',
  '_Exception',
  'FileSystemException',
  'FlutterError',
  'FormatException',
  'HandshakeException',
  'HttpException',
  'IndexError',
  'MissingPluginException',
  'NoSuchMethodError',
  'NotebookException',
  'OSError',
  'OutOfMemoryError',
  'PageFormatException',
  'PathAccessException',
  'PathExistsException',
  'PathNotFoundException',
  'PlatformException',
  'ProcessException',
  'RangeError',
  'SocketException',
  'StackOverflowError',
  'StateError',
  'TimeoutException',
  'TlsException',
  'TypeError',
  '_TypeError',
  'UnimplementedError',
  'UnsupportedError',
};

/// The fixed starts of the `debugPrint` lines of the app and Noted's packages.
/// A source test checks each one is still printed, and that every such line has
/// one.
const List<String> logPhrases = [
  'A binder\'s folder keeps its name: ',
  'A file taker failed: ',
  'A kept copy stays: ',
  'A kept entry of page ',
  'A kept entry stays: the entry that was to replace it is not there any more',
  'A late replay failed: ',
  'A replay in "',
  'A step after a delete failed (',
  'A temp of Inbox.md stays: ',
  'A kept entry of page ',
  'A kept entry stays: the entry that was to replace it is not there any more',
  'Adding the binder in ',
  'Adopting a landed mark failed: ',
  'Adopting the landed marks failed: ',
  'An unfinished save stays beside the page made of it.',
  'Asking the user failed: ',
  'Asking whether a kept entry may go failed, so it is kept: ',
  'Caching the display copy of ',
  'Carrying the edits kept for a renamed binder folder failed: ',
  'Carrying the kept copies of a renamed binder folder failed: ',
  'Checking ',
  'Checking for stray attachments folders failed: ',
  'Checking the chosen file ',
  'Checking the folders failed: ',
  'Checking the leftover ',
  'Checking the moved pages failed: ',
  'Checking the open page after its folder came back failed: ',
  'Clearing the landed mark of a recovery entry failed: ',
  'Comparing an unfinished save failed: ',
  'Copying ',
  'Copying images and files failed: ',
  'Copying the page to its new place failed: ',
  'Creating the binder failed: ',
  'Creating the steward inbox failed: ',
  'Deleting a carried recovery entry failed: ',
  'Deleting a held AI write failed: ',
  'Deleting a kept generation failed: ',
  'Deleting a replayed recovery entry failed: ',
  'Deleting an older kept generation failed: ',
  'Deleting an original failed: ',
  'Deleting an unfinished save failed: ',
  'Deleting kept generations failed: ',
  'Deleting page ',
  'Deleting the original ',
  'Deleting the original of page ',
  'Deleting the retired twin ',
  'Drawing a sheet image of ',
  'Editor commit failed: ',
  'Embedding the files of page ',
  'Expiring ',
  'Expiring a delete failed: ',
  'Expiring the set-aside folder ',
  'Export of ',
  'Filling the steward rules of ',
  'Found binder in ',
  'Giving page ',
  'Keeping ',
  'Keeping a good copy of ',
  'Keeping page ',
  'Keeping the attachments of page ',
  'Keeping the binder file: ',
  'Keeping the binder file: it changed',
  'Keeping the damaged ',
  'Keeping the merged copy of page ',
  'Kept folder of page ',
  'Listing ',
  'Listing recovery failed: ',
  'Looking at ',
  'Looking at a change in an iCloud folder failed: ',
  'Looking at the landed iCloud versions failed: ',
  'Looking at what a delete held failed: ',
  'Looking at what a delete held took too long at quit; the set-aside stays.',
  'Looking for ',
  'Looking for a damaged copy failed: ',
  'Looking for a damaged copy of ',
  'Looking for a kept copy of ',
  'Looking for binders failed: ',
  'Looking for binders in ',
  'Looking for binders took ',
  'Looking for kept attachments failed: ',
  'Looking for renamed binder folders failed: ',
  'Looking for the files of page ',
  'Looking for unfinished saves failed: ',
  'Looking for unfinished saves in a page folder failed: ',
  'Making a working copy failed: ',
  'Making the staging folder failed: ',
  'Marking a recovery entry done failed: ',
  'Marking a recovery entry landed failed: ',
  'Merging ',
  'Merging conflict copy ',
  'Merging the changed file of page ',
  'Merging the kept copy of page ',
  'Merging the tracker proposals of ',
  'Migrating the steward of ',
  'Moving page ',
  'Moving the AI codes of page ',
  'Moving the binder from ',
  'Moving the kept files of page ',
  'Moving the page failed: ',
  'Not removing ',
  'Not saving ',
  'Noted: a chart failed: ',
  'Noted: a folder call failed: ',
  'Noted: a staged version temp could not be read back and stays for the next landing: ',
  'Noted: a version temp could not be handled: ',
  'Noted: a version temp stays for the next landing: ',
  'Noted: adding a model failed: ',
  'Noted: adding a tracing image failed: ',
  'Noted: adding photos failed: ',
  'Noted: an AI request failed: ',
  'Noted: asking for a linked page failed: ',
  'Noted: asking for a map file failed: ',
  'Noted: asking for a model file failed: ',
  'Noted: asking for new versions failed: ',
  'Noted: could not remove ',
  'Noted: could not rewrite ',
  'Noted: could not save settings: ',
  'Noted: decoding a photo failed: ',
  'Noted: checking a tracing image failed: ',
  'Noted: decoding a tracing image failed: ',
  'Noted: drawing a model failed: ',
  'Noted: drawing a model for a file failed: ',
  'Noted: drawing a model\'s picture failed: ',
  'Noted: insert link skipped: ',
  'Noted: insert link: editor disposed while the dialog was open',
  'Noted: keeping the file of a visual failed: ',
  'Noted: landing a version of ',
  'Noted: landing the versions of ',
  'Noted: loading a model failed: ',
  'Noted: making a bookmark failed: ',
  'Noted: making a model\'s picture failed: ',
  'Noted: measuring a map feature failed: ',
  'Noted: no bookmark for a new folder: ',
  'Noted: opening a Noted link failed: ',
  'Noted: opening a link failed: ',
  'Noted: opening a pin failed: ',
  'Noted: paste image skipped: ',
  'Noted: picking a .prj failed: ',
  'Noted: picking a page for a pin failed: ',
  'Noted: picking map files failed: ',
  'Noted: picking photos failed: ',
  'Noted: placing a map layer failed: ',
  'Noted: reading a map file failed: ',
  'Noted: reading a map layer failed: ',
  'Noted: reading a model file failed: ',
  'Noted: reading a photo failed: ',
  'Noted: reading a tracing image failed: ',
  'Noted: reading folder-access.json failed: ',
  'Noted: reading the file of a visual failed: ',
  'Noted: reading the pages for pins failed: ',
  'Noted: reading the source of a visual failed: ',
  'Noted: reading the versions of ',
  'Noted: renewing a bookmark failed: ',
  'Noted: reset failed: ',
  'Noted: resolving a new bookmark failed: ',
  'Noted: resolving a version of ',
  'Noted: showing added photos failed: ',
  'Noted: startDownloading failed: ',
  'Noted: stopAccess failed: ',
  'Noted: storing a map file failed: ',
  'Noted: storing a photo failed: ',
  'Noted: the AI link could not start: ',
  'Noted: the iCloud self-test failed: ',
  'Noted: the landing could not be scheduled: ',
  'Noted: writing folder-access.json failed: ',
  'Open page ',
  'Opening ',
  'Opening a binder .zip failed: ',
  'Opening a page after ',
  'Opening a page after a failed delete failed: ',
  'Opening a page after the binder moved failed: ',
  'Opening a page after the move failed: ',
  'Opening a working copy failed: ',
  'Opening page ',
  'Opening the issue page failed: ',
  'Page ',
  'Page file ',
  'Placing page ',
  'Placing the copied page failed: ',
  'Placing the moved page failed: ',
  'Promoting a duplicate of page ',
  'Pruning the folder access failed: ',
  'Putting back owed attachments failed: ',
  'Putting back page ',
  'Putting back the attachments of page ',
  'Putting back the set-aside ',
  'Putting page ',
  'Putting the files of ',
  'Re-checking the merged copy of page ',
  'Reading ',
  'Reading a pasted file failed: ',
  'Reading a recovery file failed: ',
  'Reading page ',
  'Reading the binder list again failed: ',
  'Reading the clipboard failed: ',
  'Reading the file at page ',
  'Reading the file of kept page ',
  'Reading the open page after its folder came back failed: ',
  'Reading the recovery folder failed: ',
  'Reading the steward of ',
  'Reading the tracker proposals of ',
  'Recovered page ',
  'Recovering page ',
  'Refreshing the preview failed: ',
  'Refreshing the tree after a failed delete failed: ',
  'Releasing folder access failed: ',
  'Removing ',
  'Removing binder file failed: ',
  'Removing copy of page ',
  'Removing page ',
  'Removing the empty binder folder failed: ',
  'Removing the set-aside folder after a failed delete failed: ',
  'Renaming a binder\'s folder failed: ',
  'Renaming the folder ',
  'Renaming the staging folder failed: ',
  'Rendering page ',
  'Reopening a page after the binder list was read failed: ',
  'Reopening after Undo failed: ',
  'Reopening page ',
  'Replay refused: ',
  'Restoring page ',
  'Restoring the attachments of page ',
  'Retiring ',
  'Retiring a superseded kept generation failed: ',
  'Retiring the kept changes of page ',
  'Retiring the merged copy of deleted page ',
  'Retrying the save after a change in an iCloud folder failed: ',
  'Retrying the save after the landed iCloud versions failed: ',
  'Revoking an undelivered code failed for page ',
  'Rolling back the saved template failed: ',
  'Saving ',
  'Saving binder ',
  'Saving page ',
  'Saving restored page ',
  'Saving the cover of ',
  'Saving the problem report failed: ',
  'Saving the restored page beside its file failed: ',
  'Saving the restored page beside its file was refused: ',
  'Setting aside ',
  'Setting the opened binder to Guarded failed: ',
  'Settling an issued Writer code failed for page ',
  'Settling the kept changes of page ',
  'Settling the kept copy of page ',
  'Settling the steward of ',
  'Showing ',
  'Starting the folder access failed: ',
  'Starting the work of a binder hold failed: ',
  'Storing ',
  'Sweeping ',
  'Taking in a rolled-over page ',
  'Taking in an issued Writer code failed for page ',
  'Taking the kept changes of page ',
  'Taking the opened binder out again failed: ',
  'The AI replace on page ',
  'The attachments exit notice failed: ',
  'The binder hold of ',
  'The exit notice failed: ',
  'The folder ',
  'The folder is busy; leaving the leftover ',
  'The folder is busy; not keeping a good copy of ',
  'The folder is busy; not looking for a kept copy of ',
  'The folder is busy; not moving the kept files of page ',
  'The folder is busy; not removing ',
  'The folder is busy; not removing the empty binder folder: ',
  'The folder is busy; not saving the restored page beside its file: ',
  'The folder is busy; not sweeping ',
  'The inbox read failed: ',
  'The inbox refresh failed: ',
  'The inbox was not tidied: ',
  'The install id was not saved: ',
  'The merged original of page ',
  'The new binder is listed; a later step failed: ',
  'The old recovery entry ',
  'The set-aside ',
  'Trying the kept changes again failed: ',
  'Undo stopped early: ',
  'Using the default binder folder failed: ',
  'Watching ',
  'Writing an AI replace to page ',
  'Writing the marked re-keyed copy failed: ',
  'Writing the merged-copy mark of a recovery entry failed: ',
  'request_writer_code ended with an error (',
  'request_writer_code: the job of box ',
];

/// The same for the lines that start with a sync provider's name.
const List<String> providerLogPhrases = [
  'binder discovery failed: ',
  'telling the notebook failed: ',
  'the answer could not be saved: ',
  'the folder check failed: ',
];

/// The sync providers those lines name.
const List<String> logProviders = ['OneDrive', 'WebDAV'];

/// The last [problemLogLimit] problems, in memory only.
class ProblemLog {
  ProblemLog({DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;
  final Queue<Problem> _problems = Queue<Problem>();

  /// Oldest first.
  List<Problem> get problems => List.unmodifiable(_problems);

  void clear() => _problems.clear();

  /// Records an error by its type, OS error number and own frames.
  void recordError(Object error, StackTrace? stack) {
    final type = error.runtimeType.toString();
    final code = switch (error) {
      FileSystemException() => error.osError?.errorCode,
      OSError() => error.errorCode,
      _ => null,
    };
    _add(knownErrorTypes.lookup(type) ?? otherError, code, _frames(stack));
  }

  /// Records a `debugPrint` line that starts with a listed phrase: the phrase
  /// and the OS error number. Any other line is not recorded.
  void recordLine(String line) {
    final phrase = _phraseOf(line);
    if (phrase == null) return;
    // Only as an OS error prints it, and the last one: a path comes first.
    final numbers = RegExp(r'OS Error:[^\n]*?, errno = (\d{1,5})\)')
        .allMatches(line);
    _add(
      'log: $phrase',
      numbers.isEmpty ? null : int.parse(numbers.last[1]!),
      const [],
    );
  }

  void _add(String what, int? osError, List<String> frames) {
    final now = _clock().toUtc();
    final at = DateTime.utc(
      now.year,
      now.month,
      now.day,
      now.hour,
      now.minute,
      now.second,
    );
    _problems.add(Problem(at, what, osError: osError, frames: frames));
    while (_problems.length > problemLogLimit) {
      _problems.removeFirst();
    }
  }

  // The listed phrase the line starts with, the longest one, without the
  // punctuation that led into the variable part.
  static String? _phraseOf(String line) {
    var rest = line;
    var provider = '';
    var phrases = logPhrases;
    for (final p in logProviders) {
      if (line.startsWith('$p: ')) {
        provider = '$p: ';
        rest = line.substring(provider.length);
        phrases = providerLogPhrases;
      }
    }
    String? best;
    for (final phrase in phrases) {
      if (rest.startsWith(phrase) && phrase.length > (best?.length ?? 0)) {
        best = phrase;
      }
    }
    return best == null
        ? null
        : '$provider${best.replaceFirst(RegExp(r'[\s:(]+$'), '')}';
  }

  // Only frames in Noted's and Flutter's packages, rebuilt from the parts
  // matched: a file: URI or anything else on the line is dropped.
  static final RegExp _frame = RegExp(
    r'^#\d+ .*\(package:((?:noted|flutter)[a-z0-9_]*/(?:[a-z0-9_]+/)*[a-z0-9_]+\.dart):(\d+)(?::\d+)?\)\s*$',
  );

  static List<String> _frames(StackTrace? stack) {
    if (stack == null) return const [];
    final frames = <String>[];
    for (final line in stack.toString().split('\n')) {
      final m = _frame.firstMatch(line);
      if (m == null) continue;
      frames.add('package:${m[1]}:${m[2]}');
      if (frames.length == problemFrameLimit) break;
    }
    return frames;
  }
}

/// This run's log.
final ProblemLog problemLog = ProblemLog();

/// Starts recording into [log] what Flutter, the platform and `debugPrint`
/// report. The handlers that were there still run, with their results, and
/// every line is printed unchanged. Returns what puts them back.
VoidCallback installProblemLog([ProblemLog? log]) {
  final target = log ?? problemLog;
  // Recording must never add a failure to the one being reported.
  void record(VoidCallback add) {
    try {
      add();
    } on Object {
      return;
    }
  }

  final flutterBefore = FlutterError.onError;
  final platformBefore = PlatformDispatcher.instance.onError;
  final printBefore = debugPrint;
  FlutterError.onError = (details) {
    record(() => target.recordError(details.exception, details.stack));
    flutterBefore?.call(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    record(() => target.recordError(error, stack));
    // False: not handled here, so the engine reports it as before.
    return platformBefore?.call(error, stack) ?? false;
  };
  debugPrint = (String? message, {int? wrapWidth}) {
    if (message != null) record(() => target.recordLine(message));
    printBefore(message, wrapWidth: wrapWidth);
  };
  return () {
    FlutterError.onError = flutterBefore;
    PlatformDispatcher.instance.onError = platformBefore;
    debugPrint = printBefore;
  };
}
