# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Shared by the Pester suites in this folder (dot-sourced): the guard that
  keeps every test away from the real user settings.

.DESCRIPTION
  The real targets are Claude Code's MCP list (%USERPROFILE%\.claude.json or
  CLAUDE_CONFIG_DIR, and a project's .mcp.json), Claude desktop's config
  (%APPDATA%\Claude and the packaged copy under %LOCALAPPDATA%\Packages), the
  MCP folder in %LOCALAPPDATA%\Noted\mcp, Noted's data in %APPDATA%\Noted, the
  Noted shortcuts on the Desktop and in the Start menu, and Noted's keys in
  HKCU\Software\Classes.

  Static: a test starts a script under test only through Invoke-ScratchScript
  or Invoke-ScratchPowerShell. They require every target parameter of the
  script, refuse a path outside the temp folder (or one on a real target) and
  point APPDATA, LOCALAPPDATA, USERPROFILE and CLAUDE_CONFIG_DIR at scratch
  folders for the run. A test loads a script's functions only with
  Import-ScriptFunction, which parses the file and takes nothing but function
  definitions. Get-UnsafeLaunches finds a suite that does anything else (see
  its comment for the forms it flags and the ones it cannot see); the guard
  Describe in register-mcp.tests.ps1 fails on one.

  Runtime: Get-RealTargetSnapshot records existence, size and time of the real
  files (for the Claude Code config only whether the noted entry's command
  is the same, as a hash), and Assert-RealTargetsUntouched, run last in every
  suite, fails when one changed.
#>

# The real environment, taken once per Pester process, before any test
# changes it.
if (-not $global:NotedRealEnv) {
  $global:NotedRealEnv = @{
    AppData         = $env:APPDATA
    LocalAppData    = $env:LOCALAPPDATA
    UserProfile     = $env:USERPROFILE
    ClaudeConfigDir = $env:CLAUDE_CONFIG_DIR
    TempPath        = [IO.Path]::GetTempPath()
    StartMenu       = [Environment]::GetFolderPath('Programs')
    Desktop         = [Environment]::GetFolderPath('Desktop')
    ProjectRoot     = Split-Path (Split-Path (Split-Path $PSScriptRoot))
    WorkDir         = (Get-Location).Path
    RegistryBase    = 'Software\Classes'
    RegistryEnvKey  = 'Environment'
  }
}

# Names of the functions Import-ScriptFunction defined, to be removed again.
if (-not $global:NotedImported) { $global:NotedImported = New-Object Collections.ArrayList }

# The target parameters each script under test must be given.
$script:ScriptTargets = @{
  'register-mcp.ps1'          = @('AppData', 'LocalAppData', 'ClaudeCommand', 'ClaudeConfigDir')
  'package-windows.ps1'       = @('LocalAppData')
  'mcp-install.ps1'           = @()
  'install-shortcuts.ps1'     = @('LocalAppData', 'StartMenu', 'Desktop', 'RegistryRoot')
  'run-integration-tests.ps1' = @()
  'old-copies.ps1'            = @('LocalAppData', 'Desktop', 'Programs', 'Taskbar', 'ClassesKey', 'SetupMutex', 'ClientConfig')
}
# Never passed in a test: it stops Explorer.
$script:Forbidden = @{ 'install-shortcuts.ps1' = @('ResetIconCache') }
$script:EnvTargets = 'APPDATA', 'LOCALAPPDATA', 'USERPROFILE', 'CLAUDE_CONFIG_DIR'

# $Path with its 8.3 names spelled out (a runner's TEMP has one, and only
# Windows PowerShell's GetFullPath does it). What doesn't exist yet stays.
function Get-LongPath([string]$Path) {
  if ([IO.Path]::DirectorySeparatorChar -ne '\' -or $Path.IndexOf('~') -lt 0) { return $Path }
  if (-not ('NotedLongPath' -as [type])) {
    Add-Type -TypeDefinition 'using System.Runtime.InteropServices; using System.Text; public static class NotedLongPath { [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern uint GetLongPathName(string path, StringBuilder buffer, uint length); }'
  }
  $long = New-Object Text.StringBuilder 32768
  if ([NotedLongPath]::GetLongPathName($Path, $long, $long.Capacity)) { return $long.ToString() }
  $parent = Split-Path -Parent $Path
  if (-not $parent) { return $Path }
  Join-Path (Get-LongPath $parent) (Split-Path -Leaf $Path)
}

function Get-FullPath([string]$Path) {
  (Get-LongPath ([IO.Path]::GetFullPath($Path))).TrimEnd([IO.Path]::DirectorySeparatorChar)
}

function Test-UnderPath([string]$Path, [string]$Root) {
  if (-not $Root) { return $false }
  $p = Get-FullPath $Path
  $r = Get-FullPath $Root
  $p.Equals($r, 'OrdinalIgnoreCase') -or $p.StartsWith($r + [IO.Path]::DirectorySeparatorChar, 'OrdinalIgnoreCase')
}

# The real folders and files a test must never use.
function Get-RealRoots {
  $r = $global:NotedRealEnv
  $roots = @()
  if ($r.AppData) { $roots += $r.AppData }
  if ($r.LocalAppData) {
    $roots += (Join-Path $r.LocalAppData 'Noted'), (Join-Path $r.LocalAppData 'Packages'), (Join-Path $r.LocalAppData 'AnthropicClaude')
    $roots += (Join-Path $r.LocalAppData 'Noted-app'), (Join-Path $r.LocalAppData 'Programs')
  }
  if ($r.UserProfile) { $roots += (Join-Path $r.UserProfile '.claude'), (Join-Path $r.UserProfile '.claude.json') }
  if ($r.ClaudeConfigDir) { $roots += $r.ClaudeConfigDir }
  if ($r.StartMenu) { $roots += $r.StartMenu }
  if ($r.Desktop) { $roots += $r.Desktop }
  $roots
}

# Throws unless $Path is under the temp folder and not on a real target.
function Assert-ScratchPath([string]$Path, [string]$What = 'path') {
  if (-not $Path) { throw "scratch guard: $What is empty" }
  if (-not (Test-UnderPath $Path $global:NotedRealEnv.TempPath)) { throw "scratch guard: $What '$Path' is outside the temp folder" }
  foreach ($root in Get-RealRoots) {
    if (Test-UnderPath $Path $root) { throw "scratch guard: $What '$Path' is on a real target ($root)" }
  }
}

# A registry key a test may use: HKCU:\Software\Noted-Test-<32 hex digits>[\...].
function Assert-ScratchRegistryRoot([string]$Key) {
  if ($Key -notmatch '^HKCU:\\Software\\Noted-Test-[0-9a-f]{32}(\\.*)?$') { throw "scratch guard: registry key '$Key' is not HKCU:\Software\Noted-Test-<guid>" }
}

function Get-RegistryLastWrite($Key) {
  if (-not ('NotedRegProbe' -as [type])) {
    Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class NotedRegProbe { [DllImport("advapi32.dll")] static extern int RegQueryInfoKey(IntPtr h, IntPtr a, IntPtr b, IntPtr c, IntPtr d, IntPtr e, IntPtr f, IntPtr g, IntPtr i, IntPtr j, IntPtr k, out long lastWrite); public static long LastWrite(IntPtr h) { long t; return RegQueryInfoKey(h, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, out t) == 0 ? t : -1; } }'
  }
  [NotedRegProbe]::LastWrite($Key.Handle.DangerousGetHandle())
}

# A parsed JSON value as text in a stable order (object keys sorted).
function ConvertTo-StableText($o) {
  if ($null -eq $o) { return 'null' }
  if ($o -is [string]) { return "s$($o.Length):$o" }
  if ($o -is [Collections.IDictionary]) {
    $parts = foreach ($k in ($o.Keys | Sort-Object { "$_" } -CaseSensitive)) { "$(ConvertTo-StableText "$k")=$(ConvertTo-StableText $o[$k])" }
    return '{' + ($parts -join ',') + '}'
  }
  if ($o -is [Collections.IEnumerable]) { return '[' + ((@($o) | ForEach-Object { ConvertTo-StableText $_ }) -join ',') + ']' }
  "$($o.GetType().Name):$o"
}

function Get-TextHash([string]$Text) {
  $sha = [Security.Cryptography.SHA256]::Create()
  [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Text)))
}

