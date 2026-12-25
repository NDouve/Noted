// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:noted_canvas/noted_canvas.dart' show NotedTypography;

import '../data/chart_query.dart';
import '../data/query_result.dart';
import 'chart_data.dart';
import 'chart_format.dart';
import 'chart_look.dart';

/// One number, as large as its box lets it be, over its name.
class ChartNumber extends StatelessWidget {
  const ChartNumber({super.key, required this.query, required this.result, required this.words});

  final ChartQuery query;
  final QueryResult result;
  final ChartWords words;

  /// The largest line of the number.
  static const double tallest = 72;

  @override
  Widget build(BuildContext context) {
    final look = ChartLook.of(context), type = NotedTypography.of(context);
    final measure = query.measures.single, field = ChartData.fieldOf(query, measure.field);
    final value = result.rows.firstOrNull?.last as double?;
    final name = shortened(words.nameOf(measure, field));
    final unit = value == null ? null : words.unitOf(measure, field);
    final text = value == null
        ? noValue
        : words.textOf(
            value,
            measure.aggregation.needsNumbers ? field : null,
            isYear: result.isYears(measure.field, measure.aggregation),
          );
    return Semantics(
      container: true,
      label: '$name: ${withUnit(text, unit)}',
      child: ExcludeSemantics(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = constraints.biggest, hasName = size.height >= look.line * 3;
            final nameLines = size.height >= look.line * 7 ? 2 : 1;
            final room = size.height - (hasName ? look.line * nameLines + 4 : 0);
            return Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SizedBox(
                  height: math.max(0, math.min(room, tallest * math.max(1, look.scale))),
                  width: size.width,
                  child: FittedBox(
                    child: Text.rich(
                      TextSpan(
                        text: text,
                        children: [
                          if (unit != null && unit.isNotEmpty)
                            TextSpan(
                              text: unit == '%' ? '%' : ' ${shortened(unit)}',
                              style: TextStyle(fontSize: 20, color: look.muted),
                            ),
                        ],
                      ),
                      style: type.pageTitle.copyWith(
                        fontSize: 40,
                        height: 1.2,
                        letterSpacing: -0.8,
                        color: value == null ? look.muted : look.text,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                      textDirection: TextDirection.ltr,
                      textScaler: TextScaler.noScaling,
                      maxLines: 1,
                      softWrap: false,
                    ),
                  ),
                ),
                if (hasName)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      name,
                      style: look.small,
                      textDirection: directionOf(name),
                      textAlign: TextAlign.center,
                      maxLines: nameLines,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
