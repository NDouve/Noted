// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Noted canvas: the page canvas, box host, and the Flutter side of the
/// Box API.
library;

export 'src/attachment_convert.dart';
export 'src/attachment_store.dart';
export 'src/box_field_history.dart';
export 'src/box_host.dart'
    show
        BoxHost,
        DashedOutlinePainter,
        UnsupportedBoxView,
        boxGripHeight,
        boxHandleSize;
export 'src/box_module.dart';
export 'src/box_pick_list.dart' show boxHitRect, nodesAtPoint, pickRowLabel;
export 'src/box_scroll.dart';
export 'src/canvas_commands.dart';
export 'src/canvas_context_menu.dart' show ContextMenuStyle;
export 'src/canvas_target_guard.dart';
export 'src/canvas_controller.dart';
export 'src/canvas_tool.dart';
export 'src/canvas_view.dart';
export 'src/command_host.dart';
export 'src/command_toolbar.dart';
export 'src/export_format.dart';
export 'src/export_raster.dart';
export 'src/export_target.dart';
export 'src/input_mode.dart';
export 'src/commands.dart';
export 'src/page_ai_merge.dart';
export 'src/page_issues_dialog.dart';
export 'src/geometry.dart';
export 'src/import_target.dart';
export 'src/module_registry.dart';
export 'src/template_fit.dart';
export 'src/open_confirm.dart';
export 'src/noted_link_host.dart';
export 'src/design_tokens.g.dart';
export 'src/display_color.dart';
export 'src/editor_focus_hold.dart';
export 'src/editor_history.dart';
export 'src/noted_colors.dart';
export 'src/noted_menu.dart' hide NotedMenuEscape;
export 'src/noted_theme.dart';
export 'src/page_background.dart';
export 'src/page_boxes.dart';
export 'src/file_taker.dart';
export 'src/find_bar.dart' show FindBar;
export 'src/page_canvas.dart';
export 'src/page_find.dart';
export 'src/read_only_banner.dart';
export 'src/scroll_cue.dart';
export 'src/toolbar_layout.dart';
export 'src/toolbar_placeholders.dart';
export 'src/typed_text_notice.dart';
