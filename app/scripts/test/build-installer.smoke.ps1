# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Checks the parts of build-installer.ps1 that need no Inno Setup: versions,
  the payload and its list, finding ISCC's version, and that noted.iss and
  installer.runner.ps1 use the same names. Runs under Windows PowerShell 5.1
  and PowerShell 7, on any system. Starts no program; works in a folder it
  creates under the temp folder and removes it. Exits 1 if a check fails.

  Run: pwsh -File app\scripts\test\build-installer.smoke.ps1
#>
$ErrorActionPreference = 'Stop'
$scripts = Split-Path -Parent $PSScriptRoot
. (Join-Path $scripts 'build-installer.ps1') -FunctionsOnly

$failed = 0
function Expect([bool]$Ok, [string]$What) {
  if ($Ok) { Write-Host "ok   $What" } else { Write-Host "FAIL $What"; $script:failed++ }
}
# The message $Body throws, or '' when it doesn't.
function Get-Refusal([scriptblock]$Body) {
  try { [void]($Body.InvokeReturnAsIs()); '' } catch { "$($_.Exception.GetBaseException().Message)" }
}

$root = Join-Path ([IO.Path]::GetTempPath()) ('noted-installer-smoke-' + [guid]::NewGuid().ToString('N'))
[void](New-Item -ItemType Directory -Force $root)
try {
  # Versions.
  foreach ($case in @(
      @('0.1.0+1', '0.1.0-build1', '0.1.0.1'), @('1.20.3+45', '1.20.3-build45', '1.20.3.45'),
      @('0.1.0', '0.1.0', '0.1.0.0'), @('0.1.0+0', '0.1.0-build0', '0.1.0.0'))) {
    $got = ConvertTo-InstallerVersion $case[0]
    Expect ($got.Name -ceq $case[1] -and $got.File -ceq $case[2]) "$($case[0]) is $($case[1]) and $($case[2]) (got $($got.Name), $($got.File))"
  }
  foreach ($bad in '', '0.1', '0.1.0-beta', '0.1.0+x', 'v0.1.0+1', '0.1.0+1 ') {
    Expect ((Get-Refusal { ConvertTo-InstallerVersion $bad }) -match 'is not a version') "'$bad' is refused"
  }
  Expect ((Get-Refusal { ConvertTo-InstallerVersion '0.1.0+65536' }) -match '65535') 'a number that does not fit a file version is refused'
  $pubspec = Join-Path $root 'pubspec.yaml'
  foreach ($nl in "`n", "`r`n") {
    [IO.File]::WriteAllText($pubspec, "name: x${nl}version: 2.3.4+5${nl}publish_to: none$nl")
    Expect ((Get-PubspecVersion $pubspec) -ceq '2.3.4+5') "the version: line is read (line ending of $($nl.Length))"
  }
  [IO.File]::WriteAllText($pubspec, "name: x`n")
  Expect ((Get-Refusal { Get-PubspecVersion $pubspec }) -match 'No version') 'a pubspec without a version is refused'
  $ours = Get-PubspecVersion (Join-Path (Split-Path -Parent $scripts) 'pubspec.yaml')
  Expect ((Get-Refusal { ConvertTo-InstallerVersion $ours }) -eq '') "Noted's own version can be used ($ours)"

  # The payload.
  $from = Join-Path $root 'from'
  $names = 'noted.exe', 'noted_mcp.exe', 'noted_mcp.version', 'flutter_windows.dll', 'data\app.so', 'data\icudtl.dat', 'msvcp140.dll',
    'vcruntime140.dll', 'vcruntime140_1.dll', 'register-mcp.ps1', 'mcp-install.ps1', 'old-copies.ps1', 'install-shortcuts.ps1', 'README.txt', 'data\flutter_assets\README.txt'
  foreach ($name in $names) {
    $path = Join-Path $from $name
    [void](New-Item -ItemType Directory -Force (Split-Path -Parent $path))
    [IO.File]::WriteAllText($path, "content of $name")
  }
  $license = Join-Path $root 'LICENSE'
  [IO.File]::WriteAllText($license, 'licence')
  $to = Join-Path $root 'payload'
  [void](New-Item -ItemType Directory -Force $to)
  [IO.File]::WriteAllText((Join-Path $to 'stale.txt'), 'from an earlier build')
  New-InstallerPayload $from $to $license '0.1.0.1'
  $list = @([IO.File]::ReadAllLines((Join-Path $to 'installed-files.txt')))
  $files = @(Get-RelativeFile $to)
  Expect ($list[0] -ceq '# Noted 0.1.0.1') "the list starts with the file version ($($list[0]))"
  # Computed from the file's own bytes: what follows the second line, with LF.
  $raw = [Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes((Join-Path $to 'installed-files.txt'))).Replace("`r`n", "`n")
  $rest = [Text.Encoding]::ASCII.GetBytes($raw.Substring($raw.IndexOf("`n", $raw.IndexOf("`n") + 1) + 1))
  $sha = [Security.Cryptography.SHA256]::Create()
  $hash = (@($sha.ComputeHash($rest) | ForEach-Object { $_.ToString('x2') }) -join '')
  $sha.Dispose()
  Expect ($list[1] -ceq "# sha256 $hash") "the second line matches the rest ($($list[1]))"
  $expected = @($files) + '.setup-complete' | Sort-Object
  Expect ((@($list | Select-Object -Skip 2 | Sort-Object) -join '|') -ceq ($expected -join '|')) 'the list is every file of the payload and the marker'
  Expect ($list -ccontains 'data\app.so') 'names have backslashes'
  Expect (-not ($files -contains 'install-shortcuts.ps1') -and -not ($files -contains 'README.txt')) 'the two files for the zip are left out'
  Expect ($files -contains 'data\flutter_assets\README.txt') 'a deeper file of the same name is not'
  Expect ($files -contains 'LICENSE' -and $files -notcontains 'stale.txt') 'LICENSE is in and an earlier payload is gone'
  Expect ([IO.File]::ReadAllText((Join-Path $to 'data\app.so')) -ceq 'content of data\app.so') 'files are copied whole'
  Expect ([IO.File]::ReadAllBytes((Join-Path $to 'installed-files.txt'))[0] -eq 0x23) 'the list has no byte order mark'
  $odd = 'caf' + [char]0xE9 + '.txt'
  Expect ((Get-Refusal { Write-InstalledFileList (Join-Path $root 'odd.txt') @('a.txt', $odd) '1.0.0.0' }) -match 'ASCII names only') 'a name that is not ASCII is refused'
  Expect (Test-Path -LiteralPath (Join-Path $from 'README.txt')) 'the staged folder is unchanged'
  [IO.File]::Delete((Join-Path $from 'msvcp140.dll'))
  Expect ((Get-Refusal { New-InstallerPayload $from $to $license '1.0.0.0' }) -match 'lacks msvcp140\.dll$') 'a stage without a runtime DLL is refused by name'
  [IO.File]::WriteAllText((Join-Path $from 'msvcp140.dll'), 'x')
  [IO.File]::Delete((Join-Path $from 'old-copies.ps1'))
  Expect ((Get-Refusal { New-InstallerPayload $from $to $license '1.0.0.0' }) -match 'lacks old-copies\.ps1$') 'a stage without the old-copies script is refused by name'
  [IO.File]::WriteAllText((Join-Path $from 'old-copies.ps1'), 'x')
  foreach ($taken in 'unins000.exe', '.setup-complete', '.update-trial', 'installed-files.txt') {
    [IO.File]::WriteAllText((Join-Path $from $taken), 'x')
    Expect ((Get-Refusal { New-InstallerPayload $from $to $license '1.0.0.0' }) -match 'names Setup uses') "a stage with $taken is refused"
    [IO.File]::Delete((Join-Path $from $taken))
  }
  Expect ((Get-Refusal { New-InstallerPayload (Join-Path $root 'none') $to $license '1.0.0.0' }) -match 'package-windows') 'a missing stage says what to run'

  # Program images: headers only, nothing is started.
  function New-Image([int]$Machine, [int]$Kind) {
    $bytes = New-Object byte[] 1024
    $bytes[0] = 0x4D; $bytes[1] = 0x5A; $bytes[0x3C] = 0x80
    $bytes[0x80] = 0x50; $bytes[0x81] = 0x45
    [BitConverter]::GetBytes([uint16]$Machine).CopyTo($bytes, 0x84)
    [BitConverter]::GetBytes([uint16]$Kind).CopyTo($bytes, 0x96)
    , $bytes
  }
  $image = Join-Path $root 'image.bin'
  foreach ($case in @(@(0x14C, 0x102, $true, 'a 32-bit program'), @(0x8664, 0x22, $true, 'a 64-bit program'), @(0x14C, 0x2102, $false, 'a DLL'), @(0xAA64, 0x22, $false, 'an ARM64 program'))) {
    [IO.File]::WriteAllBytes($image, (New-Image $case[0] $case[1]))
    Expect ((Test-ProgramImage $image) -eq $case[2]) "$($case[3]): $($case[2])"
  }
  [IO.File]::WriteAllText($image, 'text ' * 300)
  Expect (-not (Test-ProgramImage $image)) 'text: False'
  $script:ran = $false
  Expect ((Get-Refusal { Invoke-WithoutDialogs $image { $script:ran = $true } }) -match 'refusing to start' -and -not $script:ran) 'a file that is not a program is not started'

  # ISCC's output.
  Expect ((Get-IsccVersion @('Inno Setup 6 Command-Line Compiler', 'Copyright (C) 1997-2026', 'Compiler engine version: Inno Setup 6.7.1')) -ceq '6.7.1') "ISCC's version is read from its output"
  Expect ($null -eq (Get-IsccVersion @('something else'))) 'other output has none'

  # A shipped build is refused while the update test's define is asked for, and
  # the test build without it. Both refusals come before anything is done; were
  # one missing, -SkipBuild here would find no release build.
  $package = Join-Path $scripts 'package-windows.ps1'
  $asked = $env:NOTED_UPDATE_TEST
  try {
    $env:NOTED_UPDATE_TEST = 'key|http://127.0.0.1:1'
    Expect ((Get-Refusal { & $package -SkipBuild -LocalAppData $root }) -match 'must not have it') 'a build that ships is refused with NOTED_UPDATE_TEST set'
    Expect ((Get-Refusal { & $package -SkipBuild -UpdateTest -LocalAppData $root }) -match 'a build of its own') 'a test build of an earlier build is refused'
    $env:NOTED_UPDATE_TEST = $null
    Expect ((Get-Refusal { & $package -SkipBuild -UpdateTest -LocalAppData $root }) -match 'needs NOTED_UPDATE_TEST') 'a test build without its define is refused'
  } finally {
    $env:NOTED_UPDATE_TEST = $asked
  }

  # After a test build, -SkipBuild finds that build where a shipped one would be.
  # These run a copy of the scripts in a folder without the server's package, so
  # a build that is let through stops at the server's version: nothing starts.
  $copy = Join-Path $root 'repo\app\scripts'
  $built = Join-Path $root 'repo\app\build\windows\x64\runner\Release'
  foreach ($d in $copy, (Join-Path $built 'data')) { [void](New-Item -ItemType Directory -Force $d) }
  foreach ($n in 'package-windows.ps1', 'mcp-install.ps1') { [IO.File]::Copy((Join-Path $scripts $n), (Join-Path $copy $n)) }
  $package = Join-Path $copy 'package-windows.ps1'
  [IO.File]::WriteAllBytes((Join-Path $built 'noted.exe'), (New-Image 0x8664 0x22))
  $appSo = Join-Path $built 'data\app.so'
  function Get-SkipBuildRefusal([string]$Strings) {
    $nul = [string][char]0
    [IO.File]::WriteAllBytes($appSo, [Text.Encoding]::ASCII.GetBytes("${nul}ELF$nul$Strings$nul"))
    Get-Refusal { & $package -SkipBuild -LocalAppData $root }
  }
  $asked = $env:NOTED_UPDATE_TEST
  try {
    $env:NOTED_UPDATE_TEST = $null
    foreach ($marker in 'NOTED_UPDATE_TEST_DIR', 'noted-update-test-hook') {
      $why = Get-SkipBuildRefusal "noted-binder.json`0$marker"
      Expect ($why -match 'holds the update test hook.*without -SkipBuild') "-SkipBuild refuses a build that holds $marker ($why)"
    }
    $why = Get-SkipBuildRefusal 'something else'
    Expect ($why -match "can't be checked.*without -SkipBuild") "-SkipBuild refuses an app.so without Noted's own strings ($why)"
    $why = Get-SkipBuildRefusal 'noted-binder.json'
    Expect ($why -match 'no server version is known') "-SkipBuild goes on with an ordinary build ($why)"
    [IO.File]::Delete($appSo)
    $why = Get-Refusal { & $package -SkipBuild -LocalAppData $root }
    Expect ($why -match "can't be checked.*without -SkipBuild") "-SkipBuild refuses a build without an app.so ($why)"
    Expect (-not (Test-Path -LiteralPath (Join-Path $root 'repo\app\build\package'))) 'a refused build is not staged'
  } finally {
    $env:NOTED_UPDATE_TEST = $asked
  }
  # The markers are strings only the hook has, and the control is in every build.
  $lib = Join-Path (Split-Path -Parent $scripts) 'lib'
  $hook = [IO.File]::ReadAllText((Join-Path $lib 'src\update\update_test_hook.dart'))
  Expect ($hook.Contains("environment['NOTED_UPDATE_TEST_DIR']") -and $hook.Contains("'noted-update-test-hook'")) 'the update test hook has both markers'
  $others = @(Get-ChildItem -LiteralPath $lib -Recurse -Filter *.dart | Where-Object { $_.Name -ne 'update_test_hook.dart' } |
      Where-Object { [IO.File]::ReadAllText($_.FullName) -match 'NOTED_UPDATE_TEST_DIR|noted-update-test-hook' } | ForEach-Object { $_.Name })
  Expect ($others.Count -eq 0) "no other file of the app has one $($others -join ', ')"

  # The names noted.iss, the build script and the runner test share.
  $iss = [IO.File]::ReadAllText((Join-Path (Split-Path -Parent $scripts) 'windows\installer\noted.iss'))
  $runner = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'installer.runner.ps1'))
  $guid = [regex]::Match($iss, '#define AppGuid "([0-9A-F-]{36})"').Groups[1].Value
  Expect ($guid -and $runner.Contains("Uninstall\{$guid}_is1'") -and $runner.Contains("'Noted.Setup.$guid'")) 'the runner test looks for the installer''s own uninstall entry and mutex'
  Expect ($iss.Contains('#define ManifestName "installed-files.txt"') -and $iss.Contains('#define MarkerName ".setup-complete"')) 'noted.iss uses the build script''s names'
  foreach ($name in '.update-trial', 'Noted.Update', 'result.json', '/NOTEDUPDATE=', '/NOTEDPID=', '/NOTEDRECOVER=1') {
    $mine = $name.TrimStart('/').Split('=')[0]
    Expect ($iss.Contains($mine) -and $runner.Contains($name)) "noted.iss and the runner test both use $name"
  }
  $hooks = @([regex]::Matches($iss, "Hook(?:Is|Pause)\('([a-z-]+)'\)") | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
  $unused = @($hooks | Where-Object { -not $runner.Contains("'$_'") })
  Expect ($hooks.Count -gt 5 -and $unused.Count -eq 0) "every test hook has a row ($($hooks -join ', '); without: $($unused -join ', '))"
  # Hook code outside #ifdef TestHooks would be in the shipped installer.
  $depth = 0; $outside = @()
  foreach ($line in $iss -split "`r?`n") {
    if ($line -match '^#ifdef TestHooks') { $depth = 1 } elseif ($line -match '^#(else|endif)') { $depth = 0 }
    elseif ($depth -eq 0 -and $line -match 'Hook[A-Z]' -and $line -notmatch '^\s*(;|//)') { $outside += $line.Trim() }
  }
  Expect ($outside.Count -eq 0) "test hooks are compiled in only with /DTestHooks $($outside -join '; ')"
} finally {
  Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failed) { Write-Host "$failed check(s) failed"; exit 1 }
Write-Host 'build-installer smoke: all checks passed'
exit 0
