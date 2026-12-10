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

# Throw on invalid UTF-8 instead of silently replacement-decoding it:
# a module saved in a legacy code page would otherwise ship corrupted.
# BOM on write (AHK expects it for UTF-8), throw on invalid bytes on read.
$utf8 = New-Object System.Text.UTF8Encoding $true, $true
$lines = [System.IO.File]::ReadAllLines($entry, $utf8)
$result = [System.Collections.Generic.List[string]]::new()
$seenModules = @{}

foreach ($line in $lines) {
    # Allow quoted paths, forward slashes and trailing comments.
    if ($line -match '^\s*#Include\s+"?(lib[/\\][^\s";]+)"?\s*(;.*)?$') {
        $rel = $Matches[1] -replace '/', '\'
        if ($seenModules.ContainsKey($rel)) { throw "Module included twice: $rel" }
        $seenModules[$rel] = $true
        $module = Join-Path (Join-Path $Root 'src') $rel
        if (!(Test-Path $module)) { throw "Included module not found: $module" }
        $result.Add('; ---- begin ' + $rel + ' ----')
        foreach ($mLine in [System.IO.File]::ReadAllLines($module, $utf8)) {
            if ($mLine -match '^\s*#Include\b') {
                throw "Module $rel contains an #Include; the single-file build only expands the entry script's includes: $mLine"
            }
            if ($mLine -match '^\s*#Requires\b') {
                throw "Module $rel contains a #Requires directive, which must live only in the entry script: $mLine"
            }
            $result.Add($mLine)
        }
        $result.Add('; ---- end ' + $rel + ' ----')
    } else {
        $result.Add($line)
    }
}

# A non-matching #Include line would be copied verbatim and then resolved
# relative to dist\ at runtime — fail the build instead of shipping it.
$leftover = $result | Where-Object { $_ -match '^\s*#Include\b' }
if ($leftover) {
    throw "Unresolved #Include line(s) would leak into the single file:`n$($leftover -join "`n")"
}

[System.IO.File]::WriteAllLines($out, $result, $utf8)
Write-Host "Built $out ($($result.Count) lines)"