# Hashes of a Claude Code config's MCP lists: the top-level mcpServers (user
# scope) and every projects.<dir>.mcpServers (local scope). Nothing else of the
# file is kept, and no text of it is shown: only these hashes, so another
# server, args or env on noted, or a noted entry in a project all show.
# A project whose mcpServers is missing or empty is left out: Claude Code adds
# such an entry for every new folder a session starts in (a new worktree), and
# that must not read as a change. A read that fails is tried once more, as
# Claude Code may be rewriting the file.
function Get-ClaudeConfigHashes([string]$Path) {
  for ($try = 0; $try -lt 2; $try++) {
    try {
      Add-Type -AssemblyName System.Web.Extensions
      $ser = New-Object System.Web.Script.Serialization.JavaScriptSerializer
      $ser.MaxJsonLength = [int]::MaxValue
      $ser.RecursionLimit = 1000
      $o = $ser.DeserializeObject([IO.File]::ReadAllText($Path))
      $top = Get-TextHash (ConvertTo-StableText $o['mcpServers'])
      $proj = ''
      if ($o['projects'] -is [Collections.IDictionary]) {
        foreach ($dir in ($o['projects'].Keys | Sort-Object { "$_" } -CaseSensitive)) {
          $p = $o['projects'][$dir]
          if (-not ($p -is [Collections.IDictionary] -and $p.ContainsKey('mcpServers'))) { continue }
          $m = $p['mcpServers']
          if ($null -eq $m -or ($m -is [Collections.IDictionary] -and $m.Count -eq 0)) { continue }
          $proj += "$(ConvertTo-StableText "$dir")=$(ConvertTo-StableText $m);"
        }
      }
      return @{ mcpServers = $top; projects = (Get-TextHash $proj) }
    } catch { if ($try -eq 0) { Start-Sleep -Milliseconds 200 } }
  }
  # Unreadable both times would compare equal and hide a change: fall back to
  # the file's size and time.
  $i = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
  $mark = if ($i) { "unreadable:$($i.Length):$($i.LastWriteTimeUtc.Ticks)" } else { 'unreadable' }
  @{ mcpServers = $mark; projects = $mark }
}

function Get-RealTargetFiles {
  $r = $global:NotedRealEnv
  $files = @()
  if ($r.AppData) {
    $files += Join-Path $r.AppData 'Claude\claude_desktop_config.json'
    $files += Join-Path $r.AppData 'Noted\settings.json'
    $files += Join-Path $r.AppData 'Noted\binders.json'
  }
  if ($r.LocalAppData) {
    $mcp = Join-Path $r.LocalAppData 'Noted\mcp'
    $files += $mcp
    foreach ($f in @(Get-ChildItem -LiteralPath $mcp -Recurse -Force -ErrorAction SilentlyContinue)) { $files += $f.FullName }
    foreach ($pkg in @(Get-ChildItem -LiteralPath (Join-Path $r.LocalAppData 'Packages') -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue)) {
      $files += Join-Path $pkg.FullName 'LocalCache\Roaming\Claude\claude_desktop_config.json'
    }
  }
  if ($r.StartMenu) { $files += Join-Path $r.StartMenu 'Noted.lnk' }
  if ($r.Desktop) { $files += Join-Path $r.Desktop 'Noted.lnk' }
  if ($r.ProjectRoot) { $files += Join-Path $r.ProjectRoot '.mcp.json' }
  if ($r.WorkDir) { $files += Join-Path $r.WorkDir '.mcp.json' }
  $files | Select-Object -Unique
}

