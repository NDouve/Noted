# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Pester tests (Pester 3.4) for run-integration-tests.ps1: one flutter run per
  test file, integration_test/android never passed, APPDATA and LOCALAPPDATA
  always scratch and restored. No Noted and no real flutter is started: the
  script runs with -DryRun or with a fake flutter that logs its arguments and
  environment.

  Run: Invoke-Pester app\scripts\test\run-integration-tests.tests.ps1
#>
$script = Join-Path (Split-Path -Parent $PSScriptRoot) 'run-integration-tests.ps1'

function Get-Fn([string]$Name) {
  $ast = [Management.Automation.Language.Parser]::ParseFile($script, [ref]$null, [ref]$null)
  $fn = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true) | Select-Object -First 1
  . ([scriptblock]::Create($fn.Extent.Text))
}

# An app folder with test files (including one in android/, one that isn't a
# *_test.dart and an empty `test` folder) and a fake flutter that appends
# "<file>|<args>|APPDATA|LOCALAPPDATA|PUB_CACHE|FLUTTER_SUPPRESS_ANALYTICS" to
# %FAKE_LOG% and exits 1 for a file named *fail*.
function New-FakeApp {
  $dir = Join-Path ([IO.Path]::GetTempPath()) ('noted-it-fake-' + [guid]::NewGuid().ToString('N'))
  $it = Join-Path $dir 'app\integration_test'
  New-Item -ItemType Directory -Force (Join-Path $it 'android'), (Join-Path $dir 'app\scripts'), (Join-Path $dir 'app\test'), (Join-Path $dir 'bin') | Out-Null
  foreach ($f in 'a_test.dart', 'b_fail_test.dart', 'c_test.dart', 'perf_benchmark.dart', 'android\first_launch_save_test.dart') { Set-Content (Join-Path $it $f) 'x' }
  Copy-Item $script (Join-Path $dir 'app\scripts\run.ps1')
  Set-Content (Join-Path $dir 'bin\flutter.cmd') @(
    '@echo off',
    'echo %2^|%*^|%APPDATA%^|%LOCALAPPDATA%^|%PUB_CACHE%^|%FLUTTER_SUPPRESS_ANALYTICS%>>"%FAKE_LOG%"',
    'echo %2| findstr "fail" >nul && exit /b 1',
    'exit /b 0')
  $dir
}

# Runs the script in a child process from a folder of the fake app (WorkDir,
# relative to app\). Lines are the fake flutter's log, one per invocation.
function Invoke-Fake([string[]]$ScriptArgs, [switch]$NoFlutter, [string]$WorkDir = '') {
  $ps = (Get-Command powershell).Source
  $dir = New-FakeApp
  $names = 'PATH', 'FAKE_LOG', 'APPDATA', 'LOCALAPPDATA', 'PUB_CACHE'
  $old = @{}; foreach ($n in $names) { $old[$n] = [Environment]::GetEnvironmentVariable($n) }
  try {
    $log = Join-Path $dir 'log.txt'
    $env:FAKE_LOG = $log
    if ($NoFlutter) { $env:PATH = "$env:SystemRoot\System32" } else { $env:PATH = (Join-Path $dir 'bin') + ';' + $env:PATH }
    $env:APPDATA = 'C:\Noted-Test-Real\AppData'
    $env:LOCALAPPDATA = 'C:\Noted-Test-Real\Local'
    $env:PUB_CACHE = $null
    $ErrorActionPreference = 'Continue'
    Push-Location (Join-Path (Join-Path $dir 'app') $WorkDir)
    try { $out = & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dir 'app\scripts\run.ps1') @ScriptArgs 2>&1 } finally { Pop-Location }
    $code = $LASTEXITCODE
    [pscustomobject]@{
      Exit = $code
      Out = (@($out | ForEach-Object { "$_" }) -join "`n")
      Lines = @(if (Test-Path $log) { Get-Content $log })
    }
  } finally {
    foreach ($n in $names) { [Environment]::SetEnvironmentVariable($n, $old[$n]) }
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
  }
}

