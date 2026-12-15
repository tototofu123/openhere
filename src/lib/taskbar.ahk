; OpenHere — taskbar module
; Part of the v1.0.0 module split. See src/OpenHere.ahk.

ActivateForTaskbar(hwnd, queuedAt := 0, expectPid := 0) {
    global gLastActive
    if !DllCall("IsWindow", "ptr", hwnd)
        return
    if (expectPid && WindowPid(hwnd) != expectPid) {
        Log("taskbar refresh skipped for " hwnd " (handle recycled since queueing)")
        return
    }
    if (WinGetMinMax(hwnd) = -1)
        return
    if (queuedAt) {
        ; The user deliberately switched to another window after this
        ; refresh was queued (~350 ms after placement). Foregrounding
        ; now would steal their focus for a taskbar-button cosmetic.
        fgNow := DllCall("GetForegroundWindow", "ptr")
        if (fgNow && fgNow != hwnd && gLastActive.Has(fgNow) && gLastActive[fgNow] > queuedAt) {
            Log("taskbar refresh skipped for " hwnd " (user switched windows after queueing)")
            return
        }
    }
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

    ; The taskbar button follows on its own: a plain SetWindowPos across
    ; monitors moves it to the other taskbar, background window included
    ; (measured on this machine). This used to round-trip the window with
    ; Win+Shift+Right / Win+Shift+Left, which made it visibly jump to the
    ; other monitor and back — the loudest bounce of them all — and pushed
    ; those key presses into whichever app had the focus.
    Log("refreshed taskbar button for " hwnd " on " Hex(MonitorFromHwnd(hwnd)))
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
    hwnd := WinExist("A")
    if !hwnd
        return
    SnapWindow(hwnd)
}


; Snap one window into the next free region on its monitor (the body
; of the snap hotkey, shared with the agent `snap` command).
SnapWindow(hwnd) {
    global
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
        regions := FreeRegions(GridCells(grid, wa), occ, GridAllowsMerge(grid, wa))
        for region in regions {
            if (WinGetMinMax(hwnd) = 1)
                WinRestoreGuarded(hwnd)
            SetWindowPosRect(hwnd, region.l, region.t, region.r - region.l, region.b - region.t)
            TrackPlacement(hwnd, mon, region)
            MarkPlaced(hwnd, mon, region)
            ; Manual snap still places the window, but an app that arranges
            ; itself is not held afterwards (same rule as HandleWindow).
            if !IsSelfManagingProc(WinGetProcessName(hwnd))
                ScheduleReassert(hwnd, mon, 1, region, 2)
            QueueDeferred(hwnd, "tidy", mon,,, 1400)
            Log("snap-active " hwnd " into " GridName(grid) " free region")
            return
        }
    }
    Log("snap-active: no free cell for " hwnd)
}


; Move a window one step up/down in the z-order (GW_HWNDPREV=3 is the
; window above, GW_HWNDNEXT=2 below; SetWindowPos insert-after places
; directly below the given handle, HWND_TOP=-1 is the very top).
ZOrderRaise(hwnd) {
    if !DllCall("IsWindow", "ptr", hwnd)
        return
    above := DllCall("GetWindow", "ptr", hwnd, "uint", 3, "ptr")
    if !above
        return
    aboveAbove := DllCall("GetWindow", "ptr", above, "uint", 3, "ptr")
    insertAfter := aboveAbove ? aboveAbove : -1
    DllCall("SetWindowPos", "ptr", hwnd, "ptr", insertAfter,
            "int", 0, "int", 0, "int", 0, "int", 0,
            "uint", SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE | SWP_NOOWNERZORDER, "int")
}


ZOrderLower(hwnd) {
    if !DllCall("IsWindow", "ptr", hwnd)
        return
    below := DllCall("GetWindow", "ptr", hwnd, "uint", 2, "ptr")
    if !below
        return
    DllCall("SetWindowPos", "ptr", hwnd, "ptr", below,
            "int", 0, "int", 0, "int", 0, "int", 0,
            "uint", SWP_NOSIZE | SWP_NOMOVE | SWP_NOACTIVATE | SWP_NOOWNERZORDER, "int")
}


RaiseActiveWindow(*) {
    hwnd := WinExist("A")
    if hwnd
        ZOrderRaise(hwnd)
}


LowerActiveWindow(*) {
    hwnd := WinExist("A")
    if hwnd
        ZOrderLower(hwnd)
}


TidyNow(hkName := "") {
    global
    pt := CursorPoint()
    mon := MonitorFromPointPacked(pt.x, pt.y)
    TidyGrid(mon)
    Log("tidy-now on monitor " Hex(mon))
}
