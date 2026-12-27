// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// What the user reads about imagery.
library;

import 'imagery_address.dart';

/// Shown on the map while imagery is.
const String imageryCredit = 'USDA, USGS The National Map';

/// Shown instead of the credit while no tile is on the screen.
const String imageryLoadingText = 'Loading imagery…';
const String imageryFailedText = 'Imagery didn\'t load. Move the map to try again.';

/// The same on the page, where the map can't be moved.
const String imageryFailedOnPageText = 'Imagery didn\'t load.';
const String imageryAbsentText = 'No imagery here.';

/// The text of the imagery switch, and of the question it asks once.
const String imageryConsentText =
    'Imagery comes from $imageryHost and covers the United States. Showing it sends requests there, which reveal the area you view.';

/// On a device that hasn't allowed a map that has imagery on, with a Show
/// button that asks the question. Short, so that no box is too small for it.
const String imageryAskText = 'Imagery is on for this map.';

/// Why this build of Noted can't show imagery at all.
enum ImageryUnavailable {
  /// The browser version has no HTTP client that can keep the rules of
  /// fetching (refused redirects, a generic User-Agent).
  browser('Imagery isn\'t available in the browser version.');

  const ImageryUnavailable(this.message);

  final String message;
}
