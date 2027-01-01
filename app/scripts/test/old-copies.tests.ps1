# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Pester tests (written for Pester 3.4) for old-copies.ps1.

.DESCRIPTION
  Everything is scratch: every root the script looks at is a folder under
  $TestDrive, the classes key is HKCU:\Software\Noted-Test-<guid>\Classes and
  the setup mutexes have names of their own.

  On Windows the tests run the real held files, shortcuts and registry. On
  another system (no Win32, COM or registry) the script's functions for those
  are replaced, so only the rules are tested; a server that runs while it is
  replaced and the run of the script itself are Windows only.

  Run: Invoke-Pester app\scripts\test\old-copies.tests.ps1
#>
$scripts = Split-Path -Parent $PSScriptRoot
$repo = Split-Path -Parent (Split-Path -Parent $scripts)
. (Join-Path $PSScriptRoot 'ScratchGuard.ps1')
$script:onWindows = [IO.Path]::DirectorySeparatorChar -eq '\'
if ($script:onWindows) {
  $script:realBefore = Get-RealTargetSnapshot
  Remove-StaleTestKey
}

# Stands in for the Windows calls where there are none.
function Set-PortableCalls {
  function global:Initialize-OldNative { }
  function global:New-PortableHold($Stream, [string]$Path) {
    $Stream | Add-Member -NotePropertyName Path -NotePropertyValue $Path
    $Stream | Add-Member -NotePropertyName Stream -NotePropertyValue $Stream
    $Stream | Add-Member -NotePropertyName Name -NotePropertyValue ([IO.Path]::GetFileName($Path)) -Force -PassThru
  }
  function global:Open-OldRootFolder([string]$Path) {
    if (Test-OldLink $Path) { throw "$Path is a link" }
    New-PortableHold (New-Object IO.MemoryStream) $Path
  }
  function global:Open-OldSubFolder($Parent, [string]$Name) { Open-OldRootFolder (Join-Path $Parent.Path $Name) }
  function global:Open-OldFile($Folder, [string]$Name, [bool]$Program) {
    $path = Join-Path $Folder.Path $Name
    try { $s = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None) }
    catch { throw (New-Object ComponentModel.Win32Exception 32) }
    New-PortableHold $s $path
  }
  function global:Remove-OldHold($Hold) { $Hold.Dispose(); [IO.File]::Delete($Hold.Path); 0 }
  function global:Remove-OldFolderHold($Hold) {
    if (@([IO.Directory]::GetFileSystemEntries($Hold.Path)).Count) { return 145 }
    [IO.Directory]::Delete($Hold.Path); 0
  }
  function global:Get-OldShortcutTarget([string]$Lnk) { ([IO.File]::ReadAllText($Lnk) | ConvertFrom-Json).Target }
  function global:Set-OldShortcutTarget([string]$Lnk, [string]$Exe) {
    $s = [IO.File]::ReadAllText($Lnk) | ConvertFrom-Json
    $s.Target = $Exe
    $s.WorkingDirectory = Split-Path -Parent $Exe
    $s.Icon = "$Exe,0"
    [IO.File]::WriteAllText($Lnk, (ConvertTo-Json $s))
  }
  function global:Get-OldClassValue($Roots, [string]$SubKey, [string]$Name) { $global:OldTestRegistry["$SubKey|$Name"] }
  function global:Set-OldClassValue($Roots, [string]$SubKey, [string]$Name, [string]$Value) { $global:OldTestRegistry["$SubKey|$Name"] = $Value }
  function global:Send-OldAssociationsChanged { }
  function global:Initialize-NotedHeldFile { if (-not ('NotedHeldFile' -as [type])) { Add-Type -TypeDefinition $global:OldTestHeldFile } }
  # A server here is a file that says what it would answer (New-Server).
  function global:Get-McpServerVersion([string]$Exe) {
    if ([IO.File]::ReadAllText($Exe) -cnotmatch "`nserver (\S+) (\S+) ") { return @{ Ok = $false; Error = 'no answer' } }
    @{ Ok = $true; Name = $Matches[1]; Version = $Matches[2]; Error = $null }
  }
}

# mcp-install.ps1's held files without Win32, for the installer's own steps: a
# hold is a path, and a rename never replaces.
$global:OldTestHeldFile = @'
using System;
using System.ComponentModel;
using System.IO;
using System.Security.Cryptography;
public sealed class NotedHold : IDisposable {
  public string Path, Folder, Name, Identity, LastHash;
  public bool IsDisposed;
  public NotedHold(string folder, string name) {
    Folder = folder; Name = name; Path = name == null ? folder : System.IO.Path.Combine(folder, name);
    Identity = Path;
  }
  public byte[] ReadAll() { return File.ReadAllBytes(Path); }
  public string Hash() {
    using (SHA256 sha = SHA256.Create()) LastHash = BitConverter.ToString(sha.ComputeHash(ReadAll())).Replace("-", "");
    return LastHash;
  }
  public void Dispose() { IsDisposed = true; }
}
public static class NotedHeldFile {
  public static NotedHold HoldFolder(string path) { return new NotedHold(path, null); }
  public static NotedHold HoldToAct(NotedHold folder, string name, bool exe) { return HoldToRead(System.IO.Path.Combine(folder.Path, name)); }
  public static NotedHold HoldToRead(string path) {
    if (!File.Exists(path)) throw new Win32Exception(2);
    return new NotedHold(System.IO.Path.GetDirectoryName(path), System.IO.Path.GetFileName(path));
  }
  public static NotedHold OpenLock(NotedHold folder) {
    NotedHold h = new NotedHold(folder.Path, "noted_mcp.install.lock");
    File.WriteAllBytes(h.Path, new byte[0]);
    return h;
  }
  public static string CreateFromHold(NotedHold folder, string name, NotedHold source) {
    string to = System.IO.Path.Combine(folder.Path, name);
    File.Copy(source.Path, to);
    return to;
  }
  public static void Rename(NotedHold h, string name, string pattern) {
    string to = System.IO.Path.Combine(h.Folder, name);
    if (File.Exists(to)) throw new Win32Exception(183);
    File.Move(h.Path, to);
    h.Name = name; h.Path = to;
  }
  public static void Delete(NotedHold h) { File.Delete(h.Path); h.Dispose(); }
  public static void ReleaseDelete(NotedHold h) { }
}
'@

# A server that answers with $Version: on Windows a fake server exe, elsewhere
# a file nothing starts.
function New-Server([string]$Path, [string]$Version, [string]$Payload = '', [string]$Mode = 'answer') {
  if ($script:onWindows) { New-FakeMcpServer $Path $Version $Payload $Mode; return }
  $says = switch ($Mode) { 'answer' { "server noted $Version " } 'wrongName' { "server other $Version " } default { 'nothing ' } }
  New-File $Path ([byte[]]((Get-ImageBytes) + [Text.Encoding]::ASCII.GetBytes("`n$says$Payload")))
}

function Import-OldCopies {
  Import-ScriptFunction (Join-Path $scripts 'mcp-install.ps1')
  Import-ScriptFunction (Join-Path $scripts 'old-copies.ps1')
  if (-not $script:onWindows) { Set-PortableCalls }
}

function Remove-OldCopiesFunctions {
  Remove-ImportedScriptFunction
  foreach ($n in 'New-PortableHold', 'Remove-OldHoldReal') { Remove-Item -LiteralPath "function:\$n" -ErrorAction SilentlyContinue }
}

# A file a program check accepts and nothing ever starts: on Windows a fake
# server exe, elsewhere the headers of an x64 image.
function New-Image([string]$Path) {
  if ($script:onWindows) { New-FakeMcpServer $Path '0.1.0' 'copy' } else { New-File $Path (Get-ImageBytes) }
}

