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
QueueDeferred(hwnd, kind, mon := 0, attempt := 0, arg := "", wait := 0) {
}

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

Say("failures=" fail)
FileAppend(out, A_Temp "\oh-test-drag-split.txt")
ExitApp(fail ? 1 : 0)
