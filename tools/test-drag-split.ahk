#Requires AutoHotkey v2.0
; Standalone checks for the split-on-drop logic in src\lib\drag.ahk.
; Run with: AutoHotkey64.exe /ErrorStdOut tools\test-drag-split.ahk
#Include test-globals.ahk
#Include ..\src\lib\win32.ahk
#Include ..\src\lib\grid.ahk
#Include ..\src\lib\drag.ahk

IsBrowserProc(proc) => (proc = "msedge.exe" || proc = "chrome.exe")
Log(text) {
}
TrackPlacement(hwnd, mon, spot) {
}
QueueDeferred(hwnd, kind, mon := 0, attempt := 0, arg := "", wait := 0, checks := 0, pid := 0) {
}
; the drag module now remembers the placement and holds it briefly
MarkPlaced(hwnd, mon, desired) {
}
ScheduleReassert(hwnd, mon, attempt, desired, checks := 3) {
}
; dropping the holds of a window lives in the placement module
DropHold(hwnd) {
    return false
}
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

; A full-width row on the portrait monitor: dropping on the left half
; should halve the existing window left/right, not stack another row.
row := {l: 2560, t: 155, r: 4000, b: 992}
occ := [{hwnd: 41, l: 2560, t: 155, r: 4000, b: 992, solid: true}]

s := FindDragSplit(row, occ, 2800, 500)
Check(s && s.hwnd = 41, "taken portrait row finds its owner")
Check(s && s.spot.l = 2560 && s.spot.r = 3280 && s.spot.t = 155 && s.spot.b = 992,
      "drop on left half takes the left half")
Check(s && s.keep.l = 3280 && s.keep.r = 4000, "owner keeps the right half")

s := FindDragSplit(row, occ, 3600, 500)
Check(s && s.spot.l = 3280 && s.spot.r = 4000, "drop on right half takes the right half")
Check(s && s.keep.l = 2560 && s.keep.r = 3280, "owner keeps the left half")

; A narrow landscape half is taller than wide: split top/bottom instead.
col := {l: 0, t: 0, r: 1280, b: 1528}
occL := [{hwnd: 77, l: 0, t: 0, r: 1280, b: 1528, solid: true}]
s := FindDragSplit(col, occL, 400, 300)
Check(s && s.spot.t = 0 && s.spot.b = 764, "tall slot splits top/bottom")
Check(s && s.keep.t = 764 && s.keep.b = 1528, "owner keeps the bottom half")

s := FindDragSplit(col, occL, 400, 1200)
Check(s && s.spot.t = 764 && s.spot.b = 1528, "drop low takes the bottom half")

; The DropTarget wrapper is what DragWatch actually consumes: verify it
; hands back a real rect for the owner, not a stale scalar field.
t := DragTargetFor(row, occ, 2800, 500)
Check(t && IsObject(t.splitRect), "drop target carries an object for the kept half")
Check(t && t.splitHwnd = 41 && t.splitRect.r = 4000, "drop target keeps the right half owner")
Check(t && t.cell.l = 2560 && t.cell.r = 3280, "drop target takes the left half")
t := DragTargetFor(row, [], 2800, 500)
Check(t && t.cell = row && t.splitHwnd = 0, "free cell needs no split")

; No owner in the cell, or too small to halve: no split offered.
Check(FindDragSplit(row, [], 2800, 500) = 0, "empty cell offers no split")
tiny := {l: 2560, t: 155, r: 2760, b: 395}
occT := [{hwnd: 9, l: 2560, t: 155, r: 2760, b: 395, solid: true}]
Check(FindDragSplit(tiny, occT, 2660, 275) = 0, "tiny cell is not split")

; --- minimum-size partners give up the space
a := {l: 2560, t: 155, r: 3280, b: 992}
b := {l: 3280, t: 155, r: 4000, b: 992}
ResolveSplitSizes(a, b, {left: 2560, right: 3360}, {left: 3280, right: 4000})
Check(a.r = 3360 && b.l = 3360 && b.r = 4000, "left window overflowing its half shrinks its right partner")

