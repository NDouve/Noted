# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# Writes the faulting stack of each dump, with the engine's own symbols.
param([Parameter(Mandatory)][string]$Out, [ValidateSet('debug', 'release')][string]$Mode)
$dumps = @(Get-ChildItem "$Out\dumps" -Filter *.dmp -ErrorAction SilentlyContinue)
"$($dumps.Count) dumps"
if (-not $dumps) { exit 0 }
$cdb = 'C:\Program Files (x86)\Windows Kits\10\Debuggers\x64\cdb.exe'
if (-not (Test-Path $cdb)) { 'cdb is not on this machine'; exit 0 }
$root = Split-Path (Split-Path (Get-Command flutter).Source)
$hash = (Get-Content "$root\bin\internal\engine.version").Trim()
$sym = Join-Path $env:RUNNER_TEMP 'symbols'
New-Item -ItemType Directory -Force $sym | Out-Null
curl.exe -fsSL -o "$sym\e.zip" "https://storage.googleapis.com/flutter_infra_release/flutter/$hash/windows-x64-$Mode/windows-x64-flutter.zip"
tar.exe -xf "$sym\e.zip" -C $sym flutter_windows.dll.pdb
foreach ($d in $dumps) {
  & $cdb -z $d.FullName -y "$sym;srv*$sym*https://msdl.microsoft.com/download/symbols" -c '.lines -e; .ecxr; r; kn 40; q' > "$($d.FullName).txt" 2>&1
  Get-Content "$($d.FullName).txt" | Select-Object -Last 60
}
exit 0
