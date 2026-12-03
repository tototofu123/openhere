; OpenHere — drag module
; Part of the v1.0.0 module split. See src/OpenHere.ahk.

; ------------------------------------------------------------
; Live drag awareness. While the user drags a window, no re-assert or
; tidy runs. On release, the window is snapped into the empty cell it
; was dropped over. This removes cross-monitor drag lag and makes it
; possible to refill a cell after another window was closed.
; ------------------------------------------------------------
DragWatch() {
    global gDragHwnd, gDragRect, gDragActive, gDragCell, gDragMon, gDragStartMon, gDragOverlay, gDragLastCellKey
    if !GetKeyState("LButton", "P") {
        if gDragHwnd
            FinishDrag()
        return
    }

    if !gDragHwnd {
        h := DllCall("GetForegroundWindow", "ptr")
        if !h || !DllCall("IsWindow", "ptr", h)
            return
        if (h = A_ScriptHwnd)
            return
        rc := WindowRect(h)
        vis := VisibleRect(h)
        MouseGetPos &mx, &my
        ; the press must be on the title/tab strip (a few px of slack for
        ; the invisible resize border and for tabbed browsers/terminals)
        if (my < vis.top - 4 || my > vis.top + 44 || mx < rc.left || mx > rc.right)
            return
        gDragHwnd := h
        gDragRect := rc
        gDragStartMon := MonitorFromHwnd(h)
        gDragActive := false
        gDragCell := 0
        return
    }

    if !DllCall("IsWindow", "ptr", gDragHwnd) {
        CancelDrag()
        return
    }
    rc := WindowRect(gDragHwnd)
    if (!gDragActive && (Abs(rc.left - gDragRect.left) > 6 || Abs(rc.top - gDragRect.top) > 6))
        gDragActive := true
    if !gDragActive
        return

    MouseGetPos &mx, &my
    mon := MonitorFromPointPacked(mx, my)
    wa := MonitorWorkArea(mon)
    occ := CollectOccupied(mon, gDragHwnd, wa)
    grid := DetectGrid(occ, wa)
    found := 0, bestDist := 0
    if (grid != "") {
        ; Highlight the slot the window would land in. If the cursor is
        ; over a taken slot, aim at the nearest free one so there is
        ; always a blue target while the user is moving the window.
        for cell in GridCells(grid, wa) {
            if CellOccupied(cell, occ)
                continue
            cx := (cell.l + cell.r) // 2, cy := (cell.t + cell.b) // 2
            dx := Max(0, Abs(mx - cx) - (cell.r - cell.l) // 2)
            dy := Max(0, Abs(my - cy) - (cell.b - cell.t) // 2)
            d := dx * dx + dy * dy
            if (!found || d < bestDist) {
                found := cell, bestDist := d
            }
        }
    }
    if !found {
        HideDragOverlay()
        gDragCell := 0
        return
    }
    gDragCell := found
    gDragMon := mon
    key := mon "-" found.l "-" found.t
    if (key != gDragLastCellKey) {
        gDragLastCellKey := key
        ShowDragOverlay(found)
    }
}


ShowDragOverlay(cell) {
    global gDragOverlay
    if !gDragOverlay {
        ; -DPIScale keeps x/y/w/h in physical pixels, matching the cell rects
        ; on a mixed-DPI monitor without the overlay drifting away from it.
        gDragOverlay := Gui("-DPIScale +AlwaysOnTop -Caption +ToolWindow +E0x08000000")
        gDragOverlay.BackColor := "00A0E9"
        WinSetTransparent(80, gDragOverlay)
    }
    gDragOverlay.Show("x" cell.l " y" cell.t " w" (cell.r - cell.l) " h" (cell.b - cell.t) " NA")
}


HideDragOverlay() {
    global gDragOverlay, gDragLastCellKey
    if gDragOverlay
        gDragOverlay.Hide()
    gDragLastCellKey := ""
}


FinishDrag() {
    global gDragHwnd, gDragActive, gDragCell, gDragMon, gDragStartMon, gPending
    if (gDragActive && gDragCell && DllCall("IsWindow", "ptr", gDragHwnd)) {
        hwnd := gDragHwnd
        cell := gDragCell
        SetWindowPosRect(hwnd, cell.l, cell.t, cell.r - cell.l, cell.b - cell.t)
        TrackPlacement(hwnd, gDragMon, cell)
        Log("drag: snapped " hwnd " into free cell on " Hex(gDragMon))
        ; Windows pins a taskbar button to the monitor where the drag started.
        ; SetWindowPos does not move it, so refresh after a cross-monitor drop.
        if (gDragStartMon && gDragStartMon != MonitorFromHwnd(hwnd))
            QueueDeferred(hwnd, "activate",,,, 250)
        remaining := []
        for item in gPending {
            if (item.hwnd = gDragHwnd && (item.kind = "reassert" || item.kind = "tidy"))
                continue
            remaining.Push(item)
        }
        gPending := remaining
    }
    CancelDrag()
}


CancelDrag() {
    global gDragHwnd, gDragRect, gDragActive, gDragCell, gDragMon, gDragStartMon, gDragLastCellKey
    HideDragOverlay()
    gDragHwnd := 0
    gDragRect := 0
    gDragStartMon := 0
    gDragActive := false
    gDragCell := 0
    gDragMon := 0
}
