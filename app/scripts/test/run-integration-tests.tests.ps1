# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Pester tests (Pester 3.4) for run-integration-tests.ps1: one flutter run per
  test file, integration_test/android never passed, APPDATA and LOCALAPPDATA
  always scratch and restored. No Noted and no real flutter is started: the
  script runs with -DryRun or with a fake flutter that logs its arguments and
  environment, or with a fake `flutter` function that prints given lines.

  Run: Invoke-Pester app\scripts\test\run-integration-tests.tests.ps1
#>
$script = Join-Path (Split-Path -Parent $PSScriptRoot) 'run-integration-tests.ps1'
. (Join-Path $PSScriptRoot 'ScratchGuard.ps1')
$script:realBefore = Get-RealTargetSnapshot

# What the script sees as "the real" APPDATA and LOCALAPPDATA in these tests:
# folders that do not exist, under the temp folder.
$fakeReal = Join-Path ([IO.Path]::GetTempPath()) 'noted-test-real'
$fakeRealApp = Join-Path $fakeReal 'AppData'
$fakeRealLocal = Join-Path $fakeReal 'Local'

# Defines one function of the script (globally) by parsing the file.
function Get-Fn([string]$Name) {
  Import-ScriptFunction $script $Name
}

$script:runFunctions = 'Get-PathSegments', 'Test-AndroidPath', 'Remove-StaleCmakeCache', 'Get-ExitMeaning', 'Get-RunEnd', 'Get-RunEvents', 'Format-RunEvent', 'Get-AppWatchSource', 'Start-AppWatch', 'Stop-AppWatch', 'Test-CrashCode', 'Get-RunVerdict', 'Get-AppEndText', 'Get-FailureReport', 'Invoke-TestFile', 'Invoke-IntegrationRun'

# Invoke-TestFile with a fake `flutter` function that prints $Lines and ends
# with $Code ($null: it sets none), and a fake Get-WinEvent that answers
# $Events, says there are none, or fails as a denied log does ($NoLog). With
# $Watch (New-Watch) the watcher is a fake that saw that; a text is why it
# did not start. No program is started.
function Invoke-FakeFile([string[]]$Lines, $Code, $Events, [switch]$NoLog, [switch]$Throws, [string[]]$Options = @(), $Watch) {
  foreach ($fn in $script:runFunctions) { Get-Fn $fn }
  if ($Watch) {
    $global:fakeWatch = $Watch
    function global:Start-AppWatch { $global:fakeWatch }
    if ($Watch -isnot [string]) { function global:Stop-AppWatch { $global:fakeWatch } }
  }
  $dir = Join-Path ([IO.Path]::GetTempPath()) ('noted-it-file-' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Force $dir | Out-Null
  $global:fakeFlutter = @{ Lines = $Lines; Code = $Code; Args = $null; Events = $Events; NoLog = [bool]$NoLog; Throws = [bool]$Throws; Filter = $null }
  function global:flutter {
    $global:fakeFlutter.Args = ($args | ForEach-Object { "$_" }) -join ' '
    if ($global:fakeFlutter.Throws) { throw 'no such program' }
    $global:fakeFlutter.Lines
    $global:LASTEXITCODE = $global:fakeFlutter.Code
  }
  function global:Get-WinEvent {
    param($FilterHashtable, $ErrorAction)
    $global:fakeFlutter.Filter = $FilterHashtable
    if ($global:fakeFlutter.NoLog) { throw 'Attempted to perform an unauthorized operation.' }
    if ($null -eq $global:fakeFlutter.Events) { Write-Error -Message 'No events were found.' -ErrorId 'NoMatchingEventsFound' -ErrorAction Stop }
    $global:fakeFlutter.Events
  }
  try {
    $log = Join-Path $dir 'a.log'
    $started = Get-Date
    $r = Invoke-TestFile 'a_test.dart' $Options $log 6>$null
    [pscustomobject]@{
      Result = $r
      Log = (@(Get-Content -LiteralPath $log) -join "`n")
      Args = $global:fakeFlutter.Args
      Since = $global:fakeFlutter.Filter.StartTime
      Started = $started
    }
  } finally {
    Remove-Item -Path function:flutter, function:Get-WinEvent
    Remove-Variable -Name fakeFlutter -Scope Global
    Remove-Variable -Name fakeWatch -Scope Global -ErrorAction SilentlyContinue
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
  }
}

# An app folder with test files (including one in android/, one that isn't a
# *_test.dart and an empty `test` folder) and a fake flutter that appends
# "<file>|<args>|APPDATA|LOCALAPPDATA|PUB_CACHE|FLUTTER_SUPPRESS_ANALYTICS" to
# %FAKE_LOG% and prints a failed test and exits 1 for a file named *fail*, else
# a pass.
function New-FakeApp {
  $dir = Join-Path ([IO.Path]::GetTempPath()) ('noted-it-fake-' + [guid]::NewGuid().ToString('N'))
  $it = Join-Path $dir 'app\integration_test'
  New-Item -ItemType Directory -Force (Join-Path $it 'android'), (Join-Path $dir 'app\scripts'), (Join-Path $dir 'app\test'), (Join-Path $dir 'bin') | Out-Null
  foreach ($f in 'a_test.dart', 'b_fail_test.dart', 'c_test.dart', 'perf_benchmark.dart', 'android\first_launch_save_test.dart') { Set-Content (Join-Path $it $f) 'x' }
  Copy-Item $script (Join-Path $dir 'app\scripts\run.ps1')
  Set-Content (Join-Path $dir 'bin\flutter.cmd') @(
    '@echo off',
    'echo %2^|%*^|%APPDATA%^|%LOCALAPPDATA%^|%PUB_CACHE%^|%FLUTTER_SUPPRESS_ANALYTICS%>>"%FAKE_LOG%"',
    'echo 00:01 +0: a test',
    'echo %2| findstr "fail" >nul && goto fail',
    'echo 00:02 +1: All tests passed!',
    'exit /b 0',
    ':fail',
    'echo 00:02 +0 -1: a test [E]',
    'echo 00:02 +0 -1: Some tests failed.',
    'exit /b 1')
  $dir
}

# Runs the script in a child process from a folder of the fake app (WorkDir,
# relative to app\). Lines are the fake flutter's log, one per invocation.
function Invoke-Fake([string[]]$ScriptArgs, [switch]$NoFlutter, [string]$WorkDir = '') {
  $dir = New-FakeApp
  try {
    $log = Join-Path $dir 'log.txt'
    $path = if ($NoFlutter) { "$env:SystemRoot\System32" } else { (Join-Path $dir 'bin') + ';' + $env:PATH }
    $extra = @{ FAKE_LOG = $log; NOTED_IT_LOG_DIR = (Join-Path $dir 'logs'); PATH = $path; APPDATA = $fakeRealApp; LOCALAPPDATA = $fakeRealLocal; PUB_CACHE = $null }
    $ErrorActionPreference = 'Continue'
    $out = Invoke-ScratchPowerShell (Join-Path $dir 'app\scripts\run.ps1') $ScriptArgs $dir $extra (Join-Path (Join-Path $dir 'app') $WorkDir)
    $code = $LASTEXITCODE
    [pscustomobject]@{
      Exit = $code
      Out = (@($out | ForEach-Object { "$_" }) -join "`n")
      Lines = @(if (Test-Path $log) { Get-Content $log })
    }
  } finally {
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
  }
}

# Invoke-IntegrationRun in this process, so the environment after it can be
# seen. Returns the code, the environment afterwards, the log, whether the
# scratch folders flutter saw are gone and whether a neighbouring
# noted_it_appdata_* folder (not the script's) survived.
function Invoke-InProcess([switch]$NoFlutter, [string[]]$RunArgs = @()) {
  foreach ($fn in $script:runFunctions) { Get-Fn $fn }
  $dir = New-FakeApp
  $neighbour = Join-Path ([IO.Path]::GetTempPath()) ('noted_it_appdata_' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Force $neighbour | Out-Null
  $names = 'PATH', 'FAKE_LOG', 'NOTED_IT_LOG_DIR', 'APPDATA', 'LOCALAPPDATA', 'PUB_CACHE', 'FLUTTER_SUPPRESS_ANALYTICS'
  $old = @{}; foreach ($n in $names) { $old[$n] = [Environment]::GetEnvironmentVariable($n) }
  try {
    $log = Join-Path $dir 'log.txt'
    $env:FAKE_LOG = $log
    $env:NOTED_IT_LOG_DIR = Join-Path $dir 'logs'
    if ($NoFlutter) { $env:PATH = "$env:SystemRoot\System32" } else { $env:PATH = (Join-Path $dir 'bin') + ';' + $env:PATH }
    Assert-ScratchPath $fakeRealApp 'fake APPDATA'
    Assert-ScratchPath $fakeRealLocal 'fake LOCALAPPDATA'
    $env:APPDATA = $fakeRealApp
    $env:LOCALAPPDATA = $fakeRealLocal
    $env:PUB_CACHE = $null
    $env:FLUTTER_SUPPRESS_ANALYTICS = 'false'
    $code = $null; $threw = $false; $msg = $null
    Push-Location (Join-Path $dir 'app')
    try {
      try { $code = @(Invoke-IntegrationRun $RunArgs $false 6>$null)[-1] } catch { $threw = $true; $msg = "$_" }
    } finally { Pop-Location }
    $lines = @(if (Test-Path $log) { Get-Content $log })
    $seen = @($lines | ForEach-Object { $f = $_ -split '\|'; $f[-4]; $f[-3] })
    [pscustomobject]@{
      Code = $code; Threw = $threw; Msg = $msg
      AppData = $env:APPDATA; Local = $env:LOCALAPPDATA; Pub = $env:PUB_CACHE; Analytics = $env:FLUTTER_SUPPRESS_ANALYTICS
      Lines = $lines
      Seen = $seen
      ScratchGone = (@($seen | Where-Object { Test-Path -LiteralPath $_ }).Count -eq 0)
      NeighbourKept = (Test-Path -LiteralPath $neighbour)
    }
  } finally {
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $old[$n]) }
    Remove-Item -Recurse -Force $dir, $neighbour -ErrorAction SilentlyContinue
  }
}

