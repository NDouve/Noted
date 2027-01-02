; This Source Code Form is subject to the terms of the Mozilla Public
; License, v. 2.0. If a copy of the MPL was not distributed with this
; file, You can obtain one at https://mozilla.org/MPL/2.0/.

; Noted's per-user Windows installer (Inno Setup 6, used in CI only).
; app\scripts\build-installer.ps1 compiles it and passes:
;   AppVer     the version people see, 0.1.0-build1
;   FileVer    the same as four numbers, 0.1.0.1
;   Payload    the folder to install, with its installed-files.txt
;   TestHooks  (installer.runner.ps1 only) stops and failures on request
;   Fast       (installer.runner.ps1 only) no compression
;
; Names used below: A is the installed folder, %LOCALAPPDATA%\Programs\Noted;
; P is Noted.previous beside it, where the old version waits during an upgrade.
; Inno's rollback doesn't restore files it replaced, so the old version is
; moved aside whole and never overwritten.
;
; Exceptions from BeforeInstall and AfterInstall functions don't stop an
; install (Inno shows them and goes on); those from a {code:...} constant do.
; BeforeSave and the test hooks depend on that.
;
; Noted's Update button runs Setup silently in one of two modes (U is the
; folder of that attempt, and the small files in it are how the two talk):
;   /NOTEDUPDATE=U /NOTEDPID=<pid>  says in U\ready whether it can, waits for
;       that Noted to end, installs, starts the new version and keeps the old
;       one in P until the new one has deleted A\.update-trial.
;   /NOTEDRECOVER=1  (RunOnce, after a stopped update) only puts the old
;       version back.
; Without either, Setup is the one a person runs.

#if Ver < 0x06060000 || Ver >= 0x07000000
  #error Inno Setup 6.6 or a later 6.x is needed
#endif
#ifndef AppVer
  #error Compile this with app\scripts\build-installer.ps1
#endif

#define AppGuid "6B0E2B52-6D0C-4C1B-9B1E-3A3C5D1F7A94"
#define SetupMutexName "Noted.Setup." + AppGuid
#define ManifestName "installed-files.txt"
#define MarkerName ".setup-complete"
; In A from the end of an update until the new version has started once.
#define TrialName ".update-trial"
#define RunOnceName "Noted.Update"
#define Site "https://github.com/NDouve/Noted"

