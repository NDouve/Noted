# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Runs the Windows integration suite (app/integration_test, decision 0088),
  one test file per `flutter test` run, with a scratch APPDATA and
  LOCALAPPDATA.

.DESCRIPTION
  Run it from app/. Without arguments it runs every *_test.dart directly in
  integration_test. integration_test/android is for the Android emulator and is
  never passed on Windows. Each file runs alone, one after another, in its own
  `flutter test <file> -d windows`, never as a folder. The exit code is 1 if
  any file failed (the others still run), and the summary names each file's
  result.

  Arguments: test files and folders (a folder is expanded to its *_test.dart
  files, without any android folder) and `--long` options, which are passed to
  every run. An argument is never the value of the option before it: write
  `--plain-name=<value>` (a bare option that needs a value, a bare `--`,
  --device-id, --help and --version are refused, exit 2). integration_test/android,
  in any spelling (slashes, case, `.` and `..` parts), is refused by name
  (exit 2). Any other argument that starts with a single dash is refused
  (exit 2): PowerShell would take `-d` for an abbreviation of -DryRun and the
  run would do nothing, so the script reads its arguments itself and knows only
  -DryRun. The device is always windows.

  APPDATA and LOCALAPPDATA are always new scratch folders, whether or not
  another Noted is running: the test app takes its data folder from APPDATA
  (the Windows runner's single-instance mutex is keyed on it, so with the real
  one a running Noted would take over the launch) and writes under
  LOCALAPPDATA (the MCP alias store), and a test app must never touch the real
  ones. The pub cache lives under LOCALAPPDATA by default, so PUB_CACHE is
  pointed at the real one (LOCALAPPDATA\Pub\Cache) unless it is already set.
  FLUTTER_SUPPRESS_ANALYTICS=true is set for the run, since a scratch APPDATA
  loses the user's analytics opt-out. Windows known-folder APIs and Credential
  Manager ignore these variables, so a test that calls main() is not isolated
  from secure storage. The variables are restored afterwards, also on failure, and only the
  scratch folders the script made are removed. The tests keep their own data in
  temp folders either way (Env.assertIsolated).

  Before the build, a build/windows/x64/CMakeCache.txt that names a C or C++
  compiler or a linker that no longer exists (a Visual Studio update moves
  them) is deleted, with the CMakeFiles folder beside it, so CMake configures
  again. Nothing else is deleted.

.PARAMETER DryRun
  Print the `flutter test` runs that would happen, then "scratch", and stop.

.EXAMPLE
  powershell -File scripts\run-integration-tests.ps1 integration_test\checklist_test.dart
#>
# No param block: with one, PowerShell binds `-d` to -DryRun by prefix.
$DryRun = $false
$TestArgs = @()
foreach ($a in $args) {
  # An unquoted comma makes an array (`--plain-name=a,b`): joined with a space it would change the value.
  if ($a -is [array]) { $a = $a -join ',' }
  if ("$a" -ieq '-DryRun') { $DryRun = $true }
  elseif ("$a" -match '^-[^-]') {
    [Console]::Error.WriteLine("Unknown argument '$a'. The only option is -DryRun; other arguments are test files or --long flutter options (the device is always windows).")
    exit 2
  }
  else { $TestArgs += "$a" }
}

# The path's segments, lower-cased, with `.`, empty parts and trailing dots and
# spaces dropped and `..` resolved: how Windows reads the name.
function Get-PathSegments([string]$Path) {
  $out = New-Object Collections.Generic.List[string]
  foreach ($p in ($Path -split '[\\/]')) {
    if ($p -ne '..') { $p = $p.TrimEnd('.', ' ').ToLowerInvariant() }
    if ($p -eq '') { continue }
    if ($p -eq '..') { if ($out.Count -gt 0) { $out.RemoveAt($out.Count - 1) }; continue }
    $out.Add($p)
  }
  , $out.ToArray()
}

# True when the path names integration_test/android or something inside it.
function Test-AndroidPath([string]$Path) {
  $seg = Get-PathSegments $Path
  for ($i = 0; $i -lt $seg.Count - 1; $i++) {
    if ($seg[$i] -eq 'integration_test' -and $seg[$i + 1] -eq 'android') { return $true }
  }
  $false
}

