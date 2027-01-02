// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// The public keys an update may be signed with: the one in use, then the
/// spare. `app/scripts/update-keys.ps1` writes both lines. Until then they are
/// placeholders, no update is ever accepted, and release_check.sh refuses to
/// make a release.
const String updateKeyInUse = 'PLACEHOLDER';
const String updateKeySpare = 'PLACEHOLDER';
