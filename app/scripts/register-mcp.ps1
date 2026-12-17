# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Registers Noted's MCP server with Claude Code and sets it in the
  configuration of the Claude desktop app.

.DESCRIPTION
  Finds noted_mcp.exe (next to this script in the release folder, or in
  the repository's release build), copies it to %LOCALAPPDATA%\Noted\mcp (so a
  running chat holds the copy, not the release folder; an older copy is
  replaced even while a chat runs it: the running file is renamed aside and
  deleted by a later install once nothing runs it; the new copy must answer
  as the Noted server before anything is renamed, else the old copy is kept,
  with a message, and is registered only if it answers as the expected
  version; otherwise nothing is registered), adds the copy to Claude Code with
  `claude mcp add` (user scope, so every project sees it; an earlier
  registration with the same name is replaced), and sets mcpServers.<Name> in
  Claude desktop's claude_desktop_config.json, the file the app reads: for the
  packaged (Store) app its copy under %LOCALAPPDATA%\Packages\Claude_*\
  LocalCache\Roaming\Claude, else %APPDATA%\Claude. Only that entry changes (the
  file's text is edited, not re-serialized; no BOM; written to a temp file and
  swapped in; the displaced bytes are kept beside the file when another
  program saved meanwhile). It refuses, leaving the file as it is and printing
  the entry, when the file is not a JSON object, mcpServers is not an object,
  the file changed meanwhile, or it is held open. See docs/mcp.md.

  The registration holds no secret. To let a chat read a Privileged page or
  use an AI box, give it a code made in Noted (in the AI box, or in the page
  or binder settings); the chat passes the code on each call.

.PARAMETER Exe
  The path of noted_mcp.exe, if not found automatically.

.PARAMETER Name
  The server's name in Claude (default: noted).

.PARAMETER Scope
  Claude Code scope: user (default), local or project.

.PARAMETER NoCopy
  Register the exe where it is, without copying it (0133). It is registered
  only after it answers as the Noted server with the expected version (the
  noted_mcp.version beside it, else, for an exe this script found, the
  version in packages\noted_mcp\pubspec.yaml).

.PARAMETER PrintOnly
  Only print the Claude desktop entry, with the exe where it is; change
  nothing (no copy, no Claude Code, no Claude desktop file).

.PARAMETER SkipCode
  Don't register with Claude Code.

.PARAMETER SkipDesktop
  Don't write Claude desktop's configuration; print the entry.

.PARAMETER DesktopConfig
  Write this file instead of the one found.

