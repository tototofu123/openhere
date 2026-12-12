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
IsSelfManagingProc(proc) => false
IsSpawnAppProc(proc) => false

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

; --- free space is a region, not a cell
; The first rung is the base layout: its cells are filled one at a time
; (the first window takes the left half / the top third).
g := DefaultGrid(waL)
regions := FreeRegions(GridCells(g, waL), [], GridAllowsMerge(g, waL))
Check(regions.Length = 2, "an empty landscape screen still offers two halves")
Check(regions[1].r = 1280, "the first landscape slot is the left half")

g := DefaultGrid(waP)
regions := FreeRegions(GridCells(g, waP), [], GridAllowsMerge(g, waP))
Check(regions.Length = 3, "an empty portrait screen still offers three thirds")
Check(regions[1].b = 992, "the first portrait slot is the top third")

; Two windows side by side on top and one in the middle: the empty
; bottom row is one 1/3 slot, not two 1/6 cells.
occP := [
    {l: 2560, t: 155, r: 3280, b: 992, solid: true},
    {l: 3280, t: 155, r: 4000, b: 992, solid: true},
    {l: 2560, t: 992, r: 4000, b: 1830, solid: true}
]
g := DetectGrid(occP, waP)
Check(GridName(g) = "2x3", "1+1 on top and one in the middle detects 2x3")
Check(GridAllowsMerge(g, waP), "a finer rung may merge its free space")
regions := FreeRegions(GridCells(g, waP), occP, GridAllowsMerge(g, waP))
Check(regions.Length = 1, "the empty bottom row is one free region")
Check(regions[1].l = 2560 && regions[1].r = 4000, "the free region spans the full width")
Check(regions[1].t = 1830 && regions[1].b = 2667, "the free region is the bottom third")

; A free column on a portrait screen is NOT one region: the portrait
; ladder has no vertical-band slot, so the next window takes the
; top-right cell only, not the whole right side.
occP2 := [
    {l: 2560, t: 155, r: 3280, b: 992, solid: true},
    {l: 2560, t: 992, r: 3280, b: 1830, solid: true},
    {l: 2560, t: 1830, r: 3280, b: 2667, solid: true}
]
g := DetectGrid(occP2, waP)
regions := FreeRegions(GridCells(g, waP), occP2, GridAllowsMerge(g, waP))
Check(regions.Length = 3, "the empty right column stays three cells")
Check(regions[1].l = 3280 && regions[1].r = 4000, "the next slot is the right column's top cell")
Check(regions[1].t = 155 && regions[1].b = 992, "the next slot is the top-right cell, not the full height")

; The live report: only the top-left cell taken — the newcomer gets the
; top-right cell, never the whole right side.
occP4 := [
    {l: 2560, t: 155, r: 3280, b: 992, solid: true}
]
g := DetectGrid(occP4, waP)
regions := FreeRegions(GridCells(g, waP), occP4, GridAllowsMerge(g, waP))
Check(regions[1].l = 3280 && regions[1].t = 155 && regions[1].r = 4000 && regions[1].b = 992,
    "with only the top-left taken, the next window gets the top-right cell")

; Overshoot case (the live middle-band report): with only the top-left
; taken, the middle band must be offered WHOLE even though the cells
; above and below it are also free. Greedy maximal growth used to grow
; past the band into a non-slot rectangle and fall back to one cell.
Check(regions.Length = 3, "top cell, middle band and bottom band are offered")
Check(regions[2].l = 2560 && regions[2].r = 4000 && regions[2].t = 992 && regions[2].b = 1830,
    "the middle band is offered as one 1/3 region despite free cells around it")
Check(regions[3].l = 2560 && regions[3].r = 4000 && regions[3].t = 1830 && regions[3].b = 2667,
    "the bottom band is offered as one 1/3 region too")