a := {l: 2560, t: 155, r: 3280, b: 992}
b := {l: 3280, t: 155, r: 4000, b: 992}
ResolveSplitSizes(a, b, {left: 2560, right: 3280}, {left: 3280, right: 4080})
Check(a.r = 3200 && b.l = 3200 && b.r = 4000, "right window with an 800px min width is anchored to the monitor edge")

a := {l: 2560, t: 155, r: 3280, b: 992}
b := {l: 3280, t: 155, r: 4000, b: 992}
ResolveSplitSizes(a, b, {left: 2480, right: 3280}, {left: 3280, right: 4000})
Check(a.l = 2560 && a.r = 3360 && b.l = 3360, "left window past the left edge is anchored and its partner shrinks")

a := {l: 0, t: 0, r: 1280, b: 764}
b := {l: 0, t: 764, r: 1280, b: 1528}
ResolveSplitSizes(a, b, {top: 0, bottom: 840}, {top: 764, bottom: 1528})
Check(a.b = 840 && b.t = 840, "top window's min height pushes the bottom window down")

a := {l: 0, t: 0, r: 1280, b: 764}
b := {l: 0, t: 764, r: 1280, b: 1528}
ResolveSplitSizes(a, b, {top: 0, bottom: 764}, {top: 764, bottom: 1628})
Check(a.b = 664 && b.t = 664 && b.b = 1528, "bottom window's min height is anchored to the monitor edge")

a := {l: 0, t: 0, r: 1280, b: 764}
b := {l: 0, t: 764, r: 1280, b: 1528}
ResolveSplitSizes(a, b, {top: 0, bottom: 764}, {top: 764, bottom: 1528})
Check(a.b = 764 && b.t = 764, "a clean split is left alone")

a := {l: 2560, t: 155, r: 3280, b: 992}
b := {l: 3280, t: 155, r: 4000, b: 992}
ResolveSplitSizes(a, b, {left: 2560, right: 5000}, {left: 3280, right: 4000})
Check(b.l = 3680 && a.r = 3680, "shrink stops at a 320px minimum for the partner")

; --- drag dwell: moving (any speed) vs really stopped ------------------
; A direct drag must never read as stopped, however fast or slow it
; moves; only holding still within a few px for the full dwell does.
Check(!DragDwellReached([], 400), "no samples is not a stop")
Check(!DragDwellReached([{x: 0, y: 0, t: 100}], 400), "one sample is not a stop")
Check(!DragDwellReached([{x: 0, y: 0, t: 0}, {x: 0, y: 0, t: 200}], 400),
    "stopped for less than the dwell is not a stop yet")
Check(DragDwellReached([{x: 0, y: 0, t: 0}, {x: 3, y: 0, t: 250}, {x: 0, y: 0, t: 450}], 400),
    "held still past the dwell is a stop")
Check(!DragDwellReached([{x: 0, y: 0, t: 0}, {x: 25, y: 0, t: 250}, {x: 50, y: 0, t: 500}], 400),
    "slow creep still counts as moving (direct drag stays coarse)")
Check(!DragDwellReached([{x: 0, y: 0, t: 0}, {x: 0, y: 0, t: 500}, {x: 300, y: 0, t: 560}], 400),
    "moving again cancels the stop")
Check(DragDwellReached([{x: 0, y: 0, t: 0}, {x: 500, y: 0, t: 100}, {x: 502, y: 0, t: 600}], 400),
    "stopping at a new spot starts a fresh dwell there")

; --- slow drag: fine half of the band, other half when taken ----------
waP2 := {left: 2560, top: 155, right: 4000, bottom: 2667}
rungsP := LadderRungs(waP2)
fineP := GridCells(rungsP[2], waP2)
coarseP := GridCells(rungsP[1], waP2)
st := SlowDragTarget(fineP, coarseP, [], 2900, 500)
Check(st && st.cell.l = 2560 && st.cell.r = 3280 && st.splitHwnd = 0,
    "stopped drop in a free band takes the fine left half (1/6)")
