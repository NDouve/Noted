# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Builds the Windows installer, app\build\Noted-setup-<version>.exe, from the
  folder package-windows.ps1 staged.

.DESCRIPTION
  Checks the staged folder (app\build\package\Noted), copies it to a payload
  folder without install-shortcuts.ps1 and the zip's README.txt, adds LICENSE
  and the list of installed files (installed-files.txt, which Setup uses to
  tell its own files from the user's), and compiles
  app\windows\installer\noted.iss with Inno Setup 6. Inno Setup is used here
  only; nothing of it is linked into Noted.

  The version is the one in app\pubspec.yaml: 0.1.0+1 is shown and named
  0.1.0-build1 and is 0.1.0.1 as a file version.

.PARAMETER Stage
  The staged folder. Default: app\build\package\Noted.
.PARAMETER OutputDir
  Where the installer is written. Default: app\build.
.PARAMETER Version
  A pubspec version to use instead of app\pubspec.yaml's (test installers).
.PARAMETER Iscc
  ISCC.exe. Default: PATH, then Inno Setup 6's own folder.
.PARAMETER TestHooks
  Compiles in the stops and failures installer.runner.ps1 asks for. Never for
  an installer that is given to anyone.
.PARAMETER Fast
  No compression (test installers).
.PARAMETER FunctionsOnly
  Defines the functions and returns (for tests that dot-source this file).
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File app\scripts\build-installer.ps1
#>
[CmdletBinding()]
param(
  [string]$Stage,
  [string]$OutputDir,
  [string]$Version,
  [string]$Iscc,
  [switch]$TestHooks,
  [switch]$Fast,
  [switch]$FunctionsOnly
)

# '0.1.0+1' -> @{ Name = '0.1.0-build1'; File = '0.1.0.1' }. Without a build
# number: '0.1.0' and '0.1.0.0'. Throws for anything else: a version that
# can't be compared can't be upgraded.
function ConvertTo-InstallerVersion([string]$Text) {
  if ($Text -notmatch '^(\d{1,5})\.(\d{1,5})\.(\d{1,5})(?:\+(\d{1,5}))?$') { throw "'$Text' is not a version like 0.1.0+1" }
  $parts = @($Matches[1], $Matches[2], $Matches[3])
  $build = $Matches[4]
  foreach ($n in $parts + @($build)) {
    if ($n -and [int]$n -gt 65535) { throw "'$Text' has a number above 65535, which a Windows file version can't hold" }
  }
  $core = ($parts | ForEach-Object { [string][int]$_ }) -join '.'
  if ($build) { return @{ Name = "$core-build$([int]$build)"; File = "$core.$([int]$build)" } }
  @{ Name = $core; File = "$core.0" }
}

# The version: line of a pubspec.yaml.
function Get-PubspecVersion([string]$Pubspec) {
  foreach ($line in [IO.File]::ReadAllLines($Pubspec)) {
    if ($line -match '^version:\s*(\S+)\s*$') { return $Matches[1] }
  }
  throw "No version: line in $Pubspec"
}

# Every file under $Folder as a path relative to it with backslashes, sorted.
# Throws on a link: the payload holds files only.
function Get-RelativeFile([string]$Folder) {
  $root = (Get-Item -LiteralPath $Folder).FullName.TrimEnd('\', '/')
  $names = @()
  foreach ($item in Get-ChildItem -LiteralPath $root -Recurse -Force) {
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "$($item.FullName) is a link" }
    if (-not $item.PSIsContainer) { $names += $item.FullName.Substring($root.Length + 1).Replace('/', '\') }
  }
  $sorted = [string[]]$names
  [Array]::Sort($sorted, [StringComparer]::OrdinalIgnoreCase)
  $sorted
}

# Copies the staged folder to $Payload (replaced) less the two files only the
# zip needs, adds LICENSE and writes installed-files.txt. Throws, naming the
# files, when the stage is incomplete or has a name Setup uses itself.
function New-InstallerPayload([string]$Stage, [string]$Payload, [string]$License, [string]$FileVersion) {
  $needed = 'noted.exe', 'noted_mcp.exe', 'noted_mcp.version', 'flutter_windows.dll', 'data\app.so', 'data\icudtl.dat',
    'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll', 'register-mcp.ps1', 'mcp-install.ps1', 'old-copies.ps1'
  $zipOnly = 'install-shortcuts.ps1', 'README.txt'
  if (-not (Test-Path -LiteralPath $Stage -PathType Container)) { throw "No staged folder at $Stage. Run package-windows.ps1 first." }
  $files = @(Get-RelativeFile $Stage)
  $missing = @($needed | Where-Object { $files -notcontains $_ })
  if ($missing.Count) { throw "The staged folder $Stage lacks $($missing -join ', ')" }
  $taken = @($files | Where-Object { $_ -match '^(unins\d{3}\..*|installed-files\.txt|\.setup-complete|\.update-trial|LICENSE)$' })
  if ($taken.Count) { throw "The staged folder $Stage has names Setup uses itself: $($taken -join ', ')" }

  if (Test-Path -LiteralPath $Payload) { Remove-Item -LiteralPath $Payload -Recurse -Force }
  [void](New-Item -ItemType Directory -Force $Payload)
  $listed = @()
  foreach ($name in $files) {
    if ($zipOnly -contains $name) { continue }
    $target = Join-Path $Payload $name
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($target))
    [IO.File]::Copy((Join-Path $Stage $name), $target)
    $listed += $name
  }
  [IO.File]::Copy($License, (Join-Path $Payload 'LICENSE'))
  $listed += 'LICENSE'
  $listed += 'installed-files.txt'
  $listed += '.setup-complete'
  Write-InstalledFileList (Join-Path $Payload 'installed-files.txt') $listed $FileVersion
}

# The SHA-256 on the list's second line: of every later line, each followed by
# one LF, in ASCII. noted.iss and old-copies.ps1 compute the same.
function Get-InstalledFileListHash([string[]]$Names) {
  $sha = [Security.Cryptography.SHA256]::Create()
  try {
    $bytes = [Text.Encoding]::ASCII.GetBytes((@($Names | ForEach-Object { "$_`n" }) -join ''))
    [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant()
  } finally { $sha.Dispose() }
}

# The list of what an installed version is made of: '# Noted <file version>',
# '# sha256 <hash of the rest>', then one relative path a line, itself and the
# marker included. Setup and old-copies.ps1 take a list whose hash doesn't
# match for the user's. Throws for a name that isn't ASCII.
function Write-InstalledFileList([string]$Path, [string[]]$Names, [string]$FileVersion) {
  $odd = @($Names | Where-Object { $_ -cmatch '[^\x20-\x7E]' })
  if ($odd.Count) { throw "The list of installed files holds ASCII names only, not $($odd -join ', ')" }
  $text = (@("# Noted $FileVersion", "# sha256 $(Get-InstalledFileListHash $Names)") + $Names) -join "`r`n"
  [IO.File]::WriteAllText($Path, $text + "`r`n", (New-Object Text.UTF8Encoding($false)))
}

# Whether $Path has the headers of a Windows program, 32- or 64-bit (Inno
# Setup's programs are 32-bit, which Test-RunnableImage refuses).
function Test-ProgramImage([string]$Path) {
  try { $bytes = [IO.File]::ReadAllBytes($Path) } catch { return $false }
  if ($bytes.Length -lt 512 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { return $false }
  $at = [BitConverter]::ToInt32($bytes, 0x3C)
  if ($at -lt 64 -or $at -gt $bytes.Length - 26) { return $false }
  if ([BitConverter]::ToUInt32($bytes, $at) -ne 0x4550) { return $false }
  $machine = [int][BitConverter]::ToUInt16($bytes, $at + 4)
  $kind = [int][BitConverter]::ToUInt16($bytes, $at + 22)
  (@(0x14C, 0x8664) -contains $machine) -and (($kind -band 0x2) -ne 0) -and (($kind -band 0x2000) -eq 0)
}

# Runs $Body, which starts the program $Path, with the error mode that keeps a
# failed start from showing a Windows dialog (0x8003, inherited by the
# program), and puts the old mode back. Throws, and runs nothing, when $Path
# is not a program.
function Invoke-WithoutDialogs([string]$Path, [scriptblock]$Body) {
  if (-not (Test-ProgramImage $Path)) { throw "refusing to start '$Path': not a Windows program" }
  if (-not ('NotedErrorMode' -as [type])) {
    Add-Type -TypeDefinition 'using System.Runtime.InteropServices; public static class NotedErrorMode { [DllImport("kernel32.dll")] public static extern uint SetErrorMode(uint mode); }'
  }
  $old = [NotedErrorMode]::SetErrorMode(0x8003)
  try {
    [void][NotedErrorMode]::SetErrorMode($old -bor 0x8003)
    & $Body
  } finally {
    [void][NotedErrorMode]::SetErrorMode($old)
  }
}

# ISCC.exe, or throws.
function Find-Iscc([string]$Given) {
  if ($Given) { return (Resolve-Path -LiteralPath $Given).Path }
  $onPath = Get-Command 'ISCC.exe' -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($onPath) { return $onPath.Path }
  foreach ($base in ${env:ProgramFiles(x86)}, $env:ProgramFiles) {
    if (-not $base) { continue }
    $path = Join-Path $base 'Inno Setup 6\ISCC.exe'
    if (Test-Path -LiteralPath $path) { return $path }
  }
  throw 'Inno Setup 6 (ISCC.exe) was not found. Install it or pass -Iscc.'
}

# The version ISCC prints ('Compiler engine version: Inno Setup 6.7.1'), or $null.
function Get-IsccVersion([string[]]$Output) {
  foreach ($line in $Output) {
    if ($line -match 'Inno Setup (\d+(?:\.\d+)+)') { return $Matches[1] }
  }
}

if ($FunctionsOnly) { return }

$ErrorActionPreference = 'Stop'
$app = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
if (-not $Stage) { $Stage = Join-Path $app 'build\package\Noted' }
if (Test-Path -LiteralPath $Stage) { $Stage = (Resolve-Path -LiteralPath $Stage).Path }
if (-not $OutputDir) { $OutputDir = Join-Path $app 'build' }
[void](New-Item -ItemType Directory -Force $OutputDir)
$OutputDir = (Resolve-Path -LiteralPath $OutputDir).Path
if (-not $Version) { $Version = Get-PubspecVersion (Join-Path $app 'pubspec.yaml') }
$v = ConvertTo-InstallerVersion $Version
$iscc = Find-Iscc $Iscc

$payload = Join-Path $app 'build\installer-payload'
New-InstallerPayload $Stage $payload (Join-Path $app '..\LICENSE') $v.File

$name = "Noted-setup-$($v.Name)"
$exe = Join-Path $OutputDir "$name.exe"
if (Test-Path -LiteralPath $exe) { Remove-Item -LiteralPath $exe -Force }
$options = @("/DAppVer=$($v.Name)", "/DFileVer=$($v.File)", "/DPayload=$payload", "/O$OutputDir", "/F$name")
if ($TestHooks) { $options += '/DTestHooks' }
if ($Fast) { $options += '/DFast' }
$options += Join-Path $app 'windows\installer\noted.iss'

Write-Host "Compiling $name with $iscc"
$output = @(Invoke-WithoutDialogs $iscc { & $iscc $options })
$code = $LASTEXITCODE
$isccVersion = Get-IsccVersion $output
if ($code -ne 0) {
  $output | Write-Host
  throw "ISCC failed ($code)"
}
# noted.iss refuses other versions itself; this one names the version found.
if ("$isccVersion" -notmatch '^6\.') { throw "Inno Setup 6 is needed, found '$isccVersion'" }
Write-Host "Inno Setup $isccVersion"
$output | Where-Object { $_ -match 'Warning' } | Write-Host
if (-not (Test-Path -LiteralPath $exe)) { throw "ISCC reported success but wrote no $exe" }
Write-Host "Wrote $exe"