; Split free space: an occupied cell in the middle keeps the regions apart.
occP3 := [
    {l: 2560, t: 155, r: 3280, b: 992, solid: true},
    {l: 3280, t: 155, r: 4000, b: 992, solid: true},
    {l: 2560, t: 992, r: 4000, b: 1830, solid: true},
    {l: 3280, t: 1830, r: 4000, b: 2667, solid: true}
]
g := DetectGrid(occP3, waP)
regions := FreeRegions(GridCells(g, waP), occP3, GridAllowsMerge(g, waP))
Check(regions.Length = 1, "one empty cell left is one region")
Check(regions[1].l = 2560 && regions[1].r = 3280, "the free region is the empty bottom-left cell")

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

; --- a merged region must never swallow an occupied interior cell
; 3x3 with only the centre taken: corner-only growth used to produce one
; region covering the whole monitor, centre window included.
grid33 := LadderRungs(waL)[4]
cells33 := GridCells(grid33, waL)
centre := 0
for c33 in cells33
    if (c33.ci = 2 && c33.ri = 2)
        centre := c33
occ33 := [{l: centre.l, t: centre.t, r: centre.r, b: centre.b, solid: true}]
regions33 := FreeRegions(cells33, occ33, true)
cx33 := (centre.l + centre.r) // 2, cy33 := (centre.t + centre.b) // 2
coversCentre := false
for r33 in regions33
    if (cx33 >= r33.l && cx33 <= r33.r && cy33 >= r33.t && cy33 <= r33.b)
        coversCentre := true
Check(!coversCentre, "a free region never covers the occupied centre cell")
disjoint := true
for i, ra in regions33 {
    for j, rb in regions33 {
        if (j <= i)
            continue
        if (ra.l < rb.r && ra.r > rb.l && ra.t < rb.b && ra.b > rb.t)
            disjoint := false
    }
}
Check(disjoint, "free regions never overlap each other")

; --- browser arrival prefers the leftmost browser, not the first in the list
midB := {l: 853, t: 0, r: 1706, b: 1528, proc: "chrome.exe", isBrowser: true, hwnd: 444444, lastActive: 400}
t := FindSplitTarget([leftA, rightB, midB], true, waL)
Check(t && t.hwnd = 444444, "browser arrival splits the leftmost browser")

; --- a maximized/fullscreen window cannot be a split target
fullWin := {l: 0, t: 0, r: 2560, b: 1528, proc: "notepad.exe", isBrowser: false, hwnd: 555555, lastActive: 100}
t := FindSplitTarget([fullWin], false, waL)
Check(!t, "a monitor-covering window is never a split target")

; --- rectangle union area (FindSmallSpot's overlap score)
Check(RectsUnionArea([]) = 0, "union of nothing is zero")
Check(RectsUnionArea([{l: 0, t: 0, r: 400, b: 509}, {l: 0, t: 0, r: 400, b: 509}]) = 400 * 509,
    "identical overlapping rectangles count once, not twice")
Check(RectsUnionArea([{l: 0, t: 0, r: 100, b: 100}, {l: 50, t: 50, r: 150, b: 150}]) = 17500,
    "partial overlap subtracts the shared corner once")
Check(RectsUnionArea([{l: 0, t: 0, r: 100, b: 100}, {l: 200, t: 0, r: 300, b: 100}]) = 20000,
    "disjoint rectangles add up")
Check(RectsUnionArea([{l: 0, t: 0, r: 300, b: 100}, {l: 50, t: 20, r: 80, b: 80}]) = 30000,
    "a contained rectangle adds nothing")

; --- a split result must stay usable, not collapse to a sliver
Check(SplitSpotTooSmall({l: 0, t: 0, r: 320, b: 1528}, waL),
    "a 320px full-height strip is too small to hand a newcomer")
Check(!SplitSpotTooSmall({l: 0, t: 0, r: 640, b: 1528}, waL),
    "a half-width split result is usable")
Check(!SplitSpotTooSmall({l: 2560, t: 155, r: 4000, b: 992}, waP),
    "a portrait third is usable")
Check(SplitSpotTooSmall({l: 2560, t: 155, r: 2880, b: 992}, waP),
    "a 320px portrait strip is too small")

Say("failures=" fail)
FileAppend(out, A_Temp "\oh-test-grid.txt")
ExitApp(fail ? 1 : 0)
