; OpenHere — restore module
; Part of the v1.0.0 module split. See src/OpenHere.ahk.

; ------------------------------------------------------------
; Maximize -> restore. Remember every window we place, then watch for the
; user coming back from maximized/fullscreen. Apps often restore their own
; saved size instead of the slot they had, so put it back into the grid.
; WinRestoreGuarded marks our own restores so they don't count as user ones.
; ------------------------------------------------------------
WinRestoreGuarded(hwnd) {
    global gRestoreGuard
    gRestoreGuard[hwnd] := A_TickCount
    WinRestore(hwnd)
}


WindowCoversMonitor(hwnd, mon) {
    wa := MonitorWorkArea(mon)
    rc := VisibleRect(hwnd)
    l := Max(rc.left, wa.left), t := Max(rc.top, wa.top)
    r := Min(rc.right, wa.right), b := Min(rc.bottom, wa.bottom)
    if (r <= l || b <= t)
        return false
    return ((r - l) * (b - t)) >= 0.95 * (wa.right - wa.left) * (wa.bottom - wa.top)
}


TrackPlacement(hwnd, mon, desired) {
    global gMaxState
    if !DllCall("IsWindow", "ptr", hwnd)
        return
    pid := 0
    DllCall("GetWindowThreadProcessId", "ptr", hwnd, "uint*", &pid, "uint")
    gMaxState[hwnd] := {pid: pid, mm: WinGetMinMax(hwnd),
                        full: WindowCoversMonitor(hwnd, mon),
                        mon: mon,
                        desired: IsObject(desired)
                            ? {l: desired.l, t: desired.t, r: desired.r, b: desired.b}
                            : ""}
}


RestoreWatch() {
    global gMaxState, gRestoreGuard, gEnabled
    if (gMaxState.Count = 0)
        return
    for hwnd, st in gMaxState.Clone() {
        ; Prune dead and recycled handles even while paused: otherwise
        ; entries pile up and a stale st.mm fires a spurious re-placement
        ; the moment OpenHere is re-enabled.
        dead := !DllCall("IsWindow", "ptr", hwnd, "int")
        if (!dead && st.HasOwnProp("pid") && st.pid) {
            pid := 0
            DllCall("GetWindowThreadProcessId", "ptr", hwnd, "uint*", &pid, "uint")
            if (pid && pid != st.pid)
                dead := true
        }
        if dead {
            ; gRestoreGuard only has entries for windows OpenHere itself
            ; restored, so deleting blindly throws on every other window.
            if gMaxState.Has(hwnd)
                gMaxState.Delete(hwnd)
            if gRestoreGuard.Has(hwnd)
                gRestoreGuard.Delete(hwnd)
            continue
        }
        if !gEnabled
            continue
        mm := WinGetMinMax(hwnd)
        full := WindowCoversMonitor(hwnd, st.mon)
        restored := ((st.mm = 1 && mm = 0) || (st.full && !full && mm = 0))
        st.mm := mm
        st.full := full
        if !restored
            continue
        if (gRestoreGuard.Has(hwnd) && A_TickCount - gRestoreGuard[hwnd] < 2500) {
            ; Consume the guard: it just suppressed our own restore, and
            ; leaving it set would also swallow a genuine quick user
            ; restore inside the same window.
            gRestoreGuard.Delete(hwnd)
            continue
        }
        ; The window may have been moved to another monitor since it was
        ; tracked (Win+Shift+arrow). Re-derive the monitor instead of
        ; yanking it back to the stale one.
        curMon := MonitorFromHwnd(hwnd)
        if curMon {
            st.mon := curMon
            QueueDeferred(hwnd, "restore", curMon, 0, "", 350)
        }
    }
}


RePlaceRestored(hwnd, mon) {
    global gMaxState, gEnabled, gPlacement
    if (!gEnabled || gPlacement != "snap" || !DllCall("IsWindow", "ptr", hwnd))
        return
    if (WinGetMinMax(hwnd) != 0)
        return
    ; An app that arranges itself stays where the app put it.
    if IsSelfManagingProc(WinGetProcessName(hwnd))
        return
    ; The queued monitor may be stale (the user moved the window after
    ; maximizing). Derive it fresh so the window is re-placed where it is.
    curMon := MonitorFromHwnd(hwnd)
    if curMon
        mon := curMon
    wa := MonitorWorkArea(mon)
    if MonitorProtected(mon, hwnd)
        return
    occ := CollectOccupied(mon, hwnd, wa)
    grid := DetectGrid(occ, wa)
    if (grid = "")
        return
    cells := GridCells(grid, wa)
    regions := FreeRegions(cells, occ, GridAllowsMerge(grid, wa))
    rc := VisibleRect(hwnd)
    for cell in cells {
        if (Abs(rc.left - cell.l) <= 8 && Abs(rc.top - cell.t) <= 8
            && Abs(rc.right - cell.r) <= 8 && Abs(rc.bottom - cell.b) <= 8)
            return  ; already back in its slot
    }
    for region in regions {
        if (Abs(rc.left - region.l) <= 8 && Abs(rc.top - region.t) <= 8
            && Abs(rc.right - region.r) <= 8 && Abs(rc.bottom - region.b) <= 8)
            return  ; already back in its slot
    }
    cell := ""
    st := gMaxState.Has(hwnd) ? gMaxState[hwnd] : ""
    if (st && IsObject(st.desired) && !CellOccupied(st.desired, occ))
        cell := st.desired
    if (!cell) {
        for region in regions {
            cell := region
            break
        }
    }
    if (!cell)
        return
    SetWindowPosRect(hwnd, cell.l, cell.t, cell.r - cell.l, cell.b - cell.t)
    Log("restored " hwnd " re-placed into " GridName(grid) " slot")
    TrackPlacement(hwnd, mon, cell)
    MarkPlaced(hwnd, mon, cell)
    ScheduleReassert(hwnd, mon, 1, cell, 2)
}
