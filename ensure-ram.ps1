<#
.SYNOPSIS
  Reaps stale OpenCode helper trees so they stop eating RAM.

.DESCRIPTION
  Every tool batch spawns a fresh helper set under the long-lived
  `opencode serve` process (pencil MCP, aoci, localagents, Playwright,
  codegraph) and the old sets never exit. Left alone they reach
  hundreds of processes and several GB (observed 2026-12-15:
  62 node / 18 aoci / 18 localagents / 48 cmd).

  This script kills each helper tree whose root was created more than
  -MaxAgeMinutes ago AND has had no new descendant since. Fresh trees
  from still-active sessions are kept. It never touches:
    - the opencode processes themselves
    - Strata and any tree containing it (its multi-GB private set is
      the model load, by design) - the check scans every descendant,
      since Strata can sit under a python/cmd wrapper root
    - pwsh/powershell shells (live tool calls)
    - Explorer, WindowsTerminal, ProtonVPN, or anything not rooted
      under an opencode serve process

  Killed MCP helpers respawn on demand from the serve process.

.PARAMETER MaxAgeMinutes
  Minimum age of a tree's newest process before it counts as stale.
  Default 10.

.PARAMETER TargetFreeGB
  If > 0, poll after the sweep until free RAM reaches this many GB
  or -PollSeconds elapses, then report. Default 0 (report only).

.PARAMETER PollSeconds
  How long to poll for -TargetFreeGB. Default 60.

.PARAMETER DryRun
  List what would be killed without killing anything.

.EXAMPLE
  .\ensure-ram.ps1 -DryRun
.EXAMPLE
  .\ensure-ram.ps1 -TargetFreeGB 12
#>
[CmdletBinding()]
param(
    [int]$MaxAgeMinutes = 10,
    [double]$TargetFreeGB = 0,
    [int]$PollSeconds = 60,
    [switch]$DryRun
)

$ErrorActionPreference = 'Continue'

function FreeGB {
    $os = Get-CimInstance Win32_OperatingSystem
    return $os.FreePhysicalMemory / 1MB
}

"free RAM before: {0:N1} GB" -f (FreeGB)

$all = Get-CimInstance Win32_Process
$children = @{}
foreach ($p in $all) {
    $pp = [int]$p.ParentProcessId
    if (-not $children.ContainsKey($pp)) { $children[$pp] = New-Object System.Collections.ArrayList }
    [void]$children[$pp].Add($p)
}

function Descendants($rootId) {
    $list = New-Object System.Collections.ArrayList
    $stack = New-Object System.Collections.Stack
    $stack.Push([int]$rootId)
    while ($stack.Count) {
        $id = $stack.Pop()
        if ($children.ContainsKey($id)) {
            foreach ($ch in $children[$id]) { [void]$list.Add($ch); $stack.Push([int]$ch.ProcessId) }
        }
    }
    return $list
}

$cutoff = (Get-Date).AddMinutes(-$MaxAgeMinutes)
$servePids = @($all | Where-Object { $_.Name -eq 'opencode.exe' } | ForEach-Object { [int]$_.ProcessId })
if (-not $servePids.Count) { "no opencode processes found; nothing to sweep"; return }

$killed = 0; $kept = 0; $skipped = 0
foreach ($servePid in $servePids) {
    if (-not $children.ContainsKey($servePid)) { continue }
    foreach ($root in $children[$servePid]) {
        $desc = Descendants $root.ProcessId
        # Never touch OpenCode itself (a TUI can sit under the serve
        # process), live shells, or Strata, whatever their age. The
        # Strata check scans the WHOLE tree: strata can sit under a
        # python/cmd wrapper root, and taskkill /T would take it too.
        $tree = @($root) + $desc
        $hasStrata = $false
        foreach ($t in $tree) {
            if ($t.Name -match '^strata' -or $t.CommandLine -match 'strata') { $hasStrata = $true; break }
        }
        if ($hasStrata -or $root.Name -eq 'opencode.exe' -or $root.Name -match 'pwsh|powershell') { $skipped++; continue }
        if ($root.CreationDate -ge $cutoff) { $kept++; continue }

        $newest = $root.CreationDate
        foreach ($d in $desc) { if ($d.CreationDate -gt $newest) { $newest = $d.CreationDate } }
        # A tree still gaining processes belongs to an active session.
        if ($newest -ge $cutoff) { $kept++; continue }

        $label = "$($root.Name)#$($root.ProcessId) created=$($root.CreationDate) procs=$(1 + $desc.Count)"
        if ($DryRun) {
            "DRY-RUN would kill $label"
            $killed++
        } else {
            taskkill /PID $root.ProcessId /T /F 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) { $killed++; "killed $label" }
            else { "FAILED to kill $label" }
        }
    }
}

$verb = 'killed'
if ($DryRun) { $verb = 'would-kill' }
"$verb=$killed kept(fresh/active)=$kept skipped(protected)=$skipped"

if ($TargetFreeGB -gt 0) {
    $deadline = (Get-Date).AddSeconds($PollSeconds)
    while ((FreeGB) -lt $TargetFreeGB -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 5 }
    if ((FreeGB) -lt $TargetFreeGB) {
        "WARN: free RAM still below target after sweep + ${PollSeconds}s poll"
    }
}

"free RAM after:  {0:N1} GB" -f (FreeGB)
foreach ($n in @('node','aoci','localagents','cmd','python')) {
    "$n=" + @(Get-Process $n -ErrorAction SilentlyContinue).Count
}