[Setup]
AppId={{{#AppGuid}}
AppName=Noted
AppVersion={#AppVer}
AppPublisher=Noted
AppPublisherURL={#Site}
AppSupportURL={#Site}
AppUpdatesURL={#Site}
AppCopyright=Noted contributors. Licensed under MPL-2.0.
VersionInfoVersion={#FileVer}
VersionInfoDescription=Noted Setup
PrivilegesRequired=lowest
MinVersion=10.0
ArchitecturesAllowed=x64compatible
ArchitecturesInstallIn64BitMode=x64compatible
DefaultDirName={localappdata}\Programs\Noted
UsePreviousAppDir=no
UsePreviousGroup=no
DisableDirPage=yes
DisableProgramGroupPage=yes
DefaultGroupName=Noted
; Restart Manager must never close Noted or an AI app.
CloseApplications=no
RestartApplications=no
; The second name is seen across Windows sign-ins.
SetupMutex={#SetupMutexName},Global\{#SetupMutexName}
UninstallDisplayName=Noted
UninstallDisplayIcon={app}\noted.exe
WizardStyle=modern dynamic
WizardImageFile=
WizardSmallImageFile=..\..\macos\Runner\Assets.xcassets\AppIcon.appiconset\app_icon_256.png
SetupIconFile=..\runner\resources\app_icon.ico
#ifdef Fast
Compression=none
SolidCompression=no
#else
Compression=lzma2/max
SolidCompression=yes
#endif

[Messages]
SetupAppTitle=Noted Setup
SetupWindowTitle=%1 Setup
WizardReady=Install Noted
ReadyLabel1=Noted will be installed for you only.
ReadyLabel2b=Click Install to start.
WizardPreparing=Getting ready
PreparingDesc=Setup is looking at the Noted you have.
CannotContinue=Click Cancel to close Setup.
WizardInstalling=Installing Noted
InstallingLabel=This takes a moment.
FinishedHeadingLabel=Noted is installed
FinishedLabel=You can start it from the Start menu.
FinishedLabelNoIcons=You can start it from the Start menu.
ClickFinish=Click Finish to close Setup.
ExitSetupTitle=Close Setup
ExitSetupMessage=Noted isn't installed yet. Close Setup?
SetupAborted=Noted wasn't installed.
ConfirmUninstall=Remove %1 from this PC?
UninstallStatusLabel=Removing %1.
UninstalledAll=%1 was removed.
UninstalledMost=%1 was removed, but some of its files couldn't be deleted. You can delete them yourself.

[Files]
; Read by the code below before anything is installed.
Source: "{#Payload}\{#ManifestName}"; Flags: dontcopy
; The list lands first and LICENSE last, so the test hooks stop at known points.
#ifdef TestHooks
Source: "{#Payload}\{#ManifestName}"; DestDir: "{code:HookFirstFile}"; Flags: ignoreversion
#else
Source: "{#Payload}\{#ManifestName}"; DestDir: "{app}"; Flags: ignoreversion
#endif
Source: "{#Payload}\*"; DestDir: "{app}"; Excludes: "\{#ManifestName},\LICENSE"; Flags: ignoreversion recursesubdirs
#ifdef TestHooks
Source: "{#Payload}\LICENSE"; DestDir: "{code:HookLastFile}"; Flags: ignoreversion
#else
Source: "{#Payload}\LICENSE"; DestDir: "{app}"; Flags: ignoreversion
#endif

[Icons]
; In its own folder: Programs\Noted.lnk belongs to install-shortcuts.ps1.
#ifdef TestHooks
Name: "{userprograms}\Noted\Noted"; Filename: "{app}\noted.exe"; WorkingDir: "{app}"; Comment: "Noted"; AfterInstall: HookShortcut
#else
Name: "{userprograms}\Noted\Noted"; Filename: "{app}\noted.exe"; WorkingDir: "{app}"; Comment: "Noted"
#endif

[Registry]
; Writes nothing (dontcreatekey, no value). BeforeSave runs here, after the
; files and the shortcut and before Inno saves the uninstall entry, and stops
; the install when something is missing.
Root: HKCU; Subkey: "{code:BeforeSave}"; ValueType: none; Flags: dontcreatekey

[UninstallDelete]
Type: files; Name: "{app}\{#MarkerName}"
Type: files; Name: "{app}\{#TrialName}"
; After an upgrade the folder existed before this install, so Inno doesn't
; count it as its own.
Type: dirifempty; Name: "{userprograms}\Noted"

[Run]
Filename: "{app}\noted.exe"; WorkingDir: "{app}"; Description: "Start Noted"; Flags: postinstall nowait skipifsilent; Check: WasInstalled

[Code]
const
  ATTR_READONLY = $1;
  ATTR_DIRECTORY = $10;
  ATTR_LINK = $400;
  ERR_FILE_NOT_FOUND = 2;
  ERR_PATH_NOT_FOUND = 3;
  ERR_ACCESS_DENIED = 5;
  ERR_SHARING = 32;
  ERR_LOCK = 33;
  EntryKey = 'Software\Microsoft\Windows\CurrentVersion\Uninstall\{{#AppGuid}}_is1';
  RunOnceKey = 'Software\Microsoft\Windows\CurrentVersion\RunOnce';
  SetupMutexes = '{#SetupMutexName},Global\{#SetupMutexName}';
  SYNCHRONIZE_ACCESS = $100000;
  STILL_RUNNING = $102;

type
  TNumbers = array of Cardinal;
  TFlags = array of Boolean;
  // SHELLEXECUTEINFOW as a 32-bit program lays it out.
  TRunInfo = record
    cbSize: LongWord;
    fMask: LongWord;
    Wnd: Longint;
    lpVerb: String;
    lpFile: String;
    lpParameters: String;
    lpDirectory: String;
    nShow: Integer;
    hInstApp: Longint;
    lpIDList: Longint;
    lpClass: String;
    hkeyClass: Longint;
    dwHotKey: LongWord;
    hMonitor: Longint;
    hProcess: Longint;
  end;

var
  // The old version is in P and must go back to A if this install fails.
  Moved: Boolean;
  // The install stopped after Inno had finished its part, and was undone.
  Undone: Boolean;
  // Inno has started to install (the hooks do nothing before that).
  Installing: Boolean;
  // The files this setup installs, and the folders it couldn't empty.
  NewFiles: TStringList;
  KeptFolders: String;
  // The folders Noted's setup didn't make, kept whole.
  KeptWhole: String;
  // A partly removed version that was set aside whole.
  SetAside: String;
  // Recover has changed something, so a refusal can't say nothing was.
  Recovered: Boolean;
  // The shortcut and uninstall entry as they were before the move.
  HadShortcut, HadEntry: Boolean;
  EntryNames, EntryText: TArrayOfString;
  EntryNumber: TNumbers;
  EntryIsNumber: TFlags;
  // Update mode: U (empty otherwise) and the Noted that asked.
  UpdateDir: String;
  NotedPid: Integer;
  NotedProcess: Longint;
  // That Noted has ended, saying so: every way out now writes R\result.json
  // and starts the Noted in A.
  Closed: Boolean;
  UpdateResult: String;
  // What the last refusal of WhyNotFolder is called in ready and result.json.
  WhyCode: String;
  // The old version couldn't be moved back.
  PutBackFailed: Boolean;

// Setup and Uninstall are 32-bit programs: a handle is a Longint, -1 when
// the call failed.
function ApiCreateFile(Name: String; Access, Share: LongWord; Security: Longint; Disposition, Flags: LongWord; Template: Longint): Longint;
  external 'CreateFileW@kernel32.dll stdcall';
function ApiCloseHandle(Handle: Longint): Longint;
  external 'CloseHandle@kernel32.dll stdcall';
function ApiGetFileAttributes(Name: String): Longint;
  external 'GetFileAttributesW@kernel32.dll stdcall';
function ApiSetFileAttributes(Name: String; Attributes: LongWord): Longint;
  external 'SetFileAttributesW@kernel32.dll stdcall';
function ApiMoveFileEx(Source, Target: String; Flags: LongWord): Longint;
  external 'MoveFileExW@kernel32.dll stdcall';
function ApiOpenProcess(Access: LongWord; Inherit: Longint; Id: LongWord): Longint;
  external 'OpenProcess@kernel32.dll stdcall';
function ApiWaitForSingleObject(Handle: Longint; Milliseconds: LongWord): LongWord;
  external 'WaitForSingleObject@kernel32.dll stdcall';
function ApiShellExecuteEx(var Info: TRunInfo): Longint;
  external 'ShellExecuteExW@shell32.dll stdcall';

function AppDir: String;
begin
  Result := ExpandConstant('{localappdata}\Programs\Noted');
end;

function PreviousDir: String;
begin
  Result := AppDir + '.previous';
end;

function TrialPath: String;
begin
  Result := AppDir + '\{#TrialName}';
end;

function ShortcutPath: String;
begin
  Result := ExpandConstant('{userprograms}\Noted\Noted.lnk');
end;

procedure Note(const S: String);
begin
  Log('Noted: ' + S);
end;

// The attributes of the file, folder or link itself (a link isn't followed),
// or -1 when there is nothing by that name.
function Attributes(const Path: String): Longint;
begin
  Result := ApiGetFileAttributes(Path);
end;

function Exists(const Path: String): Boolean;
begin
  Result := Attributes(Path) <> -1;
end;

function IsLink(const Path: String): Boolean;
var
  Found: Longint;
begin
  Found := Attributes(Path);
  Result := (Found <> -1) and ((Found and ATTR_LINK) <> 0);
end;

function HasMarker(const Dir: String): Boolean;
begin
  Result := FileExists(Dir + '\{#MarkerName}');
end;

#ifdef TestHooks
// /HOOK=<name> /HOOKDIR=<folder>: when the install reaches the point <name>
// it writes <folder>\paused and waits for <folder>\go, two minutes at most.
function HookIs(const Name: String): Boolean;
begin
  Result := ExpandConstant('{param:HOOK|}') = Name;
end;

procedure HookPause(const Name: String);
var
  Dir: String;
  I: Integer;
begin
  if not HookIs(Name) then
    Exit;
  Dir := ExpandConstant('{param:HOOKDIR|}');
  Note('test hook: waiting at ' + Name);
  SaveStringToFile(Dir + '\paused', 'paused', False);
  for I := 1 to 1200 do begin
    if FileExists(Dir + '\go') then
      Break;
    Sleep(100);
  end;
  Note('test hook: going on');
end;

function HookFirstFile(Param: String): String;
begin
  if Installing then
    HookPause('pause-first');
  Result := ExpandConstant('{app}');
end;

function HookLastFile(Param: String): String;
begin
  if Installing then begin
    HookPause('pause-last');
    if HookIs('fail-file') then
      RaiseException('test hook: the last file fails');
    // What Inno does itself when Cancel is clicked during the install.
    if HookIs('cancel') then
      Abort;
  end;
  Result := ExpandConstant('{app}');
end;

procedure HookShortcut;
begin
  if HookIs('fail-shortcut') then begin
    Note('test hook: removing the new shortcut');
    DeleteFile(ShortcutPath);
  end;
end;
#endif

// True while a process runs the file or has it open: opening it for writing
// with no sharing fails then. Tried for two seconds, since a virus scanner
// can hold a file for a moment.
function IsHeld(const Path: String): Boolean;
var
  Handle, Code: Longint;
  Tries: Integer;
begin
  Result := False;
  for Tries := 1 to 10 do begin
    Handle := ApiCreateFile(Path, $40000000, 0, 0, 3, $80, 0);
    Code := DLLGetLastError;
    if Handle <> -1 then begin
      ApiCloseHandle(Handle);
      Result := False;
      Exit;
    end;
    if (Code = ERR_FILE_NOT_FOUND) or (Code = ERR_PATH_NOT_FOUND) then begin
      Result := False;
      Exit;
    end;
    Result := True;
    Sleep(200);
  end;
  Note(Path + ' is held (error ' + IntToStr(Code) + ')');
end;

// Why Dir isn't a folder that may be touched, or ''.
function WhyNotPlace(const Dir: String): String;
var
  Found: Longint;
begin
  Result := '';
  Found := Attributes(Dir);
  if Found = -1 then
    Exit;
  if (Found and ATTR_LINK) <> 0 then
    Result := Dir + ' is a link to another folder. Remove the link and run this again. Nothing was changed.'
  else if (Found and ATTR_DIRECTORY) = 0 then
    Result := Dir + ' is a file. Move it away and run this again. Nothing was changed.';
end;

// Why Dir can't be touched now, or '' when it can.
function WhyNotFolder(const Dir: String): String;
begin
  Result := WhyNotPlace(Dir);
  if (Result <> '') or not Exists(Dir) then
    Exit;
  if IsHeld(Dir + '\noted.exe') then begin
    WhyCode := 'busy-window';
    Result := 'Noted is running. Close it and run this again. Nothing was changed.';
  end else if IsHeld(Dir + '\noted_mcp.exe') then begin
    WhyCode := 'busy-server';
    Result := 'An AI app is using Noted''s AI server. Close that app and run this again. Nothing was changed.';
  end;
end;

function WhyNotSetup: String;
begin
  Result := WhyNotFolder(AppDir);
  if Result = '' then
    Result := WhyNotFolder(PreviousDir);
end;

function MoveItem(const Source, Target: String; const Tries: Integer): Boolean;
var
  I, Code: Longint;
begin
  Result := False;
  for I := 1 to Tries do begin
    if ApiMoveFileEx(Source, Target, 0) <> 0 then begin
      Note('moved ' + Source + ' to ' + Target);
      Result := True;
      Exit;
    end;
    Code := DLLGetLastError;
    if (Code <> ERR_ACCESS_DENIED) and (Code <> ERR_SHARING) and (Code <> ERR_LOCK) then
      Break;
    Sleep(200);
  end;
  Note('could not move ' + Source + ' to ' + Target + ' (error ' + IntToStr(Code) + ')');
end;

procedure DeleteOurs(const Path: String);
var
  Found: Longint;
  I: Integer;
begin
  Found := Attributes(Path);
  if Found = -1 then
    Exit;
  if (Found and ATTR_READONLY) <> 0 then
    ApiSetFileAttributes(Path, $80);
  for I := 1 to 10 do begin
    if DeleteFile(Path) or not Exists(Path) then
      Exit;
    Sleep(200);
  end;
  Note('could not delete ' + Path);
end;

// A free name beside A for a folder that is put aside: Noted.failed-<time> or
// Noted.kept-<time>.
function FreeName(const Kind: String): String;
var
  Base: String;
  I: Integer;
begin
  Base := AppDir + '.' + Kind + '-' + GetDateTimeString('yyyymmdd-hhnnss', #0, #0);
  Result := Base;
  I := 2;
  while Exists(Result) do begin
    Result := Base + '-' + IntToStr(I);
    I := I + 1;
  end;
end;

// Whether the list is as Write-InstalledFileList in build-installer.ps1 wrote
// it: its first line is '# Noted ' and four numbers with dots, and its second
// '# sha256 ' and the hash of the later lines, each followed by one LF. Any
// other list, an edited one too, is the user's: what it names is never deleted.
function ListCounts(const ListPath: String): Boolean;
var
  Lines: TArrayOfString;
  Version, Part, Rest: String;
  Plain: AnsiString;
  I, Digits, Dots: Integer;
begin
  Result := False;
  if not FileExists(ListPath) then
    Exit;
  if not LoadStringsFromFile(ListPath, Lines) then
    Exit;
  if GetArrayLength(Lines) < 2 then
    Exit;
  if Copy(Lines[0], 1, 8) <> '# Noted ' then
    Exit;
  Version := Copy(Lines[0], 9, Length(Lines[0]));
  Digits := 0;
  Dots := 0;
  for I := 1 to Length(Version) do begin
    Part := Copy(Version, I, 1);
    if Pos(Part, '0123456789') > 0 then
      Digits := Digits + 1
    else if (Part = '.') and (Digits > 0) then begin
      Dots := Dots + 1;
      Digits := 0;
    end else
      Exit;
  end;
  if (Dots <> 3) or (Digits = 0) then
    Exit;
  Rest := '';
  for I := 2 to GetArrayLength(Lines) - 1 do
    Rest := Rest + Lines[I] + #10;
  // A letter the conversion would change isn't one of ours.
  Plain := AnsiString(Rest);
  if String(Plain) <> Rest then
    Exit;
  // GetSHA256OfString returns lowercase hex, as the list has it.
  Result := Lines[1] = '# sha256 ' + GetSHA256OfString(Plain);
end;

// Adds the names in a list of installed files to Names, whoever wrote it.
// False when there is no list.
function AddNames(const ListPath: String; const Names: TStringList): Boolean;
var
  Lines: TArrayOfString;
  I: Integer;
begin
  Result := FileExists(ListPath) and LoadStringsFromFile(ListPath, Lines);
  if not Result then
    Exit;
  for I := 0 to GetArrayLength(Lines) - 1 do
    if (Lines[I] <> '') and (Copy(Lines[I], 1, 1) <> '#') then
      Names.Add(Lines[I]);
end;

function NewNames: TStringList;
begin
  Result := TStringList.Create;
  Result.Sorted := True;
  Result.Duplicates := dupIgnore;
end;

// Inno's own unins000.exe, .dat and .msg.
function IsUninstallFile(const Name: String): Boolean;
var
  Ext: String;
  I: Integer;
begin
  Result := False;
  if (Length(Name) <> 12) or not SameText(Copy(Name, 1, 5), 'unins') then
    Exit;
  for I := 6 to 8 do
    if Pos(Copy(Name, I, 1), '0123456789') = 0 then
      Exit;
  Ext := LowerCase(Copy(Name, 9, 4));
  Result := (Ext = '.exe') or (Ext = '.dat') or (Ext = '.msg');
end;

// A file Inno was still unpacking when it was stopped: is-XXXXXXXXXX.tmp.
function IsUnpackFile(const Name: String): Boolean;
begin
  Result := (Length(Name) = 17) and SameText(Copy(Name, 1, 3), 'is-') and SameText(Copy(Name, 14, 4), '.tmp');
end;

// Moves the user's file, folder or link Rel from Dir to the same place in A,
// when that name is free. A link is moved itself, never followed.
procedure MoveToApp(const Dir, Rel: String);
var
  Target, Part, Rest: String;
  Found, I: Longint;
begin
  Target := AppDir + '\' + Rel;
  if Exists(Target) then begin
    Note('left ' + Dir + '\' + Rel + ': the name is taken');
    Exit;
  end;
  Part := AppDir;
  Rest := Rel;
  I := Pos('\', Rest);
  while I > 0 do begin
    Part := Part + '\' + Copy(Rest, 1, I - 1);
    Rest := Copy(Rest, I + 1, Length(Rest));
    Found := Attributes(Part);
    if Found = -1 then
      CreateDir(Part)
    else if ((Found and ATTR_LINK) <> 0) or ((Found and ATTR_DIRECTORY) = 0) then begin
      Note('left ' + Dir + '\' + Rel + ': ' + Part + ' is not a folder');
      Exit;
    end;
    I := Pos('\', Rest);
  end;
  MoveItem(Dir + '\' + Rel, Target, 5);
end;

// Empties Dir\Rel: deletes the files Names lists and Inno's own, moves
// everything else to A, and removes folders left empty. Links aren't entered.
// The marker and the list itself are left to CleanFolder.
procedure EmptyFolder(const Dir, Rel: String; const Names: TStringList; const HalfDone: Boolean);
var
  Found: TFindRec;
  Items: TStringList;
  Item, Path: String;
  Kind: Longint;
  I: Integer;
begin
  Items := TStringList.Create;
  try
    Path := Dir;
    if Rel <> '' then
      Path := Path + '\' + Rel;
    if FindFirst(Path + '\*', Found) then
      try
        repeat
          if (Found.Name <> '.') and (Found.Name <> '..') then
            Items.Add(Found.Name);
        until not FindNext(Found);
      finally
        FindClose(Found);
      end;
    for I := 0 to Items.Count - 1 do begin
      Item := Items.Strings[I];
      if Rel <> '' then
        Item := Rel + '\' + Item;
      Kind := Attributes(Dir + '\' + Item);
      if (Kind = -1) or SameText(Item, '{#ManifestName}') or SameText(Item, '{#MarkerName}') or SameText(Item, '{#TrialName}') then
        Continue;
      if (Kind and ATTR_LINK) <> 0 then
        MoveToApp(Dir, Item)
      else if (Kind and ATTR_DIRECTORY) <> 0 then begin
        EmptyFolder(Dir, Item, Names, HalfDone);
        RemoveDir(Dir + '\' + Item);
      end else if (Names.IndexOf(Item) >= 0) or IsUninstallFile(Item) or (HalfDone and IsUnpackFile(Items.Strings[I])) then begin
        DeleteOurs(Dir + '\' + Item);
#ifdef TestHooks
        HookPause('pause-clean');
#endif
      end else
        MoveToApp(Dir, Item);
    end;
  finally
    Items.Free;
  end;
end;

// Keeps a folder Noted's setup didn't make as it is, renamed
// Noted.kept-<time>. An empty one is removed.
procedure KeepWhole(const Dir: String);
var
  Kept: String;
begin
  if RemoveDir(Dir) or not Exists(Dir) then begin
    Note('removed ' + Dir + ', which was empty');
    Exit;
  end;
  Kept := FreeName('kept');
  if not MoveItem(Dir, Kept, 10) then
    Kept := Dir;
  Note('kept whole ' + Kept);
  KeptWhole := KeptWhole + #13#10 + Kept;
end;

// Removes a version that was put aside, with a complete version in A. Only a
// folder whose list counts is one, or a half-done install with no list at all
// (it may have been stopped before its list landed); others are kept whole. The
// marker goes first (without it Dir never counts as a whole version again)
// and the list last (a stopped clean-up can be finished with it). A folder
// that isn't empty afterwards is renamed Noted.kept-<time>.
procedure CleanFolder(const Dir: String; const HalfDone: Boolean);
var
  Names: TStringList;
  Kept: String;
  Listed: Boolean;
begin
  if not Exists(Dir) then
    Exit;
  Listed := ListCounts(Dir + '\{#ManifestName}');
  if not Listed and (not HalfDone or Exists(Dir + '\{#ManifestName}')) then begin
    KeepWhole(Dir);
    Exit;
  end;
  Note('cleaning ' + Dir);
  Names := NewNames;
  try
    if Listed then
      AddNames(Dir + '\{#ManifestName}', Names)
    else begin
      Names.AddStrings(NewFiles);
      if ListCounts(AppDir + '\{#ManifestName}') then
        AddNames(AppDir + '\{#ManifestName}', Names);
    end;
    DeleteOurs(Dir + '\{#MarkerName}');
    DeleteOurs(Dir + '\{#TrialName}');
    EmptyFolder(Dir, '', Names, HalfDone);
    DeleteOurs(Dir + '\{#ManifestName}');
  finally
    Names.Free;
  end;
  if RemoveDir(Dir) or not Exists(Dir) then begin
    Note('removed ' + Dir);
    Exit;
  end;
  Kept := FreeName('kept');
  if not MoveItem(Dir, Kept, 10) then
    Kept := Dir;
  Note('kept ' + Kept);
  KeptFolders := KeptFolders + #13#10 + Kept;
end;

procedure TellKept;
begin
  if SetAside <> '' then
    SuppressibleMsgBox('An earlier version of Noted was only partly removed. What was left of it is in ' + SetAside + '. If you need nothing from it, you can delete it.', mbInformation, MB_OK, IDOK);
  SetAside := '';
  if KeptWhole <> '' then
    SuppressibleMsgBox('The folder Noted was installed over wasn''t put there by Noted''s setup. It was kept as it was:' + KeptWhole, mbInformation, MB_OK, IDOK);
  KeptWhole := '';
  if KeptFolders <> '' then
    SuppressibleMsgBox('Some files in Noted''s old folder weren''t part of the new version and couldn''t be moved to it. They are in:' + KeptFolders, mbInformation, MB_OK, IDOK);
  KeptFolders := '';
end;

// Puts P back in place of A. A partial A is renamed first and only then
// cleaned, so the old version never depends on the clean-up.
function PutBack: Boolean;
var
  Failed: String;
begin
  Failed := '';
  Result := False;
  if Exists(AppDir) then begin
    Failed := FreeName('failed');
    if not MoveItem(AppDir, Failed, 25) then
      Exit;
  end;
  Result := MoveItem(PreviousDir, AppDir, 25);
  if Result and (Failed <> '') then
    CleanFolder(Failed, True);
end;

// The uninstall entry names the version the list in A starts with: 0.1.0.1 is
// shown as 0.1.0-build1.
procedure SetEntryVersion;
var
  Lines: TArrayOfString;
  Version, Build: String;
  I: Integer;
begin
  if not RegKeyExists(HKCU, EntryKey) then
    Exit;
  if not LoadStringsFromFile(AppDir + '\{#ManifestName}', Lines) or (GetArrayLength(Lines) = 0) then
    Exit;
  if Copy(Lines[0], 1, 8) <> '# Noted ' then
    Exit;
  Version := Trim(Copy(Lines[0], 9, 50));
  I := Length(Version);
  while (I > 1) and (Copy(Version, I, 1) <> '.') do
    I := I - 1;
  Build := Copy(Version, I + 1, 10);
  Version := Copy(Version, 1, I - 1);
  if Build <> '0' then
    Version := Version + '-build' + Build;
  RegWriteStringValue(HKCU, EntryKey, 'DisplayVersion', Version);
end;

// An earlier setup stopped midway when P exists. A trial file in A beside a
// marked P says the new version never started. Returns why this setup can't go
// on, or ''.
function Recover: String;
var
  Kept: String;
begin
  Result := '';
  // Only by hand: there is nothing to go back to, so A is kept. In a folder
  // Noted's setup didn't make, a file by that name is the user's.
  if Exists(TrialPath) and not HasMarker(PreviousDir) and ListCounts(AppDir + '\{#ManifestName}') then
    DeleteOurs(TrialPath);
  if not Exists(PreviousDir) then
    Exit;
  Recovered := True;
  if HasMarker(AppDir) and not Exists(TrialPath) then begin
    Note('an earlier setup stopped while cleaning up');
    CleanFolder(PreviousDir, False);
    if Exists(PreviousDir) then
      Result := 'Another program is using ' + PreviousDir + '. Close it and run this again.';
  end else if HasMarker(PreviousDir) then begin
    Note('an earlier setup stopped while installing');
    if PutBack then
      SetEntryVersion
    else begin
      PutBackFailed := True;
      Result := 'An earlier setup stopped midway, and the version you had couldn''t be put back. It is in ' + PreviousDir + '. Close the programs that use that folder and run this again.';
    end;
  end else if not Exists(AppDir) then begin
    // Stopped while cleaning up, and the complete version was then removed.
    Note('a partly removed version is left');
    Kept := FreeName('kept');
    if MoveItem(PreviousDir, Kept, 10) then
      SetAside := Kept
    else
      Result := 'Another program is using ' + PreviousDir + '. Close it and run this again.';
  end else
    Result := 'An earlier setup stopped midway, and neither folder holds a complete Noted:' + #13#10 + AppDir + #13#10 + PreviousDir + #13#10 + 'Move away what you want to keep, delete both folders and run this again. Nothing was changed.';
end;

// The version in A as four numbers: the first line of its list, or else what
// noted.exe says.
function InstalledVersion(var Version: Int64): Boolean;
var
  Lines: TArrayOfString;
begin
  Result := False;
  if LoadStringsFromFile(AppDir + '\{#ManifestName}', Lines) and (GetArrayLength(Lines) > 0) then
    if Copy(Lines[0], 1, 8) = '# Noted ' then
      Result := StrToVersion(Trim(Copy(Lines[0], 9, 50)), Version);
  if not Result then
    Result := GetPackedVersion(AppDir + '\noted.exe', Version);
end;

// The end of a refusal that comes after Recover.
function NothingChanged: String;
begin
  Result := '';
  if not Recovered then
    Result := ' Nothing was changed.';
end;

function WhyNotVersion: String;
var
  OldVersion, NewVersion: Int64;
begin
  Result := '';
  if not InstalledVersion(OldVersion) or not StrToVersion('{#FileVer}', NewVersion) then
    Exit;
  Note('installed: ' + VersionToStr(OldVersion) + ', this setup: ' + VersionToStr(NewVersion));
  if (UpdateDir <> '') and (ComparePackedVersion(OldVersion, NewVersion) >= 0) then begin
    Result := 'This setup isn''t newer than the Noted you have.';
    Exit;
  end;
  if ComparePackedVersion(OldVersion, NewVersion) <= 0 then
    Exit;
  if not WizardSilent then
    if SuppressibleMsgBox('The Noted you have is newer than this one. Replace it with the older one?', mbConfirmation, MB_YESNO or MB_DEFBUTTON2, IDNO) = IDYES then
      Exit;
  Result := 'The Noted you have is newer than this one, so this one wasn''t installed.' + NothingChanged;
end;

procedure SaveShortcutAndEntry;
var
  Count, I: Integer;
  Number: Cardinal;
  Text: String;
begin
  HadShortcut := FileExists(ShortcutPath) and CopyFile(ShortcutPath, ExpandConstant('{tmp}\before.lnk'), False);
  HadEntry := RegGetValueNames(HKCU, EntryKey, EntryNames);
  if not HadEntry then
    Exit;
  Count := GetArrayLength(EntryNames);
  SetArrayLength(EntryText, Count);
  SetArrayLength(EntryNumber, Count);
  SetArrayLength(EntryIsNumber, Count);
  for I := 0 to Count - 1 do begin
    Number := 0;
    Text := '';
    EntryIsNumber[I] := RegQueryDWordValue(HKCU, EntryKey, EntryNames[I], Number);
    if not EntryIsNumber[I] then
      RegQueryStringValue(HKCU, EntryKey, EntryNames[I], Text);
    EntryNumber[I] := Number;
    EntryText[I] := Text;
  end;
end;

procedure RestoreShortcutAndEntry;
var
  I: Integer;
begin
  if HadShortcut then begin
    ForceDirectories(ExtractFileDir(ShortcutPath));
    if not CopyFile(ExpandConstant('{tmp}\before.lnk'), ShortcutPath, False) then
      Note('could not put the shortcut back');
  end else begin
    DeleteFile(ShortcutPath);
    RemoveDir(ExtractFileDir(ShortcutPath));
  end;
  RegDeleteKeyIncludingSubkeys(HKCU, EntryKey);
  if HadEntry then
    for I := 0 to GetArrayLength(EntryNames) - 1 do
      if EntryIsNumber[I] then
        RegWriteDWordValue(HKCU, EntryKey, EntryNames[I], EntryNumber[I])
      else
        RegWriteStringValue(HKCU, EntryKey, EntryNames[I], EntryText[I]);
end;

function MoveAside: String;
begin
  Result := '';
  if not Exists(AppDir) then
    Exit;
  SaveShortcutAndEntry;
  // Fails while anything in A is open.
  Moved := MoveItem(AppDir, PreviousDir, 10);
  if not Moved then
    Result := 'Another program is using ' + AppDir + '. Close it and run this again.' + NothingChanged;
end;

// Puts the old version back after a failed install and says so.
procedure Undo;
var
  Why: String;
begin
  Moved := False;
  if PutBack then begin
    RestoreShortcutAndEntry;
    Note('the old version is back');
    SuppressibleMsgBox('Noted wasn''t installed. The version you had is still there.', mbInformation, MB_OK, IDOK);
  end else begin
    PutBackFailed := True;
    Why := 'Noted wasn''t installed, and the version you had couldn''t be put back. It is in ' + PreviousDir + '. Run this again to put it back.';
    Note(Why);
    if UpdateDir <> '' then
      MsgBox(Why, mbError, MB_OK)
    else
      SuppressibleMsgBox(Why, mbError, MB_OK, IDOK);
  end;
end;

function WriteMarker: Boolean;
var
  I: Integer;
begin
  Result := False;
#ifdef TestHooks
  if HookIs('fail-marker') then
    Exit;
#endif
  for I := 1 to 10 do begin
    Result := SaveStringToFile(AppDir + '\{#MarkerName}', '{#FileVer}', False);
    if Result then
      Exit;
    Sleep(200);
  end;
end;

// The [Registry] entry's key. Stops the install (Inno then rolls back) unless
// every listed file and the shortcut are there: Inno goes on after a shortcut
// that fails, and lets the user skip a file.
function BeforeSave(Param: String): String;
var
  I: Integer;
  Missing: String;
begin
  Result := 'Software\Noted';
  if not Installing then
    Exit;
  Missing := '';
  for I := 0 to NewFiles.Count - 1 do
    if (NewFiles.Strings[I] <> '{#MarkerName}') and not FileExists(AppDir + '\' + NewFiles.Strings[I]) then
      Missing := AppDir + '\' + NewFiles.Strings[I];
  if not FileExists(ShortcutPath) then
    Missing := ShortcutPath;
  if Missing = '' then
    Exit;
  Note('missing after the install: ' + Missing);
  SuppressibleMsgBox('This couldn''t be created: ' + Missing, mbError, MB_OK, IDOK);
  Abort;
end;

function WasInstalled: Boolean;
begin
  Result := not Undone;
end;

// ---- Update and recovery ----

// Written whole: under another name first, then renamed.
function WriteWhole(const Path, Text: String): Boolean;
begin
  Result := SaveStringToFile(Path + '.tmp', AnsiString(Text), False) and
    (ApiMoveFileEx(Path + '.tmp', Path, 1) <> 0);
  if not Result then
    Note('could not write ' + Path);
end;

// U\ready: what Noted waits for before it closes.
procedure Answer(const Code: String);
begin
  Note('ready: ' + Code);
  WriteWhole(UpdateDir + '\ready', Code);
end;

procedure LoadNewFiles;
begin
  if NewFiles <> nil then
    Exit;
  ExtractTemporaryFile('{#ManifestName}');
  NewFiles := NewNames;
  AddNames(ExpandConstant('{tmp}\{#ManifestName}'), NewFiles);
end;

// Whether a process other than the one that asked runs A\noted.exe. If Windows
// can't be asked, the check after the close stands.
function OtherNotedRuns: Boolean;
var
  Locator, Service, Found, Item, Path: Variant;
  I, Count, Id: Integer;
  Exe: String;
begin
  Result := False;
  try
    Locator := CreateOleObject('WbemScripting.SWbemLocator');
    Service := Locator.ConnectServer('.', 'root\CIMV2');
    Found := Service.ExecQuery('SELECT ProcessId, ExecutablePath FROM Win32_Process WHERE Name = ''noted.exe''');
    Count := Found.Count;
    for I := 0 to Count - 1 do begin
      Item := Found.ItemIndex(I);
      Path := Item.ExecutablePath;
      // Null for a process Windows won't show.
      if VarIsNull(Path) then
        Continue;
      Exe := Path;
      Id := Item.ProcessId;
      if (Id <> NotedPid) and SameText(Exe, AppDir + '\noted.exe') then
        Result := True;
    end;
  except
    Note('could not ask Windows for the running programs: ' + GetExceptionMessage);
  end;
end;

// While the Noted that asked still runs: '' when the update can go on, or the
// code for U\ready, with the reason in Why.
function WhyNotUpdate(var Why: String): String;
begin
  Result := 'refused';
  Why := WhyNotPlace(AppDir);
  if Why = '' then
    Why := WhyNotPlace(PreviousDir);
  if Why <> '' then
    Exit;
  if not HasMarker(AppDir) then begin
    Why := 'There is no complete Noted in ' + AppDir + '.';
    Exit;
  end;
  if IsHeld(AppDir + '\noted_mcp.exe') then begin
    Result := 'busy-server';
    Why := 'An AI app is using Noted''s AI server.';
    Exit;
  end;
  WhyCode := 'refused';
  Why := WhyNotFolder(PreviousDir);
  if Why <> '' then begin
    Result := WhyCode;
    Exit;
  end;
  if OtherNotedRuns then begin
    Result := 'busy-window';
    Why := 'Another Noted window is open.';
    Exit;
  end;
  Why := WhyNotVersion;
  if Why = '' then
    Result := '';
end;

// InitializeSetup in update mode. Setup never closes Noted.
function CanUpdate: Boolean;
var
  Code, Why: String;
begin
  Result := False;
  if not DirExists(UpdateDir) then begin
    Note('there is no folder ' + UpdateDir);
    Exit;
  end;
  NotedPid := StrToIntDef(ExpandConstant('{param:NOTEDPID|}'), 0);
  if NotedPid > 0 then
    NotedProcess := ApiOpenProcess(SYNCHRONIZE_ACCESS, 0, NotedPid);
  if NotedProcess = 0 then begin
    Code := 'refused';
    Why := 'The Noted that asked for the update isn''t running.';
  end else if CheckForMutexes(SetupMutexes) then begin
    Code := 'busy-setup';
    Why := 'Noted is already being installed or removed.';
  end else
    Code := WhyNotUpdate(Why);
  if Code = '' then begin
    Result := True;
    Exit;
  end;
  Note(Why);
  Answer(Code);
end;

// Says ready and waits, with no time limit, for the Noted that asked to end or
// to call it off. Returns why nothing may be changed, or ''.
function WaitForNoted: String;
var
  Closing: AnsiString;
  Gone: Boolean;
begin
  Answer('ok');
  repeat
    Gone := ApiWaitForSingleObject(NotedProcess, 200) <> STILL_RUNNING;
  until Gone or FileExists(UpdateDir + '\cancel');
  ApiCloseHandle(NotedProcess);
  if FileExists(UpdateDir + '\cancel') then
    Result := 'Noted called the update off. Nothing was changed.'
  else if not LoadStringFromFile(UpdateDir + '\closing', Closing) then
    Result := 'Noted ended without saying why. Nothing was changed.'
  else begin
    Closed := True;
    UpdateResult := 'not-installed';
    Result := '';
    if Trim(String(Closing)) <> 'install' then begin
      UpdateResult := 'unsaved';
      Result := 'Not everything was saved. Nothing was changed.';
    end;
  end;
  if Result <> '' then
    Note(Result);
end;

// Windows deletes a RunOnce value before it runs it.
function WriteRunOnce: Boolean;
begin
  Result := RegWriteStringValue(HKCU, RunOnceKey, '{#RunOnceName}',
    '"' + ExpandConstant('{srcexe}') + '" /VERYSILENT /SUPPRESSMSGBOXES /NOTEDRECOVER=1');
  if not Result then
    Note('could not write the RunOnce value');
end;

procedure RemoveRunOnce;
begin
  RegDeleteValue(HKCU, RunOnceKey, '{#RunOnceName}');
end;

// /NOTEDRECOVER=1: puts the old version back after a stopped update, and
// installs and starts nothing. The value stays while there is something left
// to do that a later sign-in can.
procedure RecoverOnly;
var
  Why: String;
begin
  WriteRunOnce;
  if CheckForMutexes(SetupMutexes) then begin
    Note('a setup is running');
    Exit;
  end;
  // Held until this process ends.
  CreateMutex('{#SetupMutexName}');
  CreateMutex('Global\{#SetupMutexName}');
  LoadNewFiles;
  Why := WhyNotSetup;
  if Why = '' then
    Why := Recover;
  if Why <> '' then
    Note(Why);
  if PutBackFailed then
    MsgBox(Why, mbError, MB_OK);
  if not Exists(PreviousDir) or (not HasMarker(AppDir) and not HasMarker(PreviousDir)) then
    RemoveRunOnce;
end;

function StartNoted(var Process: Longint): Boolean;
var
  Info: TRunInfo;
begin
  Info.cbSize := SizeOf(Info);
  // SEE_MASK_NOCLOSEPROCESS and SEE_MASK_FLAG_NO_UI.
  Info.fMask := $40 or $400;
  Info.lpFile := AppDir + '\noted.exe';
  Info.lpParameters := '--after-update';
  Info.lpDirectory := AppDir;
  Info.nShow := SW_SHOWNORMAL;
  Result := ApiShellExecuteEx(Info) <> 0;
  Process := Info.hProcess;
  if Result then
    Note('started ' + Info.lpFile)
  else
    Note('could not start ' + Info.lpFile);
end;

// Waits, with no time limit, until the new version deletes the trial file
// (True), or the process started here has ended and nothing runs A\noted.exe:
// the person may have opened Noted first, and then ours only handed over.
function HasStarted(const Process: Longint): Boolean;
var
  Ended: Boolean;
begin
  Note('waiting for the new version');
  while Exists(TrialPath) do begin
    Ended := Process = 0;
    if not Ended then
      Ended := ApiWaitForSingleObject(Process, 200) <> STILL_RUNNING;
    if Ended then begin
      if not IsHeld(AppDir + '\noted.exe') then
        Break;
      Sleep(200);
    end;
  end;
  Result := not Exists(TrialPath);
  if Process <> 0 then
    ApiCloseHandle(Process);
end;

// ssPostInstall in update mode: the old version stays in P until the new one
// has started.
procedure FinishUpdate;
var
  Process: Longint;
begin
  // The trial file first, so that a marked new version always has it.
  if SaveStringToFile(TrialPath, '{#FileVer}', False) and WriteMarker then begin
#ifdef TestHooks
    HookPause('pause-trial');
#endif
    UpdateResult := 'not-started';
    if StartNoted(Process) then
      if HasStarted(Process) then begin
        UpdateResult := 'updated';
        Moved := False;
        Note('the new version has started');
        CleanFolder(PreviousDir, False);
        TellKept;
        Exit;
      end;
    Note('the new version didn''t start');
  end else
    Note('could not write the marker');
  if Moved then begin
    Undone := True;
    Undo;
  end;
end;

function BuildNumber: Integer;
var
  Text: String;
begin
  Text := '{#FileVer}';
  while Pos('.', Text) > 0 do
    Delete(Text, 1, Pos('.', Text));
  Result := StrToIntDef(Text, 0);
end;

// The one way out after Noted has closed.
procedure EndUpdate;
var
  Process: Longint;
begin
  WriteWhole(ExtractFileDir(UpdateDir) + '\result.json',
    '{"result":"' + UpdateResult + '","build":' + IntToStr(BuildNumber) + '}');
  if not Exists(PreviousDir) then
    RemoveRunOnce;
  // The new one is running, or was and has been closed.
  if (UpdateResult <> 'updated') and FileExists(AppDir + '\noted.exe') then
    if StartNoted(Process) and (Process <> 0) then
      ApiCloseHandle(Process);
end;

// ---- Setup ----

function InitializeSetup: Boolean;
var
  Why: String;
begin
  if ExpandConstant('{param:NOTEDRECOVER|}') = '1' then begin
    RecoverOnly;
    Result := False;
    Exit;
  end;
  UpdateDir := ExpandConstant('{param:NOTEDUPDATE|}');
  if UpdateDir <> '' then begin
    UpdateDir := RemoveBackslash(UpdateDir);
    Result := CanUpdate;
    Exit;
  end;
  // Inno looks at SetupMutex only after this function.
  if CheckForMutexes(SetupMutexes) then
    Why := 'Noted is already being installed or removed. Wait until that ends and run this again. Nothing was changed.'
  else
    Why := WhyNotSetup;
  Result := Why = '';
  if not Result then begin
    Note(Why);
    SuppressibleMsgBox(Why, mbError, MB_OK, IDOK);
  end;
end;

// Without a picture on the left of the last page, its text starts there.
procedure InitializeWizard;
var
  Shift: Integer;
begin
  Shift := WizardForm.FinishedHeadingLabel.Left - ScaleX(40);
  if Shift <= 0 then
    Exit;
  WizardForm.WizardBitmapImage2.Visible := False;
  WizardForm.FinishedHeadingLabel.Left := WizardForm.FinishedHeadingLabel.Left - Shift;
  WizardForm.FinishedLabel.Left := WizardForm.FinishedLabel.Left - Shift;
  WizardForm.RunList.Left := WizardForm.RunList.Left - Shift;
end;

function PrepareToInstall(var NeedsRestart: Boolean): String;
var
  Code, Why: String;
begin
  if not SameText(RemoveBackslash(WizardDirValue), AppDir) then begin
    Result := 'Noted can only be installed in ' + AppDir + '. Run this again without another folder. Nothing was changed.';
    if UpdateDir <> '' then
      Answer('refused');
    Exit;
  end;
  LoadNewFiles;
  // Inno holds the setup mutexes from here, so no other setup or uninstall
  // can start while Noted closes.
  if (UpdateDir <> '') and not Closed then begin
    Code := WhyNotUpdate(Why);
    if Code <> '' then begin
      Result := Why;
      Note(Why);
      Answer(Code);
      Exit;
    end;
    Result := WaitForNoted;
    if Result <> '' then
      Exit;
  end;
  WhyCode := 'not-installed';
  Result := WhyNotSetup;
  if (Result <> '') and Closed then
    UpdateResult := WhyCode;
  if Result = '' then
    Result := Recover;
  if Result = '' then
    Result := WhyNotVersion;
  if (Result = '') and (UpdateDir <> '') then
    if not WriteRunOnce then
      Result := 'The way back after a power cut couldn''t be written. Nothing was changed.';
  if Result = '' then
    Result := MoveAside;
end;

procedure CurStepChanged(CurStep: TSetupStep);
begin
  if CurStep = ssInstall then
    Installing := True;
  if CurStep <> ssPostInstall then
    Exit;
  Installing := False;
  if UpdateDir <> '' then begin
    FinishUpdate;
    Exit;
  end;
  if WriteMarker then begin
    Moved := False;
    Note('the new version is complete');
    CleanFolder(PreviousDir, False);
    TellKept;
  end else begin
    Note('could not write the marker');
    if Moved then begin
      Undone := True;
      Undo;
    end;
  end;
end;

procedure CurPageChanged(CurPageID: Integer);
begin
  if (CurPageID = wpFinished) and Undone then begin
    WizardForm.FinishedHeadingLabel.Caption := 'Noted wasn''t installed';
    WizardForm.FinishedLabel.Caption := 'The version you had is still there.';
  end;
end;

function GetCustomSetupExitCode: Integer;
begin
  Result := 0;
  if Undone then
    Result := 4;
end;

// Runs after Inno's own rollback.
procedure DeinitializeSetup;
begin
  if Moved then
    Undo;
  TellKept;
  if Closed then
    EndUpdate;
end;

// ---- Uninstall ----

function KeptText: String;
var
  Keys: String;
begin
  Result := 'Your notes, settings and recovery files are kept. They are in:' + #13#10 +
    ExpandConstant('{userappdata}\Noted') + #13#10 +
    ExpandConstant('{localappdata}\Noted') + #13#10;
  // Stored sign-ins and remembered keys (path_provider's folder).
  Keys := ExpandConstant('{userappdata}\org.noted\noted');
  if DirExists(Keys) then
    Result := Result + Keys + #13#10;
  Result := Result + 'and in any folder you chose for them.';
end;

// Inno deletes the listed files by their paths, so a listed folder that was
// replaced by a link would lead it to another folder's files.
function WhyNotLinks: String;
var
  Names, Seen: TStringList;
  Dir: String;
  I: Integer;
begin
  Result := '';
  Names := NewNames;
  Seen := NewNames;
  try
    AddNames(AppDir + '\{#ManifestName}', Names);
    for I := 0 to Names.Count - 1 do begin
      Dir := ExtractFileDir(Names.Strings[I]);
      while (Dir <> '') and (Seen.IndexOf(Dir) < 0) do begin
        Seen.Add(Dir);
        if IsLink(AppDir + '\' + Dir) then
          Result := AppDir + '\' + Dir + ' is a link to another folder. Remove the link and run this again. Nothing was changed.';
        Dir := ExtractFileDir(Dir);
      end;
    end;
  finally
    Names.Free;
    Seen.Free;
  end;
end;

function WhyNotUninstall: String;
begin
  if not SameText(RemoveBackslash(ExpandConstant('{app}')), AppDir) then
    Result := 'Noted isn''t installed in ' + AppDir + '. Nothing was changed.'
  else
    Result := WhyNotFolder(AppDir);
  if Result = '' then
    Result := WhyNotLinks;
end;

function InitializeUninstall: Boolean;
var
  Why: String;
begin
  if CheckForMutexes(SetupMutexes) then
    Why := 'Noted is already being installed or removed. Wait until that ends and run this again. Nothing was changed.'
  else
    Why := WhyNotUninstall;
  Result := Why = '';
  if not Result then begin
    Note(Why);
    SuppressibleMsgBox(Why, mbError, MB_OK, IDOK);
    Exit;
  end;
  // Keeps a setup from starting until the uninstall ends.
  CreateMutex('{#SetupMutexName}');
  CreateMutex('Global\{#SetupMutexName}');
  Note('before: ' + KeptText);
  if not UninstallSilent then
    Result := MsgBox('Noted will be removed.' + #13#10#13#10 + KeptText, mbInformation, MB_OKCANCEL) = IDOK;
end;

procedure CurUninstallStepChanged(CurUninstallStep: TUninstallStep);
var
  Text: String;
begin
  if CurUninstallStep = usUninstall then begin
    // Noted may have been started while the questions were open.
    Text := WhyNotUninstall;
    if Text <> '' then begin
      Note(Text);
      SuppressibleMsgBox(Text, mbError, MB_OK, IDOK);
      Abort;
    end;
#ifdef TestHooks
    HookPause('pause-uninstall');
#endif
  end else if CurUninstallStep = usDone then begin
    RemoveRunOnce;
    Text := KeptText;
    if DirExists(AppDir) then
      Text := Text + #13#10#13#10 + 'Files that didn''t come with Noted are still in ' + AppDir + '.';
    Note('after: ' + Text);
    if not UninstallSilent then
      MsgBox(Text, mbInformation, MB_OK);
  end;
end;
