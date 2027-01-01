// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:noted_canvas/noted_canvas.dart';

import '../../photos_model.dart';
import 'active_photos.dart';
import 'photo_pane.dart' show lengthTag;
import 'photos_detail_controls.dart';
import 'photos_look.dart';
import 'photos_machine.dart';
import 'photos_session.dart';
import 'photos_tools.dart';

/// The key of the details panel, beside the photo or below it.
const Key photosDetailsKey = ValueKey('photos-details');
const Key photosDetailsCloseKey = ValueKey('photos-details-close');

/// The key of a tab of the panel.
Key photosDetailsTabKey(PhotosDetailsTab tab) => ValueKey('photos-details-${tab.name}');

/// The key of the row of a mark in the list of marks.
Key photosMarkRowKey(String mark) => ValueKey('photos-mark-row-$mark');

/// The key of the row of a followed mark on one photo.
Key photosTrackRowKey(String mark) => ValueKey('photos-track-row-$mark');

const Key photosCalendarKey = ValueKey('photos-calendar');

/// What a table shows where there is nothing to tell.
const String noValue = '—';

/// The details panel: what is known of the photo in sight, its marks, and the
/// followed marks with their lengths. What it does, [box] does.
class PhotosDetailsPanel extends StatelessWidget {
  const PhotosDetailsPanel({
    super.key = photosDetailsKey,
    required this.box,
    required this.isBelow,
    required this.onLeave,
  });

  final ActivePhotos box;

  /// Below the photo, not beside it.
  final bool isBelow;

  /// Gives the keyboard to the photo.
  final VoidCallback onLeave;

