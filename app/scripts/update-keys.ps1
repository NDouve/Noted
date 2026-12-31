# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

<#
.SYNOPSIS
  Makes the two keys that updates are signed with. Run once, on Windows, by the
  maintainer (docs/testing/signing.md).

.DESCRIPTION
  The key in use goes to GitHub as the secret UPDATE_SIGNING_KEY of the
  release-signing environment. The spare goes to -SparePath, protected with
  DPAPI for this Windows account. The two public keys go into
  app/lib/src/update/update_keys.dart, which is then committed.

  A private key is only ever held in memory and sent to a program's stdin. It is
  never an argument, a readable file or part of a message.

  Needs gh, signed in, and dart (after flutter pub get).

.PARAMETER SparePath
  Where the spare goes: a new file in an existing folder outside any Git
  repository.

.PARAMETER Tool
  The compiled app/tool/update_sign.dart. Compiled here when not given.

.EXAMPLE
  .\app\scripts\update-keys.ps1 -SparePath D:\Keys\noted-spare.key
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$SparePath,
  [string]$Repo = 'NDouve/noted',
  [string]$Tool
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
# A trace would print the values of variables.
Set-PSDebug -Off

$environmentName = 'release-signing'
$secretName = 'UPDATE_SIGNING_KEY'
$keyForm = '^[A-Za-z0-9+/]{43}=$'
$app = Split-Path -Parent $PSScriptRoot
$keysFile = Join-Path $app 'lib/src/update/update_keys.dart'

# DPAPI, Windows only. The test defines its own two before it runs this script.
if (-not (Test-Path function:Protect-SpareKey)) {
  function Protect-SpareKey([byte[]]$Bytes) {
    Add-Type -AssemblyName System.Security
    , [Security.Cryptography.ProtectedData]::Protect($Bytes, $null, 'CurrentUser')
  }
}
if (-not (Test-Path function:Unprotect-SpareKey)) {
  function Unprotect-SpareKey([byte[]]$Bytes) {
    Add-Type -AssemblyName System.Security
    , [Security.Cryptography.ProtectedData]::Unprotect($Bytes, $null, 'CurrentUser')
  }
}

function Stop-Keys([string]$Why) {
  Write-Host "update-keys: $Why"
  exit 1
}

# Runs a program with exactly these bytes on its stdin. A PowerShell pipeline
# would add a line end, and Windows PowerShell may add a byte order mark.
function Invoke-Program([string]$Program, [string]$Arguments, [byte[]]$Bytes) {
  $info = New-Object Diagnostics.ProcessStartInfo
  $info.FileName = $Program
  $info.Arguments = $Arguments
  $info.UseShellExecute = $false
  $info.RedirectStandardInput = $true
  $info.RedirectStandardOutput = $true
  $info.RedirectStandardError = $true
  # .NET Framework writes the console encoding's byte order mark to a child's
  # stdin as it starts.
  $encoding = [Console]::InputEncoding
  try {
    try { [Console]::InputEncoding = New-Object Text.UTF8Encoding($false) } catch { }
    $process = [Diagnostics.Process]::Start($info)
  } finally {
    try { [Console]::InputEncoding = $encoding } catch { }
  }
  $out = $process.StandardOutput.ReadToEndAsync()
  $err = $process.StandardError.ReadToEndAsync()
  if ($Bytes) {
    $process.StandardInput.BaseStream.Write($Bytes, 0, $Bytes.Length)
    $process.StandardInput.BaseStream.Flush()
  }
  $process.StandardInput.Close()
  $process.WaitForExit()
  @{ Code = $process.ExitCode; Out = $out.Result; Err = $err.Result }
}

# A new pair, its public key derived again from the private one. No message
# repeats what the tool printed.
function New-KeyPair([string]$Program) {
  $made = Invoke-Program $Program 'keygen' $null
  $lines = @($made.Out -split '\r?\n' | Where-Object { $_ })
  if ($made.Code -ne 0 -or $lines.Count -ne 2 -or $lines[0] -cnotmatch $keyForm -or $lines[1] -cnotmatch $keyForm) {
    Stop-Keys 'the signing tool did not make a key pair.'
  }
  $derived = Invoke-Program $Program 'public' ([Text.Encoding]::ASCII.GetBytes($lines[0]))
  if ($derived.Code -ne 0 -or $derived.Out.Trim() -cne $lines[1]) {
    Stop-Keys 'a public key does not belong to its private key.'
  }
  @{ Private = $lines[0]; Public = $lines[1] }
}

# The environment's answer from gh, or a refusal.
function Get-FromGitHub([string]$Gh, [string]$Path, [string]$Refusal) {
  $answer = Invoke-Program $Gh "api $Path" $null
  if ($answer.Code -ne 0) { Stop-Keys $Refusal }
  $answer.Out | ConvertFrom-Json
}

