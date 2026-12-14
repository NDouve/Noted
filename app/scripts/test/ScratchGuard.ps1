# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Shared by the Pester suites in this folder (dot-sourced): the guard that
  keeps every test away from the real user settings.

.DESCRIPTION
  The real targets are Claude Code's MCP list (%USERPROFILE%\.claude.json or
  CLAUDE_CONFIG_DIR), Claude desktop's config (%APPDATA%\Claude and the
  packaged copy under %LOCALAPPDATA%\Packages), the MCP copy in
  %LOCALAPPDATA%\Noted\mcp and Noted's data in %APPDATA%\Noted.

  Static: a test starts a script under test only through Invoke-ScratchScript
  or Invoke-ScratchPowerShell. They require every target parameter of the
  script, refuse a path outside the temp folder (or one on a real target) and
  point APPDATA, LOCALAPPDATA, USERPROFILE and CLAUDE_CONFIG_DIR at scratch
  folders for the run. Get-UnsafeLaunches finds a suite that starts a script
  any other way; the guard Describe in register-mcp.tests.ps1 fails on one.

  Runtime: Get-RealTargetSnapshot records existence, size and time (never the
  contents) of the real files, and Assert-RealTargetsUntouched, run last in
  every suite, fails when one changed.
#>

# The real environment, taken once per Pester process, before any test
# changes it.
if (-not $global:NotedRealEnv) {
  $global:NotedRealEnv = @{
    AppData         = $env:APPDATA
    LocalAppData    = $env:LOCALAPPDATA
    UserProfile     = $env:USERPROFILE
    ClaudeConfigDir = $env:CLAUDE_CONFIG_DIR
  }
}

# The target parameters each script under test must be given.
$script:ScriptTargets = @{
  'register-mcp.ps1'        = @('AppData', 'LocalAppData', 'ClaudeCommand', 'ClaudeConfigDir')
  'package-windows.ps1'     = @('LocalAppData')
  'install-shortcuts.ps1'   = @('LocalAppData')
  'run-integration-tests.ps1' = @()
}

