// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at https://mozilla.org/MPL/2.0/.

import 'dart:async' show unawaited;
import 'dart:io' show Directory, File, Platform, exit;
import 'dart:ui';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:noted_box_ai/noted_box_ai.dart';
import 'package:noted_box_attachments/noted_box_attachments.dart';
import 'package:noted_box_code/noted_box_code.dart';
import 'package:noted_box_drawing/noted_box_drawing.dart';
import 'package:noted_box_encrypted/noted_box_encrypted.dart';
import 'package:noted_box_flow/noted_box_flow.dart';
import 'package:noted_box_note/noted_box_note.dart';
import 'package:noted_box_plan/noted_box_plan.dart' show PlanModule, PlanUnits;
import 'package:noted_box_sheet/noted_box_sheet.dart' show SheetClipboard, SheetModule;
import 'package:noted_box_steward/noted_box_steward.dart';
import 'package:noted_box_template/noted_box_template.dart';
import 'package:noted_canvas/noted_canvas.dart';
import 'package:noted_core/noted_core.dart';

import 'src/ai/ai_access_service.dart';
import 'src/ai/ai_approval_dialog.dart';
import 'src/ai/ai_link_authority.dart' show AiLookupBusy;
import 'src/exit_requests.dart';
import 'src/known_folders.dart';
import 'src/ai/ai_link_server.dart';
import 'src/ai/ai_running_lock.dart';
import 'src/app_settings.dart';
import 'src/app_theme.dart';
import 'src/attachment_platform.dart';
import 'src/cloud_sync.dart' show CloudSync;
import 'src/device_storage.dart';
import 'src/encrypted_access_service.dart';
import 'src/home.dart';
import 'src/icloud_folders.dart';
import 'src/install_id.dart';
import 'src/link_log.dart';
import 'src/microsoft_account.dart';
import 'src/notebook.dart';
import 'src/onedrive_sync.dart';
import 'src/open_files.dart';
import 'src/previous_versions_dialog.dart';
import 'src/problem_log.dart';
import 'src/recovery_lock.dart';
import 'src/recovery_notice.dart';
import 'src/recovery_store.dart';
import 'src/save_trouble_bar.dart';
import 'src/secure_clipboard.dart';
import 'src/steward_actions.dart';
import 'src/title_bar.dart';
import 'src/tracker_proposals.dart';
import 'src/update/app_update.dart';
import 'src/update/update_document.dart';
import 'src/webdav_sync.dart';
import 'src/window_channel.dart';
import 'src/working_copies.dart';

/// The box modules compiled into this build (0034, stage 1).
///
/// [aiAccess] is what an AI box uses to manage its codes (per-box codes, the
/// activity log); none when null. [encryptedAccess] is the encrypted box's side
/// of the app (scopes, secure storage, secure copy, lock all); without it the
/// box asks for passphrases only and can't be created (no window for dialogs).
/// [steward] is what the steward box and inbox act through. [flowProposals] is
/// what the flow box's tracker proposals come from and are decided through
/// ([flowProposalsOf]); without it the box shows none.
///
/// [newBoxUnits] gives the units a new Plan box starts with; metric without it.
///
/// [encryptedDerive] replaces the encrypted box's Argon2id in tests.
ModuleRegistry buildModules({
  AiBoxAccess? aiAccess,
  StewardActions? steward,
  EncryptedBoxAccess? encryptedAccess,
  KekDeriver? encryptedDerive,
  FlowProposals? flowProposals,
  String? Function()? draftOwner,
  UnitSystem Function()? newBoxUnits,
}) =>
    ModuleRegistry()
      ..register(const NoteModule(), alwaysOn: true, isDefault: true)
      ..register(DrawingModule())
      // Images before files: a picture becomes an image box, anything else a
      // file box (BoxModule.fileAffinity).
      ..register(const ImageModule())
      ..register(const FileModule())
      ..register(const CodeModule())
      ..register(TextFileModule(draftOwner: draftOwner))
      ..register(AiModule(access: aiAccess))
      ..register(FlowModule(proposals: flowProposals))
      ..register(SheetModule())
      ..register(PlanModule(
        pickPage: pickPage,
        newUnits: () => switch (newBoxUnits?.call()) {
          UnitSystem.imperial => PlanUnits.imperial,
          UnitSystem.metric || null => PlanUnits.metric,
        },
      ))
      ..register(EncryptedModule(access: encryptedAccess, derive: encryptedDerive))
      // The steward's box and inbox (0239); its rules merge as a note does.
      ..register(StewardBoxModule(codec: const StewardBoxCodec(mergeRules: mergeNoteJson), actions: steward))
      ..register(StewardInboxModule(actions: steward))
      // The template box module (docs/box-modules.md): compiled in, off by
      // default. Set enabled: true to try it.
      ..register(const StickyLabelModule(), enabled: false);

