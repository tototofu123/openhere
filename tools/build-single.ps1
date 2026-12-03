# Build a single-file OpenHere.ahk from the modular source.
# The repo keeps code in src/ + src/lib/; releases ship one script.

param(
    [string]$Root = (Split-Path -Parent $PSScriptRoot)
)

$entry = Join-Path $Root 'src\OpenHere.ahk'
$outDir = Join-Path $Root 'dist'
$out = Join-Path $outDir 'OpenHere.ahk'

if (!(Test-Path $entry)) { throw "Entry script not found: $entry" }
New-Item -ItemType Directory -Path $outDir -Force | Out-Null

$lines = [System.IO.File]::ReadAllLines($entry, [System.Text.Encoding]::UTF8)
$result = [System.Collections.Generic.List[string]]::new()

foreach ($line in $lines) {
    if ($line -match '^\s*#Include\s+(lib\\[^\s]+)\s*$') {
        $module = Join-Path (Join-Path $Root 'src') ($Matches[1] -replace '/', '\')
        if (!(Test-Path $module)) { throw "Included module not found: $module" }
        $result.Add('; ---- begin ' + $Matches[1] + ' ----')
        foreach ($mLine in [System.IO.File]::ReadAllLines($module, [System.Text.Encoding]::UTF8)) {
            $result.Add($mLine)
        }
        $result.Add('; ---- end ' + $Matches[1] + ' ----')
    } else {
        $result.Add($line)
    }
}

[System.IO.File]::WriteAllLines($out, $result, [System.Text.Encoding]::UTF8)
Write-Host "Built $out ($($result.Count) lines)"