function Get-RealClaudeConfigs {
  $r = $global:NotedRealEnv
  $c = @()
  if ($r.UserProfile) { $c += Join-Path $r.UserProfile '.claude.json' }
  if ($r.ClaudeConfigDir) { $c += Join-Path $r.ClaudeConfigDir '.claude.json' }
  $c | Select-Object -Unique
}

$script:RealRegistryKeys = 'Noted.Page', 'Applications\noted.exe', 'SystemFileAssociations\.json\shell\Noted.OpenBinder', '.canvas', '.canvas\OpenWithProgids'

# Existence, size and time of the real files (their contents are not read; the
# Claude Code config's MCP lists are hashed, see Get-ClaudeConfigHashes), and
# last write time, value names and subkey names (not values) of Noted's
# registry keys and of HKCU\Environment.
function Get-RealTargetSnapshot {
  $r = $global:NotedRealEnv
  $snap = @{}
  foreach ($f in Get-RealTargetFiles) {
    $i = Get-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue
    $snap[$f] = if ($i) { "$($i.Length)|$($i.LastWriteTimeUtc.Ticks)" } else { 'absent' }
  }
  foreach ($f in Get-RealClaudeConfigs) {
    if (Test-Path -LiteralPath $f) {
      $h = Get-ClaudeConfigHashes $f
      $snap["$f#mcpServers"] = $h.mcpServers
      $snap["$f#projects.*.mcpServers"] = $h.projects
    } else { $snap["$f#mcpServers"] = 'absent'; $snap["$f#projects.*.mcpServers"] = 'absent' }
  }
  # setx writes here: value names and last write time only.
  $envKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($r.RegistryEnvKey)
  $snap["HKCU:\$($r.RegistryEnvKey)"] = if ($envKey) {
    try { "$(Get-RegistryLastWrite $envKey)|$(($envKey.GetValueNames() | Sort-Object) -join ',')" } finally { $envKey.Close() }
  } else { 'absent' }
  foreach ($k in $script:RealRegistryKeys) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$($r.RegistryBase)\$k")
    $snap["HKCU:\$($r.RegistryBase)\$k"] = if ($key) {
      try { "$(Get-RegistryLastWrite $key)|$(($key.GetValueNames() | Sort-Object) -join ',')|$(($key.GetSubKeyNames() | Sort-Object) -join ',')" } finally { $key.Close() }
    } else { 'absent' }
  }
  $snap
}

function Assert-RealTargetsUntouched($Before) {
  $now = Get-RealTargetSnapshot
  $keys = @($Before.Keys) + @($now.Keys) | Select-Object -Unique
  $changed = @($keys | Where-Object { $Before[$_] -ne $now[$_] })
  if ($changed.Count -gt 0) { throw "scratch guard: a real target changed during the tests: $($changed -join ', ')" }
}

# Restores the variables Set-ScratchEnv changed.
function Restore-ScratchEnv($Old) {
  foreach ($k in $Old.Keys) { [Environment]::SetEnvironmentVariable($k, $Old[$k]) }
}

function Set-ScratchEnv([string]$Scratch) {
  $old = @{}
  $new = [ordered]@{
    APPDATA           = Join-Path $Scratch 'env\AppData'
    LOCALAPPDATA      = Join-Path $Scratch 'env\Local'
    USERPROFILE       = Join-Path $Scratch 'env\User'
    CLAUDE_CONFIG_DIR = Join-Path $Scratch 'env\ClaudeConfig'
  }
  try {
    foreach ($k in $new.Keys) {
      $old[$k] = [Environment]::GetEnvironmentVariable($k)
      New-Item -ItemType Directory -Force $new[$k] | Out-Null
      Assert-ScratchPath $new[$k] $k
      [Environment]::SetEnvironmentVariable($k, $new[$k])
    }
  } catch {
    Restore-ScratchEnv $old
    throw
  }
  $old
}

function Assert-ScriptArguments([string]$Script, [hashtable]$Params, [string[]]$Targets) {
  $name = Split-Path -Leaf $Script
  foreach ($f in @($script:Forbidden[$name])) {
    # PowerShell binds an abbreviation of a parameter name too.
    foreach ($k in $Params.Keys) { if ($f -and $f -like "$k*") { throw "scratch guard: -$f (as -$k) is never passed in a test" } }
  }
  foreach ($t in @($Targets)) {
    if ($t -and -not $Params.ContainsKey($t)) { throw "scratch guard: -$t was not passed" }
  }
  foreach ($k in $Params.Keys) {
    if ($k -eq 'RegistryRoot') { Assert-ScratchRegistryRoot ([string]$Params[$k]) }
    # An empty -LocalAppData means none: nothing to point at, so nothing real.
    elseif ($k -eq 'LocalAppData' -and -not [string]$Params[$k]) { }
    elseif ($k -eq 'ClassesKey') { Assert-ScratchRegistryRoot "HKCU:\$($Params[$k])" }
    elseif ($k -eq 'ClientConfig') { foreach ($c in @($Params[$k])) { Assert-ScratchPath ([string]$c) "-$k" } }
    elseif ($k -in 'AppData', 'LocalAppData', 'ClaudeCommand', 'ClaudeConfigDir', 'DesktopConfig', 'StartMenu', 'Desktop', 'Programs', 'Taskbar') { Assert-ScratchPath ([string]$Params[$k]) "-$k" }
  }
}

# Runs a script under test in this process, with every target parameter given
# and the environment pointing at scratch folders under $Scratch. Returns the
# script's merged output. $Targets overrides the table (for guard tests).
function Invoke-ScratchScript([string]$Script, [hashtable]$Params = @{}, [string]$Scratch, [string[]]$Targets) {
  Assert-ScratchPath $Scratch 'Scratch'
  Assert-ScratchPath $Script 'script'
  $name = Split-Path -Leaf $Script
  if (-not $PSBoundParameters.ContainsKey('Targets')) {
    if (-not $script:ScriptTargets.ContainsKey($name)) { throw "scratch guard: '$name' is not a known script; add its target parameters to ScratchGuard.ps1" }
    $Targets = $script:ScriptTargets[$name]
  }
  Assert-ScriptArguments $Script $Params $Targets
  $saved = Set-ScratchEnv $Scratch
  try { & $Script @Params *>&1 } finally { Restore-ScratchEnv $saved }
}