# Invoke-IntegrationRun in this process, so the environment after it can be
# seen. Returns the code, the environment afterwards, the log, whether the
# scratch folders flutter saw are gone and whether a neighbouring
# noted_it_appdata_* folder (not the script's) survived.
function Invoke-InProcess([switch]$NoFlutter, [string[]]$RunArgs = @()) {
  . Get-Fn 'Get-PathSegments'; . Get-Fn 'Test-AndroidPath'; . Get-Fn 'Remove-StaleCmakeCache'; . Get-Fn 'Invoke-IntegrationRun'
  $dir = New-FakeApp
  $neighbour = Join-Path ([IO.Path]::GetTempPath()) ('noted_it_appdata_' + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Force $neighbour | Out-Null
  $names = 'PATH', 'FAKE_LOG', 'APPDATA', 'LOCALAPPDATA', 'PUB_CACHE', 'FLUTTER_SUPPRESS_ANALYTICS'
  $old = @{}; foreach ($n in $names) { $old[$n] = [Environment]::GetEnvironmentVariable($n) }
  try {
    $log = Join-Path $dir 'log.txt'
    $env:FAKE_LOG = $log
    if ($NoFlutter) { $env:PATH = "$env:SystemRoot\System32" } else { $env:PATH = (Join-Path $dir 'bin') + ';' + $env:PATH }
    $env:APPDATA = 'C:\Noted-Test-Real\AppData'
    $env:LOCALAPPDATA = 'C:\Noted-Test-Real\Local'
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

Describe 'run-integration-tests' {
  # The script in a child process: exit codes and output of its argument handling.
  function Invoke-Script([string[]]$ScriptArgs) {
    $ErrorActionPreference = 'Continue'
    $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $script @ScriptArgs 2>&1
    [pscustomobject]@{ Exit = $LASTEXITCODE; Out = (@($out | ForEach-Object { "$_" }) -join "`n") }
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
      $r.Lines[0] | Should Match '^integration_test\\a_test\.dart\|test integration_test\\a_test\.dart -d windows\|'
      $r.Lines[1] | Should Match '^integration_test\\b_fail_test\.dart\|'
      $r.Lines[2] | Should Match '^integration_test\\c_test\.dart\|'
    }

    It 'runs one given file alone, with options for every run, a value with a space intact' {
      $r = Invoke-Fake @('integration_test\a_test.dart', '--plain-name=foo bar')
      $r.Lines.Count | Should Be 1
      $r.Lines[0] | Should Match '^integration_test\\a_test\.dart\|test integration_test\\a_test\.dart "?--plain-name=foo bar"? -d windows\|'
      $r = Invoke-Fake @('integration_test\a_test.dart', 'integration_test\c_test.dart', '--plain-name=x')
      $r.Lines.Count | Should Be 2
    }

    It 'fails the run when one file fails, still runs the rest and names each result' {
      $r = Invoke-Fake @()
      $r.Exit | Should Be 1
      $r.Lines.Count | Should Be 3
      $r.Out | Should Match 'PASS\s+integration_test\\a_test\.dart'
      $r.Out | Should Match 'FAIL \(exit 1\)\s+integration_test\\b_fail_test\.dart'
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
        $r.Lines[0] | Should Match "^integration_test\\a_test\.dart\|test integration_test\\a_test\.dart $flag -d windows\|"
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
      $r.Lines[0] | Should Match 'a_test\.dart --plain-name=test -d windows\|'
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
        $ps = (Get-Command powershell).Source
        Push-Location (Join-Path $dir 'app')
        try { $out = & $ps -NoProfile -ExecutionPolicy Bypass -Command "& .\scripts\run.ps1 -DryRun --plain-name=a,b integration_test\a_test.dart" 2>&1 } finally { Pop-Location }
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
      $f[0][-2] | Should Be 'C:\Noted-Test-Real\Local\Pub\Cache'
      $f[0][-1] | Should Be 'true'
    }

    It 'restores all after success, removes its own scratch folders and only those' {
      $r = Invoke-InProcess -RunArgs @('integration_test\a_test.dart', 'integration_test\c_test.dart')
      "$($r.Msg)" | Should BeNullOrEmpty
      $r.Code | Should Be 0
      $r.Seen.Count | Should Be 4
      $r.ScratchGone | Should Be $true
      $r.NeighbourKept | Should Be $true
      $r.AppData | Should Be 'C:\Noted-Test-Real\AppData'
      $r.Local | Should Be 'C:\Noted-Test-Real\Local'
      $r.Pub | Should BeNullOrEmpty
      $r.Analytics | Should Be 'false'
    }

    It 'restores all after a failing file and removes its scratch folders' {
      $r = Invoke-InProcess
      $r.Code | Should Be 1
      $r.ScratchGone | Should Be $true
      $r.NeighbourKept | Should Be $true
      $r.AppData | Should Be 'C:\Noted-Test-Real\AppData'
      $r.Local | Should Be 'C:\Noted-Test-Real\Local'
      $r.Analytics | Should Be 'false'
    }

    It 'fails, restores everything and says so when flutter is not on PATH' {
      $r = Invoke-InProcess -NoFlutter
      $r.Threw | Should Be $false
      $r.Code | Should Be 1
      $r.AppData | Should Be 'C:\Noted-Test-Real\AppData'
      $r.Local | Should Be 'C:\Noted-Test-Real\Local'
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
    . Get-Fn 'Remove-StaleCmakeCache'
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
      $out = & { Remove-StaleCmakeCache $app } 6>&1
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
