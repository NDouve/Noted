// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'collection_data.dart';

/// The "Empty" starting point, for `CollectionCommands.start`: Name and Notes,
/// in a table.
CollectionData emptyStart() => CollectionData(
  fields: List.unmodifiable([
    CollectionField.of(CollectionFieldType.text, id: 'a00001', name: 'Name'),
    CollectionField.of(CollectionFieldType.longText, id: 'a00002', name: 'Notes'),
  ]),
  views: List.unmodifiable([CollectionView.of(CollectionViewKind.table, id: 'a00003', name: 'Table')]),
);
