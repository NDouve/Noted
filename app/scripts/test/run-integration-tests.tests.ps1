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
}
