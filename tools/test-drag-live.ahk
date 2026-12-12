#Requires AutoHotkey v2.0
; Live integration check for the drag split path.
;
; Two real top-level windows are created here. The "host" refuses to be
; narrower than 800 px by reporting a minimum track size — the same
; push-back a Chromium-style app does — and the "mate" is an ordinary
; window that takes any size. FinishDrag() is then driven with the state
; a real drag produces, and the resulting geometry is measured. Nothing
; outside this script is touched.
;
; Run with: AutoHotkey64.exe /ErrorStdOut tools\test-drag-live.ahk
DllCall("SetThreadDpiAwarenessContext", "ptr", -4, "ptr")
#Include test-globals.ahk
#Include ..\src\lib\win32.ahk
#Include ..\src\lib\grid.ahk
#Include ..\src\lib\drag.ahk

WM_GETMINMAXINFO := 0x0024
WS_OVERLAPPEDWINDOW := 0x00CF0000
SW_SHOW := 5
gMinWidth := 800

IsBrowserProc(proc) => false
Log(text) {
}
TrackPlacement(hwnd, mon, spot) {
}
QueueDeferred(hwnd, kind, mon := 0, attempt := 0, arg := "", wait := 0, checks := 0, pid := 0) {
}
; the drag module remembers the placement and holds it briefly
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
; the window rect includes the invisible resize border; the visible rect
; is what the eye sees. Both matter for a window that refuses to shrink.
Both(hwnd) {
    w := WindowRect(hwnd)
    v := VisibleRect(hwnd)
    return "win " w.left "," w.top "->" w.right "," w.bottom
        . " (w=" (w.right - w.left) ")  vis " v.left "," v.top "->" v.right "," v.bottom
        . " (w=" (v.right - v.left) ")"
}
; a few pixels of slack: the invisible border is not exactly symmetric
Near(got, want, slack := 3) {
    return Abs(got - want) <= slack
}

; --- a raw window class whose WndProc pins the minimum track width
; only for the windows listed in gMinFor.
gMinFor := Map()
gWndProc := CallbackCreate(WndProc)

WndProc(hwnd, msg, wParam, lParam) {
    global gMinFor, gMinWidth
    if (msg = WM_GETMINMAXINFO && gMinFor.Has(hwnd)) {
        ; MINMAXINFO: ptReserved(0), ptMaxSize(8), ptMaxPosition(16),
        ; ptMinTrackSize(24), ptMaxTrackSize(32)
        NumPut("Int", gMinWidth, lParam + 24)
        NumPut("Int", 400, lParam + 28)
        NumPut("Int", 32000, lParam + 32)
        NumPut("Int", 32000, lParam + 36)
        return 0
    }
    return DllCall("DefWindowProcW", "ptr", hwnd, "uint", msg, "ptr", wParam, "ptr", lParam, "int64")
}

; WNDCLASSW on x64: style(0) lpfnWndProc(8) cbClsExtra(16) cbWndExtra(20)
; hInstance(24) hIcon(32) hCursor(40) hbrBackground(48) menu(56) class(64)
clsMin := "OpenHereMinSizeHost"
clsFlex := "OpenHereFlexibleMate"

RegisterClass(className) {
    wc := Buffer(80, 0)
    NumPut("UShort", 0x0002 | 0x0001, wc, 0)
    NumPut("Ptr", gWndProc, wc, 8)
    NumPut("Ptr", StrPtr(className), wc, 64)
    if !DllCall("RegisterClassW", "ptr", wc, "ptr") {
        FileAppend("SKIP could not register the test window class " className "`n", A_Temp "\oh-test-drag-live.txt")
        ExitApp(2)
    }
}

RegisterClass(clsMin)
RegisterClass(clsFlex)

MakeWindow(className, title, x, y, w, h) {
    return DllCall("CreateWindowExW", "ptr", 0, "ptr", StrPtr(className), "ptr", StrPtr(title),
        "uint", WS_OVERLAPPEDWINDOW, "int", x, "int", y, "int", w, "int", h,
        "ptr", 0, "ptr", 0, "ptr", 0, "uint", 0x0040, "ptr")
}

; The row is 1200 px wide: the host needs 800, the mate gets the rest.
; Keep it on the primary monitor, clear of the taskbar.
rowL := 100, rowR := 1300, rowT := 600, rowB := 1437

hostHwnd := MakeWindow(clsMin, "min-size host", rowL, rowT, 1200, 837)
mateHwnd := MakeWindow(clsFlex, "flexible mate", rowL, rowT, 1200, 837)
if !hostHwnd || !mateHwnd {
    FileAppend("SKIP could not create the test windows`n", A_Temp "\oh-test-drag-live.txt")
    ExitApp(2)
}
gMinFor[hostHwnd] := true
DllCall("ShowWindow", "ptr", hostHwnd, "int", SW_SHOW, "int")
DllCall("ShowWindow", "ptr", mateHwnd, "int", SW_SHOW, "int")
Sleep 500
Say("host=" Both(hostHwnd) "  mate=" Both(mateHwnd))