st := SlowDragTarget(fineP, coarseP, [], 3600, 500)
Check(st && st.cell.l = 3280 && st.cell.r = 4000,
    "stopped drop on the right side takes the fine right half")

occHalf := [{hwnd: 51, l: 2560, t: 155, r: 3280, b: 992, solid: true}]
st := SlowDragTarget(fineP, coarseP, occHalf, 2900, 500)
Check(st && st.cell.l = 3280 && st.splitHwnd = 0,
    "stopped drop into a taken half takes the free other half without splitting")

occBand := [{hwnd: 52, l: 2560, t: 155, r: 4000, b: 992, solid: true}]
st := SlowDragTarget(fineP, coarseP, occBand, 2900, 500)
Check(st && st.splitHwnd = 52 && st.cell.l = 2560 && st.cell.r = 3280
    && st.splitRect.l = 3280,
    "stopped drop into a band one window owns splits that window")

waL2 := {left: 0, top: 0, right: 2560, bottom: 1528}
rungsL := LadderRungs(waL2)
fineL := GridCells(rungsL[2], waL2)
coarseL := GridCells(rungsL[1], waL2)
st := SlowDragTarget(fineL, coarseL, [], 400, 300)
Check(st && st.cell.t = 0 && st.cell.b = 764 && st.cell.r = 1280,
    "stopped drop on landscape takes the top quarter of the half")
occHalfL := [{hwnd: 53, l: 0, t: 0, r: 1280, b: 764, solid: true}]
st := SlowDragTarget(fineL, coarseL, occHalfL, 400, 300)
Check(st && st.cell.t = 764 && st.splitHwnd = 0,
    "stopped drop into a taken quarter takes the free bottom quarter")

; --- a window spanning the whole band can be split via a covered half --
; Detected grid is finer than the band: the hovered cell is the right
; half of the middle band, but the window behind it owns the full band.
; Dropping there must split the band owner (previously no exact match
; for the half cell, no split offered, drop fell through elsewhere).
fineRight := {l: 3280, t: 992, r: 4000, b: 1830}
occSpan := [{hwnd: 61, l: 2560, t: 992, r: 4000, b: 1830, solid: true}]
t := DragTargetFor(fineRight, occSpan, 3600, 1400)
Check(t && t.splitHwnd = 61, "dropping on a covered half splits the band-spanning owner")
Check(t && t.cell.l = 3280 && t.cell.r = 4000 && t.cell.t = 992,
    "the dropped window takes the right half of the band")
Check(t && t.splitRect.l = 2560 && t.splitRect.r = 3280,
    "the band owner keeps the left half")
t := DragTargetFor(fineRight, occSpan, 2900, 1400)
Check(t && t.splitHwnd = 61 && t.cell.l = 2560 && t.cell.r = 3280,
    "dropping on the left side of the covered band takes the left half")

; --- unshrinkable partners and sliver results --------------------------
waF := {left: 2560, top: 155, right: 4000, bottom: 2667}
Check(DragOwnerUnshrinkable({hwnd: 424242, l: 2560, t: 155, r: 4000, b: 2667}, waF),
    "a monitor-covering (fullscreen) window cannot be halved")
Check(!DragOwnerUnshrinkable({hwnd: 424242, l: 2560, t: 155, r: 4000, b: 992}, waF),
    "a one-third window can be halved")
Check(DragResultTooSmall({l: 0, t: 0, r: 320, b: 1528}),
    "a 320px drag result is a sliver")
Check(!DragResultTooSmall({l: 0, t: 0, r: 400, b: 1528}),
    "a 400px drag result still splits (partner gives up space)")

