; OpenHere — taskbar module
; Part of the v1.0.0 module split. See src/OpenHere.ahk.

ActivateForTaskbar(hwnd) {
    if !DllCall("IsWindow", "ptr", hwnd)
        return
    if (WinGetMinMax(hwnd) = -1)
        return
    ; Even an already-active window can keep a stale taskbar button when it was
    ; moved across monitors with SWP_NOACTIVATE — so re-foreground it anyway.
    ; Windows pins a taskbar button to the monitor where the window was last
    ; foreground. SetWindowPos + SWP_NOACTIVATE does NOT move that button, so
    ; foreground the window here. WinActivate alone is frequently refused
    ; while a fullscreen game holds foreground — attach to the foreground
    ; thread first so SetForegroundWindow is accepted, then nudge with the
    ; documented BringWindowToTop (and the classic SwitchToThisWindow when
    ; available). Do NOT restore here: that would un-maximize the window.
    fg := DllCall("GetForegroundWindow", "ptr")
    fgTid := DllCall("GetWindowThreadProcessId", "ptr", fg, "ptr", 0, "uint")
    myTid := DllCall("GetCurrentThreadId", "uint")
    attached := false
    if (fgTid && fgTid != myTid)
        attached := DllCall("AttachThreadInput", "uint", myTid, "uint", fgTid, "int", true, "int")
    try WinActivate(hwnd)
    try DllCall("BringWindowToTop", "ptr", hwnd)
    try DllCall("SwitchToThisWindow", "ptr", hwnd, "int", true)
    if attached
        DllCall("AttachThreadInput", "uint", myTid, "uint", fgTid, "int", false, "int")

    ; SetWindowPos does NOT move a taskbar button. Windows' own Win+Shift+arrow
    ; monitor move does (it goes through the window manager). Round-trip the
    ; window to a neighbour monitor and back, then restore the exact geometry —
    ; the button ends up on the monitor the window is really on.
    NativeTaskbarRoundTrip(hwnd)
    Log("refreshed taskbar button for " hwnd " on " Hex(MonitorFromHwnd(hwnd)))
}


; Move the active window to a neighbour monitor and back so Windows registers
; its taskbar button on the current monitor. Geometry is restored afterwards.
NativeTaskbarRoundTrip(hwnd) {
    mon := MonitorFromHwnd(hwnd)
    wa := MonitorWorkArea(mon)
    dir := ""
    Loop MonitorGetCount() {
        MonitorGetWorkArea(A_Index, &l, &t, &r, &b)
        if (l = wa.left && t = wa.top && r = wa.right && b = wa.bottom)
            continue
        if (r <= wa.left && dir = "") {
            dir := "Left"
            continue
        }
        if (l >= wa.right && (dir = "" || dir = "Left"))
            dir := "Right"
        if (b <= wa.top && dir = "")
            dir := "Up"
        if (t >= wa.bottom && dir = "")
            dir := "Down"
    }
    if (dir = "")
        return
    back := (dir = "Left") ? "Right" : (dir = "Right") ? "Left"
          : (dir = "Up") ? "Down" : "Up"

    rc := VisibleRect(hwnd)
    x := rc.left, y := rc.top, w := rc.right - rc.left, h := rc.bottom - rc.top
    wasMax := (WinGetMinMax(hwnd) = 1)
    WinActivate(hwnd)
    Sleep 120
    Send "#+{" dir "}"
    Sleep 420
    Send "#+{" back "}"
    Sleep 420
    ; snap may have resized/repositioned it — put it back exactly
    if !DllCall("IsWindow", "ptr", hwnd)
        return
    if (MonitorFromHwnd(hwnd) != mon) {
        ; the round-trip landed somewhere unexpected — undo with a plain move
        SetWindowPosRect(hwnd, x, y, w, h, false)
        return
    }
    if wasMax {
        SetWindowPosRect(hwnd, x, y, w, h)
        DllCall("ShowWindow", "ptr", hwnd, "int", SW_MAXIMIZE, "int")
    } else {
        SetWindowPosRect(hwnd, x, y, w, h, false)
    }
}


; Manual fix for any window whose button is still on the wrong taskbar.
RefreshActiveTaskbar(*) {
    hwnd := WinExist("A")
    if !hwnd
        return
    ActivateForTaskbar(hwnd)
    Log("manual taskbar refresh for " hwnd)
}


SnapActiveWindow(hkName := "") {
    global
    hwnd := WinExist("A")
    if !hwnd
        return
    if (StrLower(WinGetProcessName(hwnd)) = StrLower(WinGetProcessName(A_ScriptHwnd)))
        return
    mon := MonitorFromHwnd(hwnd)
    if MonitorProtected(mon, hwnd) {
        Log("snap-active: monitor " Hex(mon) " is protected (fullscreen/media)")
        return
    }
    wa := MonitorWorkArea(mon)
    occ := CollectOccupied(mon, hwnd, wa)
    grid := DetectGrid(occ, wa)
    if (grid != "") {
        for cell in GridCells(grid, wa) {
            if !CellOccupied(cell, occ) {
                if (WinGetMinMax(hwnd) = 1)
                    WinRestoreGuarded(hwnd)
                SetWindowPosRect(hwnd, cell.l, cell.t, cell.r - cell.l, cell.b - cell.t)
                ScheduleReassert(hwnd, mon, 6, {l: cell.l, t: cell.t, r: cell.r, b: cell.b})
                QueueDeferred(hwnd, "tidy", mon,,, 1400)
                Log("snap-active " hwnd " into " grid " free cell")
                return
            }
        }
    }
    Log("snap-active: no free cell for " hwnd)
}


TidyNow(hkName := "") {
    global
    pt := CursorPoint()
    mon := MonitorFromPointPacked(pt.x, pt.y)
    TidyGrid(mon)
    Log("tidy-now on monitor " Hex(mon))
}
