// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// Tables, their fields and the queries over them, without Flutter.
library;

export 'src/data/chart_query.dart';
export 'src/data/data_field.dart' hide exactNumber, longestNumber;
export 'src/data/source_table.dart';
export 'src/data/data_value.dart' show DataDate, DataFault, DataTime, compareText, compareValues, valueText;
export 'src/data/delimited_table.dart';
export 'src/data/json_table.dart';
export 'src/data/query.dart';
export 'src/data/query_result.dart';
export 'src/data/query_run.dart' show runQuery;
export 'src/data/refusal.dart';
export 'src/data/report_limits.dart';
export 'src/data/run_token.dart' show RunToken;
