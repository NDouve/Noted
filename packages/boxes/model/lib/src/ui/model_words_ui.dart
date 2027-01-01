// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What the Model box says.
library;

import '../../model_model.dart';

abstract final class ModelText {
  static const String empty = 'No file yet. Select the box to add an STL or 3MF file.';
  static const String emptyHere = 'Add an STL or 3MF file.';
  static const String emptyReadOnly = 'No file';
  static const String addFile = 'Add file';
  static const String loading = 'Loading';
  static const String adding = 'Reading the file';
  static const String syncing = 'Still syncing';
  static const String unavailable = 'The file isn\'t available';
  static const String damaged = 'The file is damaged';
  static const String link = 'Link';
  static const String address = 'Web address';
  static const String addLink = 'Add link';
  static const String saveLink = 'Save link';
  static const String changeLink = 'Change';
  static const String removeLink = 'Remove';
  static const String choosePage = 'Choose page';
  static const String pageLink = 'Linked to a page';
  static const String notOpened = 'This isn\'t a link that can be opened.';
  static const String badLink = 'Type an address that starts with http:// or https://, or pick a page.';
  static const String replacedWhileExporting = 'The file was replaced. Nothing was exported.';
  static const String noMemoryToExport = 'Other models are using the memory. Nothing was exported.';
  static const String notDrawn = 'The picture couldn\'t be drawn. Nothing was exported.';
  static const String tooDenseForPicture = 'Too dense for a picture';
  static const String tooDense = 'Too dense to draw at this size. Choose a smaller one. Nothing was exported.';
  static String keptAs(String copy) => '$damaged. A copy is kept as "$copy" in the page\'s folder.';
  static const String keptCopy = 'A copy is kept in the page\'s folder.';
  static const String selectToShow = 'Select to show the model';
  static const String keepView = 'Keep this view';
  static const String kept = 'Kept';
  static const String name = '3D model';
  static const String tooLarge = 'Too large for this device';
  static const String stopped = 'The model couldn\'t be shown';
  static const String noRoom = 'Shown as a picture: other models are using the memory';
  static const String newer = 'This file needs a newer version of Noted';
  static const String browser3mf = '3MF files can\'t be opened in the browser yet';
  static const String incomplete = 'Some surfaces aren\'t drawn';
  static const String tryAgain = 'Try again';
  static const String openLabel = 'Open';
  static const String focusView = 'Focus view';
  static const String fit = 'Fit the model';
  static const String changed = 'The model changed. Try again.';
  static const String dropped = 'A change to a model was dropped: the box can\'t be changed now.';
  static const String replaced = 'A change to a model was dropped: its file was replaced.';
  static const String blocked = 'This model can\'t be changed now.';
  static const String changedElsewhere = 'The model changed elsewhere too. Both versions are kept.';
}

/// The name of the file of [data], or a word for one without a name.
String modelFileName(ModelData data) => shownName(data.fileName).isEmpty ? 'The file' : shownName(data.fileName);

/// The title, or else the file's name, or else `3D model`.
String modelName(ModelData data) {
  final title = shownName(data.title);
  if (title.isNotEmpty) return title;
  final file = shownName(data.fileName);
  return file.isEmpty ? ModelText.name : file;
}

/// The size of everything, or null when it isn't known.
String? modelSizeWords(ModelData data) => switch ((data.summary.size, data.fileUnit)) {
  (final size?, final unit?) => data.units.size(size, unit),
  _ => null,
};

/// What a note of the file's reading says; null for one this version doesn't
/// know.
String? modelNoteWords(String code) => switch (code) {
  ModelNote.support => 'Supports are left out.',
  ModelNote.modifier => 'Modifiers are left out.',
  ModelNote.empty => 'Empty parts are left out.',
  ModelNote.singular => 'Parts squashed flat are left out.',
  ModelNote.materials => 'Colors and materials aren\'t shown.',
  ModelNote.settings => 'The slicer\'s settings can\'t be read, so supports may be shown.',
  ModelNote.trailing => 'The file has extra bytes after the last triangle.',
  _ => null,
};

String modelCount(int count, String one, String many) => '${grouped(count)} ${count == 1 ? one : many}';

/// 5200000 as "5,200,000".
String grouped(int number) => '$number'.replaceAllMapped(RegExp(r'(\d)(?=(\d{3})+$)'), (match) => '${match[1]},');
