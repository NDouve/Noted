# This Source Code Form is subject to the terms of the Mozilla Public
# License, v. 2.0. If a copy of the MPL was not distributed with this
# file, You can obtain one at https://mozilla.org/MPL/2.0/.

# What a monkey run says, short enough for the job's log.
param([Parameter(Mandatory)][string]$Log)
$lines = @(Get-Content $Log)
"-- $($lines.Count) lines; kinds:"
$lines | ForEach-Object { ($_ -replace '^\S+ ', '' -replace "'.*", '') -replace '\d+', 'n' } | Where-Object { $_ -notmatch '^walks' } | Group-Object | Sort-Object Count -Descending | Select-Object -First 25 | ForEach-Object { "   $($_.Count) $($_.Name)" }
$first = -1
for ($i = 0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match 'app: .*(AXTree|ERROR)') { $first = $i; break } }
if ($first -ge 0) { '-- first engine error, with what came before:'; $lines[[Math]::Max(0, $first - 12)..[Math]::Min($lines.Count - 1, $first + 6)] }
'-- end:'; $lines | Select-Object -Last 14
