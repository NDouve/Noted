// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The code block box module and the code editor it shares with the text file
/// box.
library;

export 'src/code_codec.dart';
export 'src/code_editor_box.dart' hide buildCodeSurface;
export 'src/code_module.dart';
export 'src/json_equal.dart';
export 'src/text_encoding.dart' hide debugDiffWorkCap;
export 'src/text_file_codec.dart' hide debugBase64Encodes;
export 'src/text_file_module.dart';