.PARAMETER AppData
  The %APPDATA% to use (default: the environment's).

.PARAMETER LocalAppData
  The %LOCALAPPDATA% to use (default: the environment's). The MCP copy goes
  here, and the packaged Claude desktop's config is looked for here.

.PARAMETER ClaudeCommand
  The Claude Code command to run (default: claude).

.PARAMETER ClaudeConfigDir
  Claude Code's configuration folder (its CLAUDE_CONFIG_DIR, which holds
  .claude.json and so the MCP list) for this run; default: the environment's,
  else Claude Code's own.

.PARAMETER CheckInstalled
  Only check the installed server, change nothing: %LOCALAPPDATA%\Noted\mcp\
  noted_mcp.exe must exist and answer as the Noted server (started with an
  empty folder as every data folder, so nothing real is read), with the
  version -Expect when given, and, when -Package exists, be the same file
  (SHA-256) as it. Prints what it found; exits 1 on any mismatch.

.PARAMETER Expect
  With -CheckInstalled: the server version the installed copy must report.
  Otherwise: the version the exe to register must report when no
  noted_mcp.version is beside it (default: the version in the repository's
  packages\noted_mcp\pubspec.yaml); with neither, nothing is registered.

.PARAMETER Package
  With -CheckInstalled: the noted_mcp.exe of the built package (default:
  ..\build\package\Noted\noted_mcp.exe, beside this script's folder).

  Every path the script changes can be passed, so a test can aim all of them
  at a scratch folder: -AppData, -LocalAppData, -DesktopConfig,
  -ClaudeConfigDir and -ClaudeCommand. Unknown arguments are refused.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File register-mcp.ps1
#>
[CmdletBinding()]
param(
  [string]$Exe,
  [ValidatePattern('^[A-Za-z0-9_-]+$')][string]$Name = 'noted',
  [ValidateSet('user', 'local', 'project')][string]$Scope = 'user',
  [switch]$NoCopy,
  [switch]$PrintOnly,
  [switch]$SkipCode,
  [switch]$SkipDesktop,
  [string]$DesktopConfig,
  [string]$AppData = $env:APPDATA,
  [string]$LocalAppData = $env:LOCALAPPDATA,
  [string]$ClaudeCommand = 'claude',
  [string]$ClaudeConfigDir,
  [switch]$CheckInstalled,
  [string]$Expect,
  [string]$Package,
  # Tests only: the answer of the Windows packaged-process check to use, and
  # how long to wait for another install's lock.
  [Parameter(DontShow)][int]$PackageApiResult = -1,
  [Parameter(DontShow)][int]$InstallLockWait = 60
)

$ErrorActionPreference = 'Stop'

# The installer functions live in mcp-install.ps1, shipped beside this script.
$mcpInstall = Join-Path $PSScriptRoot 'mcp-install.ps1'
if (-not (Test-Path -LiteralPath $mcpInstall)) {
  throw "mcp-install.ps1 is missing beside this script: unzip the whole package. Nothing was changed."
}
. $mcpInstall

# --- Claude desktop's config file ---------------------------------------
# The entry is added by editing the file's text, not by a JSON round trip:
# Windows PowerShell 5.1's ConvertTo-Json would flatten nesting past -Depth,
# unwrap one-element arrays, escape non-ASCII and change the layout of every
# other server in the file.

function New-JsonSerializer {
  Add-Type -AssemblyName System.Web.Extensions
  $s = New-Object System.Web.Script.Serialization.JavaScriptSerializer
  $s.MaxJsonLength = [int]::MaxValue
  $s.RecursionLimit = 1000
  , $s
}

function ConvertTo-JsonString([string]$Value) {
  $sb = New-Object Text.StringBuilder
  [void]$sb.Append('"')
  foreach ($c in $Value.ToCharArray()) {
    switch ($c) {
      '"' { [void]$sb.Append('\"') }
      '\' { [void]$sb.Append('\\') }
      default {
        if ([int]$c -lt 32) { [void]$sb.Append(('\u{0:x4}' -f [int]$c)) } else { [void]$sb.Append($c) }
      }
    }
  }
  [void]$sb.Append('"')
  $sb.ToString()
}

function Skip-JsonWs([string]$t, [int]$i) {
  while ($i -lt $t.Length -and " `t`r`n".IndexOf($t[$i]) -ge 0) { $i++ }
  $i
}

# $i is at the opening quote; returns the index after the closing one.
function Skip-JsonString([string]$t, [int]$i) {
  $j = $i + 1
  while ($j -lt $t.Length) {
    if ($t[$j] -ceq '\') { $j += 2 }
    elseif ($t[$j] -ceq '"') { return $j + 1 }
    else { $j++ }
  }
  throw 'unterminated string'
}

# Returns the index after the value starting at $i.
function Skip-JsonValue([string]$t, [int]$i) {
  $c = $t[$i]
  if ($c -ceq '"') { return (Skip-JsonString $t $i) }
  $j = $i
  if ($c -ceq '{' -or $c -ceq '[') {
    $depth = 0
    while ($j -lt $t.Length) {
      $c = $t[$j]
      if ($c -ceq '"') { $j = Skip-JsonString $t $j; continue }
      if ($c -ceq '{' -or $c -ceq '[') { $depth++ }
      elseif ($c -ceq '}' -or $c -ceq ']') { $depth--; if ($depth -eq 0) { return $j + 1 } }
      $j++
    }
    throw 'unterminated value'
  }
  while ($j -lt $t.Length -and ",}] `t`r`n".IndexOf($t[$j]) -lt 0) { $j++ }
  $j
}

# The members of the object whose '{' is at $open: Key, Start (of the key),
# ValStart and ValEnd (exclusive), plus Close (the index of '}').
function Get-JsonMembers([string]$t, [int]$open) {
  $members = New-Object Collections.ArrayList
  $ser = New-JsonSerializer
  $i = Skip-JsonWs $t ($open + 1)
  if ($t[$i] -ceq '}') { return @{ Members = $members; Close = $i } }
  while ($true) {
    if ($t[$i] -cne '"') { throw 'expected a key' }
    $ks = $i
    $ke = Skip-JsonString $t $i
    $key = $ser.DeserializeObject($t.Substring($ks, $ke - $ks))
    $i = Skip-JsonWs $t $ke
    if ($t[$i] -cne ':') { throw 'expected a colon' }
    $i = Skip-JsonWs $t ($i + 1)
    $ve = Skip-JsonValue $t $i
    [void]$members.Add(@{ Key = $key; Start = $ks; ValStart = $i; ValEnd = $ve })
    $i = Skip-JsonWs $t $ve
    if ($t[$i] -ceq ',') { $i = Skip-JsonWs $t ($i + 1); continue }
    if ($t[$i] -ceq '}') { break }
    throw 'expected a comma or a closing brace'
  }
  @{ Members = $members; Close = $i }
}

function Get-LineStart([string]$t, [int]$pos) {
  if ($pos -le 0) { return 0 }
  $t.LastIndexOf([char]10, $pos - 1) + 1
}

# Adds `"key": value` as the last member of the object at $open.
function Add-JsonMember([string]$t, [int]$open, $info, [string]$member, [string]$nl) {
  $ls = Get-LineStart $t $open
  $base = [regex]::Match($t.Substring($ls), '^[ \t]*').Value
  if ($info.Members.Count -eq 0) {
    return $t.Substring(0, $open + 1) + $nl + $base + '  ' + $member + $nl + $base + $t.Substring($info.Close)
  }
  $last = $info.Members[$info.Members.Count - 1]
  $lls = Get-LineStart $t $last.Start
  $prefix = $t.Substring($lls, $last.Start - $lls)
  if ($prefix -match '^[ \t]*$') {
    return $t.Insert($last.ValEnd, ',' + $nl + $prefix + $member)
  }
  $t.Insert($last.ValEnd, ', ' + $member)
}

# Returns $Text with mcpServers.<Name> set to the entry for $Exe, every other
# byte of the text as it was. Throws when the text is not a JSON object, or
# mcpServers is not one. $Text may be empty (a new file).
function Set-McpServerEntry([string]$Text, [string]$Name, [string]$Exe) {
  $nl = if ($Text.Contains("`r`n")) { "`r`n" } else { "`n" }
  $entry = '{ "command": ' + (ConvertTo-JsonString $Exe) + ', "args": [] }'
  $member = (ConvertTo-JsonString $Name) + ': ' + $entry
  $root = Skip-JsonWs $Text 0
  if ($root -ge $Text.Length) {
    return '{' + $nl + '  "mcpServers": {' + $nl + '    ' + $member + $nl + '  }' + $nl + '}' + $nl
  }
  $ser = New-JsonSerializer
  try { $before = $ser.DeserializeObject($Text) } catch { throw 'it is not valid JSON' }
  if ($before -isnot [Collections.IDictionary]) { throw 'its top level is not a JSON object' }
  $info = Get-JsonMembers $Text $root
  $servers = $null
  foreach ($m in $info.Members) { if ($m.Key -ceq 'mcpServers') { $servers = $m } }
  if (-not $servers) {
    $new = Add-JsonMember $Text $root $info ('"mcpServers": { ' + $member + ' }') $nl
  } else {
    if ($Text[$servers.ValStart] -cne '{') { throw '"mcpServers" in it is not a JSON object' }
    $sinfo = Get-JsonMembers $Text $servers.ValStart
    $same = $null
    foreach ($m in $sinfo.Members) { if ($m.Key -ceq $Name) { $same = $m } }
    if ($same) {
      $new = $Text.Substring(0, $same.ValStart) + $entry + $Text.Substring($same.ValEnd)
    } else {
      $new = Add-JsonMember $Text $servers.ValStart $sinfo $member $nl
    }
  }
  # Check: parsed again, everything except mcpServers.<Name> is as before.
  $after = $ser.DeserializeObject($new)
  if ($after['mcpServers'][$Name]['command'] -cne $Exe) { throw 'internal check failed: the entry is wrong' }
  [void]$after['mcpServers'].Remove($Name)
  if ($before.ContainsKey('mcpServers') -and ($before['mcpServers'] -is [Collections.IDictionary])) { [void]$before['mcpServers'].Remove($Name) }
  else { [void]$after.Remove('mcpServers') }
  if ($ser.Serialize($before) -cne $ser.Serialize($after)) { throw 'internal check failed: another key would change' }
  $new
}

# True in a packaged (MSIX) process, whose writes under AppData go to a
# private copy that no other program reads. $ApiResult is the answer of
# GetCurrentPackageFullName (15700, APPMODEL_ERROR_NO_PACKAGE, means not
# packaged); -1 asks Windows.
function Test-PackagedProcess([int]$ApiResult = -1) {
  try {
    if ($ApiResult -lt 0) {
      if (-not ('NotedPkgProbe' -as [type])) {
        Add-Type -TypeDefinition 'using System; using System.Text; using System.Runtime.InteropServices; public static class NotedPkgProbe { [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern int GetCurrentPackageFullName(ref int length, StringBuilder name); public static int Ask() { int n = 0; return GetCurrentPackageFullName(ref n, null); } }'
      }
      $ApiResult = [NotedPkgProbe]::Ask()
    }
    return $ApiResult -ne 15700
  } catch { return $false }
}

# Finds the file Claude desktop reads. Returns $null when Claude desktop is
# not installed for this user. Path, Kind (explicit, packaged, classic) and
# Other (the file of the other kind, if any).
#   * Packaged (Microsoft Store) install: Windows redirects the app's
#     %APPDATA%\Claude into the package, to <LocalAppData>\Packages\Claude_*\
#     LocalCache\Roaming\Claude, so Developer > Open App Config File opens
#     that copy and the app reads it; %APPDATA%\Claude is not used (it may not
#     exist). When the copy exists, it is the file.
#   * Classic install, or a packaged app that has not saved its own copy yet:
#     <AppData>\Claude.
function Get-DesktopConfigTarget([string]$AppData, [string]$LocalAppData, [string]$Override) {
  if ($Override) { return [pscustomobject]@{ Path = $Override; Kind = 'explicit'; Other = $null } }
  if (-not $AppData -or -not $LocalAppData) { throw 'APPDATA and LOCALAPPDATA are not set; pass -AppData and -LocalAppData.' }
  $file = 'claude_desktop_config.json'
  $real = Join-Path $AppData "Claude\$file"
  $pkg = @(Get-ChildItem -LiteralPath (Join-Path $LocalAppData 'Packages') -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue | Sort-Object Name) | Select-Object -First 1
  $packaged = if ($pkg) { Join-Path $pkg.FullName "LocalCache\Roaming\Claude\$file" } else { $null }
  if ($packaged -and (Test-Path -LiteralPath $packaged)) { return [pscustomobject]@{ Path = $packaged; Kind = 'packaged'; Other = $real } }
  if (Test-Path -LiteralPath $real) { return [pscustomobject]@{ Path = $real; Kind = 'classic'; Other = $packaged } }
  if ($packaged) { return [pscustomobject]@{ Path = $packaged; Kind = 'packaged'; Other = $real } }
  if ((Test-Path -LiteralPath (Join-Path $AppData 'Claude')) -or (Test-Path -LiteralPath (Join-Path $LocalAppData 'AnthropicClaude'))) {
    return [pscustomobject]@{ Path = $real; Kind = 'classic'; Other = $null }
  }
  $null
}

# True when the JSON file holds mcpServers.<Name>. Never prints the file.
function Test-McpEntry([string]$Path, [string]$Name) {
  try {
    if (-not (Test-Path -LiteralPath $Path)) { return $false }
    $o = (New-JsonSerializer).DeserializeObject([IO.File]::ReadAllText($Path))
    return ($o -is [Collections.IDictionary]) -and ($o['mcpServers'] -is [Collections.IDictionary]) -and $o['mcpServers'].ContainsKey($Name)
  } catch { return $false }
}

# Reads the file ($null when missing), without sharing problems with a
# running app that has it open.
function Read-ConfigBytes([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path)) { return $null }
  $fs = New-Object IO.FileStream($Path, 'Open', 'Read', ([IO.FileShare]'ReadWrite, Delete'))
  try {
    $ms = New-Object IO.MemoryStream
    $fs.CopyTo($ms)
    , $ms.ToArray()
  } finally { $fs.Dispose() }
}

# Puts the temp file $Tmp in place of the config at $Path. With $Displaced
# (when the config exists), the bytes it replaces are renamed to that name
# and kept; without, $Tmp is moved to the new $Path. A function of its own so
# a test can fail it at any point.
function Publish-ConfigBytes([string]$Tmp, [string]$Path, [string]$Displaced) {
  if ($Displaced) { [IO.File]::Replace($Tmp, $Path, $Displaced) }
  else { [IO.File]::Move($Tmp, $Path) }
}

# Sets mcpServers.<Name> in the desktop config at $Path (created if missing).
# The new text goes to a temp file beside it, which replaces the config in one
# step, after checking the config has not changed since it was read. The bytes
# it replaces are renamed to <config>.noted-<guid>.displaced and deleted only
# once they are seen to be the bytes that were read. A program that saved in
# the window between the check and the replace is therefore never lost: its
# save is kept in the .displaced file and merged (parsed and given the same
# entry) in a second round. A failed replace puts the old name back. Throws,
# naming every .displaced file left, when it cannot finish; says "was not
# changed" only when the config holds the bytes that were read and nothing is
# left beside it.
function Write-DesktopConfig([string]$Path, [string]$Name, [string]$Exe) {
  function Test-SameBytes($A, $B) {
    ($null -eq $A -and $null -eq $B) -or ($null -ne $A -and $null -ne $B -and [Linq.Enumerable]::SequenceEqual([byte[]]$A, [byte[]]$B))
  }
  # Publishes $NewBytes over the config, which must hold $Expect ($null: no
  # file). Returns @{ Displaced; Now }: the displaced file ('' if none) and the
  # config as the check read it. Throws with the config put back if it can.
  function Publish-Bytes([byte[]]$NewBytes, $Expect) {
    $g = [guid]::NewGuid().ToString('N')
    $tmp = "$Path.noted-$g.tmp"
    $disp = if ($null -ne $Expect) { "$Path.noted-$g.displaced" } else { '' }
    try {
      [IO.File]::WriteAllBytes($tmp, $NewBytes)
      $now = Read-ConfigBytes $Path
      if (-not (Test-SameBytes $Expect $now)) { throw 'it was changed by another program while this script ran; run the script again' }
      Publish-ConfigBytes $tmp $Path $disp
    } catch {
      $why = $_.Exception.Message
      if ($disp -and -not (Test-Path -LiteralPath $Path) -and (Test-Path -LiteralPath $disp)) {
        try { [IO.File]::Move($disp, $Path) } catch { }
      }
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
      if ($disp -and (Test-Path -LiteralPath $disp)) {
        throw "$Path was not written: $why. Another program's version of it is kept as $disp; the file may hold only its content."
      }
      if (Test-SameBytes $Expect (Read-ConfigBytes $Path)) { throw "$Path was not changed: $why" }
      throw "$Path was not written: $why"
    }
    @{ Displaced = $disp; Now = $now }
  }
  # Reads the displaced file while holding it, and deletes it if it equals
  # $Seen. Returns 'gone'; 'differs' (kept: a save landed in the window);
  # 'unread' (kept: it could not be read, so nothing is known about its
  # content); or 'undeleted' (it equals $Seen, a duplicate, but could not be
  # deleted).
  function Remove-DisplacedIfSame([string]$Displaced, $Seen) {
    $fs = $null
    try {
      try {
        for ($i = 1; $i -le 5 -and -not $fs; $i++) {
          try { $fs = New-Object IO.FileStream($Displaced, 'Open', 'Read', 'None') } catch { if ($i -ge 5) { throw }; Start-Sleep -Milliseconds 200 }
        }
        $ms = New-Object IO.MemoryStream
        $fs.CopyTo($ms)
        $got = $ms.ToArray()
      } catch { return 'unread' }
      if (-not (Test-SameBytes $got $Seen)) { return 'differs' }
      $fs.Dispose(); $fs = $null
      try { Remove-Item -LiteralPath $Displaced -Force } catch { return 'undeleted' }
      return 'gone'
    } finally { if ($fs) { $fs.Dispose() } }
  }
  function ConvertFrom-ConfigBytes([byte[]]$Bytes) {
    $start = if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) { 3 } else { 0 }
    (New-Object Text.UTF8Encoding($false, $true)).GetString($Bytes, $start, $Bytes.Length - $start)
  }
  # The mcpServers.<Name> entry of a config's text as normalized JSON text
  # ('' when there is none).
  function Get-EntryText([string]$T) {
    try {
      $s = New-JsonSerializer
      $o = $s.DeserializeObject($T)
      if ($o -is [Collections.IDictionary] -and $o['mcpServers'] -is [Collections.IDictionary] -and $o['mcpServers'].ContainsKey($Name)) { return $s.Serialize($o['mcpServers'][$Name]) }
    } catch { }
    ''
  }
  $utf8 = New-Object Text.UTF8Encoding($false)

  $bytes = Read-ConfigBytes $Path
  $text = ''
  if ($bytes) {
    $start = if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { 3 } else { 0 }
    try {
      $text = (New-Object Text.UTF8Encoding($false, $true)).GetString($bytes, $start, $bytes.Length - $start)
    } catch { throw "$Path is not UTF-8 text; it was not changed." }
  }
  try { $new = Set-McpServerEntry $text $Name $Exe } catch { throw "$Path was not changed: $($_.Exception.Message)" }
  $dir = Split-Path -Parent $Path
  if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
  $newBytes = $utf8.GetBytes($new)
  $r1 = Publish-Bytes $newBytes $bytes
  if (-not $r1.Displaced) { return }
  # A program that saved between the check and the replace has its bytes in
  # the displaced file, not in the second read: then merge it in.
  $left = Remove-DisplacedIfSame $r1.Displaced $r1.Now
  if ($left -eq 'gone') { return }
  if ($left -eq 'undeleted') {
    Write-Host "Kept $($r1.Displaced): it is the config as it was before this script (checked), but it could not be deleted; delete it yourself."
    return
  }
  if ($left -eq 'unread') {
    # Not read, so not known to be a duplicate: it may hold the only copy of a
    # save another program made.
    Write-Warning "UNRESOLVED CONFLICT: $($r1.Displaced) could not be read to compare it with the config, and may hold a save another program made while this script wrote $Path. Compare the two files and merge by hand; do not delete it before."
    return
  }
  # Round 2: our entry on the text the other program saved.
  $kept = $r1.Displaced
  $stop = "Another program saved $Path while this script wrote it; its version is kept as $kept."
  try { $cur = Read-ConfigBytes $Path } catch { throw "$stop The file could not be read again ($($_.Exception.Message)), so this script stopped; $Path holds the entry on the text this script read." }
  if (-not (Test-SameBytes $cur $newBytes)) { throw "$stop The file changed again, so this script stopped." }
  try {
    $other = [IO.File]::ReadAllBytes($kept)
    $otherText = ConvertFrom-ConfigBytes $other
    # A blank file is not a config to add an entry to: it is a save to resolve.
    if ([string]::IsNullOrWhiteSpace($otherText)) { throw 'the saved text is empty' }
    $merged = Set-McpServerEntry $otherText $Name $Exe
  } catch { throw "$stop It could not be merged ($($_.Exception.Message)); $Path holds the entry on the text this script read. Add the entry to the kept file's content by hand, or run the script again." }
  # The other program's change to this very entry is not ours to replace: its
  # arguments or environment would survive only in the kept file.
  if ((Get-EntryText $text) -cne (Get-EntryText $otherText)) {
    throw "$stop UNRESOLVED CONFLICT: another program changed mcpServers.$Name itself; compare $kept with $Path and merge by hand. $Path holds this script's entry on the text this script read."
  }
  try { $r2 = Publish-Bytes ($utf8.GetBytes($merged)) $newBytes } catch { throw "$stop $($_.Exception.Message)" }
  $left2 = Remove-DisplacedIfSame $r2.Displaced $r2.Now
  if ($left2 -eq 'differs' -or $left2 -eq 'unread') { throw "$stop The file changed once more while the merged entry was written, or could not be read to check; that version is kept as $($r2.Displaced). Compare both kept files with $Path and merge by hand." }
  if ($left2 -eq 'undeleted') { Write-Host "Kept $($r2.Displaced): a copy of the config before the merge, could not be deleted; delete it yourself." }
  Write-Host "Another program saved $Path while this script wrote it; its version was merged. Its previous version is kept as $kept; delete it when you have looked."
}

# The exe to install or register: $Given, or the one beside this script, or
# the repository's release build. Returns its full path; throws when there is
# none.
function Find-McpExe([string]$Given) {
  $found = $Given
  if (-not $found) {
    $candidates = @(
      (Join-Path $PSScriptRoot 'noted_mcp.exe'),
      (Join-Path $PSScriptRoot '..\build\windows\x64\runner\Release\noted_mcp.exe')
    )
    $found = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
    # package-windows.ps1 compiles to build\noted_mcp.new.exe when a process
    # holds the Release exe; take the newer of the two, never a stale one.
    $held = Join-Path $PSScriptRoot '..\build\noted_mcp.new.exe'
    if ($found -and (Test-Path $held) -and $found -ne $candidates[0]) {
      if ((Get-Item $held).LastWriteTime -gt (Get-Item $found).LastWriteTime) { $found = $held }
    } elseif (-not $found -and (Test-Path $held)) {
      $found = $held
    }
    if (-not $found) { throw "noted_mcp.exe not found. Pass -Exe <path>, or build the release first (app\scripts\package-windows.ps1)." }
  }
  (Resolve-Path $found).Path
}

if ($CheckInstalled) {
  # The finish check: nothing is changed, and the server is started with an
  # empty folder as every folder it reads.
  if (-not $LocalAppData) { throw 'LOCALAPPDATA is not set; pass -LocalAppData.' }
  $stable = Join-Path $LocalAppData 'Noted\mcp\noted_mcp.exe'
  $pkg = if ($Package) { $Package } else { Join-Path $PSScriptRoot '..\build\package\Noted\noted_mcp.exe' }
  $bad = @()
  if (-not (Test-Path -LiteralPath $stable)) {
    $bad += "there is no installed server at $stable"
  } else {
    $r = Get-McpServerVersion $stable (Join-Path ([IO.Path]::GetTempPath()) "noted-mcp-probe-$([guid]::NewGuid().ToString('N'))")
    if (-not $r.Ok) { $bad += "the installed server did not answer: $($r.Error)" }
    elseif ($r.Name -cne 'noted') { $bad += "the installed program answers as '$($r.Name)', not as the Noted server" }
    else {
      Write-Host "Installed MCP server: version $($r.Version) at $stable"
      if ($Expect -and $r.Version -cne $Expect) { $bad += "the installed server is version $($r.Version), expected $Expect" }
    }
    if ($Package -and -not (Test-Path -LiteralPath $pkg)) {
      # A package that was named must be there to compare with.
      $bad += "the package copy named with -Package does not exist: $pkg"
    } elseif (Test-Path -LiteralPath $pkg) {
      $a = (Get-FileHash -LiteralPath $stable -Algorithm SHA256).Hash
      $b = (Get-FileHash -LiteralPath $pkg -Algorithm SHA256).Hash
      if ($a -ne $b) { $bad += "the installed server is not the package's ($pkg): different SHA-256" }
      else { Write-Host "Matches the package copy: $pkg" }
    }
  }
  foreach ($b in $bad) { Write-Host "CHECK FAILED: $b" }
  if ($bad.Count -gt 0) { exit 1 }
  Write-Host 'The installed MCP server is current.'
  exit 0
}

# The version the exe at $Path must report: the noted_mcp.version beside it (a
# package carries one); else, for an exe found by this script (not named with
# -Exe: $Given), the version in the server's pubspec.yaml, and a throw when
# there is none to check against. $null for an exe the caller named.
function Get-ExpectedServerVersion([string]$Path) {
  $vf = Join-Path (Split-Path -Parent $Path) 'noted_mcp.version'
  if (Test-Path -LiteralPath $vf) {
    $v = ([IO.File]::ReadAllText($vf)).Trim()
    if (-not $v) { throw "$vf is empty, so there is no version to check $Path against; build the package again." }
    if ($Expect -and $Expect -cne $v) { throw "-Expect $Expect differs from $vf ($v); nothing is registered." }
    return $v
  }
  if ($Expect) { return $Expect }
  $pub = Join-Path $PSScriptRoot '..\..\packages\noted_mcp\pubspec.yaml'
  $m = $null
  if (Test-Path -LiteralPath $pub) { $m = Select-String -LiteralPath $pub -Pattern '^version:\s*(\S+)' | Select-Object -First 1 }
  if (-not $m) { throw "$Path has no noted_mcp.version beside it and no packages\noted_mcp\pubspec.yaml was found to take the version from, so there is nothing to check it against and it is not used. Pass -Expect <version> (the version the server reports) or build the package (app\scripts\package-windows.ps1)." }
  $m.Matches[0].Groups[1].Value
}

# -NoCopy (0133) registers the exe in place, but only after it is checked: it
# must answer as the Noted server, with the expected version (0285).
# Returns the handle that holds the exe (readable, not replaceable) from before
# its probe; the caller keeps it until both clients are registered.
function Assert-InPlaceServer([string]$Path) {
  $expect = Get-ExpectedServerVersion $Path
  $held = $null
  for ($i = 1; $i -le 5 -and -not $held; $i++) {
    try { $held = New-Object IO.FileStream($Path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read) } catch { if ($i -lt 5) { Start-Sleep -Milliseconds 200 } }
  }
  if (-not $held) { throw "$Path could not be held to check it; nothing was registered with Claude." }
  try {
    $r = Get-McpServerVersion $Path (Join-Path ([IO.Path]::GetTempPath()) "noted-mcp-probe-$([guid]::NewGuid().ToString('N'))")
    if (-not $r.Ok) { throw "$Path did not answer as the Noted server ($($r.Error)); nothing was registered with Claude." }
    if ($r.Name -cne 'noted') { throw "$Path answers as '$($r.Name)', not as the Noted server; nothing was registered with Claude." }
    if ($expect -and $r.Version -cne $expect) { throw "$Path is server version $($r.Version), but $expect is expected (noted_mcp.version beside it, or the server pubspec.yaml); nothing was registered with Claude." }
  } catch { $held.Dispose(); throw }
  $held
}

$sourceError = $null
$foundExe = $null
$hold = $null
if ($PrintOnly -or $NoCopy) {
  $Exe = Find-McpExe $Exe
}
if ($PrintOnly) {
  # Prints only: nothing is copied, so the entry shows the exe where it is.
} elseif (-not $NoCopy) {
  # The exe is found under the install lock, so a missing one still lets the
  # install put back a copy a killed install left aside.
  # RequireVersion: a kept copy is used only with a known expected version.
  # Hold: the verified copy stays held open until it is registered.
  $installStatus = @{ RequireVersion = $true; Hold = $true }
  # The version is read before the lock too, so a kept copy is checked against
  # it when another install holds the lock (a failure to find it is reported
  # by the finder below).
  $preVersion = $null
  try { $preVersion = Get-ExpectedServerVersion (Find-McpExe $Exe) } catch { }
  $copy = Install-McpServer $null $LocalAppData -ExpectVersion $preVersion -LockWait $InstallLockWait -Status $installStatus -FindSource {
    try {
      $script:foundExe = Find-McpExe $Exe
      # A release folder carries the version its server must report; an exe
      # found in the repository's build output must report the pubspec's.
      $installStatus.ExpectVersion = Get-ExpectedServerVersion $script:foundExe
      $script:foundExe
    } catch { $script:sourceError = $_.Exception.Message; $null }
  }
  if ($sourceError) { if ($installStatus.Guard) { $installStatus.Guard.Dispose() }; throw $sourceError }
  if ($copy) { $Exe = $copy; $hold = $installStatus.Guard }
  elseif ($installStatus.Ran) {
    # There is a LOCALAPPDATA, and the install left no copy that was checked as
    # the server (the exe failed its check, a competing file is at the path,
    # another install held the lock, or the copy could not be made). Nothing is
    # registered, in place or otherwise; it has said what to do.
    if ($installStatus.Guard) { $installStatus.Guard.Dispose() }
    throw "The MCP server was not installed, so nothing was registered with Claude. See the messages above; fix the cause (or put back the previous copy as printed) and run this script again."
  } else {
    # There is no LOCALAPPDATA: the exe is registered where it is.
    $Exe = if ($foundExe) { $foundExe } else { Find-McpExe $Exe }
    $hold = Assert-InPlaceServer $Exe
    Write-Warning "Could not make the copy in %LOCALAPPDATA%\Noted\mcp, so '$Exe' is registered in place. A Claude session running it will block rebuilding the release zip. Run this script again when the copy can be made."
  }
} else {
  $hold = Assert-InPlaceServer $Exe
  Write-Warning "-NoCopy: '$Exe' is registered in place. A Claude session running it holds that file, which blocks rebuilding the release zip, and a rebuild can replace it under the session. Run this script without -NoCopy to register a copy in %LOCALAPPDATA%\Noted\mcp."
}

# The verified copy stays held open until both clients are registered.
try {
if (-not $PrintOnly -and -not $SkipCode) {
  $claude = Get-Command $ClaudeCommand -ErrorAction SilentlyContinue
  if ($claude) {
    # Replace an earlier registration with the same name (this also drops a
    # token an older registration held). ("No MCP server named ..." on stderr
    # when there is none: not an error here.)
    $previous = $ErrorActionPreference
    $oldConfigDir = $env:CLAUDE_CONFIG_DIR
    if ($ClaudeConfigDir) { $env:CLAUDE_CONFIG_DIR = $ClaudeConfigDir }
    try {
      $ErrorActionPreference = 'Continue'
      try {
        & $ClaudeCommand mcp remove $Name -s $Scope 2>&1 | Out-Null
      } catch {
        # Nothing to remove.
      }
      $ErrorActionPreference = $previous
      & $ClaudeCommand mcp add $Name -s $Scope -- $Exe
      if ($LASTEXITCODE -ne 0) { throw "claude mcp add failed ($LASTEXITCODE)" }
    } finally {
      $ErrorActionPreference = $previous
      $env:CLAUDE_CONFIG_DIR = $oldConfigDir
    }
    Write-Host "Registered '$Name' with Claude Code ($Scope scope): $Exe"
  } else {
    Write-Host "Claude Code (the 'claude' command) was not found; skipped. Install it, or add the server by hand:"
    Write-Host "  claude mcp add $Name -s $Scope -- `"$Exe`""
  }
}

$entry = [ordered]@{ command = $Exe; args = @() }
$json = [ordered]@{ mcpServers = [ordered]@{ $Name = $entry } } | ConvertTo-Json -Depth 4

# Claude desktop: set mcpServers.<Name> in the file the app reads.
$written = $false
$desktopError = $null
if (-not $PrintOnly -and -not $SkipDesktop) {
  try {
    $target = Get-DesktopConfigTarget $AppData $LocalAppData $DesktopConfig
    if (-not $target) {
      Write-Host 'Claude desktop was not found for this user; its configuration was not written.'
    } elseif (Test-PackagedProcess $PackageApiResult) {
      throw 'this script runs inside a packaged app, whose writes under AppData go to a private copy that Claude desktop does not read. Run it from a normal PowerShell window (Start menu > Windows PowerShell), not from a terminal inside a packaged app.'
    } else {
      Write-DesktopConfig $target.Path $Name $Exe
      $written = $true
      Write-Host "Claude desktop: set mcpServers.$Name in $($target.Path) (no other key touched). Restart Claude to load it."
      if ($target.Other -and (Test-McpEntry $target.Other $Name)) {
        Write-Host "Note: $($target.Other) also has a '$Name' entry; Claude desktop does not read that file, and it was left alone."
      }
    }
  } catch {
    $desktopError = $_.Exception.Message
  }
}
if (-not $written) {
  if ($PrintOnly) {
    Write-Host ''
    Write-Host 'Note: -PrintOnly shows the exe where it is (no copy was made). For an entry you paste by hand, use the copy a run without -PrintOnly makes in %LOCALAPPDATA%\Noted\mcp: a chat holding the build-output exe blocks rebuilding the release.'
  }
  Write-Host ''
  Write-Host 'Claude desktop: add this to claude_desktop_config.json'
  Write-Host '(Settings > Developer > Edit Config),'
  Write-Host 'merging "mcpServers" with any servers already there, then restart Claude:'
  Write-Host ''
  Write-Output $json
}
if ($desktopError) { throw "Claude desktop's configuration was not written: $desktopError" }
} finally {
  if ($hold) { $hold.Dispose() }
}
