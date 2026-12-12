; OpenHere — drag module
; Part of the v1.0.0 module split. See src/OpenHere.ahk.

; ------------------------------------------------------------
; Live drag awareness. While the user drags a window, no re-assert or
; tidy runs. On release, the window is snapped into the empty cell it
; was dropped over. This removes cross-monitor drag lag and makes it
; possible to refill a cell after another window was closed.
; ------------------------------------------------------------
DragWatch() {
    global gDragHwnd, gDragRect, gDragActive, gDragCell, gDragMon, gDragStartMon, gDragOverlay, gDragLastCellKey, gDragSplitHwnd, gDragSplitRect, gEnabled, gDragHist, gDragStartX, gDragStartY, gDragDwellMs, gDragFastSpeed
    ; Paused means paused: no snapping, no splitting, nothing. The master
    ; toggle is checked on every other entry point; the drag path was the
    ; one exception (a drop while paused still moved windows).
    if !gEnabled {
        if gDragHwnd
            CancelDrag()
        return
    }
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
        gDragStartX := mx
        gDragStartY := my
        gDragHist := [{x: mx, y: my, t: A_TickCount}]
        return
    }

    if !DllCall("IsWindow", "ptr", gDragHwnd) {
        CancelDrag()
        return
    }
    rc := WindowRect(gDragHwnd)
    becameActive := false
    if (!gDragActive && (Abs(rc.left - gDragRect.left) > 6 || Abs(rc.top - gDragRect.top) > 6)) {
        gDragActive := true
        becameActive := true
    }
    if !gDragActive
        return

    MouseGetPos &mx, &my
    if becameActive
        gDragHist := []   ; dwell clock starts at activation, not at the grab
                          ; (a pause BEFORE moving must not read as a stop)
    mon := MonitorFromPointPacked(mx, my)
    wa := MonitorWorkArea(mon)
    occ := CollectOccupied(mon, gDragHwnd, wa)
    grid := DetectGrid(occ, wa)

    ; Moving at all — fast, slow, or just a nudge — means the coarse
    ; slot by default (a whole 1/3 band on a portrait screen, a whole
    ; 1/2 on a landscape one): a direct drag always lands there. Only
    ; really stopping switches to the fine half of the band under the
    ; cursor (1/6 portrait, 1/4 landscape): the cursor held within a
    ; few px for dwell_ms. Moving again switches straight back, and
    ; the overlay shows the change live — which is how a 1/3 window in
    ; its own band shrinks to 1/6 (stop) and grows back (drag on).
    gDragHist.Push({x: mx, y: my, t: A_TickCount})
    while (gDragHist.Length > 1 && A_TickCount - gDragHist[1].t > gDragDwellMs + 1500)
        gDragHist.RemoveAt(1)
    dwell := DragDwellReached(gDragHist, gDragDwellMs)
    ; A super-fast flick toward a side/edge is the other fine-half
    ; signal: no stop needed, the flick direction picks the side.
    vel := DragVelocityFromSamples(gDragHist)
    flick := DragEdgeFlick(vel.vx, vel.vy, (wa.bottom - wa.top > wa.right - wa.left), gDragFastSpeed)
    found := 0, bestDist := 0
    gDragSplitHwnd := 0, gDragSplitRect := 0
    if (grid != "") {
        cells := GridCells(grid, wa)
        regions := FreeRegions(cells, occ, GridAllowsMerge(grid, wa))
        ; The cell under the cursor wins. When it is taken, halve its
        ; window instead of looking elsewhere: that is the only way to
        ; turn two stacked full-width windows into a side-by-side pair.
        hovered := 0
        for cell in cells {
            if (mx < cell.l || mx > cell.r || my < cell.t || my > cell.b)
                continue
            hovered := cell
            break
        }
        ; Edge flick: a super-fast move toward the left/right edge
        ; (portrait) or top/bottom edge (landscape) aims at the fine
        ; half on that side, immediately, mid-flick.
        if (flick && hovered) {
            rungs := LadderRungs(wa)
            if (rungs.Length >= 2) {
                et := EdgeFlickTarget(GridCells(rungs[2], wa), GridCells(rungs[1], wa), occ, mx, my, wa, flick)
                if et {
                    found := et.cell
                    gDragSplitHwnd := et.splitHwnd
                    gDragSplitRect := et.splitRect
                }
            }
        }
        ; Stopped (dwell) drag: aim at the fine half of the coarse band
        ; under the cursor (1/6 on portrait, 1/4 on landscape). The
        ; dragged window itself is excluded from occ, so stopping
        ; inside its own band shrinks a 1/3 window to 1/6, and moving
        ; again (dwell=false) takes the whole band back.
        if (dwell && hovered && !found) {
            rungs := LadderRungs(wa)
            if (rungs.Length >= 2) {
                st := SlowDragTarget(GridCells(rungs[2], wa), GridCells(rungs[1], wa), occ, mx, my, wa)
                if st {
                    found := st.cell
                    gDragSplitHwnd := st.splitHwnd
                    gDragSplitRect := st.splitRect
                }
            }
        }
        if (hovered && !found) {
            if (!CellOccupied(hovered, occ)) {
                ; Free space: take the whole empty region, not one cell
                ; of it. Dropping into an empty bottom row fills that
                ; row instead of halving it.
                for region in regions {
                    if (mx < region.l || mx > region.r || my < region.t || my > region.b)
                        continue
                    found := region
                    break
                }
                if !found
                    found := hovered
            } else {
                t := DragTargetFor(hovered, occ, mx, my, wa)
                if t {
                    found := t.cell
                    gDragSplitHwnd := t.splitHwnd
                    gDragSplitRect := t.splitRect
                }
            }
        }
        ; Cursor outside the grid, or an unsplittable cell: nearest free slot.
        if !found {
            for region in regions {
                cx := (region.l + region.r) // 2, cy := (region.t + region.b) // 2
                dx := Max(0, Abs(mx - cx) - (region.r - region.l) // 2)
                dy := Max(0, Abs(my - cy) - (region.b - region.t) // 2)
                d := dx * dx + dy * dy
                if (!found || d < bestDist) {
                    found := region, bestDist := d
                }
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
    ; The key must include the size: a target that keeps its top-left but
    ; grows (half-cell split -> whole free region) has to re-render.
    key := mon "-" found.l "-" found.t "-" found.r "-" found.b
    if (key != gDragLastCellKey) {
        gDragLastCellKey := key
        ShowDragOverlay(found)
    }
}


; Resolve one hovered cell into a drop target. Free cell: snap into it.
; Taken cell: halve its owner and take the half under the cursor.
; The owner need not match the cell exactly: a window spanning the
; whole band (detected grid is finer than the band) covers this cell
; without owning it. Dropping on the covered half now splits that
; spanning window along its long edge — previously FindDragSplit
; found no exact match, no split was offered, and a half-window in the
; band could never grow back to the full band because the drop kept
; falling through to some other free region.
; The occupied window covering a cell: prefer the one containing the
; cursor (by largest overlap), else the largest overlap overall. A
; cell covered by two half-windows must resolve to the cursor's half,
; not whichever entry comes first in z-order.
CoveringWindow(cell, occ, mx, my) {
    best := 0, bestArea := 0, curBest := 0, curArea := 0
    for w in occ {
        ol := Max(w.l, cell.l), ot := Max(w.t, cell.t)
        orr := Min(w.r, cell.r), ob := Min(w.b, cell.b)
        if (orr <= ol || ob <= ot)
            continue
        a := (orr - ol) * (ob - ot)
        if (a > bestArea) {
            bestArea := a
            best := w
        }
        if (mx >= ol && mx <= orr && my >= ot && my <= ob && a > curArea) {
            curArea := a
            curBest := w
        }
    }
    return {w: curBest ? curBest : best, area: curBest ? curArea : bestArea, cur: curBest}
}


DragTargetFor(cell, occ, mx, my, wa := 0) {
    if !CellOccupied(cell, occ)
        return {cell: cell, splitHwnd: 0, splitRect: 0}
    sd := FindDragSplit(cell, occ, mx, my, wa)
    if !sd {
        cellArea := (cell.r - cell.l) * (cell.b - cell.t)
        cov := CoveringWindow(cell, occ, mx, my)
        pick := 0
        if (cov.cur && cov.w)
            pick := cov.w
        else if (cov.w && cellArea > 0 && cov.area > 0.5 * cellArea)
            pick := cov.w
        if pick {
            if (DragOwnerUnshrinkable(pick, wa))
                return {cell: cell, splitHwnd: 0, splitRect: 0}   ; occupy over it
            sd := FindDragSplit({l: pick.l, t: pick.t, r: pick.r, b: pick.b}, occ, mx, my, wa)
        }
    }
    if !sd
        return 0
    return {cell: sd.spot, splitHwnd: sd.hwnd, splitRect: sd.keep}
}


; Has the cursor really stopped? True when every sample for the last
; dwellMs stayed within radius px of the newest position. Any movement
; beyond the radius — fast or slow creep — resets the run, so a direct
; drag never reads as stopped, and stopping after a move starts a
; fresh dwell at the new spot.
DragDwellReached(samples, dwellMs, radius := 12) {
    if (samples.Length < 2)
        return false
    last := samples[samples.Length]
    t0 := last.t
    i := samples.Length
    while (i >= 1) {
        s := samples[i]
        dx := s.x - last.x, dy := s.y - last.y
        if (dx * dx + dy * dy > radius * radius)
            break
        t0 := s.t
        i -= 1
    }
    return (last.t - t0) >= dwellMs
}


; Recent cursor velocity (px/s) from drag samples {x, y, t}, over the
; last 200 ms so a settled cursor reads ~0 and a flick reads high.
DragVelocityFromSamples(samples, windowMs := 200) {
    if (samples.Length < 2)
        return {vx: 0, vy: 0}
    last := samples[samples.Length]
    first := last
    for s in samples {
        if (last.t - s.t <= windowMs) {
            first := s
            break
        }
    }
    dt := last.t - first.t
    if (dt <= 0)
        return {vx: 0, vy: 0}
    return {vx: (last.x - first.x) * 1000.0 / dt,
            vy: (last.y - first.y) * 1000.0 / dt}
}


; A super-fast flick toward a screen edge signals the fine half on
; that side: -1 toward the left/top edge, +1 toward right/bottom,
; 0 = no edge flick. Portrait flicks are horizontal, landscape ones
; vertical, and the flick axis must dominate the other by 1.5x so
; diagonal travel across the screen does not read as an edge flick.
DragEdgeFlick(vx, vy, portrait, fastSpeed) {
    if portrait {
        if (Abs(vx) > fastSpeed && Abs(vx) > 1.5 * Abs(vy))
            return (vx < 0) ? -1 : 1
    } else {
        if (Abs(vy) > fastSpeed && Abs(vy) > 1.5 * Abs(vx))
            return (vy < 0) ? -1 : 1
    }
    return 0
}


; Resolve one fine half-cell against occupancy: free -> take it;
; taken but the other half of the band free -> take that (never split
; a window that only owns its half); unshrinkable owner -> occupy the
; half over it; both halves taken -> split the band owner when one
; window owns the whole band, else the fine cell's owner.
FineHalfTarget(fine, band, fineCells, occ, mx, my, wa) {
    if !CellOccupied(fine, occ)
        return {cell: fine, splitHwnd: 0, splitRect: 0}
    cov := CoveringWindow(fine, occ, mx, my)
    if (cov.w && DragOwnerUnshrinkable(cov.w, wa))
        return {cell: fine, splitHwnd: 0, splitRect: 0}   ; occupy the fine half over it
    if band {
        for c in fineCells {
            if (c = fine)
                continue
            cx := (c.l + c.r) // 2, cy := (c.t + c.b) // 2
            if (cx < band.l || cx > band.r || cy < band.t || cy > band.b)
                continue
            if !CellOccupied(c, occ)
                return {cell: c, splitHwnd: 0, splitRect: 0}
        }
        t := DragTargetFor(band, occ, mx, my, wa)
        if t
            return t
    }
    return DragTargetFor(fine, occ, mx, my, wa)
}


; Stopped (dwell) drag target: the fine half under the cursor.
SlowDragTarget(fineCells, coarseCells, occ, mx, my, wa := 0) {
    fine := 0, band := 0
    for c in fineCells {
        if (mx >= c.l && mx <= c.r && my >= c.t && my <= c.b) {
            fine := c
            break
        }
    }
    if !fine
        return 0
    for c in coarseCells {
        if (mx >= c.l && mx <= c.r && my >= c.t && my <= c.b) {
            band := c
            break
        }
    }
    return FineHalfTarget(fine, band, fineCells, occ, mx, my, wa)
}


; Edge-flick target: the fine half on the flick side of the band under
; the cursor (left/right on portrait — wide bands — top/bottom on
; landscape — tall bands), regardless of which half the cursor is in
; yet: mid-flick it is still travelling toward that edge.
EdgeFlickTarget(fineCells, coarseCells, occ, mx, my, wa, side) {
    band := 0
    for c in coarseCells {
        if (mx >= c.l && mx <= c.r && my >= c.t && my <= c.b) {
            band := c
            break
        }
    }
    if !band
        return 0
    wideBand := ((band.r - band.l) >= (band.b - band.t))
    pick := 0
    for c in fineCells {
        cx := (c.l + c.r) // 2, cy := (c.t + c.b) // 2
        if (cx < band.l || cx > band.r || cy < band.t || cy > band.b)
            continue
        if !pick {
            pick := c
            continue
        }
        if wideBand
            pick := (side < 0) ? ((c.l < pick.l) ? c : pick) : ((c.l > pick.l) ? c : pick)
        else
            pick := (side < 0) ? ((c.t < pick.t) ? c : pick) : ((c.t > pick.t) ? c : pick)
    }
    if !pick
        return 0
    return FineHalfTarget(pick, band, fineCells, occ, (pick.l + pick.r) // 2, (pick.t + pick.b) // 2, wa)
}


; Halve the window that owns a taken cell. Returns the half the dragged
; window should take, plus the half its current owner keeps. Split along
; the longer edge, so a full-width row on a portrait monitor becomes two
; side-by-side windows. The cursor picks which side it lands on.
FindDragSplit(cell, occ, mx, my, wa := 0) {
    target := 0
    for w in occ {
        if (DragOwnerUnshrinkable(w, wa))
            continue
        if (Abs(w.l - cell.l) <= 8 && Abs(w.t - cell.t) <= 8
            && Abs(w.r - cell.r) <= 8 && Abs(w.b - cell.b) <= 8) {
            target := w
            break
        }
    }
    if !target
        return 0
    cw := cell.r - cell.l, ch := cell.b - cell.t
    if (cw >= ch) {
        half := cw // 2
        if (half < 320 || ch < 240)
            return 0
        if (mx < cell.l + half) {
            spot := {l: cell.l, t: cell.t, r: cell.l + half, b: cell.b}
            keep := {l: cell.l + half, t: cell.t, r: cell.r, b: cell.b}
        } else {
            spot := {l: cell.l + half, t: cell.t, r: cell.r, b: cell.b}
            keep := {l: cell.l, t: cell.t, r: cell.l + half, b: cell.b}
        }
    } else {
        half := ch // 2
        if (half < 240 || cw < 320)
            return 0
        if (my < cell.t + half) {
            spot := {l: cell.l, t: cell.t, r: cell.r, b: cell.t + half}
            keep := {l: cell.l, t: cell.t + half, r: cell.r, b: cell.b}
        } else {
            spot := {l: cell.l, t: cell.t + half, r: cell.r, b: cell.b}
            keep := {l: cell.l, t: cell.t, r: cell.r, b: cell.t + half}
        }
    }
    keep.pid := WindowPid(target.hwnd)   ; FinishDrag verifies the handle was not recycled
    return {hwnd: target.hwnd, spot: spot, keep: keep}
}


ShowDragOverlay(cell) {
    global gDragOverlay
    if !gDragOverlay {
        ; -DPIScale keeps x/y/w/h in physical pixels, matching the cell rects
        ; on a mixed-DPI monitor without the overlay drifting away from it.
        ; E0x20 = WS_EX_TRANSPARENT: clicks pass through the highlight to the
        ; window underneath. Without it a stuck overlay blocks the whole area.
        gDragOverlay := Gui("-DPIScale +AlwaysOnTop -Caption +ToolWindow +E0x08000000 +E0x20")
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


; Can this window actually be halved? Maximized windows ignore
; SetWindowPos resizing, and a fullscreen/monitor-covering window
; (WinGetMinMax=0 in F11) refuses to shrink too — splitting against
; either squeezed the dropped window into a 320px stick at the edge.
DragOwnerUnshrinkable(w, wa) {
    if (DllCall("IsWindow", "ptr", w.hwnd, "int") && WinGetMinMax(w.hwnd) = 1)
        return true
    if (wa && (wa.right - wa.left) * (wa.bottom - wa.top) > 0) {
        if ((w.r - w.l) * (w.b - w.t) >= 0.95 * (wa.right - wa.left) * (wa.bottom - wa.top))
            return true
    }
    return false
}


; A drag-split result below this is a sliver, not a slot: the partner's
; minimum size ate the newcomer's share. The automatic path uses the
; stricter SplitSpotTooSmall; a deliberate drop keeps more room (the
; live-tested 400px partner-gives-up-space case must still split).
DragResultTooSmall(cell) {
    return ((cell.r - cell.l) < 400 || (cell.b - cell.t) < 300)
}


FinishDrag() {
    global gDragHwnd, gDragActive, gDragCell, gDragMon, gDragStartMon, gDragSplitHwnd, gDragSplitRect, gSplitAt, gMaxState, gEnabled
    if !gEnabled {
        CancelDrag()
        return
    }
    if (gDragActive && gDragCell && DllCall("IsWindow", "ptr", gDragHwnd)) {
      try {
        hwnd := gDragHwnd
        cell := gDragCell
        ; Drop the holds from the old placement first: they still point at
        ; the slot the window came from and would drag it back there.
        DropHold(hwnd)
        if (WinGetMinMax(hwnd) = 1) {
            ; The user dragged the window to the top of the screen to
            ; maximize it. Snapping it into a cell here is the "it keeps
            ; going back to half screen" complaint. Leave it maximized and
            ; keep the slot it had, so a later restore comes back to it.
            st := gMaxState.Has(hwnd) ? gMaxState[hwnd] : ""
            slot := (st && IsObject(st.desired)) ? st.desired : cell
            if ((!st || !IsObject(st.desired)) && gDragSplitHwnd && IsObject(gDragSplitRect)) {
                ; Never record a split spot as a maximized window's restore
                ; slot: it overlaps the partner's kept half. The whole
                ; band is the coarsest honest fallback.
                slot := {l: Min(gDragSplitRect.l, cell.l), t: Min(gDragSplitRect.t, cell.t),
                         r: Max(gDragSplitRect.r, cell.r), b: Max(gDragSplitRect.b, cell.b)}
            }
            TrackPlacement(hwnd, gDragMon, slot)
            MarkPlaced(hwnd, gDragMon, slot)
            Log("drag: " hwnd " was maximized by the drag; leaving it")
        } else if (gDragSplitHwnd && IsObject(gDragSplitRect)
            && DllCall("IsWindow", "ptr", gDragSplitHwnd)) {
            keep := gDragSplitRect
            spotWant := {l: cell.l, t: cell.t, r: cell.r, b: cell.b}
            origPartner := {hwnd: gDragSplitHwnd,
                            l: Min(keep.l, spotWant.l), t: Min(keep.t, spotWant.t),
                            r: Max(keep.r, spotWant.r), b: Max(keep.b, spotWant.b)}
            waD := MonitorWorkArea(gDragMon)
            pidOK := !(keep.HasOwnProp("pid") && keep.pid && WindowPid(gDragSplitHwnd) != keep.pid)
            viable := pidOK && !DragOwnerUnshrinkable(origPartner, waD)
            if viable {
                FitSplitPair(gDragSplitHwnd, keep, hwnd, cell)
                live := VisibleRect(gDragSplitHwnd)
                livePartner := {hwnd: gDragSplitHwnd,
                                l: Max(live.left, waD.left), t: Max(live.top, waD.top),
                                r: Min(live.right, waD.right), b: Min(live.bottom, waD.bottom)}
                if (DragResultTooSmall(cell) || DragResultTooSmall(keep)
                    || DragOwnerUnshrinkable(livePartner, waD)) {
                    ; The partner's minimum size (or a mid-drag maximize)
                    ; squeezed the dropped window to a sliver. Give the
                    ; partner its whole slot back and occupy the intended
                    ; half over it instead of shipping a stick.
                    SetWindowPosRect(gDragSplitHwnd, origPartner.l, origPartner.t,
                        origPartner.r - origPartner.l, origPartner.b - origPartner.t)
                    TrackPlacement(gDragSplitHwnd, gDragMon, origPartner)
                    MarkPlaced(gDragSplitHwnd, gDragMon, origPartner)
                    viable := false
                }
            }
            if viable {
                TrackPlacement(gDragSplitHwnd, gDragMon, keep)
                TrackPlacement(hwnd, gDragMon, cell)
                MarkPlaced(gDragSplitHwnd, gDragMon, keep)
                MarkPlaced(hwnd, gDragMon, cell)
                ; The owner gave up half its slot and the dropped window has
                ; just found its place. Hold both briefly, or an app that
                ; restores its own size undoes the split right away. Apps that
                ; arrange themselves (Task Manager) are never held, even here.
                if !IsSelfManagingProc(WinGetProcessName(gDragSplitHwnd))
                    ScheduleReassert(gDragSplitHwnd, gDragMon, 2, keep, 2)
                if !IsSelfManagingProc(WinGetProcessName(hwnd))
                    ScheduleReassert(hwnd, gDragMon, 2, cell, 2)
                gSplitAt[gDragSplitHwnd] := A_TickCount
                Log("drag: split " gDragSplitHwnd " with " hwnd
                    " -> " keep.l "," keep.t "->" keep.r "," keep.b
                    " / " cell.l "," cell.t "->" cell.r "," cell.b)
            } else {
                ; Partner cannot halve (maximized/fullscreen) or its
                ; minimum would sliver us: leave it untouched and occupy
                ; the intended half over it at full intended size.
                SetWindowPosRect(hwnd, spotWant.l, spotWant.t,
                    spotWant.r - spotWant.l, spotWant.b - spotWant.t)
                TrackPlacement(hwnd, gDragMon, spotWant)
                MarkPlaced(hwnd, gDragMon, spotWant)
                if !IsSelfManagingProc(WinGetProcessName(hwnd))
                    ScheduleReassert(hwnd, gDragMon, 1, spotWant, 2)
                Log("drag: " hwnd " occupies half over unshrinkable " gDragSplitHwnd " (no split)")
            }
        } else {
            SetWindowPosRect(hwnd, cell.l, cell.t, cell.r - cell.l, cell.b - cell.t)
            TrackPlacement(hwnd, gDragMon, cell)
            MarkPlaced(hwnd, gDragMon, cell)
            if !IsSelfManagingProc(WinGetProcessName(hwnd))
                ScheduleReassert(hwnd, gDragMon, 1, cell, 2)
            Log("drag: snapped " hwnd " into " cell.l "," cell.t " on " Hex(gDragMon))
        }
        ; Windows pins a taskbar button to the monitor where the drag started.
        ; SetWindowPos does not move it, so refresh after a cross-monitor drop.
        if (gDragStartMon && gDragStartMon != MonitorFromHwnd(hwnd))
            QueueDeferred(hwnd, "activate",,,, 250, 0, WindowPid(hwnd))
      } catch Error as err {
        ; A partner dying mid-split must never strand the drag state.
        Log("drag finish failed: " err.Message " in " err.What)
      }
    }
    CancelDrag()
}


CancelDrag() {
    global gDragHwnd, gDragRect, gDragActive, gDragCell, gDragMon, gDragStartMon, gDragLastCellKey, gDragSplitHwnd, gDragSplitRect, gDragHist, gDragStartX, gDragStartY
    HideDragOverlay()
    gDragSplitHwnd := 0
    gDragSplitRect := 0
    gDragHist := []
    gDragStartX := 0
    gDragStartY := 0
    gDragHwnd := 0
    gDragRect := 0
    gDragStartMon := 0
    gDragActive := false
    gDragCell := 0
    gDragMon := 0
}
