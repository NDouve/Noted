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
  running chat holds the copy, not the release folder; the old copy is kept,
  with a message, if a process holds it), adds the copy to Claude Code with
  `claude mcp add` (user scope, so every project sees it; an earlier
  registration with the same name is replaced), and sets mcpServers.<Name> in
  Claude desktop's claude_desktop_config.json, the file the app reads: for the
  packaged (Store) app its copy under %LOCALAPPDATA%\Packages\Claude_*\
  LocalCache\Roaming\Claude, else %APPDATA%\Claude. Only that entry changes (the
  file's text is edited, not re-serialized; no BOM; written to a temp file and
  swapped in; no backup). It refuses, leaving the file as it is and printing the
  entry, when the file is not a JSON object, mcpServers is not an object, the
  file changed meanwhile, or it is held open. See docs/mcp.md.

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
  Register the exe where it is, without copying it to %LOCALAPPDATA%.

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
  # Tests only: the answer of the Windows packaged-process check to use.
  [Parameter(DontShow)][int]$PackageApiResult = -1
)

$ErrorActionPreference = 'Stop'

# Copies noted_mcp.exe to $env:LOCALAPPDATA\Noted\mcp, which is what Claude
# sessions should run: they keep the exe open, and a held exe in the build
# output blocks rebuilding. Returns the path of the copy (the existing one if
# it could not be refreshed), or $null when there is no LOCALAPPDATA or no
# copy exists. Never throws. The copy is written to a .tmp file, checked by
# hash and swapped in, so a failed copy leaves the existing one untouched.
# NOTE: this function is duplicated in package-windows.ps1 and
# register-mcp.ps1 (which ships alone in the zip); keep the two identical.
function Update-McpCopy([string]$Source, [string]$Root = $env:LOCALAPPDATA) {
  if (-not $Root) { return $null }
  $dir = Join-Path $Root 'Noted\mcp'
  $dest = Join-Path $dir 'noted_mcp.exe'
  $tmp = "$dest.tmp"
  try {
    New-Item -ItemType Directory -Force $dir | Out-Null
    # A leftover from an interrupted run.
    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    # Replace renames a running exe aside as noted_mcp.exe~RF<hex>.TMP; drop
    # those left by earlier runs, skipping any still held.
    foreach ($old in @(Get-ChildItem -LiteralPath $dir -Filter 'noted_mcp.exe~RF*.TMP' -ErrorAction SilentlyContinue)) {
      try { Remove-Item -LiteralPath $old.FullName -Force } catch { }
    }
    $hash = (Get-FileHash $Source).Hash
    if (Test-Path $dest) {
      if ((Get-FileHash $dest).Hash -eq $hash) {
        Write-Host "MCP copy is up to date: $dest"
        return $dest
      }
      try {
        # Opening for write with no sharing fails while a process runs or
        # has the file open.
        [IO.File]::Open($dest, 'Open', 'Write', 'None').Dispose()
      } catch {
        Write-Host "The MCP copy was NOT refreshed because a process holds it (usually a Claude session running noted_mcp.exe): $dest"
        Write-Host "The old copy is kept and still works. To refresh it, close the Claude sessions using it and run this script again."
        return $dest
      }
    }
    Copy-Item $Source $tmp -Force
    if ((Get-FileHash $tmp).Hash -ne $hash) { throw 'the copy does not match the source' }
    if (Test-Path $dest) {
      [IO.File]::Replace($tmp, $dest, [NullString]::Value)
    } else {
      Move-Item $tmp $dest
    }
  } catch {
    Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    if (Test-Path $dest) {
      Write-Host "The MCP copy was NOT refreshed ($($_.Exception.Message)); the existing copy is untouched. Close the Claude sessions using it and run this script again."
      return $dest
    }
    Write-Host "Could not copy noted_mcp.exe to ${dest}: $($_.Exception.Message)"
    return $null
  }
  Write-Host "Copied noted_mcp.exe to $dest"
  return $dest
}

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

# Sets mcpServers.<Name> in the desktop config at $Path (created if missing).
# The new text goes to a temp file beside it, which replaces the config in one
# step, after checking the config has not changed since it was read. No backup
# is kept. Throws, with the config untouched, when it cannot.
function Write-DesktopConfig([string]$Path, [string]$Name, [string]$Exe) {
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
  $tmp = "$Path.noted-$([guid]::NewGuid().ToString('N')).tmp"
  try {
    [IO.File]::WriteAllBytes($tmp, (New-Object Text.UTF8Encoding($false)).GetBytes($new))
    $now = Read-ConfigBytes $Path
    $same = ($null -eq $bytes -and $null -eq $now) -or ($null -ne $bytes -and $null -ne $now -and [Linq.Enumerable]::SequenceEqual([byte[]]$bytes, [byte[]]$now))
    if (-not $same) { throw 'it was changed by another program while this script ran; run the script again' }
    # A program that writes between this check and the Replace below still
    # wins the race unnoticed: the window is a few microseconds, and Replace
    # fails (leaving the config alone) while the program holds the file open.
    if ($null -ne $bytes) { [IO.File]::Replace($tmp, $Path, [NullString]::Value) }
    else { [IO.File]::Move($tmp, $Path) }
  } catch {
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    throw "$Path was not changed: $($_.Exception.Message)"
  }
}

if (-not $Exe) {
  $candidates = @(
    (Join-Path $PSScriptRoot 'noted_mcp.exe'),
    (Join-Path $PSScriptRoot '..\build\windows\x64\runner\Release\noted_mcp.exe')
  )
  $Exe = $candidates | Where-Object { Test-Path $_ } | Select-Object -First 1
  # package-windows.ps1 compiles to build\noted_mcp.new.exe when a process
  # holds the Release exe; take the newer of the two, never a stale one.
  $held = Join-Path $PSScriptRoot '..\build\noted_mcp.new.exe'
  if ($Exe -and (Test-Path $held) -and $Exe -ne $candidates[0]) {
    if ((Get-Item $held).LastWriteTime -gt (Get-Item $Exe).LastWriteTime) { $Exe = $held }
  } elseif (-not $Exe -and (Test-Path $held)) {
    $Exe = $held
  }
  if (-not $Exe) { throw "noted_mcp.exe not found. Pass -Exe <path>, or build the release first (app\scripts\package-windows.ps1)." }
}
$Exe = (Resolve-Path $Exe).Path
if ($PrintOnly) {
  # Prints only: nothing is copied, so the entry shows the exe where it is.
} elseif (-not $NoCopy) {
  $copy = Update-McpCopy $Exe $LocalAppData
  if ($copy) { $Exe = $copy } else {
    Write-Warning "Could not make the copy in %LOCALAPPDATA%\Noted\mcp, so '$Exe' is registered in place. A Claude session running it will block rebuilding the release zip. Run this script again when the copy can be made."
  }
} else {
  Write-Warning "-NoCopy: '$Exe' is registered in place. A Claude session running it holds that file, which blocks rebuilding the release zip, and a rebuild can replace it under the session. Run this script without -NoCopy to register a copy in %LOCALAPPDATA%\Noted\mcp."
}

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