# The headers of an x64 image, with nothing in it to run.
function Get-ImageBytes {
  $b = New-Object byte[] 1024
  $b[0] = 0x4D; $b[1] = 0x5A
  $b[0x3C] = 64
  $b[64] = 0x50; $b[65] = 0x45
  $b[68] = 0x64; $b[69] = 0x86    # AMD64
  $b[70] = 1                      # one section
  $b[84] = 240                    # optional header size
  $b[86] = 0x22                   # executable
  $b[88] = 0x0B; $b[89] = 0x02    # PE32+
  , $b
}

function New-File([string]$Path, $Content = 'x') {
  [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
  if ($Content -is [byte[]]) { [IO.File]::WriteAllBytes($Path, $Content) } else { [IO.File]::WriteAllText($Path, [string]$Content) }
}

function New-DirectoryLink([string]$Path, [string]$Target) {
  [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
  $kind = if ($script:onWindows) { 'Junction' } else { 'SymbolicLink' }
  [void](New-Item -ItemType $kind -Path $Path -Value $Target)
}

function Get-Bytes([string]$Ascii) { , [Text.Encoding]::ASCII.GetBytes($Ascii) }

# An installed-files.txt with a right second line, whatever its first line is.
function Get-FileList([string]$First, [string[]]$Names) {
  $sha = [Security.Cryptography.SHA256]::Create()
  $hash = @($sha.ComputeHash((Get-Bytes (($Names -join "`n") + "`n"))) | ForEach-Object { $_.ToString('x2') }) -join ''
  $sha.Dispose()
  (@($First, "# sha256 $hash") + $Names -join "`r`n") + "`r`n"
}

# The start of each build output an old copy can hold, as the tools write it.
function Get-BuildOutputs {
  $zeros = New-Object byte[] 64
  $assets = 'data\flutter_assets'
  @{
    'flutter_windows.dll'                         = Get-ImageBytes
    'desktop_drop_plugin.dll'                     = Get-ImageBytes
    'data\app.so'                                 = [byte[]](@(0x7F, 0x45, 0x4C, 0x46, 2, 1, 1) + $zeros)
    'data\icudtl.dat'                             = [byte[]](@(0x20, 0, 0xDA, 0x27, 0x14, 0, 0, 0, 0, 0, 2, 0) + (Get-Bytes 'CmnD') + $zeros)
    'installed-files.txt'                         = Get-FileList '# Noted 0.1.0.7' 'noted.exe', 'data\app.so'
    '.setup-complete'                             = '0.1.0.7'
    'noted_mcp.version'                           = '0.7.0'
    "$assets\NOTICES.Z"                           = [byte[]](@(0x1F, 0x8B, 8, 0) + $zeros)
    "$assets\fonts\MaterialIcons-Regular.otf"     = [byte[]]((Get-Bytes 'OTTO') + $zeros)
    "$assets\AssetManifest.bin"                   = [byte[]](@(0x0D, 1, 7, 1) + (Get-Bytes 'a') + @(0x0C, 1, 0x0D, 1, 7, 5) + (Get-Bytes 'asset') + @(7, 1) + (Get-Bytes 'a'))
    "$assets\AssetManifest.json"                  = '{"assets/a.svg":["assets/a.svg","assets/2.0x/a.svg"]}'
    "$assets\FontManifest.json"                   = '[{"family":"MaterialIcons","fonts":[{"asset":"fonts/MaterialIcons-Regular.otf"}]}]'
    "$assets\NativeAssetsManifest.json"           = '{"format-version":[1,0,0],"native-assets":{}}'
    "$assets\version.json"                        = '{"app_name":"noted","version":"0.1.0","build_number":"7","package_name":"noted"}'
    "$assets\shaders\ink_sparkle.frag"            = [byte[]](@(0x20, 0, 0, 0) + (Get-Bytes 'IPLR') + $zeros)
    "$assets\shaders\stretch_effect.frag"         = [byte[]](@(0x20, 0, 0, 0) + (Get-Bytes 'IPLR') + $zeros)
  }
}

# The README.txt package-windows.ps1 writes, for a version and commit.
function Get-ShippedReadme([string]$Version = '0.1.0+1', [string]$Commit = 'abc1234') {
  $text = [IO.File]::ReadAllText((Join-Path $scripts 'package-windows.ps1')).Replace("`r`n", "`n")
  $body = [regex]::Match($text, '(?s)\n@"\n(.*?)\n"@ \| Set-Content').Groups[1].Value
  $rest = $body.Substring($body.IndexOf("`n"))
  ("Noted $Version ($Commit) for Windows x64" + $rest + "`n").Replace("`n", "`r`n")
}


# Every root, under one scratch folder, with an installed Noted in it.
function New-World {
  $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
  [void][IO.Directory]::CreateDirectory($root)
  # As the known folders are: without the 8.3 name a runner's TEMP has.
  $root = Get-LongPath $root
  $key = 'Noted-Test-' + [guid]::NewGuid().ToString('N')
  $w = @{
    Root = $root; Key = $key
    Local = Join-Path $root 'local'; Desktop = Join-Path $root 'desktop'
    Programs = Join-Path $root 'programs'; Taskbar = Join-Path $root 'taskbar'
    ClassesKey = "Software\$key\Classes"
    Mutexes = @("Noted.Test.$key", "Noted.Test2.$key")
    Configs = @((Join-Path (Join-Path $root 'claude') 'claude_desktop_config.json'), (Join-Path (Join-Path $root 'home') '.claude.json'))
  }
  foreach ($d in $w.Local, $w.Desktop, $w.Programs, $w.Taskbar) { [void][IO.Directory]::CreateDirectory($d) }
  $w.A = Join-Path (Join-Path $w.Local 'Programs') 'Noted'
  $w.P = Join-Path $w.Local 'Noted-app'
  New-Image (Join-Path $w.A 'noted.exe')
  New-File (Join-Path $w.A 'flutter_windows.dll')
  New-File (Join-Path $w.A 'installed-files.txt') (Get-FileList '# Noted 9.9.9.1' 'noted.exe', 'data\only-in-this-list.bin')
  $w.Roots = New-OldRoots -LocalAppData $w.Local -Desktop $w.Desktop -Programs $w.Programs -Taskbar $w.Taskbar -ClassesKey $w.ClassesKey -SetupMutex $w.Mutexes -ClientConfig $w.Configs -Self $w.A
  $global:OldTestRegistry = @{}
  $w
}

function New-Copy($World, [string]$Name = 'Noted') {
  $d = Join-Path $World.P $Name
  New-Image (Join-Path $d 'noted.exe')
  New-Image (Join-Path $d 'noted_mcp.exe')
  $outputs = Get-BuildOutputs
  foreach ($f in 'flutter_windows.dll', 'desktop_drop_plugin.dll', 'noted_mcp.version', 'data\app.so', 'data\icudtl.dat',
    'data\flutter_assets\AssetManifest.bin', 'data\flutter_assets\fonts\MaterialIcons-Regular.otf') { New-File (Join-Path $d (Get-Native $f)) $outputs[$f] }
  $svg = 'assets\images\check.svg'
  New-File (Join-Path $d (Get-Native "data\flutter_assets\packages\appflowy_editor\$svg")) ([IO.File]::ReadAllBytes((Join-Path $repo (Get-Native "packages\third_party\appflowy_editor\$svg"))))
  New-File (Join-Path $d 'README.txt') (Get-ShippedReadme)
  # As installed: the same script in A and in the copy.
  foreach ($to in $d, $World.A) { Copy-Item -LiteralPath (Join-Path $scripts 'register-mcp.ps1') (Join-Path $to 'register-mcp.ps1') }
  $d
}

function Get-Native([string]$Relative) { $Relative.Replace('\', [string][IO.Path]::DirectorySeparatorChar) }

# Every file and folder under $Folder, with the files' hashes.
function Get-Snapshot([string]$Folder) {
  @(Get-ChildItem -LiteralPath $Folder -Recurse -Force | Sort-Object FullName | ForEach-Object {
      if ($_.PSIsContainer) { $_.FullName } else { "$($_.FullName) $((Get-FileHash -LiteralPath $_.FullName).Hash)" }
    }) -join "`n"
}

function New-Link($World, [string]$Lnk, [string]$Target, [string]$Arguments = '') {
  [void][IO.Directory]::CreateDirectory((Split-Path -Parent $Lnk))
  if ($script:onWindows) { New-ScratchShortcut $Lnk $Target $Arguments; return }
  [IO.File]::WriteAllText($Lnk, (ConvertTo-Json @{ Target = $Target; Arguments = $Arguments; WorkingDirectory = ''; Icon = '' }))
}

function Read-Link([string]$Lnk) {
  if ($script:onWindows) { return Get-ScratchShortcut $Lnk }
  [IO.File]::ReadAllText($Lnk) | ConvertFrom-Json
}

function Set-Class($World, [string]$SubKey, [string]$Value, [string]$Name = '') {
  if (-not $script:onWindows) { $global:OldTestRegistry["$SubKey|$Name"] = $Value; return }
  $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$($World.ClassesKey)\$SubKey")
  $k.SetValue($Name, $Value); $k.Close()
}

function Get-Class($World, [string]$SubKey, [string]$Name = '') { Get-OldClassValue $World.Roots $SubKey $Name }

function Remove-World($World) {
  if (-not $World) { return }
  # Links go first, not what they point to: the clean-up must not follow them.
  $todo = New-Object Collections.Generic.Stack[string]
  if (Test-Path -LiteralPath $World.Root) { $todo.Push($World.Root) }
  while ($todo.Count) {
    foreach ($d in (New-Object IO.DirectoryInfo $todo.Pop()).GetDirectories()) {
      if ($d.Attributes -band [IO.FileAttributes]::ReparsePoint) { [IO.Directory]::Delete($d.FullName) } else { $todo.Push($d.FullName) }
    }
  }
  if ($script:onWindows) { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree("Software\$($World.Key)", $false) }
}

# -List, then -Move with its token.
function Invoke-ListAndMove($World) {
  Invoke-OldMove $World.Roots (Invoke-OldList $World.Roots).token
}

function Get-Why($Answer, [string]$Path) { @($Answer.left | Where-Object { $_.path -eq $Path } | ForEach-Object { $_.why }) -join ',' }

Describe 'what counts as an old copy' {
  BeforeEach { Import-OldCopies; $script:w = New-World }
  AfterEach { Remove-World $script:w; Remove-OldCopiesFunctions }

  function Get-Listed {
    $names = [string[]]@((Invoke-OldList $script:w.Roots).copies | ForEach-Object { [IO.Path]::GetFileName($_.path) })
    [Array]::Sort($names, [StringComparer]::OrdinalIgnoreCase)
    $names -join ','
  }

  It 'lists Noted, Noted.* and Noted-* directly in Noted-app, and no other name' {
    foreach ($n in 'Noted', 'Noted.old', 'noted-2', 'NotedX', 'Other', 'My Noted') { [void](New-Copy $script:w $n) }
    [void](New-Copy $script:w 'Other\Noted')
    Get-Listed | Should Be 'Noted,noted-2,Noted.old'
  }

  It 'needs a noted.exe that is a program image for this machine' {
    $d = New-Copy $script:w
    [IO.File]::WriteAllBytes((Join-Path $d 'noted.exe'), (New-Object byte[] 512))
    Get-Listed | Should Be ''
    [IO.File]::Delete((Join-Path $d 'noted.exe'))
    Get-Listed | Should Be ''
  }

  It 'needs flutter_windows.dll or data\flutter_assets' {
    $d = New-Copy $script:w
    [IO.File]::Delete((Join-Path $d 'flutter_windows.dll'))
    Get-Listed | Should Be 'Noted'
    Remove-Item -LiteralPath (Join-Path (Join-Path $d 'data') 'flutter_assets') -Recurse -Force
    Get-Listed | Should Be ''
    New-File (Join-Path $d 'flutter_windows.dll')
    Get-Listed | Should Be 'Noted'
  }

  foreach ($mark in 'noted-binder.json', 'settings.json', 'binders.json', 'pages', '.git', 'pubspec.yaml', 'CMakeLists.txt', 'CMakeCache.txt', 'My page.canvas') {
    It "does not list a folder with $mark in it" {
      $d = New-Copy $script:w
      Get-Listed | Should Be 'Noted'
      New-File (Join-Path $d $mark)
      Get-Listed | Should Be ''
    }
  }

  It 'does not list a copy that is a link' {
    $real = New-Copy $script:w
    $away = Join-Path $script:w.Root 'away'
    Move-Item -LiteralPath $real $away
    New-DirectoryLink $real $away
    Get-Listed | Should Be ''
  }

  It 'does not list anything when Noted-app is a link' {
    [void](New-Copy $script:w)
    $away = Join-Path $script:w.Root 'away'
    Move-Item -LiteralPath $script:w.P $away
    New-DirectoryLink $script:w.P $away
    Get-Listed | Should Be ''
  }

  It 'does not list the folder the script runs from' {
    $d = New-Copy $script:w
    $script:w.Roots.Self = $d
    Get-Listed | Should Be ''
  }

  It 'lists nothing when there is no installed noted.exe' {
    [void](New-Copy $script:w)
    [IO.File]::Delete((Join-Path $script:w.A 'noted.exe'))
    Get-Listed | Should Be ''
  }

  It '-List changes nothing and gives the same token twice' {
    $d = New-Copy $script:w
    New-Link $script:w (Join-Path $script:w.Desktop 'Noted.lnk') (Join-Path $d 'noted.exe')
    $before = Get-Snapshot $script:w.Root
    $a = Invoke-OldList $script:w.Roots
    $b = Invoke-OldList $script:w.Roots
    $a.token | Should Be $b.token
    $a.token | Should Match '^[0-9a-f]{64}$'
    Get-Snapshot $script:w.Root | Should Be $before
  }

  It 'gives empty lists when nothing is found' {
    $json = ConvertTo-Json -InputObject (Invoke-OldList $script:w.Roots) -Compress
    $json | Should Match '"copies":\[\],"opens":\[\]'
  }
}

Describe 'what is removed from an old copy' {
  BeforeEach { Import-OldCopies; $script:w = New-World; $script:d = New-Copy $script:w; $script:held = $null }
  AfterEach {
    if ($script:held) { $script:held.Dispose() }
    Remove-World $script:w; Remove-OldCopiesFunctions
  }

  function In-Copy([string]$Relative) { Join-Path $script:d (Get-Native $Relative) }

  It 'removes a whole copy of a package' {
    $a = Invoke-ListAndMove $script:w
    $a.result | Should Be 'done'
    @($a.removed) -join ',' | Should Be $script:d
    @($a.left).Count | Should Be 0
    Test-Path -LiteralPath $script:d | Should Be $false
    Test-Path -LiteralPath $script:w.P | Should Be $true
    Test-Path -LiteralPath (Join-Path $script:w.A 'noted.exe') | Should Be $true
  }

  It 'removes what A''s installed-files.txt names, without regard to case, when it is the same as A''s' {
    New-File (Join-Path $script:w.A (Get-Native 'data\only-in-this-list.bin')) 'the same'
    New-File (In-Copy 'data\ONLY-in-this-list.bin') 'the same'
    # Off Windows the names A's file is looked up by are case-sensitive.
    if (-not $script:onWindows) { New-File (Join-Path $script:w.A (Get-Native 'data\ONLY-in-this-list.bin')) 'the same' }
    @((Invoke-ListAndMove $script:w).removed).Count | Should Be 1
  }

  It 'leaves a file A''s installed-files.txt names that is not the same as A''s' {
    New-File (Join-Path $script:w.A (Get-Native 'data\only-in-this-list.bin')) 'theirs'
    New-File (In-Copy 'data\only-in-this-list.bin') 'mine!!'
    Get-Why (Invoke-ListAndMove $script:w) $script:d | Should Be 'files'
    [IO.File]::ReadAllText((In-Copy 'data\only-in-this-list.bin')) | Should Be 'mine!!'
  }

  It 'leaves a file the user added to A''s installed-files.txt, the same in A and in the copy' {
    $list = Join-Path $script:w.A 'installed-files.txt'
    [IO.File]::AppendAllText($list, "my-notes.txt`r`n")
    New-File (Join-Path $script:w.A 'my-notes.txt') 'my notes'
    New-File (In-Copy 'my-notes.txt') 'my notes'
    Get-Why (Invoke-ListAndMove $script:w) $script:d | Should Be 'files'
    [IO.File]::ReadAllText((In-Copy 'my-notes.txt')) | Should Be 'my notes'
  }

  foreach ($ending in @(@{ name = 'CRLF'; text = "`r`n" }, @{ name = 'LF'; text = "`n" })) {
    It "removes an installed-files.txt the build script wrote, with $($ending.name), and leaves one with a line added" {
      Import-ScriptFunction (Join-Path $scripts 'build-installer.ps1') 'Get-InstalledFileListHash', 'Write-InstalledFileList'
      $list = In-Copy 'installed-files.txt'
      Write-InstalledFileList $list @('noted.exe', 'data\app.so', 'installed-files.txt', '.setup-complete') '0.1.0.7'
      $genuine = [IO.File]::ReadAllText($list).Replace("`r`n", $ending.text)
      New-File $list $genuine
      @((Invoke-ListAndMove $script:w).removed).Count | Should Be 1

      $d = New-Copy $script:w
      $edited = $genuine + 'my-notes.txt' + $ending.text
      New-File $list $edited
      New-File (In-Copy 'my-notes.txt') 'my notes'
      Get-Why (Invoke-ListAndMove $script:w) $d | Should Be 'files'
      [IO.File]::Exists($list) | Should Be $true
      [IO.File]::ReadAllText($list) | Should Be $edited
      [IO.File]::ReadAllText((In-Copy 'my-notes.txt')) | Should Be 'my notes'
    }
  }

  foreach ($name in @((Get-BuildOutputs).Keys | Sort-Object)) {
    It "removes $name as a build makes it, and leaves a user's file of that name" {
      New-File (In-Copy $name) (Get-BuildOutputs)[$name]
      @((Invoke-ListAndMove $script:w).removed).Count | Should Be 1

      # An empty line first: 13 is also how Flutter's asset map begins.
      foreach ($mine in "`r`nmine, and longer than any header that is looked at, to be sure of it", 'mine', '', '{"mine":["a"]}', '["mine"]', '{}') {
        $d = New-Copy $script:w
        New-File (In-Copy $name) $mine
        $a = Invoke-ListAndMove $script:w
        Get-Why $a $d | Should Be 'files'
        [IO.File]::ReadAllText((In-Copy $name)) | Should Be $mine
        Test-Path -LiteralPath (In-Copy 'noted.exe') | Should Be $false
        Remove-Item -LiteralPath $d -Recurse -Force
      }
    }
  }

  # Close to the real thing, and still someone else's.
  foreach ($case in @(
      @{ name = 'installed-files.txt'; mine = "Inventory of the shed`r`n# Noted 0.1.0.7`r`n" },
      @{ name = 'installed-files.txt'; mine = (Get-FileList '# Noted things to buy' 'milk') },
      @{ name = 'installed-files.txt'; mine = "# Noted 0.1.0.7`r`nnoted.exe`r`n" },
      @{ name = '.setup-complete'; mine = "0.1.0.7`r`nand my note" },
      @{ name = 'noted_mcp.version'; mine = '0.7.0 was the good one' },
      @{ name = 'desktop_drop_plugin.dll'; mine = 'MZ mine, which is a text and as long as the header of a program is, and then some' },
      @{ name = 'data\flutter_assets\version.json'; mine = '{"app_name":"mine","version":"1.0.0"}' },
      @{ name = 'data\flutter_assets\FontManifest.json'; mine = '[{"family":"Smith","members":["a"]}]' },
      @{ name = 'data\flutter_assets\AssetManifest.json'; mine = '{"groceries":["milk"]}' })) {
    It "leaves a user's $($case.name) with $(($case.mine.Trim() -split "`r`n")[0].Trim())" {
      New-File (In-Copy $case.name) $case.mine
      Get-Why (Invoke-ListAndMove $script:w) $script:d | Should Be 'files'
      [IO.File]::ReadAllText((In-Copy $case.name)) | Should Be $case.mine
    }
  }

  # Shipped as they are in the repository, with either line ending.
  $fixed = @{
    'data\flutter_assets\pubspec.yaml'                                         = 'app\pubspec.yaml'
    'data\flutter_assets\assets\fonts\Inter\OFL.txt'                           = 'app\assets\fonts\Inter\OFL.txt'
    'data\flutter_assets\assets\fonts\Inter\Inter-Bold.ttf'                    = 'app\assets\fonts\Inter\Inter-Bold.ttf'
    'data\flutter_assets\assets\samples\getting-started.zip'                   = 'app\assets\samples\getting-started.zip'
    'data\flutter_assets\packages\appflowy_editor\assets\images\checkmark.svg' = 'packages\third_party\appflowy_editor\assets\images\checkmark.svg'
  }
  foreach ($name in @($fixed.Keys | Sort-Object)) {
    It "knows the shipped $(($name -split '\\')[-1]) by its hash, and leaves another" {
      $bytes = [IO.File]::ReadAllBytes((Join-Path $repo (Get-Native $fixed[$name])))
      $forms = @(, $bytes)
      if ($name -notmatch '\.(ttf|zip)$') {
        $text = [Text.Encoding]::UTF8.GetString($bytes).Replace("`r`n", "`n")
        $forms = @([Text.Encoding]::UTF8.GetBytes($text), [Text.Encoding]::UTF8.GetBytes($text.Replace("`n", "`r`n")))
      }
      foreach ($form in $forms) {
        $d = New-Copy $script:w
        New-File (In-Copy $name) ([byte[]]$form)
        @((Invoke-ListAndMove $script:w).removed).Count | Should Be 1
      }
      $d = New-Copy $script:w
      New-File (In-Copy $name) ([byte[]]($bytes + [byte[]]@(32)))
      Get-Why (Invoke-ListAndMove $script:w) $d | Should Be 'files'
      Test-Path -LiteralPath (In-Copy $name) | Should Be $true
    }
  }

  It 'leaves a KaTeX font it does not know' {
    $font = 'data\flutter_assets\packages\flutter_math_fork\lib\katex_fonts\fonts\KaTeX_Main-Bold.ttf'
    New-File (In-Copy $font) 'my own font'
    Get-Why (Invoke-ListAndMove $script:w) $script:d | Should Be 'files'
    [IO.File]::ReadAllText((In-Copy $font)) | Should Be 'my own font'
  }

  It 'leaves a file that cannot be read to its end' {
    function global:Get-OldStreamHash($Stream) { throw (New-Object IO.IOException 'a bad sector') }
    Get-Why (Invoke-ListAndMove $script:w) $script:d | Should Be 'files'
    Test-Path -LiteralPath (In-Copy 'README.txt') | Should Be $true
  }

  It 'removes a whole earlier package: every path it can hold' {
    $outputs = Get-BuildOutputs
    foreach ($name in Get-OldFixedFiles) {
      $at = In-Copy $name
      $leaf = ($name -split '\\')[-1]
      if (Test-Path -LiteralPath $at) { continue }
      if ($outputs.ContainsKey($name)) { New-File $at $outputs[$name]; continue }
      if ($name -like '*.dll') { New-File $at (Get-ImageBytes); continue }
      $from = if ($name -like '*.ps1') { "app\scripts\$name" } elseif ($name -eq 'LICENSE') { 'LICENSE' }
      elseif ($name -like '*\appflowy_editor\*') { $name.Replace('data\flutter_assets\packages', 'packages\third_party') }
      elseif ($leaf -eq 'pubspec.yaml') { 'app\pubspec.yaml' }
      elseif ($name -like 'data\flutter_assets\assets\*') { $name.Replace('data\flutter_assets', 'app') }
      if ($from) { $bytes = [IO.File]::ReadAllBytes((Join-Path $repo (Get-Native $from))) }
      else { $leaf | Should Match '^KaTeX_'; $bytes = Get-Bytes $leaf }   # not in the repository: as A's
      New-File $at $bytes
      if ($leaf -like 'KaTeX_*' -or $name -like '*.ps1') { New-File (Join-Path $script:w.A (Get-Native $name)) $bytes }
    }
    $a = Invoke-ListAndMove $script:w
    Get-Why $a $script:d | Should Be ''
    Test-Path -LiteralPath $script:d | Should Be $false
  }

  foreach ($case in @('notes.txt', 'data\my drawing.png', 'data\flutter_assets\mine.json', 'my.dll', 'mine.ps1')) {
    It "leaves a user's $case with its folder, and says so" {
      New-File (In-Copy $case) 'mine'
      $a = Invoke-ListAndMove $script:w
      Get-Why $a $script:d | Should Be 'files'
      @($a.removed).Count | Should Be 0
      [IO.File]::ReadAllText((In-Copy $case)) | Should Be 'mine'
      Test-Path -LiteralPath (In-Copy 'noted.exe') | Should Be $false
      Test-Path -LiteralPath (In-Copy 'data\app.so') | Should Be $false
    }
  }

  foreach ($case in 'README.txt', 'register-mcp.ps1', 'LICENSE') {
    It "leaves an edited $case" {
      New-File (In-Copy $case) ((Get-ShippedReadme) + 'my note')
      Get-Why (Invoke-ListAndMove $script:w) $script:d | Should Be 'files'
      Test-Path -LiteralPath (In-Copy $case) | Should Be $true
    }
  }

  It 'removes a README.txt of another version and commit, with a byte order mark' {
    $bytes = [byte[]](0xEF, 0xBB, 0xBF) + [Text.Encoding]::UTF8.GetBytes((Get-ShippedReadme '0.0.3+7' '1234567890ab'))
    [IO.File]::WriteAllBytes((In-Copy 'README.txt'), [byte[]]$bytes)
    @((Invoke-ListAndMove $script:w).removed).Count | Should Be 1
  }

  It 'leaves a README.txt whose first line was changed' {
    New-File (In-Copy 'README.txt') ((Get-ShippedReadme).Replace('for Windows x64', 'is mine'))
    Get-Why (Invoke-ListAndMove $script:w) $script:d | Should Be 'files'
  }

  It 'removes a script that is byte for byte the one installed in A' {
    New-File (In-Copy 'mcp-install.ps1') 'a later version'
    New-File (Join-Path $script:w.A 'mcp-install.ps1') 'a later version'
    @((Invoke-ListAndMove $script:w).removed).Count | Should Be 1
  }

  It 'knows the shipped versions of the scripts and LICENSE by their hashes' {
    Copy-Item -LiteralPath (Join-Path $scripts 'install-shortcuts.ps1') (In-Copy 'install-shortcuts.ps1')
    Copy-Item -LiteralPath (Join-Path (Split-Path -Parent (Split-Path -Parent $scripts)) 'LICENSE') (In-Copy 'LICENSE')
    @((Invoke-ListAndMove $script:w).removed).Count | Should Be 1
  }

  It 'leaves a read-only file' {
    [IO.File]::SetAttributes((In-Copy 'data\icudtl.dat'), [IO.FileAttributes]::ReadOnly)
    $a = Invoke-ListAndMove $script:w
    Get-Why $a $script:d | Should Be 'readonly'
    Test-Path -LiteralPath (In-Copy 'data\icudtl.dat') | Should Be $true
    Test-Path -LiteralPath (In-Copy 'noted.exe') | Should Be $false
    [IO.File]::SetAttributes((In-Copy 'data\icudtl.dat'), [IO.FileAttributes]::Normal)
  }

  It 'leaves the whole copy when a program in it is read-only' {
    [IO.File]::SetAttributes((In-Copy 'flutter_windows.dll'), [IO.FileAttributes]::ReadOnly)
    $before = Get-Snapshot $script:d
    Get-Why (Invoke-ListAndMove $script:w) $script:d | Should Be 'readonly'
    Get-Snapshot $script:d | Should Be $before
    [IO.File]::SetAttributes((In-Copy 'flutter_windows.dll'), [IO.FileAttributes]::Normal)
  }

  It 'leaves the whole copy when it has a link in it, and does not follow it' {
    $away = Join-Path $script:w.Root 'away'
    New-File (Join-Path $away 'app.so') 'not in the copy'
    New-DirectoryLink (In-Copy 'data\flutter_assets\linked') $away
    $a = Invoke-ListAndMove $script:w
    Get-Why $a $script:d | Should Be 'link'
    Test-Path -LiteralPath (In-Copy 'noted.exe') | Should Be $true
    Test-Path -LiteralPath (In-Copy 'data\app.so') | Should Be $true
    [IO.File]::ReadAllText((Join-Path $away 'app.so')) | Should Be 'not in the copy'
    [IO.Directory]::Delete((In-Copy 'data\flutter_assets\linked'))
  }

  foreach ($case in 'noted.exe', 'noted_mcp.exe', 'flutter_windows.dll', 'data\flutter_assets\some.dll') {
    It "leaves the whole copy while $case is in use" {
      if (-not (Test-Path -LiteralPath (In-Copy $case))) { New-File (In-Copy $case) }
      $token = (Invoke-OldList $script:w.Roots).token
      $before = Get-Snapshot $script:d
      $script:held = New-Object IO.FileStream((In-Copy $case), [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
      if ($case -eq 'noted.exe') {
        # A running copy shares its image for reading and deleting.
        $script:held.Dispose()
        $script:held = New-Object IO.FileStream((In-Copy $case), [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]'Read, Delete'))
      }
      $a = Invoke-OldMove $script:w.Roots $token
      $script:held.Dispose()
      Get-Why $a $script:d | Should Be 'open'
      Get-Snapshot $script:d | Should Be $before
    }
  }

  It 'removes what a copy is found by last: the assets, flutter_windows.dll, then noted.exe' {
    Set-Item function:global:Remove-OldHoldReal (Get-Item function:Remove-OldHold).ScriptBlock
    $global:OldTestOrder = New-Object Collections.ArrayList
    function global:Remove-OldHold($Hold) { [void]$global:OldTestOrder.Add($Hold.Name); Remove-OldHoldReal $Hold }
    [void](Invoke-ListAndMove $script:w)
    $order = @($global:OldTestOrder)
    $order[-1] | Should Be 'noted.exe'
    $order[-2] | Should Be 'flutter_windows.dll'
    (@($order[-5..-3] | Sort-Object) -join ',') | Should Be 'AssetManifest.bin,check.svg,MaterialIcons-Regular.otf'
  }

  foreach ($at in 'app.so', 'check.svg', 'flutter_windows.dll', 'noted.exe') {
    It "finds a copy stopped at $at again, and a rerun finishes it" {
      Set-Item function:global:Remove-OldHoldReal (Get-Item function:Remove-OldHold).ScriptBlock
      $global:OldTestStop = $at
      function global:Remove-OldHold($Hold) { if ($Hold.Name -eq $global:OldTestStop) { return 1 }; Remove-OldHoldReal $Hold }
      $a = Invoke-ListAndMove $script:w
      Get-Why $a $script:d | Should Be 'failed'
      @((Invoke-OldList $script:w.Roots).copies).Count | Should Be 1
      $global:OldTestStop = ''
      $b = Invoke-ListAndMove $script:w
      @($b.removed).Count | Should Be 1
      Test-Path -LiteralPath $script:d | Should Be $false
    }
  }

  # How a config may spell D\noted_mcp.exe.
  $forms = 'as it is', 'escaped for JSON', 'with the other slash', 'with escaped slashes', 'in other letter case', 'with a \u escape'
  foreach ($i in 0, 1) {
    foreach ($form in $forms) {
      It "keeps a copy whose server config $($i + 1) names $form" {
        $path = (In-Copy 'noted_mcp.exe')
        $written = switch ($form) {
          'as it is' { $path }
          'escaped for JSON' { $path.Replace('\', '\\') }
          'with the other slash' { $path.Replace('\', '/') }
          'with escaped slashes' { $path.Replace('\', '/').Replace('/', '\/') }
          'in other letter case' { $path.ToUpperInvariant() }
          default { $path.Replace('\', '\\').Replace('noted_mcp', '\u006eoted_mcp') }
        }
        New-File $script:w.Configs[$i] ('{"token":"SECRET-MARK","command":"' + $written + '"}')
        $before = Get-Snapshot $script:d
        $a = Invoke-ListAndMove $script:w
        Get-Why $a $script:d | Should Be 'opened'
        Get-Snapshot $script:d | Should Be $before
        (ConvertTo-Json -InputObject $a -Depth 5) | Should Not Match 'SECRET-MARK'
      }
    }

    It "keeps a copy while config $($i + 1) is there and can't be read" {
      New-File $script:w.Configs[$i] '{}'
      $token = (Invoke-OldList $script:w.Roots).token
      $before = Get-Snapshot $script:d
      $script:held = New-Object IO.FileStream($script:w.Configs[$i], [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::None)
      Test-OldRegistered $script:d $script:w.Roots | Should Be $true
      $a = Invoke-OldMove $script:w.Roots $token
      ConvertTo-Json -InputObject $a -Depth 5 -Compress | Should Match '"why":"opened"'
      Get-Why $a $script:d | Should Be 'opened'
      Get-Snapshot $script:d | Should Be $before
    }
  }

  It 'removes a copy when the configs name other servers, or are not there' {
    New-File $script:w.Configs[0] ('{"command":"' + (Join-Path (Join-Path $script:w.P 'Noted-2') 'noted_mcp.exe') + '"}')
    @((Invoke-ListAndMove $script:w).removed).Count | Should Be 1
  }

  It 'does nothing when the list is no longer the one with that token' {
    $token = (Invoke-OldList $script:w.Roots).token
    [void](New-Copy $script:w 'Noted-2')
    $before = Get-Snapshot $script:w.Root
    $a = Invoke-OldMove $script:w.Roots $token
    $a.result | Should Be 'changed'
    Get-Snapshot $script:w.Root | Should Be $before
  }

  foreach ($i in 0, 1) {
    It "does nothing while setup mutex $($i + 1) is held" {
      $token = (Invoke-OldList $script:w.Roots).token
      $before = Get-Snapshot $script:w.Root
      $script:held = New-Object Threading.Mutex($false, $script:w.Mutexes[$i])
      (Invoke-OldMove $script:w.Roots $token).result | Should Be 'busy'
      Get-Snapshot $script:w.Root | Should Be $before
    }
  }

  It 'holds both setup mutexes while it works, and lets them go' {
    Set-Item function:global:Remove-OldHoldReal (Get-Item function:Remove-OldHold).ScriptBlock
    $global:OldTestMutexes = $script:w.Mutexes
    $global:OldTestSeen = @()
    function global:Remove-OldHold($Hold) {
      foreach ($name in $global:OldTestMutexes) {
        $new = $false
        (New-Object Threading.Mutex($false, $name, [ref]$new)).Dispose()
        $global:OldTestSeen += $new
      }
      Remove-OldHoldReal $Hold
    }
    (Invoke-ListAndMove $script:w).result | Should Be 'done'
    @($global:OldTestSeen | Where-Object { $_ }).Count | Should Be 0
    $global:OldTestSeen.Count | Should BeGreaterThan 0
    $new = $false
    (New-Object Threading.Mutex($false, $script:w.Mutexes[0], [ref]$new)).Dispose()
    $new | Should Be $true
  }

  It 'changes nothing, shortcuts included, when Add-Type is not allowed' {
    New-Link $script:w (Join-Path $script:w.Desktop 'Noted.lnk') (Join-Path $script:d 'noted.exe')
    $token = (Invoke-OldList $script:w.Roots).token
    $before = Get-Snapshot $script:w.Root
    function global:Initialize-OldNative { throw 'no Add-Type' }
    (Invoke-OldMove $script:w.Roots $token).result | Should Be 'failed'
    Get-Snapshot $script:w.Root | Should Be $before
  }
}

Describe 'shortcuts' {
  BeforeEach {
    Import-OldCopies; $script:w = New-World; $script:d = New-Copy $script:w
    $script:old = Join-Path $script:d 'noted.exe'
    $script:new = Join-Path $script:w.A 'noted.exe'
  }
  AfterEach { Remove-World $script:w; Remove-OldCopiesFunctions }

  function Get-Opens { @((Invoke-OldList $script:w.Roots).opens) }

  It 'finds them on the Desktop, in the Start menu, Startup and the taskbar, and moves them' {
    $links = @(
      @((Join-Path $script:w.Desktop 'One.lnk'), 'desktop'),
      @((Join-Path (Join-Path $script:w.Programs 'Sub') 'Two.lnk'), 'startmenu'),
      @((Join-Path (Join-Path $script:w.Programs 'Startup') 'Three.lnk'), 'startup'),
      @((Join-Path $script:w.Taskbar 'Four.lnk'), 'taskbar'))
    foreach ($l in $links) { New-Link $script:w $l[0] $script:old '--a "b c"' }
    $opens = Get-Opens
    (@($opens | ForEach-Object { "$($_.name):$($_.where)" } | Sort-Object) -join ' ') | Should Be 'Four:taskbar One:desktop Three:startup Two:startmenu'
    $a = Invoke-ListAndMove $script:w
    @($a.moved).Count | Should Be 4
    foreach ($l in $links) {
      $s = Read-Link $l[0]
      $s.Target | Should Be $script:new
      $s.WorkingDirectory | Should Be $script:w.A
      $s.Icon | Should Be "$($script:new),0"
      $s.Arguments | Should Be '--a "b c"'
    }
    @($a.removed).Count | Should Be 1
  }

  It 'does not look into subfolders of the Desktop or the taskbar folder, or through a link' {
    New-Link $script:w (Join-Path (Join-Path $script:w.Desktop 'Sub') 'a.lnk') $script:old
    New-Link $script:w (Join-Path (Join-Path $script:w.Taskbar 'Sub') 'b.lnk') $script:old
    $away = Join-Path $script:w.Root 'away'
    New-Link $script:w (Join-Path $away 'c.lnk') $script:old
    New-DirectoryLink (Join-Path $script:w.Programs 'linked') $away
    @(Get-Opens).Count | Should Be 0
  }

  It 'leaves another program''s noted.exe, A''s own and other names alone' {
    $other = Join-Path (Join-Path $script:w.Root 'other') 'noted.exe'
    New-Image $other
    New-Link $script:w (Join-Path $script:w.Desktop 'other.lnk') $other
    New-Link $script:w (Join-Path $script:w.Desktop 'own.lnk') $script:new
    New-Link $script:w (Join-Path $script:w.Desktop 'name.lnk') (Join-Path $script:d 'noted_mcp.exe')
    @(Get-Opens).Count | Should Be 0
  }

  It 'lists what opens a copy known only by data\flutter_assets, and moves it' {
    [IO.File]::Delete((Join-Path $script:d 'flutter_windows.dll'))
    New-Link $script:w (Join-Path $script:w.Desktop 'Noted.lnk') $script:old
    Set-Class $script:w 'Noted.Page\shell\open\command' ('"' + $script:old + '" "%1"')
    @(Get-Opens).Count | Should Be 2
    $a = Invoke-ListAndMove $script:w
    @($a.moved).Count | Should Be 2
    @($a.removed).Count | Should Be 1
  }

  It 'lists one whose noted.exe is gone, and one into a build elsewhere, which stays' {
    $build = Join-Path $script:w.Root 'build'
    New-Image (Join-Path $build 'noted.exe')
    New-File (Join-Path $build 'flutter_windows.dll')
    New-Link $script:w (Join-Path $script:w.Desktop 'build.lnk') (Join-Path $build 'noted.exe')
    New-Link $script:w (Join-Path $script:w.Desktop 'gone.lnk') (Join-Path (Join-Path $script:w.Root 'gone') 'noted.exe')
    (@(Get-Opens | ForEach-Object { $_.name }) -join ',') | Should Be 'build,gone'
    @((Invoke-ListAndMove $script:w).moved).Count | Should Be 2
    Test-Path -LiteralPath (Join-Path $build 'noted.exe') | Should Be $true
  }

  It 'names one that cannot be read, and leaves it' {
    $lnk = Join-Path $script:w.Desktop 'bad.lnk'
    New-File $lnk 'not json'
    $a = Invoke-ListAndMove $script:w
    Get-Why $a $lnk | Should Be 'failed'
    [IO.File]::ReadAllText($lnk) | Should Be 'not json'
  }

  It 'keeps a copy that a shortcut still opens, and names both' {
    $lnk = Join-Path $script:w.Desktop 'Noted.lnk'
    New-Link $script:w $lnk $script:old
    function global:Set-OldShortcutTarget([string]$Lnk, [string]$Exe) { throw 'read-only' }
    $a = Invoke-ListAndMove $script:w
    Get-Why $a $lnk | Should Be 'failed'
    Get-Why $a $script:d | Should Be 'opened'
    Test-Path -LiteralPath $script:old | Should Be $true
  }
}

Describe 'file associations' {
  BeforeEach {
    Import-OldCopies; $script:w = New-World; $script:d = New-Copy $script:w
    $script:old = Join-Path $script:d 'noted.exe'
    $script:new = Join-Path $script:w.A 'noted.exe'
    $script:verb = 'SystemFileAssociations\.json\shell\Noted.OpenBinder'
  }
  AfterEach { Remove-World $script:w; Remove-OldCopiesFunctions }

  foreach ($case in @(
      @{ n = 'Noted.Page'; command = 'Noted.Page\shell\open\command'; icon = 'Noted.Page\DefaultIcon'; value = ''; name = '.canvas pages' },
      @{ n = 'Applications\noted.exe'; command = 'Applications\noted.exe\shell\open\command'; icon = 'Applications\noted.exe\DefaultIcon'; value = ''; name = 'Open with' },
      @{ n = 'the binder verb'; command = 'SystemFileAssociations\.json\shell\Noted.OpenBinder\command'; icon = 'SystemFileAssociations\.json\shell\Noted.OpenBinder'; value = 'Icon'; name = 'Open in Noted (binders)' })) {
    It "rewrites the command and icon of $($case.n)" {
      Set-Class $script:w $case.command ('"' + $script:old + '" "%1"')
      Set-Class $script:w $case.icon "$($script:old),0" $case.value
      $o = @((Invoke-OldList $script:w.Roots).opens)
      "$($o[0].kind)|$($o[0].name)|$($o[0].where)|$($o[0].target)" | Should Be "association|$($case.name)||$($script:old)"
      $a = Invoke-ListAndMove $script:w
      @($a.moved).Count | Should Be 1
      @($a.removed).Count | Should Be 1
      Get-Class $script:w $case.command | Should Be ('"' + $script:new + '" "%1"')
      Get-Class $script:w $case.icon $case.value | Should Be "$($script:new),0"
    }
  }

  It 'makes no value that was not there, and leaves who opens .canvas alone' {
    Set-Class $script:w 'Noted.Page\shell\open\command' ('"' + $script:old + '" "%1"')
    Set-Class $script:w '.canvas' 'Other.App'
    [void](Invoke-ListAndMove $script:w)
    Get-Class $script:w 'Noted.Page\DefaultIcon' | Should BeNullOrEmpty
    Get-Class $script:w 'Applications\noted.exe\shell\open\command' | Should BeNullOrEmpty
    Get-Class $script:w '.canvas' | Should Be 'Other.App'
  }

  It 'leaves a command that opens A, or another program''s noted.exe' {
    $other = Join-Path (Join-Path $script:w.Root 'other') 'noted.exe'
    New-Image $other
    Set-Class $script:w 'Noted.Page\shell\open\command' ('"' + $script:new + '" "%1"')
    Set-Class $script:w 'Applications\noted.exe\shell\open\command' ('"' + $other + '" "%1"')
    @((Invoke-OldList $script:w.Roots).opens).Count | Should Be 0
  }

  It 'reads a command without quotes' {
    $c = Split-OldCommand 'C:\a b\noted.exe %1'
    $c.Program | Should Be 'C:\a b\noted.exe'
    $c.Rest | Should Be ' %1'
    Split-OldCommand '' | Should BeNullOrEmpty
  }
}

Describe 'server versions' {
  BeforeEach { Import-OldCopies }
  AfterEach { Remove-OldCopiesFunctions }

  foreach ($case in @(@('0.1.0', '0.2.0', -1), @('0.10.0', '0.9.0', 1), @('1.0.0', '1.0.0+5', 0), @('1.0.0-beta', '1.0.0', -1),
      @('1.0.0', '1.0.0-beta', 1), @('1.0.0-b', '1.0.0-a', 1), @('2.0.0', '2.0.0', 0),
      # Semver's own order of pre-releases, and its edges.
      @('1.0.0-beta.10', '1.0.0-beta.2', 1), @('1.0.0-beta.2', '1.0.0-beta.10', -1), @('1.0.0-beta.2', '1.0.0-beta.2', 0),
      @('1.0.0-alpha', '1.0.0-alpha.1', -1), @('1.0.0-alpha.1', '1.0.0-alpha.beta', -1), @('1.0.0-alpha.beta', '1.0.0-beta', -1),
      @('1.0.0-beta.11', '1.0.0-rc.1', -1), @('1.0.0-10', '1.0.0-9', 1), @('1.0.0-99', '1.0.0--', -1),
      @('1.0.0-a-b.1', '1.0.0-a.1', 1), @('1.0.0-Beta', '1.0.0-alpha', -1), @('1.0.0-rc.1+9', '1.0.0-rc.1+10', 0),
      @('1.0.0-b.100000000000000000000000000000000', '1.0.0-b.99999999999999999999999999999999', 1),
      @('100000000000000000000000000000000.0.0', '99999999999999999999999999999999.0.0', 1))) {
    It "compares $($case[0]) with $($case[1])" {
      Compare-McpVersion $case[0] $case[1] | Should Be $case[2]
    }
  }

  It '-RefreshServer says none, and makes nothing, without an installed server' {
    $script:w = New-World
    (Invoke-OldRefresh $script:w.Roots).result | Should Be 'none'
    Test-Path -LiteralPath (Join-Path $script:w.Local 'Noted') | Should Be $false
    Remove-World $script:w
  }
}

Describe '-RefreshServer with an installed server' {
  BeforeEach {
    Import-OldCopies; $script:w = New-World; $script:procs = @()
    $script:dir = Join-Path (Join-Path $script:w.Local 'Noted') 'mcp'
    $script:stable = Join-Path $script:dir 'noted_mcp.exe'
    New-Server (Join-Path $script:w.A 'noted_mcp.exe') '0.2.0' 'new'
    New-File (Join-Path $script:w.A 'noted_mcp.version') '0.2.0'
  }
  AfterEach {
    foreach ($p in @($script:procs)) { Stop-ScratchExe $p }
    Remove-World $script:w; Remove-OldCopiesFunctions
  }

  function Get-Result { (Invoke-OldRefresh $script:w.Roots).result }
  function Test-Same([string]$A, [string]$B) { (Get-FileHash -LiteralPath $A).Hash -eq (Get-FileHash -LiteralPath $B).Hash }

  It 'replaces an older one, also while a session runs it' -Skip:(-not $script:onWindows) {
    New-FakeMcpServer $script:stable '0.1.0' 'old'
    $script:procs += Start-ScratchExe $script:stable
    Get-Result | Should Be 'updated'
    Test-Same $script:stable (Join-Path $script:w.A 'noted_mcp.exe') | Should Be $true
    $script:procs[0].HasExited | Should Be $false
  }

  foreach ($case in @(
      @{ n = 'the same version'; version = '0.2.0'; mode = 'answer'; result = 'current' },
      @{ n = 'a newer version'; version = '0.3.0'; mode = 'answer'; result = 'current' },
      @{ n = 'a server that does not answer'; version = '0.1.0'; mode = 'silent'; result = 'left' },
      @{ n = 'another program in its place'; version = '0.1.0'; mode = 'wrongName'; result = 'left' })) {
    It "leaves $($case.n)" {
      New-Server $script:stable $case.version 'installed' $case.mode
      $before = (Get-FileHash -LiteralPath $script:stable).Hash
      Get-Result | Should Be $case.result
      (Get-FileHash -LiteralPath $script:stable).Hash | Should Be $before
      @(Get-ChildItem -LiteralPath $script:dir -Force).Count | Should Be 1
    }
  }

  # What a stopped install leaves: the copy under its aside name, and no other.
  function New-Aside([string]$Version, [string]$Mode = 'answer') {
    $script:aside = Join-Path $script:dir ('noted_mcp.old-' + ('0' * 32) + '.exe')
    New-Server $script:aside $Version 'old' $Mode
  }

  It 'puts a copy back that only its aside is left of, and replaces it when it is older' {
    New-Aside '0.1.0'
    Get-Result | Should Be 'updated'
    Test-Same $script:stable (Join-Path $script:w.A 'noted_mcp.exe') | Should Be $true
    (@(Get-ChildItem -LiteralPath $script:dir -Force | ForEach-Object { $_.Name }) -join ',') | Should Be 'noted_mcp.exe'
  }

  foreach ($version in '0.2.0', '0.3.0') {
    It "puts a copy of version $version back from its aside, and leaves it" {
      New-Aside $version
      $before = (Get-FileHash -LiteralPath $script:aside).Hash
      Get-Result | Should Be 'current'
      (Get-FileHash -LiteralPath $script:stable).Hash | Should Be $before
      Test-Path -LiteralPath $script:aside | Should Be $false
    }
  }

  foreach ($mode in 'silent', 'wrongName') {
    It "says none for an aside that is no server ($mode), which stays, and installs nothing" {
      New-Aside '0.1.0' $mode
      $before = Get-Snapshot $script:dir
      Get-Result | Should Be 'none'
      Get-Snapshot $script:dir | Should Be $before
    }
  }

  It 'puts the copy back also when A has no version beside its server, and says failed' {
    [IO.File]::Delete((Join-Path $script:w.A 'noted_mcp.version'))
    New-Aside '0.1.0'
    $before = (Get-FileHash -LiteralPath $script:aside).Hash
    Get-Result | Should Be 'failed'
    (Get-FileHash -LiteralPath $script:stable).Hash | Should Be $before
  }

  It 'says none, and changes nothing, for a folder with other files only' {
    New-File (Join-Path $script:dir 'noted_mcp.old-mine.exe') 'mine'
    $before = Get-Snapshot $script:dir
    Get-Result | Should Be 'none'
    Get-Snapshot $script:dir | Should Be $before
  }

  It 'makes no folder when asked to upgrade a server that was never installed' {
    $status = @{}
    Install-McpServer (Join-Path $script:w.A 'noted_mcp.exe') $script:w.Local -ExpectVersion '0.2.0' -Status $status -UpgradeOnly 6>$null | Should BeNullOrEmpty
    $status.Result | Should Be 'none'
    Test-Path -LiteralPath (Join-Path $script:w.Local 'Noted') | Should Be $false
  }

  It 'says failed when A''s server is not the version beside it, and keeps the old one' {
    New-Server $script:stable '0.1.0' 'old'
    [IO.File]::WriteAllText((Join-Path $script:w.A 'noted_mcp.version'), '0.4.0')
    $before = (Get-FileHash -LiteralPath $script:stable).Hash
    Get-Result | Should Be 'failed'
    (Get-FileHash -LiteralPath $script:stable).Hash | Should Be $before
  }
}

Describe 'the script as the app runs it' {
  It 'writes one JSON object and nothing else, and moves with its token' -Skip:(-not $script:onWindows) {
    Import-OldCopies
    $w = New-World
    try {
      $d = New-Copy $w
      # A copy of the script and its library in A, as installed.
      foreach ($n in 'old-copies.ps1', 'mcp-install.ps1') { Copy-Item -LiteralPath (Join-Path $scripts $n) (Join-Path $w.A $n) }
      $lnk = Join-Path $w.Desktop 'Noted.lnk'
      New-ScratchShortcut $lnk (Join-Path $d 'noted.exe')
      $roots = @('-LocalAppData', $w.Local, '-Desktop', $w.Desktop, '-Programs', $w.Programs, '-Taskbar', $w.Taskbar, '-ClassesKey', $w.ClassesKey, '-SetupMutex', $w.Mutexes[0], '-ClientConfig', $w.Configs[0])
      $script = Join-Path $w.A 'old-copies.ps1'
      $out = @(Invoke-ScratchPowerShell $script (@('-List') + $roots) $w.Root) -join "`n"
      $out.Substring(0, 1) | Should Be '{'
      $list = $out | ConvertFrom-Json
      @($list.copies).Count | Should Be 1
      $out = @(Invoke-ScratchPowerShell $script (@('-Move', '-Token', $list.token) + $roots) $w.Root) -join "`n"
      $answer = $out | ConvertFrom-Json
      $answer.result | Should Be 'done'
      @($answer.moved).Count | Should Be 1
      @($answer.removed).Count | Should Be 1
      (Get-ScratchShortcut $lnk).Target | Should Be (Join-Path $w.A 'noted.exe')
      $out = @(Invoke-ScratchPowerShell $script (@('-RefreshServer') + $roots) $w.Root) -join "`n"
      $out | Should Be '{"result":"none"}'
    } finally { Remove-World $w; Remove-OldCopiesFunctions }
  }
}

Describe 'the real targets' {
  It 'were not touched by this suite' -Skip:(-not $script:onWindows) {
    Assert-RealTargetsUntouched $script:realBefore
  }
}