# Invoke-IntegrationRun in this process, in a fake app folder, with a fake
# `flutter` function that prints a pass. Returns the code, what flutter was
# given, one line per run, and what went to stderr. No program is started.
function Invoke-FakeRun([string[]]$RunArgs) {
  foreach ($fn in $script:runFunctions) { Get-Fn $fn }
  function global:Start-AppWatch { 'not in this test' }
  $dir = New-FakeApp
  $oldLog = $env:NOTED_IT_LOG_DIR
  $oldError = [Console]::Error
  $words = New-Object IO.StringWriter
  $global:fakeRuns = New-Object Collections.Generic.List[string]
  function global:flutter {
    $global:fakeRuns.Add(($args | ForEach-Object { "$_" }) -join ' ')
    '00:01 +0: a test'
    '00:02 +1: All tests passed!'
    $global:LASTEXITCODE = 0
  }
  function global:Get-WinEvent { Write-Error -Message 'No events were found.' -ErrorId 'NoMatchingEventsFound' -ErrorAction Stop }
  try {
    $env:NOTED_IT_LOG_DIR = Join-Path $dir 'logs'
    [Console]::SetError($words)
    Push-Location (Join-Path $dir 'app')
    try { $code = @(Invoke-IntegrationRun $RunArgs $false 6>$null)[-1] } finally { Pop-Location }
    [pscustomobject]@{ Code = $code; Runs = $global:fakeRuns.ToArray(); Err = $words.ToString() }
  } finally {
    [Console]::SetError($oldError)
    $env:NOTED_IT_LOG_DIR = $oldLog
    Remove-Item -Path function:flutter, function:Get-WinEvent
    Remove-Variable -Name fakeRuns -Scope Global
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
  }
}

