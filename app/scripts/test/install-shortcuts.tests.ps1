# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Pester tests (written for Pester 3.4) for install-shortcuts.ps1.

.DESCRIPTION
  Everything is scratch: the shortcuts go to folders under $TestDrive, the
  file associations to a key HKCU:\Software\Noted-Test-<guid>\Classes that is
  deleted afterwards. -ResetIconCache is never passed (it stops Explorer).

  Run: Invoke-Pester app\scripts\test\install-shortcuts.tests.ps1
#>
$scripts = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'ScratchGuard.ps1')
$script:realBefore = Get-RealTargetSnapshot
# Test keys a crashed run left.
Remove-StaleTestKey

Describe 'install-shortcuts.ps1' {
  BeforeEach {
    $script:app = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force (Join-Path $script:app 'scripts') | Out-Null
    $script:inst = Join-Path $script:app 'scripts\install-shortcuts.ps1'
    Copy-Item (Join-Path $scripts 'install-shortcuts.ps1') $script:inst
    $script:exe = Join-Path $script:app 'noted.exe'
    Set-Content $script:exe 'exe'
    $script:rootName = 'Noted-Test-' + [guid]::NewGuid().ToString('N')
    $script:regRoot = "HKCU:\Software\$($script:rootName)\Classes"
    $script:classes = "Software\$($script:rootName)\Classes"
    $script:start = Join-Path $script:app 'start'
    $script:desk = Join-Path $script:app 'desk'
  }
  AfterEach {
    [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree("Software\$($script:rootName)", $false)
  }

  function Run-Install([hashtable]$More = @{}) {
    $p = @{ ExePath = $script:exe; LocalAppData = (Join-Path $script:app 'local'); StartMenu = $script:start; Desktop = $script:desk; RegistryRoot = $script:regRoot }
    foreach ($k in $More.Keys) { $p[$k] = $More[$k] }
    (Invoke-ScratchScript $script:inst $p $script:app | Out-String -Width 4000)
  }
  function Get-Value([string]$SubKey, [string]$Name = '') {
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$($script:classes)\$SubKey")
    if (-not $k) { return $null }
    try { $k.GetValue($Name) } finally { $k.Close() }
  }
  function Test-Key([string]$SubKey) {
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$($script:classes)\$SubKey")
    if ($k) { $k.Close() }
    [bool]$k
  }

  It 'creates the Desktop and Start menu shortcuts to noted.exe in the folders it is given' {
    Run-Install | Out-Null
    Get-ShortcutTarget (Join-Path $script:desk 'Noted.lnk') | Should Be $script:exe
    Get-ShortcutTarget (Join-Path $script:start 'Noted.lnk') | Should Be $script:exe
  }

  It 'writes the file associations under the registry root it is given, and only there' {
    Run-Install | Out-Null
    Get-Value 'Noted.Page' | Should Be 'Noted page'
    Get-Value 'Noted.Page\shell\open\command' | Should Be ('"' + $script:exe + '" "%1"')
    Get-Value '.canvas' | Should Be 'Noted.Page'
    $k = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$($script:classes)\.canvas\OpenWithProgids")
    try { $k.GetValueNames() -contains 'Noted.Page' | Should Be $true } finally { $k.Close() }
    Get-Value 'SystemFileAssociations\.json\shell\Noted.OpenBinder' 'AppliesTo' | Should Be 'System.FileName:="noted-binder.json"'
    Get-Value 'Applications\noted.exe\shell\open\command' | Should Be ('"' + $script:exe + '" "%1"')
    Test-Key 'Applications\noted.exe\SupportedTypes' | Should Be $true
  }

  It 'does not take over a default already set for .canvas' {
    $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$($script:classes)\.canvas")
    $k.SetValue('', 'Other.App'); $k.Close()
    Run-Install | Out-Null
    Get-Value '.canvas' | Should Be 'Other.App'
    Get-Value 'Noted.Page' | Should Be 'Noted page'
  }

  It 'runs again over its own shortcuts' {
    Run-Install | Out-Null
    Run-Install | Out-Null
    Test-Path (Join-Path $script:desk 'Noted.lnk') | Should Be $true
  }

  It '-Uninstall removes the shortcuts and the associations it made, and nothing else' {
    $k = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("$($script:classes)\Other.Thing")
    $k.SetValue('', 'keep'); $k.Close()
    Run-Install | Out-Null
    Run-Install @{ Uninstall = $true } | Out-Null
    Test-Path (Join-Path $script:desk 'Noted.lnk') | Should Be $false
    Test-Path (Join-Path $script:start 'Noted.lnk') | Should Be $false
    Test-Key 'Noted.Page' | Should Be $false
    Test-Key 'Applications\noted.exe' | Should Be $false
    Test-Key 'SystemFileAssociations\.json\shell\Noted.OpenBinder' | Should Be $false
    Test-Key '.canvas' | Should Be $false
    Get-Value 'Other.Thing' | Should Be 'keep'
  }

  It 'the script itself refuses a registry root that is not under HKCU:\' {
    Import-ScriptFunction $script:inst 'Get-ClassesPath'
    Get-ClassesPath 'HKCU:\Software\X\Classes' | Should Be 'Software\X\Classes'
    Get-ClassesPath 'HKCU:\Software\X\' | Should Be 'Software\X'
    foreach ($bad in 'HKLM:\Software\Classes', 'HKCU:\', 'HKCU:', 'Software\Classes', 'HKCR:\.canvas') {
      { Get-ClassesPath $bad } | Should Throw 'must be a key under HKCU'
    }
  }

  It 'sweeps old Noted-Test keys, and only those that are old enough' {
    $name = 'Noted-Test-' + [guid]::NewGuid().ToString('N')
    [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("Software\$name").Close()
    try {
      Remove-StaleTestKey (New-TimeSpan -Hours 1) "^$name`$"
      [bool][Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("Software\$name") | Should Be $true
      Start-Sleep -Milliseconds 50
      Remove-StaleTestKey ([timespan]::FromMilliseconds(10)) "^$name`$"
      [bool][Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("Software\$name") | Should Be $false
    } finally { [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree("Software\$name", $false) }
  }

  It 'refuses an argument it does not know' {
    { Run-Install @{ Bogus = $true } } | Should Throw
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