# Deletes build/windows/x64/CMakeCache.txt (and CMakeFiles beside it) when it
# names a C or C++ compiler or a linker by a path that doesn't exist any more.
# Returns $true when it deleted.
function Remove-StaleCmakeCache([string]$AppDir) {
  $dir = Join-Path $AppDir 'build\windows\x64'
  $cache = Join-Path $dir 'CMakeCache.txt'
  if (-not (Test-Path -LiteralPath $cache -PathType Leaf)) { return $false }
  $stale = $null
  foreach ($line in @(Get-Content -LiteralPath $cache -Encoding UTF8)) {
    if ($line -match '^(CMAKE_C_COMPILER|CMAKE_CXX_COMPILER|CMAKE_LINKER):[A-Z]+=(.+)$') {
      $path = $Matches[2].Trim().Trim('"')
      # Only a full path can be checked (not NOTFOUND or a bare name).
      if ([IO.Path]::IsPathRooted($path) -and -not (Test-Path -LiteralPath $path)) { $stale = "$($Matches[1]) $path"; break }
    }
  }
  if (-not $stale) { return $false }
  Remove-Item -LiteralPath $cache -Force -ErrorAction Stop
  $files = Join-Path $dir 'CMakeFiles'
  if (Test-Path -LiteralPath $files -PathType Container) { Remove-Item -LiteralPath $files -Recurse -Force }
  Write-Host "Deleted the stale $cache (and CMakeFiles): $stale no longer exists."
  $true
}


