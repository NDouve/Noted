// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The Collection box's data, without Flutter.
library;

export 'src/model/collection_builder.dart';
export 'src/model/collection_cell.dart' hide cellReads, noValue;
export 'src/model/collection_codec.dart' show CollectionCodec;
export 'src/model/collection_commands.dart';
export 'src/model/collection_data.dart' hide ShortIds;
export 'src/model/collection_draft.dart';
export 'src/model/collection_edit.dart' show CollectionEdit;
export 'src/model/collection_file.dart';
export 'src/model/collection_limits.dart' hide groupedCount;
export 'src/model/collection_names.dart' show freeName, isChoiceName, isCollectionName, isCollectionUnit;
export 'src/model/collection_start.dart';
export 'src/model/collection_table.dart';
export 'src/model/csv_writer.dart' show CollectionExport, collectionToCsv;
export 'src/model/tabbed_text.dart' show copyValues, parseTabbedText;
export 'src/model/type_change.dart' show CollectionTypeChange;
export 'src/model/value_reader.dart' show readCheckbox, readDate, readNumber, webAddress;
export 'src/model/view_query.dart';