# Runs a script in a child powershell with the same guard. $ArgList is passed
# after -File <script>; $Extra are more environment variables for the child
# (APPDATA, LOCALAPPDATA, USERPROFILE and CLAUDE_CONFIG_DIR only to a scratch
# path).
function Invoke-ScratchPowerShell([string]$Script, [string[]]$ArgList = @(), [string]$Scratch, [hashtable]$Extra = @{}, [string]$WorkDir, [switch]$X86) {
  Assert-ScratchPath $Scratch 'Scratch'
  Assert-ScratchPath $Script 'script'
  foreach ($k in $Extra.Keys) {
    if ($k -in $script:EnvTargets) { Assert-ScratchPath ([string]$Extra[$k]) "-Extra $k" }
  }
  # -X86: the 32-bit Windows PowerShell (SysWOW64), a process whose structure
  # sizes differ from this one's, for the held-file calls with pointer fields.
  $ps = if ($X86) { Join-Path $env:SystemRoot 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe' } else { (Get-Command powershell).Source }
  if ($X86 -and -not (Test-Path -LiteralPath $ps)) { throw "scratch guard: no 32-bit Windows PowerShell at $ps" }
  $saved = Set-ScratchEnv $Scratch
  $olds = @{}
  try {
    foreach ($k in $Extra.Keys) { $olds[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $Extra[$k]) }
    if ($WorkDir) { Push-Location $WorkDir }
    try { & $ps -NoProfile -ExecutionPolicy Bypass -File $Script @ArgList 2>&1 } finally { if ($WorkDir) { Pop-Location } }
  } finally {
    foreach ($k in $olds.Keys) { [Environment]::SetEnvironmentVariable($k, $olds[$k]) }
    Restore-ScratchEnv $saved
  }
}

# Same, for a -Command string.
function Invoke-ScratchPowerShellCommand([string]$Command, [string]$Scratch, [string]$WorkDir) {
  Assert-ScratchPath $Scratch 'Scratch'
  $ps = (Get-Command powershell).Source
  $saved = Set-ScratchEnv $Scratch
  try {
    if ($WorkDir) { Push-Location $WorkDir }
    try { & $ps -NoProfile -ExecutionPolicy Bypass -Command $Command 2>&1 } finally { if ($WorkDir) { Pop-Location } }
  } finally { Restore-ScratchEnv $saved }
}

# The text of a top-level function in a script file, found by parsing it.
function Get-ScriptFunctionText([string]$Path, [string]$Name) {
  $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
  $fn = $ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] -and $_.Name -eq $Name } | Select-Object -First 1
  if (-not $fn) { throw "scratch guard: function $Name not found in $Path" }
  $fn.Extent.Text
}

# Defines (globally) the top-level functions of a script file, all of them or
# those named, by parsing the file. Nothing but function definitions is
# taken, never the script's own statements; it throws if the text it would
# run is anything else.
function Import-ScriptFunction([string]$Path, [string[]]$Name) {
  $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
  $fns = @($ast.EndBlock.Statements | Where-Object { $_ -is [Management.Automation.Language.FunctionDefinitionAst] })
  if ($Name) {
    foreach ($n in $Name) { if (-not ($fns | Where-Object { $_.Name -eq $n })) { throw "scratch guard: function $n not found in $Path" } }
    $fns = @($fns | Where-Object { $Name -contains $_.Name })
  }
  foreach ($fn in $fns) {
    $text = $fn.Extent.Text -replace '^function\s+', 'function global:'
    $check = [Management.Automation.Language.Parser]::ParseInput($text, [ref]$null, [ref]$null)
    $stmts = @($check.EndBlock.Statements)
    if ($stmts.Count -ne 1 -or $stmts[0] -isnot [Management.Automation.Language.FunctionDefinitionAst] -or $check.ParamBlock) {
      throw "scratch guard: refusing to run anything but the function definition $($fn.Name)"
    }
    & ([scriptblock]::Create($text))
    if (-not $global:NotedImported.Contains($fn.Name)) { [void]$global:NotedImported.Add($fn.Name) }
  }
}

# Removes the functions Import-ScriptFunction defined (all, or those named), so
# a later call in the same shell cannot reach a script's defaults, such as the
# real LOCALAPPDATA of Install-McpServer.
function Remove-ImportedScriptFunction([string[]]$Name) {
  foreach ($n in @($global:NotedImported)) {
    if ($Name -and $Name -notcontains $n) { continue }
    Remove-Item -LiteralPath "function:\global:$n" -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath "function:\$n" -Force -ErrorAction SilentlyContinue
    $global:NotedImported.Remove($n)
  }
}

# Deletes HKCU\Software\Noted-Test-<guid> keys that a crashed run left, when
# not changed for $OlderThan. $Pattern limits which names (for tests).
function Remove-StaleTestKey([timespan]$OlderThan = (New-TimeSpan -Hours 1), [string]$Pattern = '^Noted-Test-[0-9a-f]{32}$') {
  $sw = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Software')
  if (-not $sw) { return }
  try {
    foreach ($n in $sw.GetSubKeyNames()) {
      if ($n -notmatch '^Noted-Test-[0-9a-f]{32}$' -or $n -notmatch $Pattern) { continue }
      $k = $sw.OpenSubKey($n)
      $when = [DateTime]::FromFileTimeUtc((Get-RegistryLastWrite $k))
      $k.Close()
      if ((Get-Date).ToUniversalTime() - $when -gt $OlderThan) { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree("Software\$n", $false) }
    }
  } finally { $sw.Close() }
}

