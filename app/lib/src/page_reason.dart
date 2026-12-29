// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

/// [reason], why a page file can't be opened, as a person reads it: the
/// parser's words for a field that is there twice are said plainly. The stored
/// reason and the parser's exception stay as they are.
String plainPageReason(String reason) => reason.replaceAll(
  'duplicate page field',
  'the file has the same field twice',
);
