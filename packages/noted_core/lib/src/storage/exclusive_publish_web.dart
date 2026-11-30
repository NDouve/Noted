// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.
// Web spike stub of exclusive_publish_native.dart: no hard link or no-replace
// rename in a browser.

import 'dart:io' show File, FileSystemException;

Future<bool> publishExclusive(
  File tmp,
  String target, {
  void Function()? beforeOsCall,
}) => publishExclusiveUncoordinated(tmp, target, beforeOsCall: beforeOsCall);

bool Function(String from, String to, void Function()? beforeOsCall)?
nonLinkPublisher;
int? debugLinkErrno;
int debugLinkCalls = 0;
bool? debugPublishAsAndroid;

Future<bool> publishExclusiveUncoordinated(
  File tmp,
  String target, {
  void Function()? beforeOsCall,
}) async =>
    throw FileSystemException('Exclusive publish is not supported here', target);

void checkWindowsName(String path) {}
String windowsPath(String path) => path;