if ($Repo -cnotmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') { Stop-Keys '-Repo is not like owner/name.' }

# The keys file: two placeholders, and nothing but comments beside them.
if (-not (Test-Path -LiteralPath $keysFile -PathType Leaf)) { Stop-Keys "$keysFile is missing." }
$keysText = [IO.File]::ReadAllText($keysFile)
$code = @($keysText -split '\r?\n' | Where-Object { $_ -notmatch '^\s*(//.*)?$' })
if ($code.Count -ne 2 -or
  $code[0] -cnotmatch "^const String updateKeyInUse = '[^']*';$" -or
  $code[1] -cnotmatch "^const String updateKeySpare = '[^']*';$") {
  Stop-Keys "$keysFile does not hold exactly the two key lines."
}
if ($code[0] -cnotmatch "'PLACEHOLDER'" -or $code[1] -cnotmatch "'PLACEHOLDER'") {
  Stop-Keys "$keysFile holds keys already. With new ones, installed copies would never update again."
}

# The spare's path: new, and nowhere Git could pick it up.
$spareFile = [IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SparePath))
if (Test-Path -LiteralPath $spareFile) { Stop-Keys "$spareFile exists already. Nothing is overwritten." }
$folder = Split-Path -Parent $spareFile
if (-not $folder -or -not (Test-Path -LiteralPath $folder -PathType Container)) {
  Stop-Keys "the spare's folder does not exist."
}
while ($folder) {
  if ((Get-Item -LiteralPath $folder -Force).LinkType) {
    Stop-Keys "the spare's path goes through a link ($folder)."
  }
  if (Test-Path -LiteralPath (Join-Path $folder '.git')) {
    Stop-Keys "the spare's path is inside a Git repository ($folder)."
  }
  $folder = Split-Path -Parent $folder
}

$command = @(Get-Command gh -CommandType Application -ErrorAction SilentlyContinue)
if ($command.Count -eq 0) { Stop-Keys 'gh is not installed.' }
$gh = $command[0].Source

# The environment exists, only main can use it, and it holds no key yet.
$base = "repos/$Repo/environments/$environmentName"
$only = "Set it under Settings, Environments, $environmentName, Deployment branches: selected branches, main only."
$found = Get-FromGitHub $gh $base "the environment $environmentName was not found, or gh can't read it. Make it first. $only"
$policy = $found.deployment_branch_policy
if (-not $policy -or $policy.protected_branches -or -not $policy.custom_branch_policies) {
  Stop-Keys "the environment $environmentName is open to more than main. $only"
}
$rules = @((Get-FromGitHub $gh "$base/deployment-branch-policies" 'gh could not read the branch rules.').branch_policies)
if ($rules.Count -ne 1 -or $rules[0].name -cne 'main' -or
  ($rules[0].PSObject.Properties['type'] -and $rules[0].type -cne 'branch')) {
  Stop-Keys "the environment $environmentName is open to more than main. $only"
}
$secrets = @((Get-FromGitHub $gh "$base/secrets" 'gh could not list the secrets.').secrets)
if (@($secrets | Where-Object { $_.name -eq $secretName }).Count -ne 0) {
  Stop-Keys ("$environmentName already holds $secretName. If a run of this script that failed left it there: " +
    "gh secret delete $secretName --env $environmentName --repo $Repo")
}

$compiled = $null
try {
  if (-not $Tool) {
    $dart = @(Get-Command dart -CommandType Application -ErrorAction SilentlyContinue)
    if ($dart.Count -eq 0) { Stop-Keys 'dart is not installed.' }
    $compiled = Join-Path ([IO.Path]::GetTempPath()) ('noted-keys-' + [Guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory -Path $compiled)
    $Tool = Join-Path $compiled 'update_sign.exe'
    & $dart[0].Source compile exe (Join-Path $app 'tool/update_sign.dart') -o $Tool | Out-Host
    if ($LASTEXITCODE -ne 0) { Stop-Keys 'the signing tool did not compile.' }
  }

  $inUse = New-KeyPair $Tool
  $spare = New-KeyPair $Tool
  if ($inUse.Public -ceq $spare.Public) { Stop-Keys 'both pairs came out the same.' }

  # The spare first: a key in use without its spare must never be stored.
  $plain = [Text.Encoding]::ASCII.GetBytes($spare.Private)
  $sealed = Protect-SpareKey $plain
  $stream = New-Object IO.FileStream($spareFile, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write)
  $stored = $false
  try {
    try { $stream.Write($sealed, 0, $sealed.Length) } finally { $stream.Dispose() }
    $back = Unprotect-SpareKey ([IO.File]::ReadAllBytes($spareFile))
    if ([Convert]::ToBase64String($back) -cne [Convert]::ToBase64String($plain)) {
      Stop-Keys 'the spare read back from its file is not the one written.'
    }
    # gh's own messages are not repeated: it had the key on its stdin.
    $set = Invoke-Program $gh "secret set $secretName --env $environmentName --repo $Repo" (
      [Text.Encoding]::ASCII.GetBytes($inUse.Private))
    if ($set.Code -ne 0) { Stop-Keys "gh could not store the secret (exit $($set.Code)). Nothing was changed." }
    $stored = $true
  } finally {
    # Without a stored key in use this spare belongs to nothing.
    if (-not $stored) { Remove-Item -LiteralPath $spareFile -Force }
  }

  try {
    $written = $keysText.Replace("updateKeyInUse = 'PLACEHOLDER'", "updateKeyInUse = '$($inUse.Public)'")
    $written = $written.Replace("updateKeySpare = 'PLACEHOLDER'", "updateKeySpare = '$($spare.Public)'")
    [IO.File]::WriteAllText($keysFile, $written, (New-Object Text.UTF8Encoding($false)))
  } catch {
    Write-Host "Public key in use: $($inUse.Public)"
    Write-Host "Public spare key:  $($spare.Public)"
    Stop-Keys "the keys are stored, but $keysFile could not be written. Put these two lines in it by hand."
  }
} finally {
  if ($compiled) { Remove-Item -LiteralPath $compiled -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host "Public key in use: $($inUse.Public)"
Write-Host "Public spare key:  $($spare.Public)"
Write-Host "Stored: $secretName in $environmentName, and the spare in $spareFile (opens only for this Windows account)."
Write-Host "Now commit $keysFile."
