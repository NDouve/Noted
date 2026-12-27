// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'package:flutter/foundation.dart' show kIsWeb;

import 'inline_model_worker.dart';
import 'isolate_model_worker.dart';
import 'model_queue.dart';
import 'model_renderer.dart';

/// Makes the renderer of one model.
typedef ModelRendererMaker = ModelRenderer Function();

/// Draws with the processor: in an isolate, and in the browser, which has none,
/// on the page's thread with pauses.
ModelRenderer createModelRenderer() =>
    QueuedModelRenderer(kIsWeb ? InlineModelWorker(pauses: true) : IsolateModelWorker());
