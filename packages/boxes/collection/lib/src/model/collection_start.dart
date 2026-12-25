// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'collection_data.dart';
import 'view_query.dart' show CollectionOperator;

/// The "Empty" starting point, for `CollectionCommands.start`: Name and Notes,
/// in a table.
CollectionData emptyStart() => CollectionData(
  fields: List.unmodifiable([
    CollectionField.of(CollectionFieldType.text, id: 'a00001', name: 'Name'),
    CollectionField.of(CollectionFieldType.longText, id: 'a00002', name: 'Notes'),
  ]),
  views: List.unmodifiable([CollectionView.of(CollectionViewKind.table, id: 'a00003', name: 'Table')]),
);

/// What a new box can begin as: fields, choices and views, and no records.
enum CollectionStart {
  empty('Empty', 'Name and Notes'),
  inventory('Inventory', 'What, how much and where'),
  equipment('Equipment and warranties', 'Models and serial numbers'),
  maintenance('Maintenance log', 'What was done, and what is due'),
  contacts('Contacts', 'People and how to reach them');

  const CollectionStart(this.label, this.about);

  final String label;
  final String about;

  /// The content, with ids of its own each time: a box opens on the view that
  /// was shown last, which it finds by the id.
  CollectionData make() => switch (this) {
    empty => emptyStart(),
    inventory => _make(_inventory),
    equipment => _make(_equipment),
    maintenance => _make(_maintenance),
    contacts => _make(_contacts),
  };
}

typedef _Field = ({String name, CollectionFieldType type, List<String> choices});

/// Fields are named by their name; a hidden one is only left out of this view.
typedef _View = ({
  String name,
  CollectionViewKind kind,
  List<String> hidden,
  Map<String, double> widths,
  (String field, {bool descending})? sort,
  (String field, CollectionOperator operator, Object? value)? rule,
  String? group,
});

typedef _Start = ({List<_Field> fields, List<_View> views});

_Field _field(String name, CollectionFieldType type, [List<String> choices = const []]) =>
    (name: name, type: type, choices: choices);

_View _view(
  String name,
  CollectionViewKind kind, {
  List<String> hidden = const [],
  Map<String, double> widths = const {},
  (String, {bool descending})? sort,
  (String, CollectionOperator, Object?)? rule,
  String? group,
}) => (name: name, kind: kind, hidden: hidden, widths: widths, sort: sort, rule: rule, group: group);

// No currency and no unit of measure is assumed: a price is a plain number,
// and what a quantity counts is a choice.

// Names wider than the default of their type, with the mark of a sort.
const Map<String, double> _restockWidth = {'To restock': 130};
const Map<String, double> _warrantyWidth = {'Warranty until': 170};

final _Start _inventory = (
  fields: [
    _field('Name', CollectionFieldType.text),
    _field('Category', CollectionFieldType.choice, ['Equipment', 'Materials', 'Parts', 'Supplies', 'Other']),
    _field('Quantity', CollectionFieldType.number),
    _field('Counted in', CollectionFieldType.choice, ['pieces', 'boxes', 'kg', 'lb', 'L', 'gal', 'm', 'ft']),
    _field('Location', CollectionFieldType.text),
    _field('To restock', CollectionFieldType.checkbox),
    _field('Notes', CollectionFieldType.longText),
  ],
  views: [
    _view('All', CollectionViewKind.table, widths: _restockWidth),
    _view('By category', CollectionViewKind.cards, group: 'Category'),
    _view(
      'To restock',
      CollectionViewKind.table,
      widths: _restockWidth,
      rule: ('To restock', CollectionOperator.isOn, null),
    ),
  ],
);

