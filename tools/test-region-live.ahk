#Requires AutoHotkey v2.0
; Live checks that need real windows:
;   - a window that lands in the empty part of a 2x3 grid fills the whole
;     free region (the bottom third), not one cell of it;
;   - a window the running instance spawned stays with the app: the screen
;     of the app's other window wins over the cursor.
; Run with: AutoHotkey64.exe /ErrorStdOut tools\test-region-live.ahk
#Include test-globals.ahk
#Include ..\src\lib\win32.ahk
#Include ..\src\lib\grid.ahk
#Include ..\src\lib\placement.ahk

; stubs for the parts that live in other modules
Log(text) {
}
TrackPlacement(hwnd, mon, desired) {
}
WinRestoreGuarded(hwnd) {
}
IsPopupDialog(hwnd) => false
IsAgentWindow(hwnd) => false
MonitorIndexFromHandle(hMon) => 1
AgentQuietApplies(proc) => true
QuietAgentWindow(hwnd, mon) {
}
LeastCrowdedMonitor() => 0
MaintainGroups() {
}
PollAgentCommands() {
}
RestoreWatch() {
}
RePlaceRestored(hwnd, mon) {
}
ActivateForTaskbar(hwnd, queuedAt := 0, expectPid := 0) {
}
IsSelfManagingProc(proc) => false
IsSpawnAppProc(proc) => false
RegisterHotkeys(attempt := 1) {
}

out := ""
Say(v) {
    global out
    out .= v "`n"
    ; the trace is flushed when the script exits
    FileAppend(v "`n", A_Temp "\oh-region-trace.txt", "UTF-8")
}
fail := 0
skipped := false
Check(ok, label) {
    global fail
    if !ok
        fail++
    Say((ok ? "PASS " : "FAIL ") label)
}
Near(a, b, tol := 3) => (Abs(a - b) <= tol)

gPlacement := "snap"
Say("start")

; --- candidate screens: portrait first, then the rest ----------------
; The region check needs a screen with free space. Trying only the
; portrait made it skip (exit 2) whenever that screen was full, which
; is most of the time on a working machine — so scan every monitor and
; use the first one that actually has a free region.
cands := []
for m in MonitorList() {
    waM := MonitorWorkArea(m)
    if ((waM.right - waM.left) < (waM.bottom - waM.top))
        cands.InsertAt(1, m)
    else
        cands.Push(m)
}
if !cands.Length {
    Say("SKIP no monitors found")
    FileAppend(out, A_Temp "\oh-test-region-live.txt", "UTF-8")
    ExitApp(2)
}
chosen := cands[1]
wa := MonitorWorkArea(chosen)

guis := []
MakeWin(title, l, t, r, b) {
    global guis
    g := Gui()
    g.Add("Text",, title)
    g.Show("x" l " y" t " w" (r - l) " h" (b - t))
    guis.Push(g)
    ; place it the way OpenHere does: the visible frame has to land on the
    ; cell edges, the invisible border is added on top of that
    SetWindowPosRect(g.Hwnd, l, t, r - l, b - t)
    Sleep(250)
    return g.Hwnd
}

; The newcomer. It is placed where the app would put it: the first free
; region of the screen, not one cell of it.
w4 := MakeWin("newcomer", wa.left + 40, wa.top + 40, wa.left + 340, wa.top + 240)
Sleep(700)

; Scan candidates (portrait first) for one with a free region. The
; newcomer counts as an obstacle on its home screen only via exclude;
; MoveToMonitor below moves it to the chosen screen for real.
occ := [], grid := "", regions := []
for cand in cands {
    waC := MonitorWorkArea(cand)
    occC := CollectOccupied(cand, w4, waC)
    gridC := DetectGrid(occC, waC)
    regionsC := (gridC = "") ? [] : FreeRegions(GridCells(gridC, waC), occC, GridAllowsMerge(gridC, waC))
    Say("candidate " Hex(cand) " grid=" GridName(gridC) " regions=" regionsC.Length)
    if (regionsC.Length) {
        chosen := cand
        wa := waC
        occ := occC
        grid := gridC
        regions := regionsC
        break
    }
}
Say("chosen=" Hex(chosen) " grid=" GridName(grid) " occupied=" occ.Length)
for o in occ
    Say("  occupied " o.hwnd " " WinGetClass(o.hwnd) " " o.l "," o.t "->" o.r "," o.b
        " solid=" o.solid)
if (!regions.Length) {
    ; Every screen is full right now (other apps are on them) — the
    ; split path takes over and there is no free region to check.
    ; Report it as a skip (exit 2), not a pass: nothing was proven.
    Say("SKIP no screen has free space right now")
    skipped := true
} else {
    want := regions[1]
    desired := MoveToMonitor(w4, chosen)
    Check(IsObject(desired), "the newcomer got a slot")
    if IsObject(desired) {
        Check(Near(desired.l, want.l) && Near(desired.t, want.t)
            && Near(desired.r, want.r) && Near(desired.b, want.b),
            "the newcomer fills the whole free region, not one cell of it")
        Say("region " want.l "," want.t "->" want.r "," want.b
            " (" (want.r - want.l) "x" (want.b - want.t) ")")
        rc := VisibleRect(w4)
        Check(Near(rc.right - rc.left, desired.r - desired.l, 20),
            "the window really is as wide as the region")
        Check(Near(rc.bottom - rc.top, desired.b - desired.t, 20),
            "the window really is as tall as the region")
    }
}

; --- a spawned window stays with the app --------------------------
; Both windows belong to this script, so the second one is a spawn from
; the running instance: it belongs on the screen of the first one.
w5 := MakeWin("spawn", wa.left + 60, wa.top + 60, wa.left + 360, wa.top + 260)
Sleep(400)
mon := InstanceWindowMonitor(w5)
homeMon := MonitorFromHwnd(w4)
Check(mon = homeMon, "a spawned window stays on the screen of the app's other window")
Say("failures=" fail)
FileAppend(out, A_Temp "\oh-test-region-live.txt", "UTF-8")
for g in guis
    try g.Destroy()
; Exit codes: 0 = all checks passed, 1 = a check failed, 2 = skipped
; (no free region to test against). A bare ExitApp here always exited 0,
; so a failing spawn check reported success to any caller.
ExitApp(skipped ? 2 : (fail ? 1 : 0))