# Makes a shortcut in a scratch folder (a COM call kept out of the suites).
function New-ScratchShortcut([string]$Lnk, [string]$Target, [string]$Arguments = '') {
  Assert-ScratchPath $Lnk 'shortcut'
  $s = (New-Object -ComObject WScript.Shell).CreateShortcut($Lnk)
  $s.TargetPath = $Target
  $s.Arguments = $Arguments
  $s.Save()
}

# @{ Target; Arguments; WorkingDirectory; Icon } of a scratch shortcut.
function Get-ScratchShortcut([string]$Lnk) {
  Assert-ScratchPath $Lnk 'shortcut'
  $s = (New-Object -ComObject WScript.Shell).CreateShortcut($Lnk)
  @{ Target = $s.TargetPath; Arguments = $s.Arguments; WorkingDirectory = $s.WorkingDirectory; Icon = $s.IconLocation }
}

# Reads the target of a shortcut (a COM call kept out of the suites).
function Get-ShortcutTarget([string]$Lnk) {
  $shell = New-Object -ComObject WScript.Shell
  $shell.CreateShortcut($Lnk).TargetPath
}

# A fake Noted MCP server: a real console exe (so Windows holds its image
# while it runs, as it does the real server), built here, outside the suites,
# from source this file owns, and cached per argument set. It answers
# `initialize` with serverInfo { name, version }, then waits on stdin until
# EOF. -Payload is a string compiled in, so two fakes of one version can have
# different bytes. -Mode: answer (default), silent (never answers) or
# wrongName (answers as another server).
function New-FakeMcpServer([string]$Path, [string]$Version, [string]$Payload = '', [ValidateSet('answer', 'silent', 'wrongName')][string]$Mode = 'answer') {
  Assert-ScratchPath $Path 'fake server exe'
  $template = @'
using System;
using System.IO;
using System.Runtime.InteropServices;
public static class FakeServer {
  [DllImport("kernel32.dll")] static extern uint SetErrorMode(uint mode);
  static readonly string Payload = "@PAYLOAD@";
  static readonly string Mode = "@MODE@";
  static bool Same(string a, string b) {
    return a != null && b != null && string.Equals(Path.GetFullPath(a).TrimEnd('\\'), Path.GetFullPath(b).TrimEnd('\\'), StringComparison.OrdinalIgnoreCase);
  }
  public static int Main(string[] args) {
    if (args.Length > 0 && args[0] == "--payload") Console.Out.WriteLine(Payload);
    // The error mode this process inherited (a test asserts the launcher set it).
    if (args.Length > 0 && args[0] == "--error-mode") { Console.Out.WriteLine(SetErrorMode(0)); return 0; }
    // The probe must point every place the real server reads or writes
    // (--data-dir, --alias-dir, APPDATA, LOCALAPPDATA) at one empty folder.
    // A fake started for another purpose says so with --no-isolation-check.
    bool check = true; string dd = null, ad = null;
    for (int i = 0; i < args.Length; i++) {
      if (args[i] == "--no-isolation-check") check = false;
      if (args[i] == "--data-dir" && i + 1 < args.Length) dd = args[i + 1];
      if (args[i] == "--alias-dir" && i + 1 < args.Length) ad = args[i + 1];
    }
    if (check) {
      string app = Environment.GetEnvironmentVariable("APPDATA"), loc = Environment.GetEnvironmentVariable("LOCALAPPDATA");
      if (!Same(dd, ad) || !Same(dd, app) || !Same(dd, loc) || !Directory.Exists(dd) || Directory.GetFileSystemEntries(dd).Length != 0) {
        Console.Error.WriteLine("isolation broken");
        return 3;
      }
    }
    string line;
    while ((line = Console.In.ReadLine()) != null) {
      if (Mode != "silent" && line.Contains("\"initialize\"")) {
        Console.Out.WriteLine("{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"protocolVersion\":\"2024-11-05\",\"capabilities\":{},\"serverInfo\":{\"name\":\"" + (Mode == "wrongName" ? "other" : "noted") + "\",\"version\":\"@VERSION@\"}}}");
        Console.Out.Flush();
      }
    }
    return 0;
  }
}
'@
  $safe = { param($s) ($s -replace '[^A-Za-z0-9 ._-]', '_') }
  $src = $template.Replace('@PAYLOAD@', (& $safe $Payload)).Replace('@MODE@', $Mode).Replace('@VERSION@', (& $safe $Version))
  $key = Get-TextHash ($src + '/platform:x64')
  $cache = Join-Path $global:NotedRealEnv.TempPath 'noted-fake-mcp-cache'
  Assert-ScratchPath $cache 'fake server cache'
  New-Item -ItemType Directory -Force $cache | Out-Null
  $built = Join-Path $cache "$($key.Replace('-', '').Substring(0, 24)).exe"
  if (-not (Test-Path -LiteralPath $built)) {
    # Add-Type -OutputType ConsoleApplication writes a DLL in Windows
    # PowerShell 5.1, so the .NET Framework's own compiler is run.
    $csc = Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
    # PowerShell 7 runs on .NET, whose folder has no such compiler.
    if (-not (Test-Path -LiteralPath $csc)) { $csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe' }
    $id = [guid]::NewGuid().ToString('N')
    $part = Join-Path $cache "$id.exe"
    $cs = Join-Path $cache "$id.cs"
    [IO.File]::WriteAllText($cs, $src)
    # x64: an AnyCPU .NET Framework exe is a 32-bit (I386) image, which the
    # runnable-image check refuses on a 64-bit OS, as it must.
    $log = & $csc /nologo /target:exe /platform:x64 "/out:$part" $cs 2>&1
    Remove-Item -LiteralPath $cs -Force
    if (-not (Test-Path -LiteralPath $part)) { throw "the fake server did not compile: $($log -join ' ')" }
    # Another run may have built the same file meanwhile: keep that one.
    try { Move-Item -LiteralPath $part $built -ErrorAction Stop } catch {
      if (-not (Test-Path -LiteralPath $built)) { throw }
    }
    Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
  }
  New-Item -ItemType Directory -Force (Split-Path -Parent $Path) | Out-Null
  Copy-Item -LiteralPath $built $Path -Force
}

# The Windows events a "this application could not be started" dialog leaves:
# Application log, provider 'Wow64 Emulation Layer', id 1109, and System log,
# provider 'Application Popup'. Returns those since $Since whose text names a
# path under $Roots (the 8.3 form of a root counts too). $Query, for tests,
# replaces the log read: a scriptblock taking ($Since) that returns events.
function Get-DialogEvent([datetime]$Since, [string[]]$Roots, [scriptblock]$Query) {
  $needles = @()
  foreach ($r in $Roots) {
    if (-not $r) { continue }
    $full = [IO.Path]::GetFullPath($r).TrimEnd('\')
    $needles += $full
    try { $needles += (New-Object -ComObject Scripting.FileSystemObject).GetFolder($full).ShortPath } catch { }
  }
  $events = if ($Query) { & $Query $Since } else {
    @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; ProviderName = 'Wow64 Emulation Layer'; Id = 1109; StartTime = $Since } -ErrorAction SilentlyContinue) +
    @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Application Popup'; StartTime = $Since } -ErrorAction SilentlyContinue)
  }
  @($events | Where-Object {
      $m = [string]$_.Message
      $hit = $false
      foreach ($n in $needles) { if ($n -and $m.IndexOf($n, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $hit = $true } }
      $hit
    })
}

# The launcher the tests start every exe through is the production one
# (mcp-install.ps1: Test-RunnableImage and Start-CheckedProcess), so a test
# runs exactly the check and the error mode the installer does. Loaded on
# demand, because Remove-ImportedScriptFunction removes imported functions.
function Initialize-Launcher {
  if (-not (Get-Command Start-CheckedProcess -ErrorAction SilentlyContinue) -or -not (Get-Command Test-RunnableImage -ErrorAction SilentlyContinue)) {
    Import-ScriptFunction (Join-Path (Split-Path -Parent $PSScriptRoot) 'mcp-install.ps1') 'Test-RunnableImage', 'Start-CheckedProcess'
  }
}

# Throws, starting nothing, unless $Path is a program image this machine runs
# (and is under the temp folder). Every exe a test may start passes this first.
function Assert-RunnableImage([string]$Path) {
  Assert-ScratchPath $Path 'exe'
  Initialize-Launcher
  $r = Test-RunnableImage $Path
  if (-not $r.Ok) { throw "scratch guard: refusing to start '$Path': $($r.Error)" }
}

# Hands a scratch file straight to the launcher, with no check of its own, to
# test the launcher's refusal: a text file must throw from Start-CheckedProcess
# itself. Returns the process when it started (a test must not call it on a
# file it expects to run).
function Invoke-CheckedStart([string]$Path) {
  Assert-ScratchPath $Path 'exe'
  Initialize-Launcher
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = $Path
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  Start-CheckedProcess $psi
}

# Starts a fake server (checked, through Start-CheckedProcess) with
# --error-mode and returns what it reports as its inherited error mode, with
# this process's error mode before and after: @{ Child; Before; After }.
function Get-LaunchedErrorMode([string]$Path) {
  Assert-RunnableImage $Path
  if (-not ('NotedErrorModeProbe' -as [type])) {
    Add-Type -TypeDefinition 'using System.Runtime.InteropServices; public static class NotedErrorModeProbe { [DllImport("kernel32.dll")] static extern uint SetErrorMode(uint mode); public static uint Get() { uint m = SetErrorMode(0); SetErrorMode(m); return m; } }'
  }
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = $Path
  $psi.Arguments = '--error-mode'
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true
  $before = [NotedErrorModeProbe]::Get()
  $p = Start-CheckedProcess $psi
  try {
    $said = $p.StandardOutput.ReadToEnd()
    [void]$p.WaitForExit(5000)
  } finally { $p.Dispose() }
  @{ Child = [uint32]$said.Trim(); Before = $before; After = [NotedErrorModeProbe]::Get() }
}

# Starts a scratch exe (a fake server) with stdin held open, and waits until
# it has answered `initialize` (so its image is loaded). Returns the process.
function Start-ScratchExe([string]$Path, [string[]]$ArgList = @()) {
  Assert-ScratchPath $Path 'exe'
  Assert-RunnableImage $Path
  $psi = New-Object Diagnostics.ProcessStartInfo
  $psi.FileName = $Path
  $psi.Arguments = (@('--no-isolation-check') + $ArgList) -join ' '
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardInput = $true
  $psi.RedirectStandardOutput = $true
  $p = Start-CheckedProcess $psi
  $p.StandardInput.WriteLine('{"jsonrpc":"2.0","id":1,"method":"initialize"}')
  $p.StandardInput.Flush()
  [void]$p.StandardOutput.ReadLineAsync().Wait(5000)
  $p
}

# Ends a process Start-ScratchExe started: stdin closed, then waited for.
function Stop-ScratchExe($Process) {
  try { $Process.StandardInput.Close() } catch { }
  if (-not $Process.WaitForExit(5000)) { $Process.Kill(); [void]$Process.WaitForExit(5000) }
  $Process.Dispose()
}

# A fake `claude` command: appends "<CLAUDE_CONFIG_DIR>|<arguments>" to
# <dir>\claude.log and exits 0. Returns its path.
function New-FakeClaude([string]$Dir) {
  Assert-ScratchPath $Dir 'fake claude folder'
  New-Item -ItemType Directory -Force $Dir | Out-Null
  $cmd = Join-Path $Dir 'claude.cmd'
  [IO.File]::WriteAllText($cmd, "@echo off`r`necho %CLAUDE_CONFIG_DIR%^|%*>>`"%~dp0claude.log`"`r`nexit /b 0`r`n")
  $cmd
}

# mcp-install.ps1's held files without Win32, for a suite that runs where there is
# none: a hold is a path, and a rename never replaces.
function Add-FakeHeldFile {
  if ('NotedHeldFile' -as [type]) { return }
  Add-Type -TypeDefinition @'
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
}

# The watcher of run-integration-tests.ps1 (its C# in $Source) with fake reads
# in place of Windows: Watch is the watcher, Reads the fake. A test sets the
# fields of Reads.Apps[id] (made with Reads.Add) while the watcher runs.
function New-FakeAppWatch([string]$Source, [string]$AppDir, [string]$Log, [int[]]$Before = @()) {
  Assert-ScratchPath $Log 'watcher log'
  if (-not ('NotedFakeReads' -as [type])) {
    Add-Type -TypeDefinition ($Source.Replace('NotedAppWatch', 'NotedFakeWatch') + @'

public sealed class NotedFakeReads : NotedFakeWatch.Reads {
  public sealed class App {
    public string Path; public volatile bool Ended; public volatile int Code; public long EndTime; public volatile int Window;
    public volatile bool IsHung, NoExitCode, EndsInWindowRead;
  }
  public readonly System.Collections.Concurrent.ConcurrentDictionary<int, App> Apps = new System.Collections.Concurrent.ConcurrentDictionary<int, App>();
  public volatile int ForegroundWindow = 7;
  public volatile int Released;
  public App Add(int id, string path) { App a = new App(); a.Path = path; Apps[id] = a; return a; }
  public override string RealPath(string dir) { return dir; }
  public override int[] Ids() {
    List<int> ids = new List<int>();
    foreach (KeyValuePair<int, App> p in Apps) { if (!p.Value.Ended) ids.Add(p.Key); }
    return ids.ToArray();
  }
  public override IntPtr Open(int id) { return new IntPtr(id); }
  public override void Release(IntPtr h) { Released++; }
  public override string ImagePath(IntPtr h) { return Apps[(int)h].Path; }
  public override bool HasEnded(IntPtr h, int ms) { return Apps[(int)h].Ended; }
  public override int ExitCode(IntPtr h) {
    if (Apps[(int)h].NoExitCode) throw new Win32Exception(5, "no exit code");
    return Apps[(int)h].Code;
  }
  public override void Times(IntPtr h, out long start, out long end) { start = 0; end = Apps[(int)h].EndTime; }
  public override IntPtr MainWindow(int id) {
    App a = Apps[id];
    if (a.EndsInWindowRead) { a.Ended = true; throw new InvalidOperationException("the process has exited"); }
    return new IntPtr(a.Window);
  }
  public override bool Hung(IntPtr window) {
    foreach (App a in Apps.Values) { if (a.Window == (int)window) return a.IsHung; }
    return false;
  }
  public override IntPtr Foreground(out int owner) {
    owner = ForegroundWindow;
    if (owner < 0) throw new InvalidOperationException("no foreground");
    return new IntPtr(owner);
  }
  public override string Name(int id) { return "app" + id; }
}
'@)
  }
  $reads = New-Object NotedFakeReads
  foreach ($id in $Before) { [void]$reads.Add($id, "$AppDir\build\windows\noted.exe") }
  [pscustomobject]@{ Watch = (New-Object NotedFakeWatch $AppDir, $Log, $reads); Reads = $reads }
}

# The guarded in-process functions: parameter names in order. A call must give
# every one, by name or position (a named argument counts once).
$script:GuardedFunctions = @{
  'install-mcpserver'        = @('Source', 'Root')
  'get-mcpserverversion'     = @('Exe', 'EmptyDir')
  'get-mcpexpectedversion'   = @('Exe', 'Pubspec')
  'publish-configbytes'      = @('Tmp', 'Path', 'Displaced')
  'get-desktopconfigtarget'  = @('AppData', 'LocalAppData', 'Override')
  'write-desktopconfig'      = @('Path', 'Name', 'Exe')
  'test-mcpentry'            = @('Path', 'Name')
  'read-configbytes'         = @('Path')
  'new-oldroots'             = @('LocalAppData', 'Desktop', 'Programs', 'Taskbar', 'ClassesKey', 'SetupMutex', 'ClientConfig', 'Self')
}
# Further named parameters of a guarded function that name no real target (a
# version, a wait, the folder the probe makes its empty folder in), allowed.
$script:GuardedOptional = @{
  'install-mcpserver'    = @('ExpectVersion', 'LockWait', 'ProbeRoot', 'ProbeTimeout', 'Status', 'SourceHold', 'SourceError', 'UpgradeOnly')
  'get-mcpserverversion' = @('TimeoutSec')
  'get-mcpexpectedversion' = @('Expect', 'Holds')
}

# Finds the ways a suite starts a script, or runs script text, other than
# through Invoke-ScratchScript, Invoke-ScratchPowerShell and
# Import-ScriptFunction. Returns one line per finding ("line N: what"); a file
# that does not parse is a finding. Flags:
#   * `&` or `.` on anything but a plain command name (a variable, a path, a
#     string, a parenthesis, a script block), and a command name that is a
#     path or ends in .ps1 .exe .cmd .bat;
#   * powershell, pwsh, cmd, Start-Process (saps, start), Start-Job (sajb),
#     Start-ThreadJob, Invoke-Command (icm), Invoke-Expression (iex),
#     Invoke-Item, Add-Type, Set-Alias and New-Alias, and New-Object of a COM
#     object or a process;
#   * [scriptblock]::Create, .InvokeScript, .NewScriptBlock, .AddScript,
#     .Invoke() and friends, and the types System.Diagnostics.Process, its
#     ProcessStartInfo and PowerShell;
#   * a call to one of the guarded functions (above) that leaves a target
#     argument out, uses splatting, or passes $env:APPDATA, LOCALAPPDATA,
#     USERPROFILE, CLAUDE_CONFIG_DIR or HOME.
# Not seen: a bare command name that is really an exe or script on PATH (a
# test fake is a function, and there is no way to tell them apart here),
# script text run by something not listed (a module, Invoke-Pester on another
# file, a COM or .NET type not listed), and what a function defined in
# another file does. The guard is therefore a fence for mistakes, not a proof;
# the runtime snapshot is the second layer.
function Get-UnsafeLaunches([string]$Path) {
  $errors = $null
  $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$errors)
  $found = @()
  if ($errors -and @($errors).Count -gt 0) { return @("line $(@($errors)[0].Extent.StartLineNumber): the file does not parse") }
  $launchers = 'powershell', 'powershell.exe', 'pwsh', 'pwsh.exe', 'cmd', 'cmd.exe', 'start-process', 'saps', 'start', 'start-job', 'sajb', 'start-threadjob', 'invoke-expression', 'iex', 'invoke-command', 'icm', 'invoke-item', 'ii', 'add-type', 'set-alias', 'new-alias', 'sal', 'nal', 'claude', 'claude.cmd', 'claude.exe', 'npx', 'npx.cmd', 'node', 'node.exe', 'reg', 'reg.exe', 'setx', 'setx.exe', 'npm', 'npm.cmd', 'bunx', 'bun', 'bun.exe'
  $badTypes = '^(system\.)?(diagnostics\.process|diagnostics\.processstartinfo|management\.automation\.powershell|management\.automation\.runspaces\..*|powershell)$'
  $badMembers = 'invokescript', 'newscriptblock', 'addscript', 'invoke', 'invokereturnasis', 'invokewithcontext', 'invokecommand'
  $envRef = '\$env:(APPDATA|LOCALAPPDATA|USERPROFILE|CLAUDE_CONFIG_DIR|HOME)\b'

  foreach ($c in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)) {
    $line = $c.Extent.StartLineNumber
    $first = $c.CommandElements[0]
    $name = $c.GetCommandName()
    $lower = if ($name) { $name.ToLowerInvariant() } else { $null }
    if ($lower -and $launchers -contains $lower) { $found += "line ${line}: starts a program or runs text with '$name'"; continue }
    if ($lower -eq 'new-object' -and $c.Extent.Text -match '(?i)comobject|diagnostics\.process|processstartinfo') { $found += "line ${line}: New-Object of a COM object or a process"; continue }
    if ($name -and ($name -match '\.(ps1|exe|cmd|bat|com)$' -or $name -match '[\\/]')) { $found += "line ${line}: starts '$name' directly"; continue }
    if ($c.InvocationOperator -ne 'Unknown') {
      $plain = $first -is [Management.Automation.Language.StringConstantExpressionAst] -and $first.StringConstantType -eq 'BareWord' -and $first.Value -match '^[A-Za-z_][\w-]*$'
      $guardLoad = $c.Extent.Text -match "^\.\s*\(Join-Path \`$PSScriptRoot 'ScratchGuard\.ps1'\)\s*$"
      if (-not $plain -and -not $guardLoad) {
        $what = if ($first -is [Management.Automation.Language.VariableExpressionAst]) { "calls the script held in `$$($first.VariablePath.UserPath) directly" } else { "uses '$($c.InvocationOperator)' on '$($first.Extent.Text)', not a plain function name" }
        $found += "line ${line}: $what"
        continue
      }
    }
    if ($lower -and $script:GuardedFunctions.ContainsKey($lower)) {
      $params = $script:GuardedFunctions[$lower]
      $named = @(); $pos = 0; $bad = $false
      $els = @($c.CommandElements | Select-Object -Skip 1)
      for ($i = 0; $i -lt $els.Count; $i++) {
        $e = $els[$i]
        if ($e -is [Management.Automation.Language.CommandParameterAst]) {
          $m = @($params | Where-Object { $_ -like "$($e.ParameterName)*" })
          $o = @(@($script:GuardedOptional[$lower]) | Where-Object { $_ -and $_ -like "$($e.ParameterName)*" })
          $exact = @($params | Where-Object { $_ -eq $e.ParameterName })
          if ($exact.Count -eq 1) { $named += $exact[0] }
          elseif ($m.Count -eq 1 -and $o.Count -eq 0) { $named += $m[0] }
          elseif ($m.Count -eq 0 -and $o.Count -eq 1) { }
          else { $bad = $true }
          if (-not $e.Argument) { $i++ }
        } elseif ($e -is [Management.Automation.Language.VariableExpressionAst] -and $e.Splatted) { $bad = $true }
        else { $pos++ }
      }
      $rest = @($params | Where-Object { $named -notcontains $_ })
      if ($bad -or $pos -lt $rest.Count) { $found += "line ${line}: $name without every target argument ($($params -join ', ')) given explicitly" }
      elseif ($c.Extent.Text -match $envRef) { $found += "line ${line}: $name given the real environment" }
    }
  }
  foreach ($m in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
    $line = $m.Extent.StartLineNumber
    $member = "$($m.Member.Extent.Text)".Trim("'", '"').ToLowerInvariant()
    $typeName = if ($m.Expression -is [Management.Automation.Language.TypeExpressionAst]) { $m.Expression.TypeName.FullName.ToLowerInvariant() } else { $null }
    if ($typeName -match '^(system\.management\.automation\.)?scriptblock$' -and $member -eq 'create') { $found += "line ${line}: [scriptblock]::Create runs script text"; continue }
    if ($typeName -match '(^|\.)process$' -and $member -eq 'start') { $found += "line ${line}: [Process]::Start starts a program"; continue }
    if ($badMembers -contains $member) { $found += "line ${line}: .$($m.Member.Extent.Text)() runs code" }
  }
  foreach ($t in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.TypeExpressionAst] }, $true)) {
    if ($t.TypeName.FullName -match $badTypes) { $found += "line $($t.Extent.StartLineNumber): uses the type [$($t.TypeName.FullName)]" }
  }
  $found | Select-Object -Unique
}