function Get-FullPath([string]$Path) {
  [IO.Path]::GetFullPath($Path).TrimEnd('\')
}

function Test-UnderPath([string]$Path, [string]$Root) {
  if (-not $Root) { return $false }
  $p = Get-FullPath $Path
  $r = Get-FullPath $Root
  $p.Equals($r, 'OrdinalIgnoreCase') -or $p.StartsWith($r + '\', 'OrdinalIgnoreCase')
}

# The real folders and files a test must never use.
function Get-RealRoots {
  $r = $global:NotedRealEnv
  $roots = @()
  if ($r.AppData) { $roots += $r.AppData }
  if ($r.LocalAppData) {
    $roots += (Join-Path $r.LocalAppData 'Noted'), (Join-Path $r.LocalAppData 'Packages'), (Join-Path $r.LocalAppData 'AnthropicClaude')
  }
  if ($r.UserProfile) { $roots += (Join-Path $r.UserProfile '.claude'), (Join-Path $r.UserProfile '.claude.json') }
  if ($r.ClaudeConfigDir) { $roots += $r.ClaudeConfigDir }
  $roots
}

# Throws unless $Path is under the temp folder and not on a real target.
function Assert-ScratchPath([string]$Path, [string]$What = 'path') {
  if (-not $Path) { throw "scratch guard: $What is empty" }
  if (-not (Test-UnderPath $Path ([IO.Path]::GetTempPath()))) { throw "scratch guard: $What '$Path' is outside the temp folder" }
  foreach ($root in Get-RealRoots) {
    if (Test-UnderPath $Path $root) { throw "scratch guard: $What '$Path' is on a real target ($root)" }
  }
}

function Get-RealTargetFiles {
  $r = $global:NotedRealEnv
  $files = @()
  if ($r.UserProfile) { $files += Join-Path $r.UserProfile '.claude.json' }
  if ($r.ClaudeConfigDir) { $files += Join-Path $r.ClaudeConfigDir '.claude.json' }
  if ($r.AppData) {
    $files += Join-Path $r.AppData 'Claude\claude_desktop_config.json'
    $files += Join-Path $r.AppData 'Noted\settings.json'
    $files += Join-Path $r.AppData 'Noted\binders.json'
  }
  if ($r.LocalAppData) {
    $files += Join-Path $r.LocalAppData 'Noted\mcp\noted_mcp.exe'
    foreach ($pkg in @(Get-ChildItem -LiteralPath (Join-Path $r.LocalAppData 'Packages') -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue)) {
      $files += Join-Path $pkg.FullName 'LocalCache\Roaming\Claude\claude_desktop_config.json'
    }
  }
  $files
}

# Existence, size and time of the real files; never their contents.
function Get-RealTargetSnapshot {
  $snap = @{}
  foreach ($f in Get-RealTargetFiles) {
    $i = Get-Item -LiteralPath $f -ErrorAction SilentlyContinue
    $snap[$f] = if ($i) { "$($i.Length)|$($i.LastWriteTimeUtc.Ticks)" } else { 'absent' }
  }
  $snap
}

function Assert-RealTargetsUntouched($Before) {
  $now = Get-RealTargetSnapshot
  $changed = @($Before.Keys | Where-Object { $Before[$_] -ne $now[$_] })
  if ($changed.Count -gt 0) { throw "scratch guard: a real target changed during the tests: $($changed -join ', ')" }
}

# Runs a script under test in this process, with every target parameter given
# and the environment pointing at scratch folders under $Scratch. Returns the
# script's merged output. $Targets overrides the table (for guard tests).
function Invoke-ScratchScript([string]$Script, [hashtable]$Params = @{}, [string]$Scratch, [string[]]$Targets) {
  Assert-ScratchPath $Scratch 'Scratch'
  Assert-ScratchPath $Script 'script'
  if (-not $PSBoundParameters.ContainsKey('Targets')) {
    $name = Split-Path -Leaf $Script
    if ($name -eq 'run.ps1') { $name = 'run-integration-tests.ps1' }
    if (-not $script:ScriptTargets.ContainsKey($name)) { throw "scratch guard: '$name' is not a known script; add its target parameters to ScratchGuard.ps1" }
    $Targets = $script:ScriptTargets[$name]
  }
  foreach ($t in @($Targets) + @('DesktopConfig', 'ClaudeConfigDir', 'AppData', 'LocalAppData', 'ClaudeCommand')) {
    if ($Targets -contains $t -and -not $Params.ContainsKey($t)) { throw "scratch guard: -$t was not passed" }
    if ($Params.ContainsKey($t)) { Assert-ScratchPath ([string]$Params[$t]) "-$t" }
  }
  $saved = Set-ScratchEnv $Scratch
  try { & $Script @Params *>&1 } finally { Restore-ScratchEnv $saved }
}

# Runs a script in a child powershell with the same guard. $ArgList is passed
# after -File <script>; $Extra are more environment variables for the child.
function Invoke-ScratchPowerShell([string]$Script, [string[]]$ArgList = @(), [string]$Scratch, [hashtable]$Extra = @{}, [string]$WorkDir) {
  Assert-ScratchPath $Scratch 'Scratch'
  Assert-ScratchPath $Script 'script'
  $ps = (Get-Command powershell).Source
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

function Set-ScratchEnv([string]$Scratch) {
  $old = @{}
  $new = @{
    APPDATA           = Join-Path $Scratch 'env\AppData'
    LOCALAPPDATA      = Join-Path $Scratch 'env\Local'
    USERPROFILE       = Join-Path $Scratch 'env\User'
    CLAUDE_CONFIG_DIR = Join-Path $Scratch 'env\ClaudeConfig'
  }
  foreach ($k in $new.Keys) {
    $old[$k] = [Environment]::GetEnvironmentVariable($k)
    New-Item -ItemType Directory -Force $new[$k] | Out-Null
    Assert-ScratchPath $new[$k] $k
    [Environment]::SetEnvironmentVariable($k, $new[$k])
  }
  $old
}

function Restore-ScratchEnv($Old) {
  foreach ($k in $Old.Keys) { [Environment]::SetEnvironmentVariable($k, $Old[$k]) }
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

# Finds the ways a suite starts a script that bypass the helpers above.
# Returns one line per finding ("line N: what").
function Get-UnsafeLaunches([string]$Path) {
  $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
  $found = @()
  $launchers = 'powershell', 'powershell.exe', 'pwsh', 'pwsh.exe', 'cmd', 'cmd.exe', 'start-process', 'invoke-expression', 'iex', 'invoke-command', 'start'
  $scriptVars = '^(reg|pkg|script|ps|exe|scriptPath|regScript)$'
  $cmds = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)
  foreach ($c in $cmds) {
    $first = $c.CommandElements[0]
    $name = $c.GetCommandName()
    $line = $c.Extent.StartLineNumber
    if ($name -and $launchers -contains $name.ToLowerInvariant()) { $found += "line ${line}: starts a program with '$name'"; continue }
    if ($name -and $name -match '\.ps1$') { $found += "line ${line}: starts the script '$name' directly"; continue }
    if ($c.InvocationOperator -ne 'Unknown') {
      if ($first -is [Management.Automation.Language.VariableExpressionAst] -and $first.VariablePath.UserPath -match ('(^|:)' + $scriptVars.Trim('^$') + '$')) {
        $found += "line ${line}: calls the script held in `$$($first.VariablePath.UserPath) directly"
      } elseif ($first -is [Management.Automation.Language.StringConstantExpressionAst] -and $first.Value -match '\.ps1$') {
        $found += "line ${line}: calls the script '$($first.Value)' directly"
      }
    }
    if ($name -eq 'Update-McpCopy' -and @($c.CommandElements).Count -lt 3) {
      $found += "line ${line}: Update-McpCopy without an explicit root"
    }
  }
  $found
}