; The host must actually refuse to shrink below 800 px.
SetWindowPosRect(hostHwnd, rowL, rowT, 500, 837)
Sleep 400
rhw := WindowRect(hostHwnd)
Say("host shrunk to " Both(hostHwnd))
Check(rhw.right - rhw.left >= 800, "the min-size host really refuses to go below 800 px")

; Put the host alone in row 1, full width.
SetWindowPosRect(hostHwnd, rowL, rowT, 1200, 837)
SetWindowPosRect(mateHwnd, rowL, rowT, 1200, 837)
Sleep 500
Say("before host=" Both(hostHwnd) "  mate=" Both(mateHwnd))

; --- case 1: drop the mate on the LEFT half of the host's row.
; The host keeps the right half; the mate takes the left half and gives up
; the space the host needs.
gDragHwnd := mateHwnd
gDragActive := true
gDragStartMon := 0x10000
gDragMon := 0x10000
gDragCell := {l: rowL, t: rowT, r: rowL + 600, b: rowB}
gDragSplitHwnd := hostHwnd
gDragSplitRect := {l: rowL + 600, t: rowT, r: rowR, b: rowB}
FinishDrag()
Sleep 500
rh := VisibleRect(hostHwnd)
rm := VisibleRect(mateHwnd)
Say("after  host=" Both(hostHwnd) "  mate=" Both(mateHwnd))
Check(Near(rh.right, rowR), "host stays anchored to the right edge of the row")
Check(WindowRect(hostHwnd).right - WindowRect(hostHwnd).left >= 800, "host keeps its 800 px minimum width")
Check(Near(rm.left, rowL), "mate starts where the row starts")
Check(Near(rm.right, rh.left), "mate ends where the host starts")
Check(rm.right <= rh.left, "mate does not overlap the host")
Check(rh.right - rm.left = rowR - rowL, "the pair still spans the full row")

; --- case 2: same pair, the mate takes the RIGHT half.
SetWindowPosRect(hostHwnd, rowL, rowT, 1200, 837)
SetWindowPosRect(mateHwnd, rowL, rowT, 1200, 837)
Sleep 500
gDragHwnd := mateHwnd
gDragActive := true
gDragCell := {l: rowL + 600, t: rowT, r: rowR, b: rowB}
gDragSplitHwnd := hostHwnd
gDragSplitRect := {l: rowL, t: rowT, r: rowL + 600, b: rowB}
FinishDrag()
Sleep 500
rh := VisibleRect(hostHwnd)
rm := VisibleRect(mateHwnd)
Say("after2 host=" Both(hostHwnd) "  mate=" Both(mateHwnd))
Check(Near(rh.left, rowL), "host stays anchored to the left edge of the row")
Check(WindowRect(hostHwnd).right - WindowRect(hostHwnd).left >= 800, "host keeps its 800 px minimum width on the left")
Check(Near(rm.right, rowR), "mate ends where the row ends")
Check(rm.left >= rh.right, "mate does not overlap the host")
Check(rm.right - rh.left = rowR - rowL, "the pair still spans the full row")

; --- case 3: the dragged window is the one with the minimum size.
; The host (owner) gives up the space instead.
SetWindowPosRect(hostHwnd, rowL, rowT, 1200, 837)
SetWindowPosRect(mateHwnd, rowL, rowT, 1200, 837)
Sleep 500
gDragHwnd := hostHwnd
gDragActive := true
gDragCell := {l: rowL, t: rowT, r: rowL + 600, b: rowB}
gDragSplitHwnd := mateHwnd
gDragSplitRect := {l: rowL + 600, t: rowT, r: rowR, b: rowB}
FinishDrag()
Sleep 500
rh := VisibleRect(hostHwnd)
rm := VisibleRect(mateHwnd)
Say("after3 host=" Both(hostHwnd) "  mate=" Both(mateHwnd))
Check(WindowRect(hostHwnd).right - WindowRect(hostHwnd).left >= 800, "the dragged min-size window keeps its width")
Check(Near(rh.left, rowL), "the dragged min-size window is anchored to the cell it was dropped into")
Check(Near(rm.left, rh.right), "the partner gives up the space")
Check(rm.right - rh.left = rowR - rowL, "the pair still spans the full row")

DllCall("DestroyWindow", "ptr", hostHwnd, "int")
DllCall("DestroyWindow", "ptr", mateHwnd, "int")
CallbackFree(gWndProc)
Say("failures=" fail)
FileAppend(out, A_Temp "\oh-test-drag-live.txt")
ExitApp(fail ? 1 : 0)