/// This computer's name, or null if it can't be found.
String? computerName() {
  String? name;
  try {
    name = Platform.localHostname;
  } on Object {
    name = null;
  }
  if (name == null || name.isEmpty) name = Platform.environment['COMPUTERNAME'];
  return name == null || name.isEmpty ? null : name;
}

/// The lock that tells `noted_mcp` Noted is running, kept for the whole
/// process (the OS lets go of it when the app exits or dies).
AiRunningLock? appRunningLock;

/// This install's id, the owner of the drafts a text file box writes (R-8).
/// Null until `onOwned` has loaded it, which is before the first page loads.
final InstallId appInstallId = InstallId();

/// The Windows runner's custom frame, set in [main] (null elsewhere and in
/// tests): the app draws the title bar when it is set.
WindowChannel? appWindow;

/// The channel to the Windows runner, on Windows only; null elsewhere, where
/// the native caption stays. [windows] is for tests.
WindowChannel? windowChannelForPlatform({bool? windows}) =>
    (windows ?? (!kIsWeb && Platform.isWindows)) ? WindowChannel() : null;

/// Turns the runner's custom frame on through [channel] and returns it; null
/// when there is none or the runner can't (the native caption stays).
Future<WindowChannel?> startCustomFrame({WindowChannel? channel}) async {
  if (channel == null) return null;
  try {
    await channel.enable();
  } on PlatformException {
    return null;
  }
  return channel;
}

Future<void> main(List<String> args) async {
  // The first line main() prints: the emulator job counts these to see that a
  // second MainActivity never starts a second engine.
  debugPrint('NOTED_MAIN_START');
  WidgetsFlutterBinding.ensureInitialized();
  installProblemLog();
  // Android: publishes by rename where SELinux refuses `link`. Before any
  // storage is read or written (the order is checked by a test).
  useRenamePublishOnAndroid();
  // The bundled Inter font is SIL OFL 1.1; its licence ships with it.
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(
      const ['Inter'],
      await rootBundle.loadString('assets/fonts/Inter/OFL.txt'),
    );
  });
  // Windows: the custom title bar replaces the native caption; it is turned on
  // just before the app screen (openWhenOwned), so the plain screens before it
  // keep the native caption.
  appWindow = windowChannelForPlatform();
  // On a phone or tablet, finds the app's folders before any default path is
  // read (0129).
  try {
    await initDeviceStorage();
  } on Object catch (e) {
    runApp(StorageErrorApp(error: e));
    return;
  }
  // --- One process owns recovery (R-1 v5, 3.1) ---------------------------
  // Taken before anything is built and held for the life of the process. A
  // second process says so and quits; a lock that can't be taken for another
  // reason lets Noted run with recovery refused (state 4 with the cause).
  final recoveryLock = RecoveryLock.besides(defaultRecoveryDirectory(defaultBindersFile()));
  if (recoveryLock.acquireSync() == RecoveryLockResult.heldByOther) {
    runApp(AlreadyOpenApp(hadFiles: openArgs(args).isNotEmpty));
    return;
  }
  // --- end -------------------------------------------------------------------
  installLinkLog();
  final settings = AppSettings(
    defaultSettingsFile(),
    profileMarker: defaultBindersFile(),
    profileData: defaultPagesDirectory(),
    profileBinders: defaultBindersDirectory(),
  );
  final notebook = buildAppNotebook(settings: settings, recoveryLock: recoveryLock);
  FileClipboard.read = readClipboardFiles;
  NoteClipboard.readHtml = SheetClipboard.readHtml = readClipboardHtml;
  NoteClipboard.changeCount = SheetClipboard.changeCount = clipboardChangeCounter;
  final openFiles = OpenFileService(notebook);
  // Null in a build without NOTED_MS_CLIENT_ID: no Microsoft sign-in at all.
  final microsoft = MicrosoftAccount.create();
  // Mobile builds with a client id only: the OneDrive pull (sync stage 3).
  final sync = buildOneDriveSync(notebook, microsoft);
  // The first-launch keychain clean-up, one step for everything that holds a
  // keychain secret (N6): started below, whether or not Microsoft is configured.
  final cleaner = KeychainCleaner(settings);
  // Mobile builds: the WebDAV pull. It waits for the clean-up step.
  final webdav = buildWebDavSync(notebook, cleaner);
  // Windows only; null elsewhere.
  final update = createAppUpdate(
    document: NotebookDocument(notebook),
    settings: settings,
    close: () async => appWindow?.close(),
  );
  await openWhenOwned(
    notebook,
    defaultAiDataFolder(),
    show: runApp,
    settings: settings,
    openFiles: openFiles,
    microsoft: microsoft,
    sync: sync,
    webdav: webdav,
    update: update,
    args: args,
    // The clean-up can write settings.json: not before the lock.
    onOwned: () {
      // The first page loads after this: its text files know their owner.
      appInstallId.load();
      startOwned(cleaner: cleaner, microsoft: microsoft, settings: settings);
    },
  );
  // After the first frame, so the window can show the questions.
  WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(notebook.askPendingAiApprovals()));
}

