#Requires AutoHotkey v2.0
; Standalone checks for the grid and split logic in src\lib\grid.ahk.
; Run with: AutoHotkey64.exe /ErrorStdOut tools\test-grid.ahk
#Include test-globals.ahk
#Include ..\src\lib\win32.ahk
#Include ..\src\lib\grid.ahk

; globals the extracted functions expect from the entry point
GWL_EXSTYLE := -20
WS_EX_TOOLWINDOW := 0x00000080
DWMWA_CLOAKED := 14
SHELL_CLASSES := []
gLastActive := Map()
gSplitAt := Map()

IsBrowserProc(proc) => (proc = "msedge.exe" || proc = "chrome.exe")

out := ""
Say(v) {
    global out
    out .= v "`n"
}
fail := 0
Check(ok, label) {
    global fail
    if !ok
        fail++
    Say((ok ? "PASS " : "FAIL ") label)
}

; --- empty monitors start at the first ladder rung
waL := {left: 0, top: 0, right: 2560, bottom: 1528}
waP := {left: 2560, top: 155, right: 4000, bottom: 2667}

g := DefaultGrid(waL)
Check(GridName(g) = "2x1", "empty landscape grid is 2x1")
cells := GridCells(g, waL)
Check(cells[1].l = 0 && cells[2].l = 1280, "landscape fills left half before right half")

g := DefaultGrid(waP)
Check(GridName(g) = "1x3", "empty portrait grid is 1x3")
cells := GridCells(g, waP)
Check(cells[1].t = 155 && cells[2].t = 992 && cells[3].t = 1830, "portrait fills top third first")

; --- live portrait arrangement: full-width bottom row must not collapse the grid
occ := [
    {l: 2560, t: 155,  r: 3280, b: 992,  solid: true},
    {l: 3280, t: 155,  r: 4000, b: 992,  solid: true},
    {l: 2560, t: 992,  r: 3280, b: 1830, solid: true},
    {l: 2561, t: 1830, r: 4000, b: 2667, solid: true},
    {l: 3230, t: 1264, r: 3950, b: 1683, solid: false}   ; floating chat window
]
g := DetectGrid(occ, waP)
Check(GridName(g) = "2x3", "portrait with full-width bottom detects 2x3")
cells := GridCells(g, waP)
Check(!CellOccupied(cells[4], occ), "middle-right slot stays available")
Check(CellOccupied(cells[5], occ) && CellOccupied(cells[6], occ), "full-width PDF occupies both bottom slots")

; --- landscape halves stay a 2x1 grid
occL := [
    {l: 0,    t: 0, r: 1280, b: 1528, solid: true},
    {l: 1280, t: 0, r: 2560, b: 1528, solid: true}
]
Check(GridName(DetectGrid(occL, waL)) = "2x1", "two full-height halves detect 2x1")

; --- split target follows the left slot, but never overrides the browser rule
leftB := {l: 0, t: 0, r: 1280, b: 1528, proc: "msedge.exe", isBrowser: true, hwnd: 111111, lastActive: 100}
rightB := {l: 1280, t: 0, r: 2560, b: 1528, proc: "msedge.exe", isBrowser: true, hwnd: 222222, lastActive: 200}
t := FindSplitTarget([leftB, rightB], true, waL)
Check(t && t.hwnd = 111111, "browser arrival splits the left browser")
t := FindSplitTarget([leftB, rightB], false, waL)
Check(!t, "app arrival cannot split a browser")
leftA := {l: 0, t: 0, r: 1280, b: 1528, proc: "notepad.exe", isBrowser: false, hwnd: 333333, lastActive: 300}
t := FindSplitTarget([leftA, rightB], false, waL)
Check(t && t.hwnd = 333333, "app arrival splits the left app")
t := FindSplitTarget([leftB, leftA], false, waL)
Check(t && t.hwnd = 333333, "browser rule beats leftmost preference")

Say("failures=" fail)
FileAppend(out, A_Temp "\oh-test-grid.txt")
ExitApp(fail ? 1 : 0)
