// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

// What the versions model can do with a device, and what it can see of it: only
// what a person can do and see, and the page files as text. The real device is
// versions_notebook.dart; versions_fake.dart is a stand-in that keeps every
// version always, for testing the model itself.

/// The answers the conflict dialog has.
enum Choice { keepThis, keepOther, placeBoth, merge, deleteIt, keepBox }

/// The boxes a run has.
enum BoxKind { note, code, encrypted }

/// What a device was doing when it ended without saving.
enum During { nothing, save, leave, arrival, start }

/// The question the dialog shows for a box: which of the box's versions it is
/// about, and the answers it offers.
typedef Question = ({int version, List<Choice> choices});

/// The page nobody shares: a device that left the shared page has it open.
const homePage = '00000000000000aa';

/// The shared pages, and where they are: `p/` is the folder of standalone
/// pages, `b/` the binder.
const firstPage = '00000000000000b1';
const secondPage = '00000000000000b2';

String pageOfPath(String path) => path.split('/').last.substring(0, 16);

abstract interface class VersionsDevice {
  String get name;

  bool get isRunning;

  /// Starts Noted on the device's folders and waits until it is idle.
  Future<void> start();

  /// Quits it in order.
  Future<void> stop();

  /// Ends it without saving, [operations] file operations after [during] began
  /// (or once that is done). [doesLast]: the last of them is done.
  Future<void> crash(During during, int operations, {required bool doesLast});

  /// Whether the page folders can't be written.
  set isBlocked(bool value);

  /// The page on screen, and its text as it would be saved.
  String? get openPage;
  String? screen();

  Future<void> open(String page);

  /// Each does what a person does to box [box] of the open page and says
  /// whether anything was done. [how] picks among the ways there are.
  /// The word is typed in [commits] changes of the box, as an editor hands on
  /// what is typed, and one step for Undo.
  bool typeAtEnd(String box, String word, int how, {int commits = 1});
  bool typeOver(String box, String word, int how, {int commits = 1});
  bool insert(String box, BoxKind kind, String word);
  bool delete(String box);
  bool move(String box, int how);
  bool encrypt(String box, String newBox);
  bool seal(String box, String newBox);
  bool undo();
  bool redo();

  /// The question the dialog asks about [box] now, or null.
  Question? questionOf(String box);
  bool settle(String box, Choice choice, String word);

  /// Gives [page], open or not, the title [title].
  Future<bool> rename(String page, String title);

  /// The page file [text] as another program leaves it that adds a text of its
  /// own.
  String withOutsideText(String text, String box, String word);

  /// Moves [page] to the other folder.
  Future<bool> moveAcross(String page);

  /// Waits until it has nothing left to do. Returns what it still does when that
  /// never ends.
  Future<String?> quiet();

  /// Lets time pass.
  Future<void> pass(Duration time);

  /// The page files in its folders (`p/<name>`, `b/<name>`), and one's text.
  List<String> get paths;
  String? read(String path);

  /// The time of a file by the clock of the device that wrote it.
  DateTime? timeOf(String path);

  /// What the drive does: writes or removes a file; [arrived] then tells Noted.
  /// Its time is [time], or now.
  void put(String path, String? text, {DateTime? time});
  Future<void> arrived(List<String> paths);

  /// The texts of the pages in the lists of kept edits and unfinished saves, as
  /// Noted shows them.
  Future<List<String>> kept();

  /// The page files Noted lists as ones it can't use, such as a second file of
  /// a page, and leaves alone.
  List<String> get listed;

  /// What can be read on the page that is open of those, and of its earlier places:
  /// when it says that another file of it, or an earlier place, has or had text that
  /// isn't here, the text that *Show* opens, by path. An earlier place has no file
  /// any more: its text comes from what this device kept.
  Map<String, String> get shownThere;

  /// What threw since the last call.
  List<String> takeErrors();

  /// Deletes its folders.
  Future<void> end();
}