/// What starts once Noted owns its data (from `openWhenOwned`'s `onOwned`): the
/// keychain clean-up step (N6), whether or not Microsoft is configured, then
/// Microsoft's restore, which waits for the same step.
void startOwned({required KeychainCleaner cleaner, MicrosoftAccount? microsoft, required AppSettings settings}) {
  unawaited(cleaner.cleanKeychainOnce());
  if (microsoft != null) unawaited(microsoft.start(settings: settings, cleaner: cleaner));
}

/// Shown instead of the app when another Noted process already owns the
/// recovery folder (R-1 v5): there is only the one choice.
class AlreadyOpenApp extends StatelessWidget {
  const AlreadyOpenApp({super.key, this.hadFiles = false});

  /// A file was named on the command line: it is not opened by this process.
  final bool hadFiles;

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Noted',
    debugShowCheckedModeBanner: false,
    theme: buildNotedTheme(Brightness.light, touch: false),
    darkTheme: buildNotedTheme(Brightness.dark, touch: false),
    themeMode: ThemeMode.system,
    home: Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Noted is already open.', key: ValueKey('already-open-text')),
            if (hadFiles)
              const Text('Open the file from there.', key: ValueKey('already-open-file')),
            const SizedBox(height: 16),
            FilledButton(
              key: const ValueKey('already-open-quit'),
              autofocus: true,
              onPressed: () => exit(0),
              child: const Text('Quit'),
            ),
          ],
        ),
      ),
    ),
  );
}

/// Shown instead of the app when the device's app folders can't be found, so
/// the launch isn't blank.
class StorageErrorApp extends StatelessWidget {
  const StorageErrorApp({super.key, required this.error});

  final Object error;

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: ColoredBox(
      color: const Color(0xFFFFFFFF),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Center(
          child: Text(
            "Noted can't find its storage folders on this device.\n\n$error",
            style: const TextStyle(color: Color(0xFF000000), fontSize: 16),
          ),
        ),
      ),
    ),
  );
}

/// The folder for `ai-access.json`, `ai-activity.json`, `ai-link.json` and the
/// running lock: beside `binders.json` (and `settings.json`) on desktop. Mobile
/// has no AI service, so nothing is written there.
Directory defaultAiDataFolder([File? bindersFile]) => (bindersFile ?? defaultBindersFile()).absolute.parent;