  /// How many rows of marks were made, for the tests that count work.
  @visibleForTesting
  static int rowsMade = 0;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final side = BorderSide(color: colors.outline);
    return Semantics(
      container: true,
      label: 'Details',
      explicitChildNodes: true,
      // Tab goes through all of it, as it is read, before what is beside it.
      child: FocusTraversalGroup(
        child: Material(
          color: colors.surface,
          shape: isBelow ? Border(top: side) : Border(left: side),
          child: ListenableBuilder(
            listenable: box,
            builder: (context, _) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _tabs(context),
                Divider(height: 1, thickness: 1, color: colors.outline),
                // Its own group: what is scrolled away isn't above the tabs.
                Expanded(child: FocusTraversalGroup(child: _body(context))),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tabs(BuildContext context) {
    final metrics = NotedMetrics.of(context), type = NotedTypography.of(context);
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: metrics.space1),
      child: Row(
        children: [
          Expanded(
            child: _Shrinking(
              children: [
                for (final tab in PhotosDetailsTab.values)
                  Semantics(
                    selected: tab == box.detailsTab,
                    child: TextButton(
                      key: photosDetailsTabKey(tab),
                      onPressed: () => box.showDetailsTab(tab),
                      style: TextButton.styleFrom(
                        minimumSize: Size.square(metrics.controlSize),
                        padding: EdgeInsets.symmetric(horizontal: metrics.space1),
                        foregroundColor: tab == box.detailsTab ? colors.primary : colors.onSurface,
                        textStyle: tab == box.detailsTab ? type.bodyStrong : type.body,
                        shape: RoundedRectangleBorder(borderRadius: metrics.borderMd),
                      ),
                      child: Text(tab.label, maxLines: 1),
                    ),
                  ),
              ],
            ),
          ),
          IconButton(
            key: photosDetailsCloseKey,
            tooltip: 'Close details',
            iconSize: metrics.icon,
            constraints: BoxConstraints.tightFor(width: metrics.controlSize, height: metrics.controlSize),
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.close_rounded),
            onPressed: () => box.showsDetails = false,
          ),
        ],
      ),
    );
  }

  Widget _body(BuildContext context) {
    final metrics = NotedMetrics.of(context), tab = box.detailsTab;
    return CustomScrollView(
      key: ValueKey(tab),
      slivers: [
        SliverPadding(
          padding: EdgeInsets.symmetric(horizontal: metrics.space3, vertical: metrics.space1),
          sliver: SliverMainAxisGroup(
            slivers: switch (tab) {
              PhotosDetailsTab.photo => [_part(_photo(context))],
              PhotosDetailsTab.marks => _marks(),
              PhotosDetailsTab.followed => _followed(),
            },
          ),
        ),
      ],
    );
  }

  static Widget _part(List<Widget> children) => SliverToBoxAdapter(
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
  );

  PhotosDetailField _field(String name, String label, PhotosTextTarget target, {required String item, String? hint}) =>
      PhotosDetailField(box: box, name: name, label: label, target: target, item: item, hint: hint, onLeave: onLeave);

  // The photo -------------------------------------------------------------------

  /// How many of the items that can't be shown have a row.
  static const int _mostUnusable = 20;

  List<Widget> _photo(BuildContext context) {
    final photo = box.photo, data = box.data, undated = box.nextUndated;
    final unusable = data.unusable;
    return [
      if (photo == null)
        const PhotosDetailText('There are no photos yet.')
      else ...[
        PhotosDetailHeading(
          'Photo ${box.photos.indexWhere((other) => other.id == photo.id) + 1} of ${box.photos.length}',
        ),
        if (photo.date == null) const PhotosDetailText('When was this taken?'),
        _field('date', 'Date', DateText(photo.id), item: photo.id, hint: 'YYYY-MM-DD'),
        if (photo.isDateFromPhoto) const PhotosDetailText('From the photo'),
        PhotosDetailButton(key: photosCalendarKey, text: 'Pick a date', onPressed: () => _pickDate(context, photo)),
        if (undated != null)
          PhotosDetailButton(text: 'Next photo without a date', onPressed: () => box.choosePhoto(undated.id)),
        _field('caption', 'Caption', CaptionText(photo.id), item: photo.id),
        const PhotosDetailHeading('Scale'),
        PhotosDetailMenu<PhotosUnit>(
          label: 'Unit',
          value: data.unit,
          choices: {for (final unit in PhotosUnit.values) unit: unitLabel(unit)},
          onChosen: box.setUnit,
        ),
        const PhotosDetailText('The unit is for all photos of this box.'),
        ..._scale(photo),
        ..._lineUp(photo),
      ],
      if (photo != null) PhotosDetailButton(text: 'Delete photo', onPressed: box.deletePhoto),
      if (data.shown.morePhotos > 0) PhotosDetailText(PhotosShown.moreText(data.shown.morePhotos)),
      if (unusable.isNotEmpty) ...[
        const PhotosDetailHeading('Can\'t be shown'),
        const PhotosDetailText(
          'These items are damaged, or from a newer version of Noted. They are kept.',
          isProblem: true,
        ),
        for (final item in unusable.take(_mostUnusable))
          PhotosDetailRow(
            label: _unusableName(item),
            child: PhotosDetailButton(text: 'Delete', onPressed: () => box.deleteUnusable(item)),
          ),
        if (unusable.length > _mostUnusable) PhotosDetailText(PhotosShown.moreText(unusable.length - _mostUnusable)),
      ],
    ];
  }

  static String _unusableName(UnusableItem item) => switch (item.place) {
    (track: final track?, mark: _, photo: _) => 'Followed name ${track + 1}',
    (mark: final mark?, photo: final photo?, track: _) => 'Mark ${mark + 1} of photo ${photo + 1}',
    _ => 'Photo ${(item.place.photo ?? 0) + 1}',
  };

  Future<void> _pickDate(BuildContext context, Photo photo) async {
    // The day alone: a time that was typed for another day says nothing.
    final now = DateTime.now(), old = DateTime.tryParse(photo.date?.day ?? '');
    final first = DateTime(1826), last = DateTime(now.year + 1, 12, 31);
    final start = old == null || old.isBefore(first) || old.isAfter(last) ? now : old;
    final day = await showDatePicker(context: context, initialDate: start, firstDate: first, lastDate: last);
    // The user may be elsewhere by now.
    if (day == null || !box.isInFocus || box.photo?.id != photo.id) return;
    if (PhotoDate.of(day.year, day.month, day.day) case final date?) box.setDate(date);
  }

  List<Widget> _scale(Photo photo) {
    final scale = photo.scale;
    // What is typed is for the line its field was opened on.
    final line = switch (box.text) {
      PhotosTextEntry(target: ScaleText(photo: final id), :final drawn) when id == photo.id => drawn,
      _ => box.input.scaleLine,
    };
    return [
      if (line != null || scale != null) ...[
        _field(
          'scale',
          'Real length',
          ScaleText(photo.id),
          item: line == null ? photo.id : '${photo.id} line',
          hint: 'Such as 12 ${box.data.unit.id}',
        ),
        const PhotosDetailText(scaleSentence),
      ] else
        const PhotosDetailText('$noScaleText. Draw along something whose length you know.'),
      if (line == null)
        PhotosDetailButton(
          text: scale == null ? 'Set scale' : 'Draw it again',
          onPressed: () {
            box.setTool(PhotosTool.setScale);
            if (box.tool == PhotosTool.setScale) onLeave();
          },
        ),
      if (scale != null && line == null) PhotosDetailButton(text: 'Remove scale', onPressed: box.clearScale),
    ];
  }

  List<Widget> _lineUp(Photo photo) {
    if (!box.canCompare && photo.align == null) return const [];
    return [
      const PhotosDetailHeading('Line-up'),
      // Each keeps its place, whatever the text below, so a second click never
      // does something else.
      PhotosDetailButton(
        text: 'Line up two photos',
        onPressed: !box.canCompare || box.input.lineUp != null
            ? null
            : () {
                box.toggleLineUp();
                if (box.input.lineUp != null) onLeave();
              },
      ),
      PhotosDetailButton(text: 'Reset line-up', onPressed: photo.align == null ? null : box.resetLineUp),
      PhotosDetailText(photo.alignText(box.data.unit) ?? 'Not lined up'),
    ];
  }

  // The marks -------------------------------------------------------------------

  List<Widget> _marks() {
    final photo = box.photo, marks = box.marks, mark = box.selectedMark, count = box.selection.length;
    return [
      _part([
        if (mark != null)
          ..._mark(photo!, mark)
        else if (count > 1) ...[
          PhotosDetailHeading('$count marks selected'),
          _color(),
          PhotosDetailButton(text: 'Delete marks', onPressed: box.deleteSelection),
        ],
        PhotosDetailHeading(marks.isEmpty ? 'No marks on this photo' : 'Marks on this photo'),
      ]),
      SliverList.builder(
        itemCount: marks.length,
        itemBuilder: (context, index) {
          rowsMade++;
          final mark = marks[index];
          return _Row(
            key: photosMarkRowKey(mark.id),
            icon: markIcon(mark.kind),
            title: [
              markTitle(mark),
              oneLine(mark.label, PhotosLimits.labelLength),
            ].where((part) => part.isNotEmpty).join(', '),
            value: mark.kind.isMeasured ? lengthTag(photo!.lengthOf(mark), box.data.unit) : null,
            isSelected: box.selection.contains(mark.id),
            onTap: () => box.pick(photo!.id, mark.id, toggles: _toggles),
          );
        },
      ),
      if (box.data.shown.moreMarks > 0) _part([PhotosDetailText(PhotosShown.moreText(box.data.shown.moreMarks))]),
    ];
  }

  bool get _toggles {
    final keys = HardwareKeyboard.instance;
    return box.adds || keys.isShiftPressed || keys.isControlPressed || keys.isMetaPressed;
  }

  Widget _color() => PhotosDetailMenu<MarkColor>(
    label: 'Color',
    value: box.color,
    choices: {for (final color in MarkColor.values) color: color.label},
    onChosen: box.setColor,
  );

  List<Widget> _mark(Photo photo, PhotoMark mark) {
    final track = box.data.trackOf(mark);
    return [
      PhotosDetailHeading(markTitle(mark)),
      if (mark.kind == MarkKind.pin) _field('number', 'Number', PinNumberText(mark.id), item: mark.id),
      _field('label', mark.kind == MarkKind.text ? 'Text' : 'Label', LabelText(mark.id), item: mark.id),
      _color(),
      if (mark.kind.isMeasured) ...[
        PhotosDetailValue('Length', lengthTag(photo.lengthOf(mark), box.data.unit)),
        if (box.data.shown.tracks.isNotEmpty)
          PhotosDetailMenu<String?>(
            label: 'Follow as',
            isWide: true,
            value: track?.id,
            choices: {
              null: 'Nothing',
              for (final track in box.data.shown.tracks) track.id: trackName(track),
              // One past those that are shown.
              if (track != null) track.id: trackName(track),
            },
            onChosen: box.follow,
          ),
        if (track == null) ...[
          _field('follow', 'Follow as new', NewTrackText(mark.id), item: mark.id, hint: 'New name'),
          const PhotosDetailText('A followed mark has the same name on every photo, so its lengths are compared.'),
        ],
      ],
      PhotosDetailButton(text: 'Delete mark', onPressed: box.deleteSelection),
    ];
  }

  // The followed marks ----------------------------------------------------------

  List<Widget> _followed() {
    final table = box.table, unit = box.data.unit;
    return [
      if (table.isEmpty)
        _part([
          const PhotosDetailText('Nothing is followed yet. Select a line or an outline, then give it a name in Marks.'),
        ]),
      for (final (:track, :rows) in table) ...[
        _part([
          PhotosDetailHeading(trackName(track)),
          _field('track', 'Name', TrackText(track.id), item: track.id),
          if (rows.isEmpty) const PhotosDetailValue('Length', noValue),
        ]),
        SliverList.builder(
          itemCount: rows.length,
          itemBuilder: (context, index) {
            final row = rows[index], caption = oneLine(row.photo.caption, PhotosLimits.captionLength);
            return _Row(
              key: photosTrackRowKey(row.mark.id),
              title: [row.photo.date?.text ?? noDateText, if (caption.isNotEmpty) caption].join(', '),
              value: lengthTag(row.length, unit),
              more: row.isFirst
                  ? 'First'
                  : row.change == null
                  ? 'Change $noValue'
                  : 'Change ${unit.change(row.change!)}',
              isSelected: box.selection.contains(row.mark.id),
              onTap: () => box.pick(row.photo.id, row.mark.id),
            );
          },
        ),
        _part([PhotosDetailButton(text: 'Stop following on all photos', onPressed: () => box.deleteTrack(track.id))]),
      ],
      if (table.isNotEmpty) _part([const PhotosDetailText(scaleSentence)]),
      if (box.data.shown.moreTracks > 0) _part([PhotosDetailText(PhotosShown.moreText(box.data.shown.moreTracks))]),
    ];
  }
}

/// The name of a followed mark on one line.
String trackName(PhotoTrack track) => oneLine(track.name, PhotosLimits.nameLength);

/// A line of a list that goes to a mark.
class _Row extends StatelessWidget {
  const _Row({
    super.key,
    this.icon,
    required this.title,
    required this.value,
    this.more,
    required this.isSelected,
    required this.onTap,
  });

