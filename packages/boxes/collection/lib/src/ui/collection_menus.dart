// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

part of 'collection_box_view.dart';

/// The menus of a field, of the views and of a narrow header.
extension _Menus on CollectionBoxViewState {
  Future<void> _menu(Rect at, List<PopupMenuEntry<String>> Function() items, void Function(String id) chosen) async {
    final overlay = Overlay.of(context, rootOverlay: true).context.findRenderObject()! as RenderBox;
    final from = overlay.globalToLocal(at.bottomLeft), to = overlay.globalToLocal(at.bottomRight);
    final id = await _ask(
      (context) => showMenu<String>(
        context: context,
        useRootNavigator: true,
        position: RelativeRect.fromLTRB(from.dx, from.dy, overlay.size.width - to.dx, 0),
        items: items(),
      ),
    );
    if (id != null && mounted) chosen(id);
  }

  PopupMenuEntry<String> _item(
    CollectionTool tool, {
    String? label,
    bool isDestructive = false,
    bool hasIcon = false,
  }) => NotedMenuItem(
    key: ValueKey('menu-${tool.id}'),
    value: tool.name,
    label: label ?? tool.label,
    icon: tool.checks && !hasIcon ? null : tool.icon,
    leading: tool.checks && !hasIcon ? MenuCheckMark(checked: isOn(tool)) : null,
    destructive: isDestructive,
    enabled: canRun(tool),
  );

  static const String _show = 'show ';

  void _fieldMenu(Rect at) {
    final target = _target;
    // The box may not be worked in yet.
    _grid.requestFocus();
    _afterFrame(() {
      _syncActive();
      unawaited(
        _menu(
          at,
          () => [
            _item(CollectionTool.sortAscending),
            _item(CollectionTool.sortDescending),
            _item(CollectionTool.clearSort),
            const NotedMenuDivider(),
            _item(CollectionTool.renameField),
            _item(CollectionTool.fieldSettings),
            _item(CollectionTool.moveFieldLeft),
            _item(CollectionTool.moveFieldRight),
            _item(CollectionTool.hideField),
            _item(CollectionTool.addField),
            for (final field in _editor.hiddenFields)
              NotedMenuItem(value: '$_show${field.id}', label: 'Show "${field.name}"', icon: Icons.visibility_outlined),
            const NotedMenuDivider(),
            _item(CollectionTool.deleteField, isDestructive: true),
          ],
          (id) => id.startsWith(_show)
              ? _showField(target.view!, id.substring(_show.length))
              : _run(CollectionTool.values.byName(id), target),
        ),
      );
    });
  }

  void _showField(String view, String field) {
    if (_editor.data.view(view) == null) return _editor.say(collectionViewGoneNotice);
    if (_editor.data.field(field) == null) return _editor.say(collectionFieldGoneNotice);
    _editor.write((commands) => commands.setHidden(view, field, hidden: false));
  }

  void _showView(String view) =>
      _editor.data.view(view) == null ? _editor.say(collectionViewGoneNotice) : _editor.showView(view);

  void _headerMenu(Rect at, List<PopupMenuEntry<String>> Function() items) {
    if (!_editor.commitDraft()) return;
    final target = _target;
    _grid.requestFocus();
    _afterFrame(() {
      _syncActive();
      unawaited(
        _menu(at, items, (id) {
          if (id == _field) {
            // What its menu has is for this field too.
            if (_isThere(target, CollectionTool.fieldSettings)) fieldMenu(at);
          } else if (id.startsWith(_show)) {
            _showView(id.substring(_show.length));
          } else {
            _run(CollectionTool.values.byName(id), target);
          }
        }),
      );
    });
  }

  static const String _field = 'field';

  // The active field's menu, for the keyboard, which can't open it at its heading.
  List<PopupMenuEntry<String>> get _fieldItem => [
    if (_editor.activeField case final field?)
      NotedMenuItem(
        key: const ValueKey('menu-collection-field'),
        value: _field,
        label: 'Field "${field.name}"…',
        icon: Icons.view_column_outlined,
      ),
  ];

  // The kinds of a new view.
  List<PopupMenuEntry<String>> _newViews({required bool isAlone}) => [
    for (final MapEntry(key: tool, value: kind) in _viewKinds.entries) _item(tool, label: isAlone ? kind.label : null),
  ];

  List<PopupMenuEntry<String>> get _viewItems => [
    _item(CollectionTool.renameView),
    _item(CollectionTool.moveViewLeft),
    _item(CollectionTool.moveViewRight),
    // Cards have no headings whose menu has it.
    if (_editor.isCards) _item(CollectionTool.clearSort),
    const NotedMenuDivider(),
    _item(CollectionTool.deleteView, isDestructive: true),
  ];

  void _addViewMenu(Rect at) => _headerMenu(at, () => _newViews(isAlone: true));

  void _viewMenu(Rect at) => _headerMenu(
    at,
    () => [
      ..._viewItems,
      if (_editor.activeField != null) ...[const NotedMenuDivider(), ..._fieldItem],
    ],
  );

  // Everything of a narrow header, the views, and the menu of the active field.
  void _moreMenu(Rect at) => _headerMenu(
    at,
    () => [
      _item(CollectionTool.search),
      for (final tool in _viewTools)
        _item(tool, label: _countOf(tool) == 0 ? null : '${tool.label}: ${_stateOf(tool)}', hasIcon: true),
      const NotedMenuDivider(),
      for (final view in _editor.data.shownViews)
        NotedMenuItem(
          key: ValueKey('menu-collection-view-${view.id}'),
          value: '$_show${view.id}',
          label: view.name,
          leading: MenuCheckMark(checked: view.id == _editor.view?.id),
        ),
      const NotedMenuDivider(),
      ..._fieldItem,
      _item(CollectionTool.addField),
      const NotedMenuDivider(),
      ..._newViews(isAlone: false),
      ..._viewItems,
    ],
  );
}