/// The folder of the alias store (0272). The real one (see
/// [aiAliasDirectoryPath]) only when the data folder is the user's own default
/// one: no `NOTED_PAGES_DIR`, and the folder of the binders file is the default
/// data folder. Any other run (a test, a scratch profile, a changed `APPDATA`)
/// keeps its aliases in an `aliases` folder beside its data folder, so it can
/// never write the user's real store.
///
/// On Windows the default data folder is `Noted` in the roaming folder as
/// Windows reports it ([realRoamingFolder], the known-folder call), not the
/// `APPDATA` variable a run can change; a roaming folder that is redirected
/// still counts as default. Elsewhere it is `~/.noted`.
///
/// Null, with no alias store, when the default folder can't be found (Windows
/// gives no roaming folder, or there is no `HOME`): a run that can't tell
/// whether it is the user's own must not guess, and the folder beside the data
/// is only for a data folder known to differ from the default.
///
/// The parameters are for tests.
Directory? defaultAiAliasFolder({
  File? bindersFile,
  Map<String, String>? env,
  String? os,
  String? pagesOverride,
  String? Function()? realRoamingFolder,
}) {
  final environment = env ?? Platform.environment;
  final system = os ?? Platform.operatingSystem;
  final data = (bindersFile ?? defaultBindersFile()).absolute.parent;
  Directory beside() => Directory('${data.path}${Platform.pathSeparator}aliases');
  if ((pagesOverride ?? const String.fromEnvironment('NOTED_PAGES_DIR')).isNotEmpty) return beside();

  final String? expected;
  if (system == 'windows') {
    final roaming = (realRoamingFolder ?? windowsRoamingAppData)();
    expected = roaming == null || roaming.isEmpty ? null : '${roaming.replaceAll(RegExp(r'[\\/]+$'), '')}\\Noted';
  } else {
    final home = environment['HOME'];
    expected = home == null || home.isEmpty ? null : '$home/.noted';
  }
  if (expected == null) return null;
  if (!samePlace(expected, data.path)) return beside();
  final path = aiAliasDirectoryPath(environment, system);
  return path == null ? null : Directory(path);
}

/// Whether [a] and [b] are the same folder: compared after resolving links and
/// short (8.3) names as far as the folders exist, else as text (separators and
/// case ignored).
@visibleForTesting
bool samePlace(String a, String b) => _placeKey(a) == _placeKey(b);