  final IconData? icon;
  final String title;
  final String? value;
  final String? more;
  final bool isSelected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final metrics = NotedMetrics.of(context), colors = Theme.of(context).colorScheme;
    final type = NotedTypography.of(context), muted = type.small.copyWith(color: colors.onSurfaceVariant);
    final under = [?value, ?more].join(' · ');
    return Semantics(
      container: true,
      button: true,
      selected: isSelected,
      label: [title, ?value, ?more].join(', '),
      onTap: onTap,
      excludeSemantics: true,
      child: PhotosFocusRing(
        child: Material(
          color: isSelected ? colors.primaryContainer : Colors.transparent,
          borderRadius: metrics.borderMd,
          child: InkWell(
            borderRadius: metrics.borderMd,
            onTap: onTap,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: metrics.controlSize),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: metrics.space2, vertical: metrics.space1),
                child: Row(
                  children: [
                    if (icon != null) ...[
                      Icon(icon, size: metrics.icon, color: colors.onSurfaceVariant),
                      SizedBox(width: metrics.space2),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(title, style: type.body),
                          if (under.isNotEmpty) Text(under, style: muted),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// A line of [children] over all the width, made smaller when it has no room.
class _Shrinking extends StatelessWidget {
  const _Shrinking({required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => FittedBox(
      fit: BoxFit.scaleDown,
      child: ConstrainedBox(
        constraints: BoxConstraints(minWidth: constraints.maxWidth),
        child: Row(mainAxisAlignment: MainAxisAlignment.spaceAround, children: children),
      ),
    ),
  );
}
