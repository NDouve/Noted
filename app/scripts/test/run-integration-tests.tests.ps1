# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Pester tests (Pester 3.4) for run-integration-tests.ps1: the data-folder
  key matches the runner's, and a held mutex selects the scratch APPDATA.
  No Noted and no flutter is started (the script runs with -DryRun).

  Run: Invoke-Pester app\scripts\test\run-integration-tests.tests.ps1
#>
$script = Join-Path (Split-Path -Parent $PSScriptRoot) 'run-integration-tests.ps1'

function Get-Fn([string]$Name) {
  $ast = [Management.Automation.Language.Parser]::ParseFile($script, [ref]$null, [ref]$null)
  $fn = $ast.FindAll({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq $Name }, $true) | Select-Object -First 1
  . ([scriptblock]::Create($fn.Extent.Text))
}

Describe 'run-integration-tests' {
  It 'computes the same key as the runner (FNV-1a 64 over the lower-cased UTF-16 path)' {
    . Get-Fn 'Get-DataFolderKey'
    # Expected value computed with an independent Dart implementation.
    Get-DataFolderKey 'C:\Noted-Test' $null | Should Be '4546243bda8c5781'
  }

  It 'lower-cases only A-Z, as towlower in the C locale does (a non-ASCII capital stays)' {
    . Get-Fn 'Get-DataFolderKey'
    # Independent Dart value for the path c:\noted-test-U+00C4\noted.
    Get-DataFolderKey ('C:\Noted-Test-' + [char]0xC4) $null | Should Be 'c278048cb0a08228'
  }

  It 'uses the real APPDATA when no Noted holds the mutex' {
    $old = $env:APPDATA
    try {
      $env:APPDATA = 'C:\Noted-Test-Free'
      (& $script -DryRun | Select-Object -Last 1) | Should Be 'real'
    } finally { $env:APPDATA = $old }
  }

  It 'uses a scratch APPDATA when the single-instance mutex is held' {
    $old = $env:APPDATA
    $m = New-Object Threading.Mutex($true, 'Local\Noted.SingleInstance.v1.4546243bda8c5781')
    try {
      $env:APPDATA = 'C:\Noted-Test'
      (& $script -DryRun | Select-Object -Last 1) | Should Be 'scratch'
    } finally {
      $env:APPDATA = $old
      $m.ReleaseMutex(); $m.Dispose()
    }
  }

  # The script in a child process: exit codes and output of its argument handling.
  function Invoke-Script([string[]]$ScriptArgs) {
    $old = $env:APPDATA
    try {
      $env:APPDATA = 'C:\Noted-Test-Free'
      # CI runs with "stop", which would turn the child's error output into an exception here.
      $ErrorActionPreference = 'Continue'
      $out = & powershell -NoProfile -ExecutionPolicy Bypass -File $script @ScriptArgs 2>&1
      [pscustomobject]@{ Exit = $LASTEXITCODE; Out = (@($out | ForEach-Object { "$_" }) -join "`n") }
    } finally { $env:APPDATA = $old }
  }

  It 'refuses -d windows instead of taking -d for -DryRun' {
    $r = Invoke-Script @('-d', 'windows')
    $r.Exit | Should Not Be 0
    $r.Out | Should Match "Unknown argument '-d'"
    $r.Out | Should Not Match '(?m)^real\s*$'
  }

  It 'refuses other single-dash arguments, also an abbreviation of -DryRun' {
    (Invoke-Script @('-Dry')).Exit | Should Not Be 0
    (Invoke-Script @('-x', 'a_test.dart')).Exit | Should Not Be 0
  }

  It 'keeps -DryRun, in any case and beside a test file, working' {
    $r = Invoke-Script @('-dryrun', 'integration_test\a_test.dart')
    $r.Exit | Should Be 0
    $r.Out | Should Match '(?m)^real\s*$'
  }


  # A copy of the script in an empty app folder, with a flutter that only
  # prints its arguments, one per line in brackets.
  function Invoke-WithFakeFlutter([string[]]$ScriptArgs) {
    $dir = Join-Path ([IO.Path]::GetTempPath()) ('noted-it-args-' + [guid]::NewGuid().ToString('N'))
    $oldPath = $env:PATH; $oldAppData = $env:APPDATA
    try {
      New-Item -ItemType Directory -Force (Join-Path $dir 'app\scripts'), (Join-Path $dir 'bin') | Out-Null
      Copy-Item $script (Join-Path $dir 'app\scripts\run.ps1')
      Set-Content (Join-Path $dir 'bin\flutter.cmd') @('@echo off', ':next', 'if "%~1"=="" exit /b 0', 'echo [%~1]', 'shift', 'goto next')
      $env:PATH = (Join-Path $dir 'bin') + ';' + $env:PATH
      $env:APPDATA = 'C:\Noted-Test-Free'
      $out = & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $dir 'app\scripts\run.ps1') @ScriptArgs 2>&1
      (@($out | ForEach-Object { "$_" }) -join '')
    } finally {
      $env:PATH = $oldPath; $env:APPDATA = $oldAppData
      Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
    }
  }

  It 'runs the whole suite without arguments' {
    Invoke-WithFakeFlutter @() | Should Be '[test][integration_test][-d][windows]'
  }

  It 'passes one test file whole' {
    Invoke-WithFakeFlutter @('integration_test\checklist_test.dart') | Should Be '[test][integration_test\checklist_test.dart][-d][windows]'
  }

  It 'passes a test file and an option whose value has a space' {
    Invoke-WithFakeFlutter @('integration_test\a_test.dart', '--name', 'foo bar') | Should Be '[test][integration_test\a_test.dart][--name][foo bar][-d][windows]'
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