# Runs every test file alone and returns the exit code: 0, 1 when a file
# failed or flutter could not be run, 2 for a refused argument or nothing to run.
function Invoke-IntegrationRun([string[]]$TestArgs, [bool]$DryRun) {
  $files = New-Object Collections.Generic.List[string]
  $options = New-Object Collections.Generic.List[string]
  $given = $false
  $valueOptions = 'name', 'plain-name', 'tags', 'exclude-tags', 'dart-define', 'dart-define-from-file', 'reporter', 'file-reporter', 'timeout', 'concurrency', 'flavor', 'device-user', 'shard-index', 'total-shards', 'test-randomize-ordering-seed', 'coverage-path', 'coverage-package', 'dds-port', 'debug-logs-dir', 'enable-experiment', 'packages', 'platform', 'wrap-column', 'frontend-server-starter-path'
  $here = (Get-Location).ProviderPath
  # The android check by text and by full path (the current folder may be inside android).
  $isAndroid = {
    param([string]$p)
    if (Test-AndroidPath $p) { return $true }
    try {
      $full = [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $here $p }))
      return (Test-AndroidPath $full)
    } catch { return $false }
  }
  $refuseAndroid = { param([string]$a) [Console]::Error.WriteLine("Refused '$a': integration_test/android is for the Android emulator and is never run on Windows.") }
  foreach ($a in $TestArgs) {
    if ($a -match '^-') {
      $eq = $a.IndexOf('=')
      $name = $(if ($eq -ge 0) { $a.Substring(0, $eq) } else { $a }).ToLowerInvariant()
      $val = if ($eq -ge 0) { $a.Substring($eq + 1) } else { $null }
      $bare = $name -replace '^--', ''
      $msg = $null
      if ($a -eq '--') { $msg = "a bare '--' is not accepted" }
      elseif ($bare -eq 'device-id') { $msg = 'the device is always windows' }
      elseif ($bare -eq 'help' -or $bare -eq 'version') { $msg = "'$a' would be passed to every run and no test would run; use Get-Help for this script" }
      elseif ($null -eq $val -and ($valueOptions -contains $bare -or $bare -match '^local-(engine|web-sdk)')) { $msg = "an option's value is part of it: write $name=<value>" }
      if ($a.Contains('"')) { $msg = 'a double quote cannot be passed on safely; leave it out (a value with a space needs no quotes inside the argument)' }
      if ($msg) { [Console]::Error.WriteLine("Refused '$a': $msg."); return 2 }
      if ($val -and (& $isAndroid $val)) { & $refuseAndroid $a; return 2 }
      $options.Add($a)
      continue
    }
    if ([string]::IsNullOrWhiteSpace($a) -or $a.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0) {
      [Console]::Error.WriteLine("Refused '$a': not a usable file or folder name.")
      return 2
    }
    if (& $isAndroid $a) { & $refuseAndroid $a; return 2 }
    if (Test-Path -LiteralPath $a -PathType Container) {
      $given = $true
      $base = $a.TrimEnd('\', '/')
      $root = (Resolve-Path -LiteralPath $a).Path.TrimEnd('\')
      foreach ($f in @(Get-ChildItem -LiteralPath $a -Recurse -File -Filter '*_test.dart' | Sort-Object FullName)) {
        $rel = $f.FullName.Substring($root.Length).TrimStart('\')
        if (@((Get-PathSegments $rel) | Select-Object -SkipLast 1) -contains 'android') { continue }
        if (Test-AndroidPath $f.FullName) { continue }
        $files.Add($base + '\' + $rel)
      }
    }
    elseif (($a -match '(?i)\.dart$') -and (Test-Path -LiteralPath $a -PathType Leaf)) { $given = $true; $files.Add($a) }
    else {
      [Console]::Error.WriteLine("Refused '$a': not an existing .dart file or folder (options start with --).")
      return 2
    }
  }
  if (-not $given -and (Test-Path -LiteralPath 'integration_test' -PathType Container)) {
    foreach ($f in @(Get-ChildItem -LiteralPath 'integration_test' -File -Filter '*_test.dart' | Sort-Object Name)) { $files.Add('integration_test\' + $f.Name) }
  }
  $files = @($files | Select-Object -Unique)
  if ($files.Count -eq 0) {
    [Console]::Error.WriteLine('No integration test files found (run it from app/).')
    return 2
  }
  if ($DryRun) {
    foreach ($f in $files) { "flutter test $f $($options -join ' ') -d windows" | Out-Host }
    'scratch' | Out-Host
    return 0
  }
  if (-not (Get-Command flutter -ErrorAction SilentlyContinue)) {
    [Console]::Error.WriteLine('flutter was not found on PATH: nothing was run.')
    return 1
  }

  Remove-StaleCmakeCache (Get-Location).Path | Out-Null

  $names = 'APPDATA', 'LOCALAPPDATA', 'PUB_CACHE', 'FLUTTER_SUPPRESS_ANALYTICS'
  $old = @{}
  foreach ($n in $names) { $old[$n] = [Environment]::GetEnvironmentVariable($n) }
  $tmp = [IO.Path]::GetTempPath()
  $scratchApp = Join-Path $tmp ('noted_it_appdata_' + [guid]::NewGuid().ToString('N'))
  $scratchLocal = Join-Path $tmp ('noted_it_localappdata_' + [guid]::NewGuid().ToString('N'))
  $made = @()
  $results = @()
  try {
    if (-not $old['PUB_CACHE'] -and $old['LOCALAPPDATA']) { $env:PUB_CACHE = Join-Path $old['LOCALAPPDATA'] 'Pub\Cache' }
    # A scratch APPDATA has no analytics opt-out of the user's: keep the tool quiet.
    $env:FLUTTER_SUPPRESS_ANALYTICS = 'true'
    foreach ($d in $scratchApp, $scratchLocal) { New-Item -ItemType Directory -Force $d | Out-Null; $made += $d }
    $env:APPDATA = $scratchApp
    $env:LOCALAPPDATA = $scratchLocal
    foreach ($f in $files) {
      $global:LASTEXITCODE = $null
      $code = -1
      try {
        # Out-Host keeps flutter's output out of this function's return value.
        & flutter test $f @options -d windows | Out-Host
        if ($null -ne $LASTEXITCODE) { $code = $LASTEXITCODE }
      } catch { [Console]::Error.WriteLine("flutter could not be run: $_") }
      $results += [pscustomobject]@{ File = $f; Exit = $code }
    }
  } finally {
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $old[$n]) }
    foreach ($d in $made) { if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue } }
  }
  Write-Host 'Integration test summary:'
  foreach ($r in $results) { Write-Host ('  {0}  {1}' -f $(if ($r.Exit -eq 0) { 'PASS' } else { "FAIL (exit $($r.Exit))" }), $r.File) }
  if ($results.Count -lt $files.Count -or @($results | Where-Object { $_.Exit -ne 0 }).Count -gt 0) { return 1 }
  0
}

if ($MyInvocation.InvocationName -eq '.') { return }

exit (Invoke-IntegrationRun $TestArgs $DryRun)