; --- covered cell with two half owners: the cursor's half wins --------
bandTop := {l: 2560, t: 155, r: 4000, b: 992}
occHalves := [{hwnd: 72, l: 3280, t: 155, r: 4000, b: 992, solid: true},
              {hwnd: 71, l: 2560, t: 155, r: 3280, b: 992, solid: true}]
t := DragTargetFor(bandTop, occHalves, 2900, 500, waP2)
Check(t && t.splitHwnd = 71 && t.cell.l = 2560 && t.cell.r = 3280,
    "cursor in the left half splits the left half's owner, not z-order first")
t := DragTargetFor(bandTop, occHalves, 3600, 500, waP2)
Check(t && t.splitHwnd = 72 && t.cell.l = 3280,
    "cursor in the right half splits the right half's owner")

; --- monitor-covering owner: occupy the hovered cell, split nothing ----
occFull := [{hwnd: 73, l: 2560, t: 155, r: 4000, b: 2667, solid: true}]
t := DragTargetFor(bandTop, occFull, 2900, 500, waP2)
Check(t && t.splitHwnd = 0 && t.cell.l = 2560 && t.cell.t = 155 && t.cell.b = 992,
    "dropping on a fullscreen window occupies the hovered cell without splitting")
st := SlowDragTarget(fineP, coarseP, occFull, 2900, 500, waP2)
Check(st && st.splitHwnd = 0 && st.cell.l = 2560 && st.cell.r = 3280,
    "stopped drop on a fullscreen window occupies its fine half")

; --- edge flick: super-fast toward a side means the fine half there -----
vel := DragVelocityFromSamples([{x: 0, y: 0, t: 0}, {x: 300, y: 0, t: 100}])
Check(vel.vx > 2500 && vel.vy = 0, "a 300px move in 100ms reads as a fast rightward flick")
vel := DragVelocityFromSamples([{x: 0, y: 0, t: 0}, {x: 3000, y: 0, t: 1000},
                                 {x: 3010, y: 0, t: 1100}, {x: 3020, y: 0, t: 1200}])
Check(vel.vx < 1000, "an old jump does not count once the cursor settles")
Check(DragEdgeFlick(3000, 0, true, 2500) = 1, "fast rightward flick on portrait aims right")
Check(DragEdgeFlick(-3000, 0, true, 2500) = -1, "fast leftward flick on portrait aims left")
Check(DragEdgeFlick(3000, 2500, true, 2500) = 0, "diagonal travel is not an edge flick")
Check(DragEdgeFlick(1000, 0, true, 2500) = 0, "ordinary fast drag is not an edge flick")
Check(DragEdgeFlick(0, -3000, false, 2500) = -1, "fast upward flick on landscape aims top")
Check(DragEdgeFlick(0, 3000, false, 2500) = 1, "fast downward flick on landscape aims bottom")

et := EdgeFlickTarget(fineP, coarseP, [], 3900, 500, waP2, 1)
Check(et && et.cell.l = 3280 && et.cell.r = 4000 && et.splitHwnd = 0,
    "right-edge flick takes the right fine half (1/6)")
et := EdgeFlickTarget(fineP, coarseP, [], 3900, 500, waP2, -1)
Check(et && et.cell.l = 2560 && et.cell.r = 3280,
    "left-edge flick takes the left fine half even from the right side")
occRight := [{hwnd: 81, l: 3280, t: 155, r: 4000, b: 992, solid: true}]
et := EdgeFlickTarget(fineP, coarseP, occRight, 3900, 500, waP2, 1)
Check(et && et.cell.l = 2560 && et.splitHwnd = 0,
    "flick into a taken half takes the free other half")
et := EdgeFlickTarget(fineL, coarseL, [], 400, 1200, waL2, -1)
Check(et && et.cell.t = 0 && et.cell.b = 764 && et.cell.r = 1280,
    "top-edge flick on landscape takes the top quarter")

Say("failures=" fail)
FileAppend(out, A_Temp "\oh-test-drag-split.txt")
ExitApp(fail ? 1 : 0)