String _placeKey(String path) {
  var s = path;
  try {
    // The folder itself may not exist yet: resolve its nearest folder that does.
    var dir = Directory(path);
    final rest = <String>[];
    while (!dir.existsSync() && dir.parent.path != dir.path) {
      rest.insert(0, dir.path.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty).last);
      dir = dir.parent;
    }
    if (dir.existsSync()) {
      s = [dir.resolveSymbolicLinksSync(), ...rest].join(Platform.pathSeparator);
    }
  } on Object {
    s = path;
  }
  s = s.replaceAll('/', r'\');
  // Case doesn't tell folders apart on Windows and macOS, and does elsewhere.
  if (Platform.isWindows || Platform.isMacOS) s = s.toLowerCase();
  if (s.startsWith(r'\\?\')) s = s.substring(4);
  s = s.replaceAll(RegExp(r'\\{2,}'), r'\');
  while (s.length > 3 && s.endsWith(r'\')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// What to tell the user when the alias folder is not the real one the AI
/// server reads (a scratch run, or a data folder that isn't the default), so a
/// mismatch is never silent. Null when [folder] is the real folder, or there is
/// none (then the offer says so itself).
String? defaultAiAliasNotice(Directory? folder, {Map<String, String>? env, String? os}) {
  if (folder == null) return null;
  final real = aiAliasDirectoryPath(env ?? Platform.environment, os ?? Platform.operatingSystem);
  if (real != null && samePlace(real, folder.path)) return null;
  return "This copy of Noted keeps names in its own folder, not where the AI server on this computer looks, so a local AI can't use them.";
}

/// The notebook with this build's platform wiring (0129): on mobile there is
/// no AI access service (no MCP server), no folder watching and no folder
/// picker (neither file_selector's iOS nor its Android folder picker gives
/// a usable path). The folders default to the platform's; tests pass their
/// own.
Notebook buildAppNotebook({
  AppSettings? settings,
  Directory? pagesDirectory,
  File? bindersFile,
  RecoveryLock? recoveryLock,
  IcloudFolders? icloud,
  FolderLocks? folderLocks,
}) {
  final binders = bindersFile ?? defaultBindersFile();
  final locks = folderLocks ?? FolderLocks();
  // iOS and macOS only: bookmarks, the iCloud picker, coordination (R5.3).
  // The Notebook resolves the bookmarks before its first load.
  icloud ??= buildIcloudFolders(binders, locks);
  // The one lock the notebook and the cloud pulls share (stage 3, G11). On
  // a device the working copies (OneDrive, WebDAV) are read-only here while the
  // sync only pulls.
  final oneDriveRoot = deviceOneDriveRoot();
  final webDavRoot = deviceWebDavRoot();
  late final Notebook notebook;
  final aliasFolder = isMobilePlatform ? null : defaultAiAliasFolder(bindersFile: bindersFile);
  final aiAccess = isMobilePlatform
      ? null
      : AiAccessService(
          dataFolder: defaultAiDataFolder(binders),
          aliasFolder: aliasFolder,
          aliasNotice: defaultAiAliasNotice(aliasFolder),
          pageOfBox: (id) async {
            try {
              return await notebook.aiPageOfBox(id);
            } on AiLookupBusy {
              return null;
            }
          },
          // Polling (which trims the log and prunes codes) starts in
          // openWhenOwned, once the running lock is held.
        );
  // The encrypted box's side of the app; its lifecycle watch starts with the
  // app widget.
  final encrypted = appEncryptedAccess = EncryptedAccessService(
    currentPageId: () => notebook.currentId,
    binderIdOfPage: (id) {
      final folder = notebook.binderOfPage(id);
      if (folder == null) return null;
      for (final b in notebook.binders) {
        if (b.path == folder) return b.binder?.id;
      }
      return null;
    },
    binderTitle: (binderId) {
      for (final b in notebook.binders) {
        if (b.binder?.id == binderId) return b.title;
      }
      return null;
    },
    searchScope: () => notebook.searchScope(),
    disallowedBoxTypes: (id) => notebook.disallowedBoxTypesFor(id),
    settings: settings,
  );
  final copiesFolder = defaultWorkingCopiesDirectory();
  return notebook = Notebook(
    PageStore(pagesDirectory ?? defaultPagesDirectory()),
    buildModules(
      aiAccess: aiAccess,
      steward: NotebookStewardActions(() => notebook),
      encryptedAccess: encrypted,
      flowProposals: flowProposalsOf(() => notebook),
      draftOwner: () => appInstallId.value,
      newBoxUnits: settings == null ? null : () => settings.newBoxUnits,
    ),
    bindersFile: binders,
    recoveryDirectory: defaultRecoveryDirectory(binders),
    pickFolder: pickFolderFor(icloud),
    watchFiles: !isMobilePlatform,
    deviceName: computerName(),
    settings: settings,
    aiAccess: aiAccess,
    cacheDirectory: defaultCacheDirectory(),
    attachmentPicker: pickAttachments,
    attachmentOpener: openWithDefaultApp,
    workingCopies: copiesFolder == null ? null : WorkingCopies(copiesFolder),
    recoveryLock: recoveryLock,
    folderLocks: locks,
    icloud: icloud,
    readOnlyRoots: isMobilePlatform ? [?oneDriveRoot?.path, ?webDavRoot?.path] : const [],
    readOnlyRootNames: isMobilePlatform && webDavRoot != null ? {webDavRoot.path: 'WebDAV'} : const {},
  );
}

/// The folder access of this build (`folder-access.json` beside the settings):
/// null except on iOS and macOS, where a folder needs a bookmark or
/// coordination (R5.3). [platform] is a seam for tests.
IcloudFolders? buildIcloudFolders(File bindersFile, FolderLocks locks, {CloudPlatform? platform}) {
  final p = platform ?? cloudPlatformOfThisDevice();
  if (p == CloudPlatform.other) return null;
  final dir = defaultSettingsFile().absolute.parent;
  return IcloudFolders(
    channel: MethodCloudFolderChannel(),
    file: File('${dir.path}${Platform.pathSeparator}$folderAccessFileName'),
    platform: p,
    locks: locks,
    ownFolders: [dir.path, defaultPagesDirectory().path],
  );
}

/// The folder picker of this build: iCloud's on iOS, the usual one plus a
/// bookmark on macOS, none on Android, the usual one elsewhere (Windows is
/// unchanged: the iCloud for Windows folder is a plain desktop folder).
Future<String?> Function()? pickFolderFor(IcloudFolders? icloud) {
  Future<String?> usual() => getDirectoryPath(confirmButtonText: 'Use this folder');
  if (icloud != null && icloud.active) {
    return () async {
      try {
        return await icloud.pick(pickDirectory: icloud.platform == CloudPlatform.macos ? usual : null);
      } on PlatformException catch (e) {
        throw NotebookException('Could not choose the folder: ${e.message ?? e.code}');
      } on CloudPickRefused catch (e) {
        throw NotebookException(e.message);
      }
    };
  }
  return isMobilePlatform ? null : usual;
}

/// The OneDrive pull of this build: null on desktop, in a build without a
/// client id (no [microsoft]) and when the device's folders aren't known.
/// It uses the notebook's own [FolderLocks].
OneDriveSync? buildOneDriveSync(Notebook notebook, MicrosoftAccount? microsoft) {
  if (!isMobilePlatform || microsoft == null) return null;
  final root = deviceOneDriveRoot();
  final support = deviceSupportDirectory();
  if (root == null || support == null) return null;
  return OneDriveSync.create(notebook: notebook, microsoft: microsoft, workingRoot: root, support: support);
}

/// The WebDAV pull of this build: null on desktop and when the device's
/// folders aren't known. It uses the notebook's own [FolderLocks], and waits
/// for [cleaner] before it reads or writes the password.
WebDavSync? buildWebDavSync(Notebook notebook, KeychainCleaner cleaner) {
  if (!isMobilePlatform) return null;
  final root = deviceWebDavRoot();
  final support = deviceSupportDirectory();
  if (root == null || support == null) return null;
  return WebDavSync.create(
    notebook: notebook,
    workingRoot: root,
    support: support,
    keychainReady: cleaner.cleanKeychainOnce,
  );
}

/// Starts the app in the one order that keeps `noted_mcp` out of an open page
/// (run 2026-11-06-02):
///
/// 1. try the running lock once; if another process holds it, [show] a
///    [WaitingForLockApp] and wait for it with no limit (a server's hold ends
///    within seconds), so nothing is built, read or written meanwhile;
/// 2. start the access service's polling (it trims the log and prunes revoked
///    codes, both writes) and, unless [startLink] is false, the local link, so
///    a link that answers implies the lock is held;
/// 3. [show] the app, then load the notebook and open the files named in [args].
///
/// On mobile there is no lock, no link and no MCP server (0129), so nothing waits.
Future<({AiRunningLock? lock, AiLinkServer? link})> openWhenOwned(
  Notebook notebook,
  Directory dataFolder, {
  required void Function(Widget) show,
  bool startLink = true,
  AppSettings? settings,
  OpenFileService? openFiles,
  MicrosoftAccount? microsoft,
  OneDriveSync? sync,
  WebDavSync? webdav,
  AppUpdate? update,
  List<String> args = const [],
  VoidCallback? onOwned,
}) async {
  AiRunningLock? lock;
  if (!isMobilePlatform) {
    // Held until the app exits: it tells noted_mcp that Noted is running.
    lock = appRunningLock = AiRunningLock(dataFolder);
    if (!lock.acquire(tries: 1)) {
      show(WaitingForLockApp(lock: lock));
      await lock.waitHeld();
      // Disposed while waiting: never poll, link or load without the lock.
      if (!lock.held) return (lock: lock, link: null);
    }
    notebook.aiAccess?.startPolling(const Duration(seconds: 3));
  }
  onOwned?.call();
  final link = lock != null && startLink ? await startAiLink(notebook, dataFolder) : null;
  // The custom frame goes on just before the first frame of the app screen.
  final window = await startCustomFrame(channel: appWindow);
  show(NotedApp(notebook: notebook, settings: settings, aiLink: link, runningLock: lock, openFiles: openFiles, microsoft: microsoft, sync: sync, webdav: webdav, window: window, update: update));
  // A load that fails or hangs shows its error screen, with Retry.
  await notebook.loadChecked();
  // The setup waits for this start, and starts Noted with --after-update.
  if (update != null) unawaited(update.start(afterUpdate: args.contains('--after-update')));
  // Only once a load has succeeded (this one, or a later Retry): it adds its
  // folder to the loaded notebook and starts polling. start() is idempotent.
  for (final CloudSync? s in [sync, webdav]) {
    if (s == null) continue;
    if (notebook.loadError == null) {
      unawaited(s.start());
    } else {
      unawaited(notebook.loadSucceeded.then((_) => s.start()));
    }
  }
  // Files named on the command line, then those a second launch hands over.
  if (!isMobilePlatform) unawaited(openFiles?.start(args));
  return (lock: lock, link: link);
}

/// Starts the local link the MCP server writes through (invariant 4), with
/// `ai-link.json` in [dataFolder]. Returns null, with a log line that holds no
/// secrets, if it can't bind; the app then runs without it.
Future<AiLinkServer?> startAiLink(Notebook notebook, Directory dataFolder) async {
  final server = AiLinkServer(
    file: File('${dataFolder.path}${Platform.pathSeparator}$aiLinkFileName'),
    handler: notebook.handleAiLink,
  );
  try {
    await server.start();
    return server;
  } on Object catch (e) {
    debugPrint('Noted: the AI link could not start: ${e.runtimeType}');
    return null;
  }
}

/// What the app does to the notebook before it exits: writes unsaved edits,
/// then drops a delete that Undo could still reach (its Deleted bar goes away
/// with the window without ever reporting that it closed). False: the user chose
/// to stay (the question Your changes will be lost) or [mayGo], asked last, says
/// no; nothing is dropped then.
Future<bool> saveBeforeExit(Notebook notebook, {bool Function()? mayGo}) async {
  if (!await notebook.prepareToExit()) return false;
  if (!(mayGo?.call() ?? true)) return false;
  await notebook.discardPendingDelete();
  return true;
}

/// On quit: names, with its path, each set-aside folder of attachments that is
/// not back beside its page ([Notebook.assetsOwedAtExit]). Nothing is lost: the
/// files are kept. Resolves when dismissed, or at once if there is nothing to
/// say or no window to show it in; quitting is never refused.
Future<void> showAttachmentsOwedOnExit(Notebook notebook, GlobalKey<NavigatorState> navigator) async {
  final owed = notebook.assetsOwedAtExit;
  if (owed.isEmpty) return;
  final context = navigator.currentContext;
  if (context == null || !context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      key: const ValueKey('attachments-exit-notice'),
      title: const Text('Some attachments are not back yet'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final o in owed)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  o.inPlace
                      ? '${o.path}: kept; not put back automatically'
                      : '${o.path}: kept; put back at the next start once its page is there',
                ),
              ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          key: const ValueKey('attachments-exit-ok'),
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Quit'),
        ),
      ],
    ),
  );
}

class NotedApp extends StatefulWidget {
  const NotedApp({super.key, required this.notebook, this.settings, this.aiLink, this.runningLock, this.openFiles, this.microsoft, this.sync, this.webdav, this.window, this.update});

  final Notebook notebook;

  /// The app's own updating (Windows); null: none.
  final AppUpdate? update;

  /// The runner's custom frame (Windows); the home draws the title bar. Null: none.
  final WindowChannel? window;

  /// The local link for AI writes; stopped (and its file removed) when the
  /// app exits cleanly. Null: none is running.
  final AiLinkServer? aiLink;

  /// The lock that says Noted is running; let go of when the app exits.
  final AiRunningLock? runningLock;

  /// Opens files named at launch or by a second launch; its notices show here.
  final OpenFileService? openFiles;

  /// This device's settings (the theme). Null: the defaults, not saved.
  final AppSettings? settings;

  /// The Microsoft account of a build with a client id; null hides sign-in.
  final MicrosoftAccount? microsoft;

  /// The OneDrive pull (mobile builds with a client id); null elsewhere.
  final OneDriveSync? sync;

  /// The WebDAV pull (mobile builds); null elsewhere.
  final WebDavSync? webdav;

  @override
  State<NotedApp> createState() => _NotedAppState();
}

class _NotedAppState extends State<NotedApp> {
  late final AppLifecycleListener _lifecycle;
  final _exit = ExitRequests();
  final _navigatorKey = GlobalKey<NavigatorState>();
  late final AppSettings _settings = widget.settings ?? AppSettings(null);

  @override
  void initState() {
    super.initState();
    // AI code approvals and per-write questions are asked in this window.
    widget.notebook.aiApprover = (request) => showAiApprovalDialog(_navigatorKey, request);
    // Questions about changes that couldn't be saved (R-1 v5) are asked here too.
    widget.notebook.questioner = (q, title) => showTroubleQuestion(_navigatorKey, q, title);
    // So is Previous versions, opened from the box menu.
    previousVersionsContextOf = () => _navigatorKey.currentContext;
    // Encrypted boxes: their dialogs are asked in this window; relock on
    // timeout and when the app leaves the screen.
    final encrypted = appEncryptedAccess;
    if (encrypted != null) {
      encrypted.dialogContextOf = () => _navigatorKey.currentContext;
      encrypted.start();
    }
    widget.openFiles?.notify = (message) {
      final context = _navigatorKey.currentContext;
      if (context != null) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(message)));
    };
    // The answer is onExitRequested's below; the runner's own path to it
    // depends on Windows (see takeClose). Also when the custom frame couldn't be
    // turned on (widget.window is null then).
    unawaited((widget.window ?? appWindow)?.takeClose(() => unawaited(ServicesBinding.instance.exitApplication(AppExitType.cancelable))));
    _lifecycle = AppLifecycleListener(
      // Write unsaved edits before the window closes.
      onExitRequested: () => _exit.answer(() async {
        // Logged so a normal close (Alt+F4, the close button) can be told
        // apart from a crash in the `flutter run` console.
        debugPrint('Noted: window close requested; saving before exit.');
        final update = widget.update;
        update?.exitStarted();
        // After the save began: the app stays open and works as before.
        AppExitResponse stay() {
          widget.notebook.setExiting(false);
          update?.exitCancelled();
          return AppExitResponse.cancel;
        }

        try {
          // Before the notebook is made ready to close: a "no" leaves it as it is.
          if (!(update?.mayExit(beforeSave: true) ?? true)) {
            update?.exitCancelled();
            return AppExitResponse.cancel;
          }
          // --- Saving at quit has a time limit (R-1 v5) ---------------------------
          // What doesn't save goes to recovery as on leaving a page; the question
          // "Your changes will be lost" can cancel the quit (and keeps a pending delete).
          // An update's setup must be able to hear from this exit: asked before
          // the delete is dropped, while everything still runs.
          if (!await saveBeforeExit(widget.notebook, mayGo: update?.mayExit)) return stay();
          try {
            await showRecoveryNoticeOnExit(widget.notebook, _navigatorKey);
          } on Object catch (e) {
            debugPrint('The exit notice failed: $e');
          }
          try {
            await showAttachmentsOwedOnExit(widget.notebook, _navigatorKey);
          } on Object catch (e) {
            debugPrint('The attachments exit notice failed: $e');
          }
          // --- end ---------------------------------------------------------------
          // Encrypted boxes lock and the secure copy is cleared (0010).
          await appEncryptedAccess?.quit();
          await widget.aiLink?.dispose();
          widget.runningLock?.release();
          // Last: an update's setup is told whether to install.
          await update?.beforeExit();
          return AppExitResponse.exit;
        } on Object catch (e) {
          debugPrint('Noted: the exit failed, so the app stays open: $e');
          return stay();
        }
      }),
      onHide: widget.notebook.coverHidden,
      // A binder list that could not be read is read again.
      onResume: () {
        unawaited(widget.notebook.retrySettings());
        widget.notebook.retryCovers();
        widget.notebook.lookForMissingBinders();
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _settings,
      builder: (context, _) => _app(),
    );
  }

  Widget _app() {
    // The last input being touch grows controls to 44px and rows to 40px.
    return ValueListenableBuilder<bool>(
      valueListenable: InputModeNotifier.instance,
      builder: (context, touch, _) => _materialApp(touch),
    );
  }

  Widget _materialApp(bool touch) {
    return MaterialApp(
      title: 'Noted',
      navigatorKey: _navigatorKey,
      debugShowCheckedModeBanner: false,
      theme: buildNotedTheme(Brightness.light, touch: touch),
      darkTheme: buildNotedTheme(Brightness.dark, touch: touch),
      themeMode: _settings.themeMode,
      builder: (context, child) {
        final copy = appEncryptedAccess?.clipboard;
        final screen = InputModeScope(child: NotedMessenger(child: child!));
        final app = OneDriveScope(
          sync: widget.sync,
          child: WebDavScope(
            sync: widget.webdav,
            child: copy == null
                ? screen
                : Stack(
                    children: [
                      Positioned.fill(child: screen),
                      // The countdown of a secure copy from an encrypted box.
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 24,
                        child: Center(child: SecureCopyChip(clipboard: copy)),
                      ),
                    ],
                  ),
          ),
        );
        final window = widget.window;
        if (window == null) return app;
        // The Navigator keeps the whole window, so global and overlay
        // coordinates agree (popups, the editor's menus). The bar is painted on
        // top of it; the runner owns those pixels (caption hit codes), so
        // nothing under it takes a click. The app reserves the top inset:
        // dialogs and routes use the padding, the home and its drawer a spacer.
        final media = MediaQuery.of(context);
        const bar = DesignMetrics.titleBarHeight;
        return Stack(
          children: [
            Positioned.fill(
              child: MediaQuery(
                data: media.copyWith(
                  padding: media.padding.copyWith(top: media.padding.top + bar),
                  viewPadding: media.viewPadding.copyWith(top: media.viewPadding.top + bar),
                ),
                child: app,
              ),
            ),
            Positioned(left: 0, top: 0, right: 0, child: TitleBar(window: window)),
          ],
        );
      },
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        ...noteLocalizationsDelegates,
      ],
      supportedLocales: const [Locale('en')],
      home: Home(notebook: widget.notebook, settings: _settings, microsoft: widget.microsoft, window: widget.window, update: widget.update),
    );
  }
}