Describe 'run-integration-tests' {
  # The script in a child process: exit codes and output of its argument handling.
  function Invoke-Script([string[]]$ScriptArgs) {
    Invoke-Fake $ScriptArgs
  }

  It 'refuses -d windows instead of taking -d for -DryRun' {
    $r = Invoke-Script @('-d', 'windows')
    $r.Exit | Should Not Be 0
    $r.Out | Should Match "Unknown argument '-d'"
    $r.Out | Should Not Match '(?m)^scratch\s*$'
  }

  It 'refuses other single-dash arguments, also an abbreviation of -DryRun' {
    (Invoke-Script @('-Dry')).Exit | Should Not Be 0
    (Invoke-Script @('-x', 'a_test.dart')).Exit | Should Not Be 0
  }

  It 'keeps -DryRun, in any case and beside a test file, working, and it says scratch' {
    $r = Invoke-Fake @('-dryrun', 'integration_test\a_test.dart')
    $r.Exit | Should Be 0
    $r.Out | Should Match '(?m)^scratch\s*$'
    $r.Lines.Count | Should Be 0
  }

  Context 'integration_test/android is never passed' {
    It 'is not in the plan without arguments' {
      $r = Invoke-Fake @()
      ($r.Lines -join "`n") | Should Not Match 'android'
      $r.Lines.Count | Should Be 3
    }

    It 'is not in the plan for the folder' {
      $r = Invoke-Fake @('integration_test')
      ($r.Lines -join "`n") | Should Not Match 'android'
      $r.Lines.Count | Should Be 3
    }

    It 'is refused by name, in any spelling, and flutter never starts' {
      foreach ($p in 'integration_test\android\first_launch_save_test.dart', 'integration_test/android/first_launch_save_test.dart',
        'integration_test\android', 'integration_test/android/', 'INTEGRATION_TEST\Android\First_Launch_Save_Test.dart',
        '.\integration_test\.\android\x_test.dart', 'integration_test\suites\..\android\x_test.dart',
        'integration_test//android//x_test.dart', 'integration_test\android.\x_test.dart') {
        $r = Invoke-Fake @($p)
        $r.Exit | Should Be 2
        $r.Out | Should Match 'Refused'
        $r.Lines.Count | Should Be 0
      }
    }

    It 'is refused when it is given among other files' {
      $r = Invoke-Fake @('integration_test\a_test.dart', 'integration_test/android/first_launch_save_test.dart')
      $r.Exit | Should Be 2
      $r.Lines.Count | Should Be 0
    }
  }

  Context 'one flutter run per file' {
    It 'runs each file alone, in order, never as a folder' {
      $r = Invoke-Fake @()
      $r.Lines.Count | Should Be 3
      $r.Lines[0] | Should Match '^integration_test\\a_test\.dart\|test integration_test\\a_test\.dart -d windows --reporter=expanded\|'
      $r.Lines[1] | Should Match '^integration_test\\b_fail_test\.dart\|'
      $r.Lines[2] | Should Match '^integration_test\\c_test\.dart\|'
    }

    It 'runs one given file alone, with options for every run, a value with a space intact' {
      $r = Invoke-Fake @('integration_test\a_test.dart', '--plain-name=foo bar')
      $r.Lines.Count | Should Be 1
      $r.Lines[0] | Should Match '^integration_test\\a_test\.dart\|test integration_test\\a_test\.dart "?--plain-name=foo bar"? -d windows --reporter=expanded\|'
      $r = Invoke-Fake @('integration_test\a_test.dart', 'integration_test\c_test.dart', '--plain-name=x')
      $r.Lines.Count | Should Be 2
    }

    It 'fails the run when one file fails, still runs the rest and names each result' {
      $r = Invoke-Fake @()
      $r.Exit | Should Be 1
      $r.Lines.Count | Should Be 3
      $r.Out | Should Match 'PASS\s+integration_test\\a_test\.dart'
      $r.Out | Should Match 'TEST FAILED\s+integration_test\\b_fail_test\.dart'
      $r.Out | Should Match 'PASS\s+integration_test\\c_test\.dart'
    }

    It 'succeeds when every file passes' {
      (Invoke-Fake @('integration_test\a_test.dart', 'integration_test\c_test.dart')).Exit | Should Be 0
    }
  }

  Context 'arguments' {
    It 'refuses the Android file from a current folder inside integration_test or integration_test\android' {
      foreach ($case in @(@('integration_test\android', 'first_launch_save_test.dart'), @('integration_test\android', '.'), @('integration_test', 'android\first_launch_save_test.dart'), @('integration_test\android', '..\android'))) {
        $r = Invoke-Fake @($case[1]) -WorkDir $case[0]
        $r.Exit | Should Be 2
        $r.Lines.Count | Should Be 0
      }
    }

    It 'gives exactly one run with one file after a flag that takes no value' {
      foreach ($flag in '--verbose', '--ignore-timeouts', '--coverage') {
        $r = Invoke-Fake @($flag, 'integration_test\a_test.dart')
        $r.Exit | Should Be 0
        $r.Lines.Count | Should Be 1
        $r.Lines[0] | Should Match "^integration_test\\a_test\.dart\|test integration_test\\a_test\.dart $flag -d windows --reporter=expanded\|"
      }
    }

    It 'refuses a bare option that needs a value, also when the next argument is a folder name, and runs nothing' {
      foreach ($case in @(@('--plain-name', 'test'), @('--plain-name'), @('--name', 'foo bar'), @('integration_test\a_test.dart', '--timeout'), @('--local-engine', 'x'))) {
        $r = Invoke-Fake $case
        $r.Exit | Should Be 2
        $r.Out | Should Match 'write --[a-z-]+=<value>'
        $r.Lines.Count | Should Be 0
      }
    }

    It 'passes --option=value intact, also with a folder name as the value' {
      $r = Invoke-Fake @('--plain-name=test', 'integration_test\a_test.dart')
      $r.Exit | Should Be 0
      $r.Lines.Count | Should Be 1
      $r.Lines[0] | Should Match 'a_test\.dart --plain-name=test -d windows --reporter=expanded\|'
    }

    It 'refuses a bare --, --device-id in any form, --help and --version, and runs nothing' {
      foreach ($p in '--', '--device-id', '--device-id=chrome', '--help', '--version') {
        $r = Invoke-Fake @($p)
        $r.Exit | Should Be 2
        $r.Out | Should Match 'Refused'
        $r.Lines.Count | Should Be 0
      }
    }

    It 'refuses the Android file after a flag, from inside integration_test, and in an option value' {
      foreach ($case in @(@('--verbose', 'android\first_launch_save_test.dart'), @('--ignore-timeouts', 'integration_test\android\first_launch_save_test.dart'), @('--name=integration_test/android/x'), @('--plain-name=android\first_launch_save_test.dart'))) {
        $r = Invoke-Fake $case -WorkDir 'integration_test'
        $r.Exit | Should Be 2
        $r.Lines.Count | Should Be 0
      }
    }

    It 'refuses an Android file given after a flag with no value, from inside integration_test' {
      $r = Invoke-Fake @('a_test.dart', '--ignore-timeouts', 'android\first_launch_save_test.dart') -WorkDir 'integration_test'
      $r.Exit | Should Be 2
      $r.Out | Should Match 'Refused'
      $r.Lines.Count | Should Be 0
    }

    It 'refuses a bare --frontend-server-starter-path' {
      $r = Invoke-Fake @('--frontend-server-starter-path', 'x')
      $r.Exit | Should Be 2
      $r.Out | Should Match 'write --frontend-server-starter-path=<value>'
    }

    It 'refuses an empty argument, one with illegal path characters, and an option with a double quote, and runs nothing' {
      foreach ($p in '', ' ', 'integration_test\a|b_test.dart', 'integration_test\a<b_test.dart', '--name=a"b') {
        $r = Invoke-InProcess -RunArgs @('integration_test\a_test.dart', $p)
        $r.Code | Should Be 2
        $r.Lines.Count | Should Be 0
      }
    }

    It 'keeps a comma in an unquoted value of a call from PowerShell' {
      $dir = New-FakeApp
      try {
        $out = Invoke-ScratchPowerShellCommand '& .\scripts\run.ps1 -DryRun --plain-name=a,b integration_test\a_test.dart' $dir (Join-Path $dir 'app')
        (@($out | ForEach-Object { "$_" }) -join "`n") | Should Match 'a_test\.dart --plain-name=a,b -d windows'
      } finally { Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue }
    }

    It 'refuses a target that is not an existing .dart file or folder, and runs nothing' {
      foreach ($p in 'integration_test\a_test', 'integration_test\a_test.dart?line=3', 'integration_test\missing_test.dart') {
        $r = Invoke-Fake @($p)
        $r.Exit | Should Be 2
        $r.Out | Should Match 'Refused'
        $r.Lines.Count | Should Be 0
      }
    }
  }

  Context 'scratch APPDATA and LOCALAPPDATA' {
    It 'says scratch with -DryRun even with no Noted running' {
      $r = Invoke-Fake @('-DryRun')
      $r.Out | Should Match '(?m)^scratch\s*$'
    }

    It 'gives flutter new scratch folders, always, the real pub cache and no analytics' {
      $r = Invoke-Fake @('integration_test\a_test.dart', 'integration_test\c_test.dart')
      $tmp = [IO.Path]::GetTempPath()
      $f = $r.Lines | ForEach-Object { , ($_ -split '\|') }
      $f[0][-4] | Should Match 'noted_it_appdata_[0-9a-f]{32}$'
      $f[0][-3] | Should Match 'noted_it_localappdata_[0-9a-f]{32}$'
      $f[0][-4].StartsWith($tmp) | Should Be $true
      $f[0][-2] | Should Be (Join-Path $fakeRealLocal 'Pub\Cache')
      $f[0][-1] | Should Be 'true'
    }

    It 'restores all after success, removes its own scratch folders and only those' {
      $r = Invoke-InProcess -RunArgs @('integration_test\a_test.dart', 'integration_test\c_test.dart')
      "$($r.Msg)" | Should BeNullOrEmpty
      $r.Code | Should Be 0
      $r.Seen.Count | Should Be 4
      $r.ScratchGone | Should Be $true
      $r.NeighbourKept | Should Be $true
      $r.AppData | Should Be $fakeRealApp
      $r.Local | Should Be $fakeRealLocal
      $r.Pub | Should BeNullOrEmpty
      $r.Analytics | Should Be 'false'
    }

    It 'restores all after a failing file and removes its scratch folders' {
      $r = Invoke-InProcess
      $r.Code | Should Be 1
      $r.ScratchGone | Should Be $true
      $r.NeighbourKept | Should Be $true
      $r.AppData | Should Be $fakeRealApp
      $r.Local | Should Be $fakeRealLocal
      $r.Analytics | Should Be 'false'
    }

    It 'fails, restores everything and says so when flutter is not on PATH' {
      $r = Invoke-InProcess -NoFlutter
      $r.Threw | Should Be $false
      $r.Code | Should Be 1
      $r.AppData | Should Be $fakeRealApp
      $r.Local | Should Be $fakeRealLocal
      $r.Pub | Should BeNullOrEmpty
      $r.Analytics | Should Be 'false'
      $r.NeighbourKept | Should Be $true
    }

    It 'exits non-zero and names flutter when run as a script with no flutter on PATH' {
      $r = Invoke-Fake @() -NoFlutter
      $r.Exit | Should Not Be 0
      $r.Out | Should Match 'flutter was not found'
      $r.Out | Should Not Match 'PASS'
    }
  }

  Context 'Remove-StaleCmakeCache' {
    Get-Fn 'Remove-StaleCmakeCache'
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('noted-it-test-' + [guid]::NewGuid().ToString('N'))
    $exe = Join-Path $tmp 'cl.exe'
    New-Item -ItemType Directory -Force $tmp | Out-Null
    Set-Content $exe 'x'

    # An app folder whose CMakeCache.txt has these lines; returns the app dir.
    function New-App([string[]]$Lines) {
      $app = Join-Path $tmp ([guid]::NewGuid().ToString('N'))
      $b = Join-Path $app 'build\windows\x64'
      New-Item -ItemType Directory -Force (Join-Path $b 'CMakeFiles') | Out-Null
      Set-Content (Join-Path $b 'CMakeCache.txt') $Lines
      Set-Content (Join-Path $b 'CMakeFiles\x.txt') 'x'
      Set-Content (Join-Path $b 'other.txt') 'x'
      $app
    }

    It 'deletes the cache and CMakeFiles, only those, when a compiler path is gone' {
      $app = New-App @("CMAKE_C_COMPILER:FILEPATH=$exe", "CMAKE_CXX_COMPILER:FILEPATH=$tmp\gone\cl.exe")
      $b = Join-Path $app 'build\windows\x64'
      $out = Remove-StaleCmakeCache $app 6>&1
      Test-Path (Join-Path $b 'CMakeCache.txt') | Should Be $false
      Test-Path (Join-Path $b 'CMakeFiles') | Should Be $false
      Test-Path (Join-Path $b 'other.txt') | Should Be $true
      (@($out | ForEach-Object { "$_" }) -join "`n") | Should Match 'stale'
      $exe | Should Exist
    }

    It 'deletes it when the linker path is gone' {
      $app = New-App @("CMAKE_LINKER:FILEPATH=$tmp\gone\link.exe")
      Remove-StaleCmakeCache $app 6>$null | Out-Null
      Test-Path (Join-Path $app 'build\windows\x64\CMakeCache.txt') | Should Be $false
    }

    It 'deletes nothing when the paths exist, are NOTFOUND or are not compilers' {
      $app = New-App @("CMAKE_C_COMPILER:FILEPATH=$exe", "CMAKE_CXX_COMPILER:FILEPATH=$exe", 'CMAKE_LINKER:FILEPATH=NOTFOUND', "CMAKE_RC_COMPILER:FILEPATH=$tmp\gone\rc.exe")
      $b = Join-Path $app 'build\windows\x64'
      (Remove-StaleCmakeCache $app) | Should Be $false
      Test-Path (Join-Path $b 'CMakeCache.txt') | Should Be $true
      Test-Path (Join-Path $b 'CMakeFiles\x.txt') | Should Be $true
    }

    It 'keeps the cache when its compiler is in a folder with a non-ASCII name, or is quoted' {
      $odd = Join-Path $tmp ('V' + [char]0xE9)
      New-Item -ItemType Directory -Force $odd | Out-Null
      Set-Content (Join-Path $odd 'cl.exe') 'x'
      $app = New-App @('x')
      $cache = Join-Path $app 'build\windows\x64\CMakeCache.txt'
      [IO.File]::WriteAllText($cache, "CMAKE_C_COMPILER:STRING=`"$exe`"`nCMAKE_LINKER:FILEPATH=$odd\cl.exe`n", (New-Object Text.UTF8Encoding($false)))
      (Remove-StaleCmakeCache $app) | Should Be $false
      Test-Path $cache | Should Be $true
    }

    It 'leaves CMakeFiles and fails when the cache cannot be deleted' {
      $app = New-App @("CMAKE_LINKER:FILEPATH=$tmp\gone\link.exe")
      $b = Join-Path $app 'build\windows\x64'
      $held = [IO.File]::Open((Join-Path $b 'CMakeCache.txt'), 'Open', 'Read', 'Read')
      try { { Remove-StaleCmakeCache $app } | Should Throw } finally { $held.Dispose() }
      Test-Path (Join-Path $b 'CMakeFiles\x.txt') | Should Be $true
    }

    It 'does nothing without a cache' {
      (Remove-StaleCmakeCache (Join-Path $tmp 'none')) | Should Be $false
    }

    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
  }
}

Describe 'the reporter of a run' {
  foreach ($p in '--reporter=json', '--reporter=compact', '--reporter=github', '--reporter=silent', '--reporter=EXPANDED', '--reporter=', '--Reporter=json', '--machine', '--machine=true', '--MACHINE') {
    It "refuses $p, names --file-reporter and runs nothing" {
      $r = Invoke-FakeRun @('--reporter=expanded', $p, '--no-machine')
      $r.Code | Should Be 2
      $r.Runs.Count | Should Be 0
      $r.Err | Should Match ([regex]::Escape("Refused '$p': ") + '.*--file-reporter=<name>:<file>')
    }
  }

  It 'runs with --reporter=expanded, --no-machine and --file-reporter' {
    foreach ($p in '--reporter=expanded', '--no-machine', '--file-reporter=json:out.json') {
      $r = Invoke-FakeRun @($p)
      $r.Err | Should Be ''
      $r.Runs.Count | Should Be 3
      $r.Runs[0] | Should Match " $p -d windows"
    }
  }
}

# What `flutter test --reporter=expanded` prints when the app dies during the
# second of three tests: test_core 0.6.18 (flutter 3.47.8) starts the rest on
# the closed channel, then lists every unfinished test, oldest first
# (runner/engine.dart, runner/reporter/expanded.dart and failure_summary.dart),
# and flutter exits 1.
$appDied = @(
  '00:00 +0: loading C:/app/integration_test/a_test.dart',
  '00:01 +0: Notes first test',
  '00:09 +1: Notes second test',
  '00:10 +1: Notes third test',
  '00:10 +1: Notes second test - did not complete [E]',
  '00:10 +1: Notes third test - did not complete [E]',
  '00:10 +1: Some tests failed.',
  '',
  'Failing tests:',
  '  C:/app/integration_test/a_test.dart: Notes second test (did not complete)',
  '  C:/app/integration_test/a_test.dart: Notes third test (did not complete)')

# What Stop-AppWatch returns: one app per code in $Codes ($null: still
# running), with the ids 4660 (0x1234) and up, ended $After seconds from now.
function New-Watch([object[]]$Codes = @(), [double]$After = -60, [string]$Problem) {
  $id = 4659
  $apps = @(foreach ($c in $Codes) {
      $id++
      [pscustomobject]@{ Id = $id; Ended = ($null -ne $c); Code = $(if ($null -eq $c) { 0 } else { $c }); EndedAt = [datetime]::UtcNow.AddSeconds($After) }
    })
  [pscustomobject]@{ Apps = $apps; Problem = $(if ($Problem) { $Problem } else { $null }) }
}

# An Application log event; $Message is about noted.exe by default.
function New-Event([string]$Provider = 'Application Error', [string]$Message = "Faulting application name: noted.exe`r`nException code: 0xc0000005`r`nFaulting process id: 0x1234") {
  [pscustomobject]@{ ProviderName = $Provider; Id = 1000; TimeCreated = 'then'; Message = $Message }
}

Describe 'the verdict of a file' {
  $passed = @('00:00 +0: loading a_test.dart', '00:01 +0: Notes first test', '00:02 +1: All tests passed!')
  $failedTest = @('00:01 +0: Notes first test', '00:02 +0 -1: Notes first test [E]', '00:02 +0 -1: Notes second test', '00:03 +1 -1: Some tests failed.')
  $cut = @('00:01 +0: Notes first test')
  # The code flutter's TerminateProcess(-1) leaves; codes are Int32, as the watcher gives them.
  $tool = -1
  $av = -1073741819
  $callback = -1073740771
  $rows = @(
    @{ n = 'a pass followed by the tool''s kill'; lines = $passed; code = 0; watch = (New-Watch $tool); want = 'PASS' }
    @{ n = 'a pass with the app still running'; lines = $passed; code = 0; watch = (New-Watch @(, $null)); want = 'PASS' }
    @{ n = 'a pass, then the app closes normally'; lines = $passed; code = 0; watch = (New-Watch 0 60); want = 'PASS' }
    @{ n = 'a pass the watcher did not see'; lines = $passed; code = 0; watch = (New-Watch -Problem 'no'); want = 'PASS' }
    @{ n = 'a pass whose end nobody saw'; lines = $passed; code = 0; watch = (New-Watch -Problem 'no'); noLog = $true; want = 'UNKNOWN' }
    @{ n = 'a pass with the app still running and no log'; lines = $passed; code = 0; watch = (New-Watch @(, $null)); noLog = $true; want = 'UNKNOWN' }
    @{ n = 'a pass followed by the tool''s kill, no log'; lines = $passed; code = 0; watch = (New-Watch $tool); noLog = $true; want = 'PASS' }
    @{ n = 'a failed test whose app nobody saw end'; lines = $failedTest; code = 1; watch = (New-Watch -Problem 'no'); noLog = $true; want = 'TEST FAILED' }
    @{ n = 'a pass while another Noted crashes'; lines = $passed; code = 0; watch = (New-Watch $tool); events = @(New-Event -Message "Faulting application name: noted.exe`r`nFaulting process id: 0x99"); want = 'PASS' }
    @{ n = 'a Windows Error Reporting event alone'; lines = $passed; code = 0; watch = (New-Watch $tool); events = @(New-Event 'Windows Error Reporting'); want = 'PASS' }
    @{ n = 'exit 0 without "All tests passed!"'; lines = $cut; code = 0; watch = (New-Watch $tool); want = 'UNKNOWN' }
    @{ n = 'exit 0 with "Some tests failed." and no failed test'; lines = @($cut + '00:02 +1: Some tests failed.'); code = 0; watch = (New-Watch $tool); want = 'UNKNOWN' }
    @{ n = '"All tests passed!" with flutter exit 1'; lines = $passed; code = 1; watch = (New-Watch $tool); want = 'UNKNOWN' }
    @{ n = '"All tests passed!" with no flutter exit'; lines = $passed; code = $null; watch = (New-Watch $tool); want = 'UNKNOWN' }
    @{ n = 'exit 0 with a test that failed'; lines = @($failedTest[0..2] + $passed[2]); code = 0; watch = (New-Watch $tool); want = 'TEST FAILED' }
    @{ n = 'exit 0 with a test that did not complete'; lines = @($appDied[0..5] + $passed[2]); code = 0; watch = (New-Watch $tool); want = 'CONNECTION LOST' }
    @{ n = 'an access violation with flutter exit 1'; lines = $appDied; code = 1; watch = (New-Watch $av); want = 'CRASH' }
    @{ n = 'an exception in a window callback'; lines = $appDied; code = 1; watch = (New-Watch $callback); want = 'CRASH' }
    @{ n = 'a crash after the pass, flutter exit 0'; lines = $passed; code = 0; watch = (New-Watch $av 60); want = 'CRASH' }
    @{ n = 'an abort (code 3) after the pass'; lines = $passed; code = 0; watch = (New-Watch 3 60); want = 'CRASH' }
    @{ n = 'a breakpoint (0x80000003) after the pass'; lines = $passed; code = 0; watch = (New-Watch -2147483645 60); want = 'CRASH' }
    @{ n = 'an abort (code 3) after a failed test'; lines = $failedTest; code = 1; watch = (New-Watch 3 60); want = 'CRASH' }
    @{ n = 'a crash before any test'; lines = @(); code = 1; watch = (New-Watch $av); want = 'CRASH' }
    @{ n = 'the app''s Application Error event alone'; lines = $appDied; code = 1; watch = (New-Watch $tool); events = @(New-Event); want = 'CRASH' }
    @{ n = 'an Application Error event with no app seen'; lines = $appDied; code = 1; watch = (New-Watch -Problem 'no'); events = @(New-Event); want = 'CRASH' }
    @{ n = 'the app closed normally'; lines = $appDied; code = 1; watch = (New-Watch 0); want = 'APP CLOSED' }
    @{ n = 'the app closed with code 3'; lines = $appDied; code = 1; watch = (New-Watch 3); want = 'APP CLOSED' }
    @{ n = 'the app gone after the results, tests not complete'; lines = $appDied; code = 1; watch = (New-Watch 0 60); want = 'APP CLOSED' }
    @{ n = 'the app closed before "All tests passed!"'; lines = $passed; code = 0; watch = (New-Watch 0); want = 'APP CLOSED' }
    @{ n = 'the app closed and flutter stopped without results'; lines = $cut; code = 0; watch = (New-Watch 0); want = 'APP CLOSED' }
    @{ n = 'tests not complete, ended by the tool'; lines = $appDied; code = 1; watch = (New-Watch $tool); want = 'CONNECTION LOST' }
    @{ n = 'tests not complete, ended by the tool while the app answered a close'; lines = @($appDied[0], 'Noted: window close requested; saving before exit.') + @($appDied | Select-Object -Skip 1); code = 1; watch = (New-Watch $tool); want = 'APP CLOSED' }
    @{ n = 'tests not complete, the app still running'; lines = $appDied; code = 1; watch = (New-Watch @(, $null)); want = 'CONNECTION LOST' }
    @{ n = 'tests not complete, the app''s end unknown'; lines = $appDied; code = 1; watch = (New-Watch @(, $null) -Problem 'broke off'); want = 'UNKNOWN' }
    @{ n = 'tests not complete, no app seen'; lines = $appDied; code = 1; watch = (New-Watch); want = 'UNKNOWN' }
    @{ n = 'a test failed'; lines = $failedTest; code = 1; watch = (New-Watch $tool); want = 'TEST FAILED' }
    @{ n = 'a test failed, then the app closes normally'; lines = $failedTest; code = 1; watch = (New-Watch 0 60); want = 'TEST FAILED' }
    @{ n = 'a failed build'; lines = @('Error: Build process failed.'); code = 1; watch = (New-Watch); want = 'NOT STARTED' }
    @{ n = 'a suite that never loaded'; lines = @('00:00 +0: loading C:/a_test.dart', '00:09 +0 -1: loading C:/a_test.dart [E]', '00:09 +0 -1: Some tests failed.'); code = 1; watch = (New-Watch $tool); want = 'NOT STARTED' }
    @{ n = 'no test of that name'; lines = @('00:00 +0: loading C:/a_test.dart', 'No tests ran.'); code = 79; watch = (New-Watch $tool); want = 'NOT STARTED' }
    @{ n = 'a pass in a format it cannot read'; lines = @('{"success":true,"type":"done","time":9}'); code = 0; watch = (New-Watch $tool); want = 'UNKNOWN' }
    @{ n = 'exit 0 with no output'; lines = @(); code = 0; watch = (New-Watch); want = 'UNKNOWN' }
    @{ n = '"All tests passed!" with no test read'; lines = @($passed[0], $passed[2]); code = 0; watch = (New-Watch $tool); want = 'UNKNOWN' }
    @{ n = 'no flutter exit and no test'; lines = @(); code = $null; watch = (New-Watch); want = 'NOT STARTED' }
    @{ n = 'flutter ended part way'; lines = $cut; code = 1; watch = (New-Watch @(, $null)); want = 'UNKNOWN' })
  foreach ($row in $rows) {
    It "is $($row.want) for $($row.n)" {
      $r = Invoke-FakeFile $row.lines $row.code $row.events -Watch $row.watch -NoLog:([bool]$row.noLog)
      $r.Result.Verdict | Should Be $row.want
    }
  }

  It 'goes on, with the reason in the log, when the event log could not be read' {
    $r = Invoke-FakeFile $passed 0 -NoLog -Watch (New-Watch $tool)
    $r.Result.Verdict | Should Be 'PASS'
    $r.Log | Should Match "Application log couldn't be read: Attempted"
    (Invoke-FakeFile $appDied 1 -NoLog -Watch (New-Watch $av)).Result.Verdict | Should Be 'CRASH'
  }

  It 'comes with the app''s own exit code and its meaning' {
    $r = Invoke-FakeFile $appDied 1 -Watch (New-Watch $av)
    $r.Log | Should Match 'a_test\.dart: CRASH\n'
    $r.Log | Should Match "noted\.exe's exit code: 0xC0000005 \(access violation\)\n"
    (Invoke-FakeFile $appDied 1 -Watch (New-Watch $callback)).Result.App | Should Be '0xC000041D (an unhandled exception in a window callback)'
    (Invoke-FakeFile $appDied 1 -Watch (New-Watch @(, $null))).Result.App | Should Be 'none, still running'
    (Invoke-FakeFile $appDied 1 -Watch (New-Watch)).Result.App | Should Be 'none, no noted.exe was seen'
    (Invoke-FakeFile $appDied 1 -Watch (New-Watch -Problem 'broke off')).Result.App | Should Be 'unknown (broke off)'
  }

  It 'logs Restart Manager and process exit monitor events of the time, also on a pass, and no others' {
    $events = @((New-Event 'Microsoft-Windows-RestartManager' 'Starting session 0'), (New-Event 'Microsoft-Windows-ProcessExitMonitor' 'ended by x'), (New-Event 'Outlook' 'mail words'))
    $r = Invoke-FakeFile $passed 0 $events -Watch (New-Watch $tool)
    $r.Result.Verdict | Should Be 'PASS'
    $r.Log | Should Match 'RestartManager 1000 at then\n\s+Starting session 0'
    $r.Log | Should Match 'ProcessExitMonitor 1000 at then\n\s+ended by x'
    $r.Log | Should Not Match 'mail words'
  }
}

Describe 'the watcher' {
  foreach ($fn in $script:runFunctions) { Get-Fn $fn }
  # Either sign of Windows is enough: the real processes are never skipped there.
  $windows = $env:OS -eq 'Windows_NT' -or [IO.Path]::DirectorySeparatorChar -eq '\'
  $script:realProcessesRan = $false

  It 'that cannot start does not stop the run: the verdict stands and the exit code is unknown' {
    foreach ($fn in $script:runFunctions) { Get-Fn $fn }
    $none = Join-Path ([IO.Path]::GetTempPath()) ('noted-it-none-' + [guid]::NewGuid().ToString('N'))
    $why = Start-AppWatch $none (Join-Path $none 'a.app.log')
    $why -is [string] | Should Be $true
    $why | Should Not BeNullOrEmpty
    $r = Invoke-FakeFile @('00:01 +0: a test', '00:02 +1: All tests passed!') 0 -Watch $why
    $r.Result.Verdict | Should Be 'PASS'
    $r.Result.App | Should Be "unknown ($why)"
  }
  It 'is stopped when the run breaks off' {
    foreach ($fn in $script:runFunctions) { Get-Fn $fn }
    $global:watchStops = 0
    function global:Start-AppWatch { 'fake' }
    function global:Stop-AppWatch { $global:watchStops++; if ($global:watchStops -eq 1) { throw 'broken off' } }
    function global:flutter { $global:LASTEXITCODE = 0 }
    $log = Join-Path ([IO.Path]::GetTempPath()) ('noted-it-stop-' + [guid]::NewGuid().ToString('N') + '.log')
    try {
      try { Invoke-TestFile 'a_test.dart' @() $log 6>$null | Out-Null; $threw = $false } catch { $threw = $true }
      $threw | Should Be $true
      $global:watchStops | Should Be 2
    } finally {
      Remove-Item function:flutter
      Remove-Variable watchStops -Scope Global
      Remove-Item -LiteralPath $log -ErrorAction SilentlyContinue
      foreach ($fn in $script:runFunctions) { Get-Fn $fn }
    }
  }

  # Waits until the watcher's log matches; the watcher looks every 50 ms.
  function Wait-WatchLog([string]$Log, [string]$Pattern) {
    $until = [datetime]::UtcNow.AddSeconds(30)
    do {
      $stream = [IO.File]::Open($Log, 'Open', 'Read', 'ReadWrite')
      try { $text = (New-Object IO.StreamReader($stream)).ReadToEnd() } finally { $stream.Dispose() }
      if ($text -match $Pattern) { return $text }
      Start-Sleep -Milliseconds 20
    } while ([datetime]::UtcNow -lt $until)
    throw "the watcher's log never matched '$Pattern': $text"
  }

  Context 'with fake reads' {
    foreach ($fn in $script:runFunctions) { Get-Fn $fn }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('noted-it-watch-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $tmp | Out-Null
    $build = 'C:\x\app\build\windows\x64\runner\Debug\noted.exe'
    $log = Join-Path $tmp 'a.app.log'

    It 'records each noted.exe of the build folder with its own exit code and time, and no other' {
      $f = New-FakeAppWatch (Get-AppWatchSource) 'C:\x\app' $log @(11)
      $closed = $f.Reads.Add(12, $build.ToUpperInvariant())
      $killed = $f.Reads.Add(13, $build)
      [void]$f.Reads.Add(14, $build)
      [void]$f.Reads.Add(15, 'C:\Program Files\Noted\noted.exe')
      foreach ($id in 12, 13, 14, 15) { Wait-WatchLog $log "noted\.exe pid $id\b|app start pid $id\b" | Out-Null }
      $at = New-Object datetime 2026, 1, 2, 3, 4, 5, ([DateTimeKind]::Utc)
      $closed.EndTime = $at.ToFileTimeUtc(); $closed.Code = 3; $closed.Ended = $true
      $killed.EndTime = $at.ToFileTimeUtc(); $killed.Code = -1; $killed.Ended = $true
      $seen = Stop-AppWatch $f.Watch
      $seen.Problem | Should BeNullOrEmpty
      (@($seen.Apps | Sort-Object Id | ForEach-Object { "$($_.Id) $($_.Ended) $($_.Code)" }) -join ',') | Should Be '12 True 3,13 True -1,14 False 0'
      @($seen.Apps | Where-Object { $_.Id -eq 12 })[0].EndedAt | Should Be $at
      $f.Reads.Released | Should Be 5
      $text = [IO.File]::ReadAllText($log)
      $text | Should Match 'already running, not this run''s: noted\.exe pid 11\b'
      $text | Should Match 'app end pid 13 code 0xFFFFFFFF at 2026-01-02 03:04:05\.000Z'
      $text | Should Match 'app still running pid 14'
    }

    It 'goes on when a process ends in the middle of a look, and still has its exit code' {
      $f = New-FakeAppWatch (Get-AppWatchSource) 'C:\x\app' $log
      $app = $f.Reads.Add(21, $build)
      Wait-WatchLog $log 'app start pid 21\b' | Out-Null
      $app.Code = -1073741819; $app.EndsInWindowRead = $true
      Wait-WatchLog $log 'reading the window of pid 21 failed: the process has exited' | Out-Null
      Wait-WatchLog $log 'app end pid 21 code 0xC0000005 seen at' | Out-Null
      [void]$f.Reads.Add(22, $build)
      Wait-WatchLog $log 'app start pid 22\b' | Out-Null
      $seen = Stop-AppWatch $f.Watch
      $seen.Problem | Should BeNullOrEmpty
      $a = @($seen.Apps | Where-Object { $_.Id -eq 21 })[0]
      $a.Code | Should Be -1073741819
      # Windows gave no end time: when it was seen.
      ([datetime]::UtcNow - $a.EndedAt).TotalMinutes | Should BeLessThan 5
    }

    It 'goes on when the foreground window cannot be read, and logs that once' {
      $f = New-FakeAppWatch (Get-AppWatchSource) 'C:\x\app' $log
      $f.Reads.ForegroundWindow = -1
      Wait-WatchLog $log 'reading the foreground window failed: no foreground' | Out-Null
      [void]$f.Reads.Add(31, $build)
      Wait-WatchLog $log 'app start pid 31\b' | Out-Null
      $f.Reads.ForegroundWindow = 8
      $text = Wait-WatchLog $log 'foreground app8 pid 8\b'
      [regex]::Matches($text, 'no foreground').Count | Should Be 1
      (Stop-AppWatch $f.Watch).Problem | Should BeNullOrEmpty
    }

    It 'says the exit code is unknown when it cannot be read' {
      $f = New-FakeAppWatch (Get-AppWatchSource) 'C:\x\app' $log
      $app = $f.Reads.Add(41, $build)
      Wait-WatchLog $log 'app start pid 41\b' | Out-Null
      $app.NoExitCode = $true; $app.Ended = $true
      $seen = Stop-AppWatch $f.Watch
      Get-AppEndText $seen | Should Be 'unknown (reading the end of pid 41 failed: no exit code)'
    }

    It 'logs the main window, when it stops answering, and the foreground window by process' {
      $f = New-FakeAppWatch (Get-AppWatchSource) 'C:\x\app' $log
      $app = $f.Reads.Add(51, $build)
      Wait-WatchLog $log 'foreground app7 pid 7\b' | Out-Null
      $app.Window = 500; Wait-WatchLog $log 'app pid 51 main window appeared' | Out-Null
      $app.IsHung = $true; Wait-WatchLog $log 'app pid 51 stopped answering' | Out-Null
      $app.IsHung = $false; Wait-WatchLog $log 'app pid 51 answers again' | Out-Null
      $app.Window = 0; Wait-WatchLog $log 'app pid 51 main window gone' | Out-Null
      Stop-AppWatch $f.Watch | Out-Null
    }

    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
  }

  # A fake noted.exe in a scratch build folder, and one outside it.
  It 'does the same with real processes' -Skip:(-not $windows) {
    $script:realProcessesRan = $true
    foreach ($fn in $script:runFunctions) { Get-Fn $fn }
    $dir = Join-Path ([IO.Path]::GetTempPath()) ('noted-it-watch-' + [guid]::NewGuid().ToString('N'))
    $exe = Join-Path $dir 'build\windows\x64\runner\Debug\noted.exe'
    $other = Join-Path $dir 'other\noted.exe'
    New-FakeMcpServer $exe '1.0.0'
    New-FakeMcpServer $other '1.0.0'
    $log = Join-Path $dir 'a.app.log'
    $started = @()
    try {
      $before = Start-ScratchExe $exe; $started += $before
      $watch = Start-AppWatch $dir $log
      $watch -is [string] | Should Be $false
      $closed = Start-ScratchExe $exe; $started += $closed
      $killed = Start-ScratchExe $exe; $started += $killed
      $alive = Start-ScratchExe $exe; $started += $alive
      $foreign = Start-ScratchExe $other; $started += $foreign
      foreach ($p in $closed, $killed, $alive, $foreign) { Wait-WatchLog $log "pid $($p.Id)\b" | Out-Null }
      $closed.StandardInput.Close(); [void]$closed.WaitForExit(10000)
      $killed.Kill(); [void]$killed.WaitForExit(10000)
      $seen = Stop-AppWatch $watch
      $seen.Problem | Should BeNullOrEmpty
      (@($seen.Apps | ForEach-Object { $_.Id } | Sort-Object) -join ',') | Should Be (@($closed.Id, $killed.Id, $alive.Id | Sort-Object) -join ',')
      $a = @($seen.Apps | Where-Object { $_.Id -eq $closed.Id })[0]
      $a.Ended | Should Be $true
      $a.Code | Should Be 0
      [Math]::Abs(($a.EndedAt - $closed.ExitTime.ToUniversalTime()).TotalSeconds) | Should BeLessThan 1
      @($seen.Apps | Where-Object { $_.Id -eq $killed.Id })[0].Code | Should Be -1
      @($seen.Apps | Where-Object { $_.Id -eq $alive.Id })[0].Ended | Should Be $false
      $alive.HasExited | Should Be $false
      $foreign.HasExited | Should Be $false
      $before.HasExited | Should Be $false
      [IO.File]::ReadAllText($log) | Should Match "app end pid $($killed.Id) code 0xFFFFFFFF at \d{4}-\d\d-\d\d \d\d:\d\d:\d\d\.\d{3}Z"
    } finally {
      foreach ($p in $started) { if (-not $p.HasExited) { Stop-ScratchExe $p } }
      Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
    }
  }
}

Describe 'the watcher on Windows' {
  It 'did not skip the real processes, if this is Windows' {
    $script:realProcessesRan | Should Be ([Environment]::OSVersion.Platform -eq 'Win32NT')
  }
}

Describe 'the log of a run' {
  It 'keeps the whole output and the exit code, and says nothing more on a pass' {
    $r = Invoke-FakeFile @('00:00 +0: loading a_test.dart', '00:00 +0: opens a page', '00:01 +1: All tests passed!') 0
    $r.Result.Exit | Should Be 0
    $r.Log | Should Match 'opens a page'
    $r.Log | Should Match 'exit code: 0 \(0x00000000\)'
    $r.Result.Verdict | Should Be 'PASS'
    $r.Log | Should Not Match 'Last test started'
  }

  It 'asks for the expanded reporter, unless it is given' {
    (Invoke-FakeFile @() 0).Args | Should Be 'test a_test.dart -d windows --reporter=expanded'
    (Invoke-FakeFile @() 0 -Options '--reporter=expanded').Args | Should Be 'test a_test.dart --reporter=expanded -d windows'
  }

  It 'on any non-zero exit names the last test started, the code and the events of noted.exe, whatever the output says' {
    $events = @(
      (New-Object psobject -Property @{ ProviderName = 'Application Error'; Id = 1000; TimeCreated = 'then'; Message = "Faulting application name: noted.exe`r`nException code: 0xc0000005" }),
      (New-Object psobject -Property @{ ProviderName = 'Application Error'; Id = 1000; TimeCreated = 'then'; Message = 'Faulting application name: noted_mcp.exe' }))
    $r = Invoke-FakeFile @('00:01 +0: Notes first test', 'words nobody knows') 1 $events
    $r.Log | Should Match 'a_test\.dart: CRASH'
    $r.Log | Should Match 'Last test started: Notes first test\n'
    $r.Log | Should Match "flutter's exit code: 1 \(0x00000001\)"
    $r.Log | Should Match 'Exception code: 0xc0000005'
    $r.Log | Should Not Match 'noted_mcp'
    $r.Log | Should Not Match 'Did not complete'
    ($r.Since -le $r.Started.AddSeconds(5)) | Should Be $true
    ($r.Since -ge $r.Started.AddSeconds(-5)) | Should Be $true
  }

  It 'when the app dies, points at the first test that did not complete' {
    $r = Invoke-FakeFile $appDied 1
    $r.Log | Should Match 'Last test started: Notes third test\n'
    $r.Log | Should Match 'Did not complete: 2 tests, the first \(running when they stopped\): Notes second test\n'
    $r.Log | Should Match 'No Windows error events for noted\.exe since the file started'
    $r.Log | Should Not Match "couldn't be read"
  }

  It 'gives the load failure and the request to close the window as hints' {
    $r = Invoke-FakeFile @('00:00 +0 -1: loading C:/a_test.dart [E]', '  Failed to load "C:/a_test.dart": Unable to start the app on the device.') 1
    $r.Log | Should Match 'The suite did not load: Unable to start the app on the device\.'
    $r.Log | Should Match 'Last test started: none'
    $r = Invoke-FakeFile @('00:01 +0: a test', 'Noted: window close requested; saving before exit.') 1
    $r.Log | Should Match 'asked to close its window'
  }

  It 'says that the event log could not be read, not that it held nothing' {
    $r = Invoke-FakeFile @('00:01 +0: a test') 1 -NoLog
    $r.Log | Should Match "Application log couldn't be read: Attempted to perform an unauthorized operation"
    $r.Log | Should Not Match 'No Windows error events'
  }

  It 'keeps a missing exit code apart from -1' {
    $r = Invoke-FakeFile @() -1 -Watch (New-Watch)
    $r.Result.Exit | Should Be -1
    $r.Log | Should Match 'ended from outside'
    $r = Invoke-FakeFile @() $null -Watch (New-Watch)
    $r.Result.Exit | Should BeNullOrEmpty
    $r.Log | Should Match 'No exit code: flutter gave none'
    $r.Log | Should Not Match 'ended from outside'
    $r = Invoke-FakeFile @() 0 -Throws
    $r.Result.Exit | Should BeNullOrEmpty
    $r.Log | Should Match 'No exit code: flutter could not be run: no such program'
  }

  It 'prints the log folder, keeps one log per file and names each result' {
    foreach ($fn in $script:runFunctions) { Get-Fn $fn }
    $dir = New-FakeApp
    $old = @{}
    $names = 'APPDATA', 'LOCALAPPDATA', 'PUB_CACHE', 'FLUTTER_SUPPRESS_ANALYTICS', 'NOTED_IT_LOG_DIR'
    foreach ($n in $names) { $old[$n] = [Environment]::GetEnvironmentVariable($n) }
    function global:flutter {
      '00:01 +0: a test'
      if ("$args" -notmatch 'c_test') { '00:01 +1: All tests passed!'; $global:LASTEXITCODE = 0 }
    }
    try {
      $env:APPDATA = $fakeRealApp
      $env:LOCALAPPDATA = $fakeRealLocal
      # Relative to the current folder, which is not the process's own here.
      $env:NOTED_IT_LOG_DIR = '../logs'
      Push-Location (Join-Path $dir 'app')
      try { $out = @(Invoke-IntegrationRun @((Join-Path 'integration_test' 'a_test.dart'), (Join-Path 'integration_test' 'c_test.dart')) $false 6>&1) } finally { Pop-Location }
      $text = ($out | ForEach-Object { "$_" }) -join "`n"
      $out[-1] | Should Be 1
      $folders = @(Get-ChildItem -LiteralPath (Join-Path $dir 'logs'))
      $folders.Count | Should Be 1
      $text.Contains("Logs: $($folders[0].FullName)") | Should Be $true
      (@(Get-ChildItem -LiteralPath $folders[0].FullName | Sort-Object Name | ForEach-Object { $_.Name }) -join ',') | Should Be '01-a_test.dart.app.log,01-a_test.dart.log,02-c_test.dart.app.log,02-c_test.dart.log'
      $text | Should Match 'PASS\s+integration_test.a_test\.dart'
      $text | Should Match 'UNKNOWN\s+integration_test.c_test\.dart\n\s+last test started: a test; noted\.exe: .+; flutter: no exit code'
    } finally {
      Remove-Item -Path function:flutter
      foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $old[$n]) }
      Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
    }
  }
}

Describe 'the real targets' {
  It 'were not touched by this suite' {
    Assert-RealTargetsUntouched $script:realBefore
  }
}

Describe 'the imported script functions' {
  It 'are removed again, so a later call cannot reach a script default such as the real LOCALAPPDATA' {
    Remove-ImportedScriptFunction
    @($global:NotedImported).Count | Should Be 0
    Get-Command Install-McpServer -ErrorAction SilentlyContinue | Should BeNullOrEmpty
    Get-Command Write-DesktopConfig -ErrorAction SilentlyContinue | Should BeNullOrEmpty
  }
}