final _Start _equipment = (
  fields: [
    _field('Name', CollectionFieldType.text),
    _field('Status', CollectionFieldType.choice, ['In use', 'Stored', 'In repair', 'Retired']),
    _field('Maker', CollectionFieldType.text),
    _field('Model', CollectionFieldType.text),
    _field('Serial number', CollectionFieldType.text),
    _field('Bought on', CollectionFieldType.date),
    _field('Bought from', CollectionFieldType.text),
    _field('Price', CollectionFieldType.number),
    _field('Warranty until', CollectionFieldType.date),
    _field('Manual', CollectionFieldType.url),
    _field('Notes', CollectionFieldType.longText),
  ],
  views: [
    _view('All', CollectionViewKind.table, widths: _warrantyWidth),
    _view(
      'Warranty ends in 90 days',
      CollectionViewKind.table,
      widths: _warrantyWidth,
      sort: ('Warranty until', descending: false),
      rule: ('Warranty until', CollectionOperator.nextDays, 90),
    ),
    _view('By status', CollectionViewKind.cards, group: 'Status'),
    _view('Form', CollectionViewKind.form),
  ],
);

final _Start _maintenance = (
  fields: [
    _field('Task', CollectionFieldType.text),
    _field('Item', CollectionFieldType.text),
    _field('Kind', CollectionFieldType.choice, ['Inspection', 'Cleaning', 'Service', 'Repair', 'Replacement']),
    _field('Done on', CollectionFieldType.date),
    _field('Done by', CollectionFieldType.text),
    _field('Cost', CollectionFieldType.number),
    _field('Next due', CollectionFieldType.date),
    _field('Notes', CollectionFieldType.longText),
  ],
  views: [
    _view('Log', CollectionViewKind.table, sort: ('Done on', descending: true)),
    _view(
      // What is overdue comes first.
      'By due date',
      CollectionViewKind.table,
      sort: ('Next due', descending: false),
      rule: ('Next due', CollectionOperator.notEmpty, null),
    ),
    _view('By kind', CollectionViewKind.cards, group: 'Kind'),
  ],
);

final _Start _contacts = (
  fields: [
    _field('Name', CollectionFieldType.text),
    _field('Group', CollectionFieldType.choice, ['Family', 'Friends', 'Work', 'Services']),
    _field('Phone', CollectionFieldType.text),
    _field('Email', CollectionFieldType.text),
    _field('Organization', CollectionFieldType.text),
    _field('Role', CollectionFieldType.text),
    _field('Address', CollectionFieldType.longText),
    _field('Website', CollectionFieldType.url),
    _field('Notes', CollectionFieldType.longText),
  ],
  views: [
    _view('All', CollectionViewKind.table, sort: ('Name', descending: false)),
    _view('Cards', CollectionViewKind.cards, hidden: ['Notes'], sort: ('Name', descending: false), group: 'Group'),
    _view('Form', CollectionViewKind.form),
  ],
);

CollectionData _make(_Start start) {
  final ids = ShortIds(CollectionData());
  final byName = {for (final field in start.fields) field.name: ids.next()};
  return CollectionData(
    fields: List.unmodifiable([
      for (final field in start.fields)
        CollectionField.of(
          field.type,
          id: byName[field.name]!,
          name: field.name,
          choices: List.unmodifiable([
            for (final choice in field.choices) CollectionChoice(id: ids.next(), name: choice),
          ]),
        ),
    ]),
    views: List.unmodifiable([
      for (final view in start.views)
        CollectionView.of(
          view.kind,
          id: ids.next(),
          name: view.name,
          fields: List.unmodifiable([
            // A field that isn't listed comes after the listed ones.
            if (view.hidden.isNotEmpty || view.widths.isNotEmpty)
              for (final field in start.fields)
                ViewField(
                  byName[field.name]!,
                  width: view.widths[field.name],
                  hidden: view.hidden.contains(field.name),
                ),
          ]),
          sort: List.unmodifiable([
            if (view.sort case (final field, :final descending))
              CollectionSort(byName[field]!, descending: descending),
          ]),
          filter: switch (view.rule) {
            null => null,
            (final field, final operator, final value) => CollectionFilter(
              rules: List.unmodifiable([CollectionRule(byName[field]!, operator.key, value: value)]),
            ),
          },
          group: view.group == null ? null : byName[view.group]!,
        ),
    ]),
  );
}
