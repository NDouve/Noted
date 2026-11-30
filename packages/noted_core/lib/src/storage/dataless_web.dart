// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
// Web spike stub of dataless_native.dart: nothing in a browser is a cloud
// placeholder.

const String stillDownloading = 'Still downloading';
const int sfDataless = 0x40000000;

bool isDataless(String path, {int? statFlags}) => false;
String stubNameOf(String name) => '.$name.icloud';
String? stubTargetName(String stubName) => null;
bool hasStub(String path) => false;

Set<String>? debugDatalessPaths;
void debugMarkDataless(String path) {}
void debugUnmarkDataless(String path) {}
String debugDatalessKey(String path) => path;
Object? debugDatalessAbi;
Object? get debugDatalessLookupFailure => null;
void debugResetDataless() {}
